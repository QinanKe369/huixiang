package com.huixiang.huixiang

import android.app.AlarmManager
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.database.sqlite.SQLiteDatabase
import android.os.Build
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.LinkedHashMap
import java.util.Locale
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * 本地存储与自动归位（原生 SQLite 直写 huixiang.db，与 Flutter sqflite 共用同一数据库）
 * 支持：任务自动归位、笔记库归位（groups/chunks/docs）、纯录音胶囊、快照改归位与撤回、小组件今日打勾、原生精确闹钟。
 */
object FlashStore {
    private val lock = Any()
    private const val DB_NAME = "huixiang.db"
    const val ACTION_FLASH_ALARM = "com.huixiang.huixiang.FLASH_ALARM"
    const val ACTION_STOP_FLASH_ALARM = "com.huixiang.huixiang.STOP_FLASH_ALARM"
    // 时间段任务「结束提醒」的 PendingIntent requestCode / 通知 id 偏移（主提醒用 taskId / 91000000+taskId）
    const val END_ALARM_OFFSET = 4000000
    const val END_NOTIF_OFFSET = 4000000

    const val COLOR_CAT = 1
    const val COLOR_REMIND = 2
    const val COLOR_NONE = 3
    const val COLOR_SUB = 4
    const val COLOR_NOTE = 5

    const val DEFAULT_NOTE_GROUP = "闪念笔记"
    private val VOICE_RE = Regex("""\[hxvoice:([^\]|]+)\|(\d+)\]""")

    data class QuickParsed(val title: String, val priority: Int, val dueMs: Long?, val repeat: String, val endMs: Long? = null)
    data class PlaceOutcome(val ok: Boolean, val desc: String, val kind: String, val targetId: Int)
    data class SimpleTask(val id: Int, val title: String, val note: String, val catId: Int, val subs: String)
    data class NoteGroupItem(val id: Int, val name: String)

    // ---------------- 数据库打开（修 busy_timeout 必须执行游标才生效） ----------------
    private fun openDb(context: Context): SQLiteDatabase? {
        return try {
            val f = context.getDatabasePath(DB_NAME)
            if (!f.exists()) return null
            val d = SQLiteDatabase.openDatabase(f.absolutePath, null, SQLiteDatabase.OPEN_READWRITE)
            try {
                d.rawQuery("PRAGMA busy_timeout = 4000", null).use { it.moveToFirst() }
            } catch (_: Exception) {}
            d
        } catch (_: Exception) { null }
    }

    private fun logHistory(db: SQLiteDatabase, action: String, detail: String) {
        try {
            val cv = ContentValues()
            cv.put("ts", System.currentTimeMillis())
            cv.put("action", action)
            cv.put("detail", if (detail.length > 300) detail.substring(0, 300) else detail)
            db.insert("history", null, cv)
        } catch (_: Exception) {}
    }

    // ---------------- 音频标记工具（Flutter 端按同一格式解析） ----------------
    fun voiceTagOf(path: String, sec: Int): String = "[hxvoice:$path|$sec]"

    fun hasVoice(text: String): Boolean = text.contains("[hxvoice:")

    fun voiceLabelOf(text: String): String {
        val m = VOICE_RE.find(text) ?: return ""
        val sec = m.groupValues[2].toIntOrNull() ?: 0
        return "🎙 语音（${sec}秒）"
    }

    fun stripVoiceTag(text: String): String = VOICE_RE.replace(text, "").trim()

    // ---------------- 分类 / 笔记分组 / 文档 ----------------
    private fun catNameOf(cats: List<Pair<Int, String>>, id: Int): String {
        for (c in cats) if (c.first == id) return c.second
        return "未分类"
    }

    fun catList(context: Context): List<Pair<Int, String>> = synchronized(lock) {
        val out = ArrayList<Pair<Int, String>>()
        val db = openDb(context) ?: return out
        try { out.addAll(catListInner(db)) } catch (_: Exception) {} finally { try { db.close() } catch (_: Exception) {} }
        out
    }

    private fun catListInner(db: SQLiteDatabase): List<Pair<Int, String>> {
        val out = ArrayList<Pair<Int, String>>()
        db.rawQuery("SELECT id, name FROM cats ORDER BY ord, id", null).use { c ->
            while (c.moveToNext()) out.add(Pair(c.getInt(0), c.getString(1) ?: ""))
        }
        return out
    }

    private fun groupListInner(db: SQLiteDatabase): List<NoteGroupItem> {
        val out = ArrayList<NoteGroupItem>()
        db.rawQuery("SELECT id, name FROM groups ORDER BY ord, id", null).use { c ->
            while (c.moveToNext()) out.add(NoteGroupItem(c.getInt(0), c.getString(1) ?: ""))
        }
        return out
    }

    fun groupList(context: Context): List<NoteGroupItem> = synchronized(lock) {
        val out = ArrayList<NoteGroupItem>()
        val db = openDb(context) ?: return out
        try {
            out.addAll(groupListInner(db))
        } catch (_: Exception) {} finally { try { db.close() } catch (_: Exception) {} }
        out
    }

    // 取或建「闪念笔记」分组（默认落点）
    private fun ensureGroupInner(db: SQLiteDatabase, wantedId: Int?): Pair<Int, String> {
        val groups = groupListInner(db)
        if (wantedId != null && wantedId > 0) {
            for (g in groups) if (g.id == wantedId) return Pair(g.id, g.name)
        }
        for (g in groups) if (g.name == DEFAULT_NOTE_GROUP) return Pair(g.id, g.name)
        var maxOrd = 0
        db.rawQuery("SELECT COALESCE(MAX(ord), 0) FROM groups", null).use { c ->
            if (c.moveToFirst()) maxOrd = c.getInt(0)
        }
        val cv = ContentValues()
        cv.put("name", DEFAULT_NOTE_GROUP); cv.put("ord", maxOrd + 1)
        val newId = db.insert("groups", null, cv)
        return Pair(newId.toInt(), DEFAULT_NOTE_GROUP)
    }

    fun ensureDefaultGroupId(context: Context): Int = synchronized(lock) {
        val db = openDb(context) ?: return 0
        try {
            val r = ensureGroupInner(db, null)
            r.first
        } catch (_: Exception) { 0 } finally { try { db.close() } catch (_: Exception) {} }
    }

    // docs 表（id, filename）建或复用「闪念速记」文档，chunks 通过 docId 关联
    private fun ensureFlashDocInner(db: SQLiteDatabase): Int {
        db.rawQuery("SELECT id FROM docs WHERE filename=? LIMIT 1", arrayOf("闪念速记")).use { c ->
            if (c.moveToFirst()) return c.getInt(0)
        }
        val cv = ContentValues(); cv.put("filename", "闪念速记")
        return db.insert("docs", null, cv).toInt()
    }

    // ---------------- 一句话时间/优先级解析（与 lib/nlp.dart 一致） ----------------
    // 时间段解析：「上午11:00到下午4:00睡觉」「晚上10点到凌晨2点」「11点到4点」等 → 一条任务，开始/结束各提醒一次
    private const val RANGE_PERIOD = "(?:凌晨|早上|上午|中午|下午|晚上|夜里)?"
    // 时:分 / 时：分 / 时.分 / 时。分（语音输入法常把冒号写成点）
    private const val RANGE_HM = "(?:[:：]\\s*\\d{1,2}|[.。]\\s*\\d{2})"
    private const val RANGE_TOKEN = "$RANGE_PERIOD\\s*\\d{1,2}\\s*(?:$RANGE_HM|(?:点|时)\\s*(?:半|\\d{1,2}\\s*分?)?)?"
    // 带分钟精度的时钟标记（语音逗号写法用；两边都必须带分钟）
    private const val RANGE_MIN_TOKEN = "$RANGE_PERIOD\\s*\\d{1,2}\\s*(?:$RANGE_HM|(?:点|时)\\s*(?:半|\\d{1,2}\\s*分?))"
    private const val RANGE_SEP_PUNCT = "[\\s，,、；;]*"
    // 「到」前后可能带语音多出来的逗号/顿号/空格：上午6:49，到上午6:50睡觉
    private val RANGE_RE = Regex("(从|自)?$RANGE_SEP_PUNCT($RANGE_TOKEN)\\s*(?:睡|上班|工作|学习|开会|上课|休息|值班)?$RANGE_SEP_PUNCT(?:一直|直接)?$RANGE_SEP_PUNCT(?:到|至|~|～|—|–|－|-)$RANGE_SEP_PUNCT($RANGE_TOKEN)")
    private val COMMA_RANGE_RE = Regex("(从|自)?\\s*($RANGE_MIN_TOKEN)\\s*(?:[，,、；;]|\\s+)\\s*($RANGE_MIN_TOKEN)")
    private val SINGLE_CLOCK_RE = Regex("(凌晨|早上|上午|中午|下午|晚上|夜里)?\\s*(\\d{1,2})\\s*(?:[:：]\\s*\\d{1,2}|[.。]\\s*\\d{2}|(?:点|时)\\s*(?:半|\\d{1,2}\\s*分?)?)")

    private fun parseClockToken(token: String): Triple<Int, Int, String>? {
        val s = token.trim()
        val m = Regex("""^(凌晨|早上|上午|中午|下午|晚上|夜里)?\s*(\d{1,2})\s*(.*)$""").find(s) ?: return null
        val h = m.groupValues[2].toIntOrNull() ?: return null
        val period = m.groupValues[1]
        val tail = m.groupValues[3].trim()
        var mi = 0
        if (tail.isNotEmpty()) {
            when {
                tail.startsWith(":") || tail.startsWith("：") ->
                    mi = Regex("""^(\d{1,2})""").find(tail.substring(1).trim())?.groupValues?.get(1)?.toIntOrNull() ?: return null
                tail.startsWith(".") || tail.startsWith("。") ->
                    mi = Regex("""^(\d{2})""").find(tail.substring(1).trim())?.groupValues?.get(1)?.toIntOrNull() ?: return null
                tail.startsWith("点") || tail.startsWith("时") -> {
                    val rest = tail.substring(1).trim()
                    mi = if (rest.startsWith("半")) 30
                    else Regex("""^(\d{1,2})""").find(rest)?.groupValues?.get(1)?.toIntOrNull() ?: 0
                }
                else -> return null
            }
        }
        if (h > 23 || mi > 59) return null
        return Triple(h, mi, period)
    }

    private fun applyPeriodH(h0: Int, period: String): Int {
        var h = h0
        when (period) {
            "下午", "晚上", "夜里" -> if (h < 12) h += 12
            "中午" -> if (h in 1..5) h += 12
            "凌晨" -> if (h == 12) h = 0
            "早上", "上午" -> if (h == 12) h = 0
        }
        return h
    }

    // 24 小时制 → 中文习惯叫法：上午11:00 / 下午4:00 / 凌晨2:00 / 晚上8:00
    fun cnClock(ms: Long): String {
        val c = Calendar.getInstance()
        c.timeInMillis = ms
        val h = c.get(Calendar.HOUR_OF_DAY)
        val mi = c.get(Calendar.MINUTE)
        val mm = if (mi < 10) "0$mi" else "$mi"
        val h12 = if (h % 12 == 0) 12 else h % 12
        val p = when {
            h < 6 -> "凌晨"
            h < 9 -> "早上"
            h < 12 -> "上午"
            h == 12 -> "中午"
            h < 18 -> "下午"
            else -> "晚上"
        }
        return "$p$h12:$mm"
    }

    private val weekMap: LinkedHashMap<String, Int> by lazy {
        val m = LinkedHashMap<String, Int>()
        val arr = listOf("周一" to 1, "周二" to 2, "周三" to 3, "周四" to 4, "周五" to 5, "周六" to 6, "周日" to 7,
            "星期一" to 1, "星期二" to 2, "星期三" to 3, "星期四" to 4, "星期五" to 5, "星期六" to 6, "星期日" to 7, "星期天" to 7)
        for (e in arr) m[e.first] = e.second
        m
    }

    fun parseQuick(raw: String, nowMs: Long = System.currentTimeMillis()): QuickParsed {
        var s = raw.trim()
        var priority = 1
        var repeat = "none"
        var hasDate = false

        if (Regex("每天|每日").containsMatchIn(s)) repeat = "daily"
        else if (Regex("每周|每星期").containsMatchIn(s)) repeat = "weekly"
        else if (Regex("每月").containsMatchIn(s)) repeat = "monthly"

        val nowCal = Calendar.getInstance()
        nowCal.timeInMillis = nowMs
        val nYear = nowCal.get(Calendar.YEAR)
        val nMonth = nowCal.get(Calendar.MONTH)
        val nDay = nowCal.get(Calendar.DAY_OF_MONTH)

        if (Regex("重要|紧急|立刻|马上").containsMatchIn(s) ||
            Regex("(^|\\s)p1(\\s|$)", RegexOption.IGNORE_CASE).containsMatchIn(s)) priority = 2
        if (Regex("(^|\\s)p3(\\s|$)").containsMatchIn(s) || Regex("不重要|随便|有空").containsMatchIn(s)) priority = 0

        val day = Calendar.getInstance()
        day.timeInMillis = nowMs
        day.set(Calendar.HOUR_OF_DAY, 0); day.set(Calendar.MINUTE, 0); day.set(Calendar.SECOND, 0); day.set(Calendar.MILLISECOND, 0)

        when {
            Regex("明早|明天早上|明天上午").containsMatchIn(s) -> {
                day.add(Calendar.DAY_OF_MONTH, 1); hasDate = true
                s = Regex("明早|明天早上|明天上午").replace(s, "")
            }
            Regex("明晚|明天下午").containsMatchIn(s) -> {
                day.add(Calendar.DAY_OF_MONTH, 1); hasDate = true
                s = Regex("明晚|明天下午").replace(s, "")
            }
            s.contains("明天") -> {
                day.add(Calendar.DAY_OF_MONTH, 1); hasDate = true; s = s.replace("明天", "")
            }
            s.contains("大后天") -> {
                day.add(Calendar.DAY_OF_MONTH, 3); hasDate = true; s = s.replace("大后天", "")
            }
            s.contains("后天") -> {
                day.add(Calendar.DAY_OF_MONTH, 2); hasDate = true; s = s.replace("后天", "")
            }
            Regex("今天|今晚").containsMatchIn(s) -> {
                hasDate = true; s = Regex("今天|今晚").replace(s, "")
            }
        }

        for (e in weekMap.entries) {
            if (s.contains(e.key)) {
                val wd = day.get(Calendar.DAY_OF_WEEK)
                val isoWd = if (wd == Calendar.SUNDAY) 7 else wd - 1
                val diff = (e.value - isoWd + 7) % 7
                day.add(Calendar.DAY_OF_MONTH, if (diff == 0) 7 else diff)
                hasDate = true
                s = s.replace(e.key, "")
                break
            }
        }

        val md = Regex("""(\d{1,2})月(\d{1,2})[日号]""").find(s)
        if (md != null) {
            val m = (md.groupValues[1].toIntOrNull() ?: 1) - 1
            val dd = md.groupValues[2].toIntOrNull() ?: 1
            val dt = Calendar.getInstance()
            dt.set(nYear, m, dd, 0, 0, 0); dt.set(Calendar.MILLISECOND, 0)
            if (dt.timeInMillis < day.timeInMillis) dt.set(Calendar.YEAR, nYear + 1)
            day.timeInMillis = dt.timeInMillis
            hasDate = true
            s = s.replace(md.value, "")
        }

        var dueMs: Long? = null
        var endMs: Long? = null

        // 先识别时间段（A 到 B / 语音逗号写法 A，B）：识别成功后不再按单点时间解析
        val rm = RANGE_RE.find(s) ?: COMMA_RANGE_RE.find(s)
        if (rm != null) {
            val a = parseClockToken(rm.groupValues[2])
            val b = parseClockToken(rm.groupValues[3])
            if (a != null && b != null) {
                var h1 = applyPeriodH(a.first, a.third)
                var h2 = applyPeriodH(b.first, b.third)
                if (b.third.isEmpty()) {
                    // 按「时+分」比较：6:21~6:22 是同一上午的 6:22，不能只比小时（否则变成 18:22）
                    val min1 = h1 * 60 + a.second
                    val min2 = h2 * 60 + b.second
                    if (min2 <= min1) {
                        if (h1 >= 18 && h2 <= 6) h2 += 24   // 晚上10点到2点 → 次日凌晨2点
                        else if (h2 < 12) h2 += 12          // 上午11点到4点 → 下午4点
                    }
                }
                val c1 = day.clone() as Calendar
                c1.set(Calendar.HOUR_OF_DAY, h1); c1.set(Calendar.MINUTE, a.second)
                c1.set(Calendar.SECOND, 0); c1.set(Calendar.MILLISECOND, 0)
                val c2 = day.clone() as Calendar
                c2.set(Calendar.HOUR_OF_DAY, h2); c2.set(Calendar.MINUTE, b.second)
                c2.set(Calendar.SECOND, 0); c2.set(Calendar.MILLISECOND, 0)
                if (!c2.after(c1)) c2.add(Calendar.DAY_OF_MONTH, 1)
                // 只有结束时间也过去了才顺延到明天；时间段进行中（已开始未结束）保持今天
                if (!hasDate && c2.timeInMillis < nowMs) {
                    c1.add(Calendar.DAY_OF_MONTH, 1)
                    c2.add(Calendar.DAY_OF_MONTH, 1)
                }
                dueMs = c1.timeInMillis
                endMs = c2.timeInMillis
                s = s.removeRange(rm.range)
            }
        }

        if (endMs == null) {
            var hh: Int? = null
            var mm = 0
            val tm = SINGLE_CLOCK_RE.find(s)
            val tc = if (tm != null) parseClockToken(tm.value) else null
            if (tm != null && tc != null) {
                hh = applyPeriodH(tc.first, tc.third)
                mm = tc.second
                if (hh in 0..23) {
                    s = s.removeRange(tm.range)
                } else {
                    hh = null
                }
            }

            if (hh != null) {
                val d = day.clone() as Calendar
                d.set(Calendar.HOUR_OF_DAY, hh); d.set(Calendar.MINUTE, mm); d.set(Calendar.SECOND, 0); d.set(Calendar.MILLISECOND, 0)
                if (!hasDate && d.timeInMillis < nowMs) d.add(Calendar.DAY_OF_MONTH, 1)
                dueMs = d.timeInMillis
            } else if (hasDate) {
                val d = day.clone() as Calendar
                d.set(Calendar.HOUR_OF_DAY, 9); d.set(Calendar.MINUTE, 0); d.set(Calendar.SECOND, 0); d.set(Calendar.MILLISECOND, 0)
                dueMs = d.timeInMillis
            }
        }

        var title = Regex("每天|每日|每周|每星期|每月|重要|紧急|立刻|马上|不重要|随便|有空").replace(s, "")
        title = Regex("""(^|\s)[pP][0-3](\s|$)""").replace(title, " ")
        title = Regex("""\s+""").replace(title, " ").trim()
        if (title.isEmpty()) title = raw.trim()
        return QuickParsed(title, priority, dueMs, repeat, endMs)
    }

    // ---------------- 相似度（二元+单字指纹余弦） ----------------
    private fun fingerprint(text: String): HashMap<String, Int> {
        val t = text.replace(Regex("""\s+"""), "")
        val f = HashMap<String, Int>()
        if (t.length >= 2) {
            for (i in 0 until t.length - 1) {
                val bi = t.substring(i, i + 2)
                f[bi] = (f[bi] ?: 0) + 1
            }
        }
        for (i in 0 until t.length) {
            val c = t[i].toString()
            f[c] = (f[c] ?: 0) + 1
        }
        return f
    }

    private fun similarity(a: Map<String, Int>, b: Map<String, Int>): Double {
        if (a.isEmpty() || b.isEmpty()) return 0.0
        var dot = 0.0; var na = 0.0; var nb = 0.0
        for ((k, v) in a) {
            na += v * v
            val bv = b[k]
            if (bv != null) dot += v * bv
        }
        for ((_, v) in b) nb += v * v
        if (na == 0.0 || nb == 0.0) return 0.0
        return dot / (sqrt(na) * sqrt(nb))
    }

    // ---------------- 任务 / 子任务 / 笔记写入 ----------------
    private fun insertTask(db: SQLiteDatabase, title: String, catId: Int, priority: Int, dueMs: Long?, repeat: String, note: String = "", endMs: Long? = null): Int {
        val cv = ContentValues()
        cv.put("title", title); cv.put("note", note); cv.put("catId", catId); cv.put("priority", priority)
        if (dueMs != null) cv.put("dueMs", dueMs) else cv.putNull("dueMs")
        if (endMs != null && dueMs != null && endMs > dueMs) cv.put("endMs", endMs)
        cv.put("repeat", repeat); cv.put("done", 0); cv.putNull("doneAtMs"); cv.putNull("deletedAtMs")
        cv.put("subs", "[]"); cv.put("color", 0); cv.put("alertMode", 0); cv.putNull("taskSound")
        cv.put("vibProfile", 0); cv.put("vibOnMs", -1); cv.put("vibOffMs", -1); cv.put("vibDurSec", -1); cv.put("leadMin", 0)
        return try {
            db.insert("tasks", null, cv).toInt()
        } catch (_: Exception) {
            // 老库还没有 endMs 列时降级：不带 endMs 再插一次
            try {
                cv.remove("endMs")
                db.insert("tasks", null, cv).toInt()
            } catch (_: Exception) { -1 }
        }
    }

    private fun appendSub(db: SQLiteDatabase, taskId: Int, text: String) {
        var old = "[]"
        db.rawQuery("SELECT subs FROM tasks WHERE id=?", arrayOf(taskId.toString())).use { c ->
            if (c.moveToFirst()) old = c.getString(0) ?: "[]"
        }
        val arr = try { JSONArray(old) } catch (_: Exception) { JSONArray() }
        val o = JSONObject()
        o.put("t", text); o.put("d", false)
        arr.put(o)
        val cv = ContentValues(); cv.put("subs", arr.toString())
        db.update("tasks", cv, "id=?", arrayOf(taskId.toString()))
    }

    private fun removeSub(db: SQLiteDatabase, taskId: Int, text: String) {
        var old = "[]"
        db.rawQuery("SELECT subs FROM tasks WHERE id=?", arrayOf(taskId.toString())).use { c ->
            if (c.moveToFirst()) old = c.getString(0) ?: "[]"
        }
        val src = try { JSONArray(old) } catch (_: Exception) { JSONArray() }
        val out = JSONArray()
        var removed = false
        for (i in 0 until src.length()) {
            val item = src.optJSONObject(i) ?: continue
            if (!removed && item.optString("t") == text) { removed = true; continue }
            out.put(item)
        }
        val cv = ContentValues(); cv.put("subs", out.toString())
        db.update("tasks", cv, "id=?", arrayOf(taskId.toString()))
    }

    private fun insertChunkInner(db: SQLiteDatabase, groupId: Int, text: String): Int {
        val docId = ensureFlashDocInner(db)
        var ord = 1
        db.rawQuery("SELECT COALESCE(MAX(ord), 0) FROM chunks WHERE groupId=?", arrayOf(groupId.toString())).use { c ->
            if (c.moveToFirst()) ord = c.getInt(0) + 1
        }
        val cv = ContentValues()
        cv.put("docId", docId); cv.put("groupId", groupId); cv.put("text", text); cv.put("ord", ord)
        return db.insert("chunks", null, cv).toInt()
    }

    private fun guessGroupByNameInner(db: SQLiteDatabase, body: String): Int? {
        if (body.length < 2) return null
        var bestId: Int? = null
        var bestLen = 0
        for (g in groupListInner(db)) {
            val gn = g.name.trim()
            if (gn.length < 2 || gn == "未分组" || gn == "未分类" || gn == DEFAULT_NOTE_GROUP) continue
            if (body.contains(gn) && gn.length > bestLen) { bestId = g.id; bestLen = gn.length }
        }
        return bestId
    }

    private fun placeToNoteInner(db: SQLiteDatabase, body: String, groupHint: Int?, audioPath: String?, durationSec: Int): Triple<Int, Int, String> {
        val g = ensureGroupInner(db, groupHint ?: guessGroupByNameInner(db, body))
        val text = when {
            !audioPath.isNullOrEmpty() && body.isNotEmpty() -> "${voiceTagOf(audioPath, durationSec)} $body"
            !audioPath.isNullOrEmpty() -> voiceTagOf(audioPath, durationSec)
            else -> body
        }
        val cleanLabel = if (!audioPath.isNullOrEmpty() && body.isEmpty())
            "🎙 语音闪念（${durationSec}秒）"
        else if (!audioPath.isNullOrEmpty())
            "🎙 语音（${durationSec}秒） $body"
        else body
        val chunkId = insertChunkInner(db, g.first, text)
        return Triple(chunkId, g.first, g.second + "\u0000" + cleanLabel)
    }

    // ---------------- 主入口：记一条闪念（文字/录音），可自动归位或进笔记库 ----------------
    fun place(
        context: Context,
        raw: String,
        forceNote: Boolean = false,
        noteGroupId: Int = 0,
        audioPath: String? = null,
        durationSec: Int = 0
    ): PlaceOutcome = synchronized(lock) {
        var text = raw.trim()
        val hasNotePrefix = text.startsWith("笔记：") || text.startsWith("笔记:") || text.startsWith("#笔记")
        if (hasNotePrefix) {
            text = when {
                text.startsWith("笔记：") -> text.substring(3)
                text.startsWith("笔记:") -> text.substring(3)
                text.startsWith("#笔记") -> text.removePrefix("#笔记")
                else -> text
            }.trim()
        }
        val toNote = forceNote || hasNotePrefix
        if (text.isEmpty() && audioPath.isNullOrEmpty()) return@synchronized PlaceOutcome(false, "内容为空", "", 0)

        val db = openDb(context) ?: return@synchronized PlaceOutcome(false, "打不开本地数据库", "", 0)
        try {
            // A. 进笔记库
            if (toNote) {
                val r = placeToNoteInner(db, text, if (noteGroupId > 0) noteGroupId else null, audioPath, durationSec)
                val chunkId = r.first
                val groupId = r.second
                val parts = r.third.split("\u0000")
                val groupName = parts[0]
                val cleanLabel = parts.getOrElse(1) { text }
                logHistory(db, "闪念入笔记", "「${text.ifEmpty { cleanLabel }}」→ 笔记库「$groupName」")
                addCapsule(context, cleanLabel, "note", chunkId, "", "笔记 · $groupName", COLOR_NOTE, groupId, 0L, body = text, audio = (audioPath ?: ""), dur = durationSec)
                notifyDataChanged(context)
                return@synchronized PlaceOutcome(true, "已存进笔记库「$groupName」", "note", chunkId)
            }

            // B. 录音胶囊（默认自动归位）：不猜语义，直接建到未分类，note 里带音频标记；若附带了时间词则尊重时间
            if (!audioPath.isNullOrEmpty()) {
                val p = if (text.isNotEmpty()) parseQuick(text) else null
                val title = if (text.isNotEmpty()) (p?.title?.ifEmpty { text } ?: text) else "🎙 语音闪念（${durationSec}秒）"
                val noteVal = voiceTagOf(audioPath, durationSec)
                val dueMs = p?.dueMs
                val pEnd = p?.endMs
                val endMsV: Long? = if (dueMs != null && pEnd != null && pEnd > dueMs) pEnd else null
                val newId = insertTask(db, title, 0, p?.priority ?: 1, dueMs, p?.repeat ?: "none", noteVal, endMsV)
                var desc = "已存到「未分类」（带语音，可播放）"
                var tag = "语音 · 未分类"
                var ctype = COLOR_NONE
                if (dueMs != null) {
                    val sdf = SimpleDateFormat("M月d日 HH:mm", Locale.CHINA)
                    if (endMsV != null) {
                        desc = "已建语音时间段提醒（${cnClock(dueMs)}–${cnClock(endMsV)}，开始结束各提醒一次）"
                        tag = "时间段 · ${cnClock(dueMs)}–${cnClock(endMsV)}"
                    } else {
                        desc = "已建语音提醒（${sdf.format(Date(dueMs))}）"
                        tag = "提醒 · " + SimpleDateFormat("M-d HH:mm", Locale.CHINA).format(Date(dueMs))
                    }
                    ctype = COLOR_REMIND
                    addNativeAlarmId(context, newId)
                    scheduleNativeAlarm(context, newId, dueMs, 0)
                    pref(context).edit().putLong("alarm_ms_$newId", dueMs).apply()
                    if (endMsV != null && endMsV > System.currentTimeMillis()) {
                        scheduleEndAlarm(context, newId, endMsV)
                        pref(context).edit().putLong("alarm_end_ms_$newId", endMsV).apply()
                    }
                }
                logHistory(db, "语音闪念", "「$title」→ $desc")
                addCapsule(context, title, "task", newId, "", tag, ctype, 0, dueMs ?: 0L, body = text, audio = audioPath, dur = durationSec)
                notifyDataChanged(context)
                return@synchronized PlaceOutcome(true, desc, "task", newId)
            }

            // C. 纯文字自动归位（先查「归错学习规则」：用户手动改过一次的关键词直接命中，不再乱猜）
            val cats = catListInner(db)
            val learnedRule = matchLearnRule(context, text)
            if (learnedRule != null) {
                val rKind = learnedRule.optString("kind")
                val rId = learnedRule.optInt("id")
                val p0 = parseQuick(text)
                if (p0.dueMs == null && rKind == "note") {
                    val gValid = groupListInner(db).any { it.id == rId }
                    if (gValid) {
                        val r = placeToNoteInner(db, text, rId, null, 0)
                        val parts = r.third.split("\u0000")
                        val groupName = parts[0]
                        val cleanLabel = parts.getOrElse(1) { text }
                        logHistory(db, "闪念归位(已学习)", "「$text」→ 按学习规则入笔记库「$groupName」")
                        addCapsule(context, cleanLabel, "note", r.first, "", "笔记 · $groupName", COLOR_NOTE, r.second, 0L, body = text)
                        notifyDataChanged(context)
                        return@synchronized PlaceOutcome(true, "按记忆规则入笔记库「$groupName」", "note", r.first)
                    }
                }
                if (p0.dueMs == null && rKind == "cat" && (rId == 0 || cats.any { it.first == rId })) {
                    val cleanT = p0.title.trim().ifEmpty { text }
                    val newId = insertTask(db, cleanT, rId, p0.priority, null, p0.repeat)
                    val cname = catNameOf(cats, rId)
                    logHistory(db, "闪念归位(已学习)", "「$text」→ 按学习规则入「$cname」")
                    addCapsule(context, text, "task", newId, "", if (rId == 0) "未分类" else "分类 · $cname", if (rId == 0) COLOR_NONE else COLOR_CAT, rId, 0L)
                    notifyDataChanged(context)
                    return@synchronized PlaceOutcome(true, "按记忆规则归入「$cname」", "task", newId)
                }
            }
            val openTasks = ArrayList<SimpleTask>()
            db.rawQuery("SELECT id, title, note, catId, subs FROM tasks WHERE done=0 AND deletedAtMs IS NULL ORDER BY dueMs IS NULL, dueMs, priority DESC, id", null).use { c ->
                while (c.moveToNext()) openTasks.add(SimpleTask(c.getInt(0), c.getString(1) ?: "", c.getString(2) ?: "", c.getInt(3), c.getString(4) ?: "[]"))
            }
            val p = parseQuick(text)
            val cleanTitle = p.title.trim().ifEmpty { text }
            val qf = fingerprint(text)
            var bestTask: SimpleTask? = null
            var bestTaskScore = 0.0
            for (t in openTasks) {
                val sc = similarity(qf, fingerprint("${t.title} ${t.note}"))
                if (sc > bestTaskScore) { bestTaskScore = sc; bestTask = t }
            }
            var bestCat: Pair<Int, String>? = null
            var bestCatScore = 0.0
            for (c in cats) {
                val sb = StringBuilder()
                for (t in openTasks) if (t.catId == c.first) sb.append(t.title).append(' ')
                var sc = similarity(qf, fingerprint("${c.second} $sb"))
                if (c.second.length >= 2 && text.contains(c.second)) sc += 0.35
                if (sc > bestCatScore) { bestCatScore = sc; bestCat = c }
            }

            if (p.dueMs == null && bestTask != null && bestTaskScore >= 0.24) {
                val bt = bestTask!!
                appendSub(db, bt.id, cleanTitle)
                val pct = (bestTaskScore * 100).roundToInt()
                logHistory(db, "闪念归位", "「$text」→ 归入任务「${bt.title}」子任务（贴合度 ${pct}%）")
                addCapsule(context, text, "sub", bt.id, cleanTitle, "子任务 · ${bt.title}", COLOR_SUB, bt.catId, 0L)
                notifyDataChanged(context)
                return@synchronized PlaceOutcome(true, "已挂到任务「${bt.title}」的子任务里", "sub", bt.id)
            }

            val targetCatId = if (bestCat != null && bestCatScore >= 0.12) bestCat!!.first else 0
            val pDue2 = p.dueMs
            val pEndRaw = p.endMs
            val pEnd2: Long? = if (pDue2 != null && pEndRaw != null && pEndRaw > pDue2) pEndRaw else null
            val newId = insertTask(db, cleanTitle, targetCatId, p.priority, p.dueMs, p.repeat, endMs = pEnd2)
            var where = "新建任务到「${catNameOf(cats, targetCatId)}」"
            var tag = if (targetCatId == 0) "未分类" else "分类 · ${catNameOf(cats, targetCatId)}"
            var cType = if (targetCatId == 0) COLOR_NONE else COLOR_CAT
            if (p.dueMs != null) {
                val sdf = SimpleDateFormat("M月d日 HH:mm", Locale.CHINA)
                if (pEnd2 != null) {
                    where += "（${cnClock(p.dueMs)}–${cnClock(pEnd2)} 时间段，开始结束各提醒一次）"
                    tag = "时间段 · ${cnClock(p.dueMs)}–${cnClock(pEnd2)}"
                } else {
                    where += "（${sdf.format(Date(p.dueMs))} 提醒）"
                    tag = "提醒 · " + SimpleDateFormat("M-d HH:mm", Locale.CHINA).format(Date(p.dueMs))
                }
                cType = COLOR_REMIND
                addNativeAlarmId(context, newId)
                scheduleNativeAlarm(context, newId, p.dueMs, 0)
                pref(context).edit().putLong("alarm_ms_$newId", p.dueMs).apply()
                if (pEnd2 != null && pEnd2 > System.currentTimeMillis()) {
                    scheduleEndAlarm(context, newId, pEnd2)
                    pref(context).edit().putLong("alarm_end_ms_$newId", pEnd2).apply()
                }
            }
            logHistory(db, "闪念归位", "「$text」→ $where")
            addCapsule(context, text, "task", newId, "", tag, cType, targetCatId, p.dueMs ?: 0L)
            notifyDataChanged(context)
            PlaceOutcome(true, where, "task", newId)
        } catch (e: Exception) {
            PlaceOutcome(false, "归位失败：${e.message ?: "异常"}", "", 0)
        } finally {
            try { db.close() } catch (_: Exception) {}
        }
    }

    // ---------------- 最近胶囊（prefs 存储） ----------------
    private const val PREF_CAPS = "capsules"

    private fun pref(context: Context) = context.getSharedPreferences("hx_native", Context.MODE_PRIVATE)

    fun capsulesArray(context: Context): JSONArray {
        val s = pref(context).getString(PREF_CAPS, "[]") ?: "[]"
        return try { JSONArray(s) } catch (_: Exception) { JSONArray() }
    }

    private fun saveCapsules(context: Context, arr: JSONArray) {
        pref(context).edit().putString(PREF_CAPS, arr.toString()).apply()
    }

    private fun addCapsule(context: Context, rawText: String, kind: String, targetId: Int,
                           subText: String, tag: String, color: Int, catId: Int, dueMs: Long,
                           body: String = "", audio: String = "", dur: Int = 0) {
        val old = capsulesArray(context)
        val out = JSONArray()
        val o = JSONObject()
        o.put("token", System.currentTimeMillis() * 100 + (0..99).random())
        o.put("ts", System.currentTimeMillis())
        o.put("text", rawText)
        o.put("body", body); o.put("audio", audio); o.put("dur", dur)
        o.put("kind", kind)
        o.put("targetId", targetId); o.put("subText", subText); o.put("tag", tag)
        o.put("color", color); o.put("catId", catId); o.put("dueMs", dueMs)
        o.put("moved", false)
        o.put("undo", JSONArray())
        out.put(o)
        for (i in 0 until minOf(old.length(), 9)) {
            val item = old.optJSONObject(i) ?: continue
            out.put(item)
        }
        saveCapsules(context, out)
    }

    private fun catTag(catId: Int, catName: String, dueMs: Long): Triple<String, Int, Int> {
        if (dueMs > 0) return Triple("提醒 · " + SimpleDateFormat("M-d HH:mm", Locale.CHINA).format(Date(dueMs)), COLOR_REMIND, catId)
        if (catId == 0) return Triple("未分类", COLOR_NONE, catId)
        return Triple("分类 · $catName", COLOR_CAT, catId)
    }

    // 当前位置的 DB 快照（供「撤回改动」恢复）
    private fun snapshotCurrent(db: SQLiteDatabase, o: JSONObject): JSONObject? {
        try {
            val snap = JSONObject()
            val kind = o.optString("kind")
            snap.put("kind", kind); snap.put("targetId", o.optInt("targetId"))
            snap.put("subText", o.optString("subText")); snap.put("tag", o.optString("tag"))
            snap.put("color", o.optInt("color")); snap.put("catId", o.optInt("catId")); snap.put("dueMs", o.optLong("dueMs"))
            val data = JSONObject()
            when (kind) {
                "task" -> {
                    val tid = o.optInt("targetId")
                    db.rawQuery("SELECT title, note, catId, priority, dueMs, repeat, color, alertMode, taskSound, vibProfile, vibOnMs, vibOffMs, vibDurSec, leadMin, subs FROM tasks WHERE id=?", arrayOf(tid.toString())).use { c ->
                        if (!c.moveToFirst()) return null
                        data.put("id", tid)
                        data.put("title", c.getString(0) ?: "")
                        data.put("note", c.getString(1) ?: "")
                        data.put("catId", c.getInt(2))
                        data.put("priority", c.getInt(3))
                        if (c.isNull(4)) data.put("dueMs", JSONObject.NULL) else data.put("dueMs", c.getLong(4))
                        data.put("repeat", c.getString(5) ?: "none")
                        data.put("color", c.getInt(6)); data.put("alertMode", c.getInt(7))
                        if (c.isNull(8)) data.put("taskSound", JSONObject.NULL) else data.put("taskSound", c.getString(8))
                        data.put("vibProfile", c.getInt(9)); data.put("vibOnMs", c.getInt(10))
                        data.put("vibOffMs", c.getInt(11)); data.put("vibDurSec", c.getInt(12))
                        data.put("leadMin", c.getInt(13)); data.put("subs", c.getString(14) ?: "[]")
                    }
                    // 时间段结束时间（老库无 endMs 列时忽略）
                    try {
                        db.rawQuery("SELECT endMs FROM tasks WHERE id=?", arrayOf(tid.toString())).use { c ->
                            if (c.moveToFirst() && !c.isNull(0)) data.put("endMs", c.getLong(0))
                        }
                    } catch (_: Exception) {}
                }
                "note" -> {
                    val cid = o.optInt("targetId")
                    db.rawQuery("SELECT docId, groupId, text, ord FROM chunks WHERE id=?", arrayOf(cid.toString())).use { c ->
                        if (!c.moveToFirst()) return null
                        data.put("id", cid)
                        data.put("docId", c.getInt(0)); data.put("groupId", c.getInt(1))
                        data.put("text", c.getString(2) ?: ""); data.put("ord", c.getInt(3))
                    }
                }
                "sub" -> {
                    data.put("parentId", o.optInt("targetId"))
                    data.put("subText", o.optString("subText"))
                }
                else -> return null
            }
            snap.put("data", data)
            return snap
        } catch (_: Exception) { return null }
    }

    // 移除当前胶囊位置对应的 DB 产物
    private fun removeAtPosition(context: Context, db: SQLiteDatabase, o: JSONObject, softDeleteTask: Boolean) {
        val kind = o.optString("kind")
        val id = o.optInt("targetId")
        when (kind) {
            "task" -> {
                val cv = ContentValues()
                if (softDeleteTask) {
                    cv.put("deletedAtMs", System.currentTimeMillis())
                    db.update("tasks", cv, "id=?", arrayOf(id.toString()))
                } else {
                    db.delete("tasks", "id=?", arrayOf(id.toString()))
                }
                cancelNativeAlarm(context, id)
                dismissFlutterNotifications(context, id)
            }
            "note" -> {
                db.delete("chunks", "id=?", arrayOf(id.toString()))
            }
            "sub" -> {
                removeSub(db, id, o.optString("subText"))
            }
        }
    }

    private fun restoreFromSnapshot(db: SQLiteDatabase, snap: JSONObject) {
        val data = snap.getJSONObject("data")
        val kind = snap.optString("kind")
        when (kind) {
            "task" -> {
                val cv = ContentValues()
                cv.put("id", data.getInt("id"))
                cv.put("title", data.optString("title"))
                cv.put("note", data.optString("note"))
                cv.put("catId", data.optInt("catId")); cv.put("priority", data.optInt("priority"))
                if (data.isNull("dueMs")) cv.putNull("dueMs") else cv.put("dueMs", data.optLong("dueMs"))
                if (data.has("endMs") && !data.isNull("endMs")) cv.put("endMs", data.optLong("endMs"))
                cv.put("repeat", data.optString("repeat", "none"))
                cv.put("done", 0); cv.putNull("doneAtMs"); cv.putNull("deletedAtMs")
                cv.put("subs", data.optString("subs", "[]")); cv.put("color", data.optInt("color"))
                cv.put("alertMode", data.optInt("alertMode"))
                if (data.isNull("taskSound")) cv.putNull("taskSound") else cv.put("taskSound", data.optString("taskSound"))
                cv.put("vibProfile", data.optInt("vibProfile")); cv.put("vibOnMs", data.optInt("vibOnMs"))
                cv.put("vibOffMs", data.optInt("vibOffMs")); cv.put("vibDurSec", data.optInt("vibDurSec"))
                cv.put("leadMin", data.optInt("leadMin"))
                try {
                    db.insert("tasks", null, cv)
                } catch (_: Exception) {
                    cv.remove("id"); cv.remove("endMs")
                    try { db.insert("tasks", null, cv) } catch (_: Exception) {}
                }
            }
            "note" -> {
                val cv = ContentValues()
                cv.put("id", data.getInt("id")); cv.put("docId", data.getInt("docId"))
                cv.put("groupId", data.getInt("groupId")); cv.put("text", data.optString("text"))
                cv.put("ord", data.optInt("ord"))
                try { db.insert("chunks", null, cv) } catch (_: Exception) { cv.remove("id"); db.insert("chunks", null, cv) }
            }
            "sub" -> {
                appendSub(db, data.getInt("parentId"), data.optString("subText"))
            }
        }
    }

    private fun updateCapsuleAfterMove(o: JSONObject, newKind: String, newTargetId: Int, newSubText: String, tag: String, color: Int, catId: Int, dueMs: Long) {
        o.put("kind", newKind); o.put("targetId", newTargetId); o.put("subText", newSubText)
        o.put("tag", tag); o.put("color", color); o.put("catId", catId); o.put("dueMs", dueMs)
        o.put("moved", true)
    }

    /**
     * 改归位：destKind = "cat"（destId = catId，0=未分类）或 "note"（destId = 笔记分组 groupId）
     */
    fun moveCapsule(context: Context, token: Long, destKind: String, destId: Int): String = synchronized(lock) {
        val arr = capsulesArray(context)
        var found: JSONObject? = null
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i)
            if (o != null && o.optLong("token") == token) { found = o; break }
        }
        if (found == null) return@synchronized "这条胶囊已不存在"
        val curKind = found.optString("kind")
        if (destKind == "cat" && curKind == "task" && found.optInt("catId") == destId && found.optLong("dueMs") == 0L) {
            return@synchronized "本来就在这个分类里"
        }
        if (destKind == "note" && curKind == "note" && found.optInt("catId") == destId) {
            return@synchronized "本来就在这个笔记分组里"
        }

        val db = openDb(context) ?: return@synchronized "打不开数据库"
        try {
            val bodyText = found.optString("body").ifEmpty { stripVoiceTag(found.optString("text")) }
            val audioStr = found.optString("audio")
            val audioPath = if (audioStr.isNotEmpty()) audioStr else null
            val audioDur = found.optInt("dur", 0)
            val isVoice = audioPath != null

            val curUndo = found.optJSONArray("undo") ?: JSONArray()
            if (curUndo.length() >= 6) curUndo.remove(0)
            val snap = snapshotCurrent(db, found)
            if (snap != null) curUndo.put(snap)

            removeAtPosition(context, db, found, false)
            var desc = ""

            if (destKind == "note") {
                val r = placeToNoteInner(db, bodyText, destId, audioPath, audioDur)
                val chunkId = r.first
                val groupId = r.second
                val parts = r.third.split("\u0000")
                val groupName = parts[0]
                val cleanLabel = parts.getOrElse(1) { bodyText }
                val newTag = "笔记 · $groupName"
                found.put("text", cleanLabel)
                updateCapsuleAfterMove(found, "note", chunkId, "", newTag, COLOR_NOTE, groupId, 0L)
                desc = "已改放到笔记库「$groupName」"
                logHistory(db, "手动归位", "「$cleanLabel」→ $desc")
            } else {
                val newCatId = destId
                val cats = catListInner(db)
                val cname = catNameOf(cats, newCatId)
                var dueMs: Long? = null
                var endMsM: Long? = null
                var repeat = "none"
                var priority = 1
                if (curKind == "task" && snap != null) {
                    val d = snap.getJSONObject("data")
                    if (!d.isNull("dueMs")) dueMs = d.optLong("dueMs")
                    if (d.has("endMs") && !d.isNull("endMs")) endMsM = d.optLong("endMs")
                    repeat = d.optString("repeat", "none")
                    priority = d.optInt("priority", 1)
                }
                val noteVal = if (audioPath != null) voiceTagOf(audioPath, audioDur) else ""
                val title = if (isVoice) (bodyText.ifEmpty { "🎙 语音闪念（${audioDur}秒）" }) else bodyText
                val newId = insertTask(db, title, newCatId, priority, dueMs, repeat, noteVal, endMsM)
                if (dueMs != null) {
                    addNativeAlarmId(context, newId)
                    scheduleNativeAlarm(context, newId, dueMs, 0)
                    pref(context).edit().putLong("alarm_ms_$newId", dueMs).apply()
                    if (endMsM != null && endMsM > System.currentTimeMillis()) {
                        scheduleEndAlarm(context, newId, endMsM)
                        pref(context).edit().putLong("alarm_end_ms_$newId", endMsM).apply()
                    }
                }
                val tg = catTag(newCatId, cname, dueMs ?: 0L)
                found.put("text", title)
                updateCapsuleAfterMove(found, "task", newId, "", tg.first, tg.second, newCatId, dueMs ?: 0L)
                desc = "已改放到「$cname」"
                logHistory(db, "手动归位", "「$title」→ $desc")
            }
            found.put("undo", curUndo)
            saveCapsules(context, arr)
            // 归错改一次就记住：把这段闪念的首个关键词 → 用户选定的目标 存成学习规则（与 Flutter 端共享同一 prefs 键）
            try {
                learnRuleFromText(context, bodyText.ifEmpty { found.optString("text") }, destKind, if (destKind == "note") (found.optInt("catId")) else destId)
            } catch (_: Exception) {}
            notifyDataChanged(context)
            desc
        } catch (e: Exception) {
            "改归位失败：${e.message}"
        } finally { try { db.close() } catch (_: Exception) {} }
    }

    /**
     * 撤销：若改过归位（moved=true）则撤回最近一次改动、回到上一位置；若从未改过则撤销整条闪念（任务进回收站可恢复）。
     * 返回 Pair<提示文案, 是否从列表移除>
     */
// ---------------- 闪念归错学习规则（与 Flutter 共享 FlutterSharedPreferences 的 flutter.flash_learn_rules） ----------------
    private const val LEARN_PREF_KEY = "flutter.flash_learn_rules"

    private fun learnPrefs(context: Context) =
        context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)

    private fun keywordOf(raw: String): String {
        var s = stripVoiceTag(raw).trim()
        s = s.replace(Regex("^(笔记：|笔记:|#笔记)\\s*"), "")
        val segs = s.split(Regex("[：:，,。！？!?.\\s（）()【】\\[\\]]"))
            .map { it.trim() }.filter { it.length >= 2 }
        if (segs.isNotEmpty()) {
            val first = segs[0]
            return if (first.length > 6) first.substring(0, 6) else first
        }
        val clean = s.replace(Regex("[^\\u4e00-\\u9fa5a-zA-Z0-9]"), "")
        return if (clean.length > 6) clean.substring(0, 6) else clean
    }

    private fun learnRuleFromText(context: Context, rawText: String, kind: String, id: Int) {
        val kw = keywordOf(rawText)
        if (kw.length < 2 || (kind != "cat" && kind != "note")) return
        val p = learnPrefs(context)
        val arr = try { JSONArray(p.getString(LEARN_PREF_KEY, "[]") ?: "[]") } catch (_: Exception) { JSONArray() }
        val out = JSONArray()
        val item = JSONObject()
        item.put("kw", kw); item.put("kind", kind); item.put("id", id); item.put("ts", System.currentTimeMillis())
        out.put(item)
        var kept = 0
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            if (o.optString("kw") == kw) continue
            if (kept >= 120) continue
            out.put(o); kept++
        }
        p.edit().putString(LEARN_PREF_KEY, out.toString()).apply()
    }

    private fun matchLearnRule(context: Context, text: String): JSONObject? {
        val p = learnPrefs(context)
        val raw = p.getString(LEARN_PREF_KEY, "[]") ?: "[]"
        val arr = try { JSONArray(raw) } catch (_: Exception) { return null }
        var best: JSONObject? = null
        var bestLen = 0
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val kw = o.optString("kw")
            if (kw.length >= 2 && text.contains(kw) && kw.length > bestLen) {
                best = o; bestLen = kw.length
            }
        }
        return best
    }

    fun undoCapsule(context: Context, token: Long): String = synchronized(lock) {
        val arr = capsulesArray(context)
        var found: JSONObject? = null
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i)
            if (o != null && o.optLong("token") == token) { found = o; break }
        }
        if (found == null) return@synchronized "这条已不存在"
        val db = openDb(context) ?: return@synchronized "打不开数据库"
        try {
            val undoArr = found.optJSONArray("undo") ?: JSONArray()
            if (found.optBoolean("moved", false) && undoArr.length() > 0) {
                val snap = undoArr.getJSONObject(undoArr.length() - 1)
                undoArr.remove(undoArr.length() - 1)
                // 撤掉当前位置产物，恢复快照位置
                removeAtPosition(context, db, found, false)
                restoreFromSnapshot(db, snap)
                found.put("kind", snap.optString("kind"))
                found.put("targetId", snap.optInt("targetId"))
                found.put("subText", snap.optString("subText"))
                found.put("tag", snap.optString("tag"))
                found.put("color", snap.optInt("color"))
                found.put("catId", snap.optInt("catId"))
                found.put("dueMs", snap.optLong("dueMs"))
                found.put("undo", undoArr)
                if (undoArr.length() == 0) found.put("moved", false)
                // 若恢复的任务有提醒时间，重新排原生闹钟
                if (snap.optString("kind") == "task" && snap.optLong("dueMs") > System.currentTimeMillis()) {
                    val tid = snap.optInt("targetId")
                    val due = snap.optLong("dueMs")
                    addNativeAlarmId(context, tid)
                    scheduleNativeAlarm(context, tid, due, 0)
                    pref(context).edit().putLong("alarm_ms_$tid", due).apply()
                }
                // 时间段任务的结束闹钟
                if (snap.optString("kind") == "task") {
                    val sd = snap.optJSONObject("data")
                    val snapEnd = if (sd != null && sd.has("endMs") && !sd.isNull("endMs")) sd.optLong("endMs") else 0L
                    if (snapEnd > System.currentTimeMillis()) {
                        val tid = snap.optInt("targetId")
                        addNativeAlarmId(context, tid)
                        scheduleEndAlarm(context, tid, snapEnd)
                        pref(context).edit().putLong("alarm_end_ms_$tid", snapEnd).apply()
                    }
                }
                logHistory(db, "撤销改归位", "回到「${found.optString("tag")}」")
                saveCapsules(context, arr)
                notifyDataChanged(context)
                return@synchronized "已撤回改动，回到「${found.optString("tag")}」"
            }

            // 最初归位的撤销：task 进回收站，sub 移除，note 删除段落；并从胶囊列表去掉
            removeAtPosition(context, db, found, true)
            val clean = found.optString("text")
            if (found.optString("kind") == "note") {
                logHistory(db, "撤销闪念归位", "从笔记库撤回「$clean」")
            } else {
                logHistory(db, "撤销闪念归位", "撤回闪念「$clean」")
            }
            val out = JSONArray()
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                if (o.optLong("token") != token) out.put(o)
            }
            saveCapsules(context, out)
            notifyDataChanged(context)
            "已撤销归位（新建任务已进回收站可找回）"
        } catch (e: Exception) {
            "撤销失败：${e.message}"
        } finally { try { db.close() } catch (_: Exception) {} }
    }

    private fun dismissFlutterNotifications(context: Context, taskId: Int) {
        try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.cancel(taskId)
            nm.cancel(50000000 + taskId)
            nm.cancel(70000000 + taskId)
            for (k in 1..5) nm.cancel(90000000 + taskId * 10 + k)
            nm.cancel(91000000 + taskId)
        } catch (_: Exception) {}
    }

    // 通知 Flutter 数据已变：写 flutter.native_rev 供 App 前台 5 秒内自动重读，同时发服务广播与刷小组件
    private fun notifyDataChanged(context: Context) {
        try {
            val fp = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val cur = fp.getLong("flutter.native_rev", 0L)
            fp.edit().putLong("flutter.native_rev", cur + 1).commit()
        } catch (_: Exception) {}
        try { HuixiangWidgetProvider.refreshAll(context) } catch (_: Exception) {}
        sendChangedBroadcast(context)
    }

    fun sendChangedBroadcast(context: Context) {
        try {
            context.sendBroadcast(Intent(FlashOverlayService.ACTION_INTERNAL_CHANGED).setPackage(context.packageName))
        } catch (_: Exception) {}
    }

    // ---------------- 三合一桌面小组件：今日待办与打勾 ----------------
    fun queryTodayTasks(context: Context): List<HashMap<String, Any?>> {
        val list = ArrayList<HashMap<String, Any?>>()
        synchronized(lock) {
            val db = openDb(context) ?: return list
            try {
                val cal = Calendar.getInstance()
                cal.set(Calendar.HOUR_OF_DAY, 23); cal.set(Calendar.MINUTE, 59); cal.set(Calendar.SECOND, 59); cal.set(Calendar.MILLISECOND, 999)
                val todayEnd = cal.timeInMillis
                val catNames = HashMap<Int, String>()
                for (c in catListInner(db)) catNames[c.first] = c.second
                val sql = "SELECT id, title, catId, color, dueMs, priority, subs FROM tasks " +
                    "WHERE deletedAtMs IS NULL AND done=0 AND dueMs IS NOT NULL AND dueMs < ? " +
                    "ORDER BY dueMs ASC, priority DESC, id ASC LIMIT 300"
                db.rawQuery(sql, arrayOf(todayEnd.toString())).use { c ->
                    while (c.moveToNext()) {
                        val subsStr = c.getString(6) ?: "[]"
                        var subDone = 0; var subTotal = 0
                        try {
                            val arr = JSONArray(subsStr)
                            subTotal = arr.length()
                            for (i in 0 until subTotal) {
                                if (arr.optJSONObject(i)?.optBoolean("d", false) == true) subDone++
                            }
                        } catch (_: Exception) {}
                        val catId = c.getInt(2)
                        val hm = hashMapOf<String, Any?>(
                            "id" to c.getInt(0),
                            "title" to stripVoiceTag(c.getString(1) ?: ""),
                            "catId" to catId,
                            "catName" to (if (catId == 0) "未分类" else (catNames[catId] ?: "未分类")),
                            "color" to c.getInt(3),
                            "dueMs" to c.getLong(4),
                            "endMs" to 0L,
                            "priority" to c.getInt(5),
                            "subInfo" to (if (subTotal > 0) "子项 $subDone/$subTotal" else "")
                        )
                        list.add(hm)
                    }
                }
                // 时间段任务补上结束时间（老库没有 endMs 列时跳过，不影响原逻辑）
                try {
                    var hasEnd = false
                    db.rawQuery("SELECT endMs FROM tasks LIMIT 1", null).use { hasEnd = true }
                    if (hasEnd) {
                        val endMap = HashMap<Int, Long>()
                        db.rawQuery("SELECT id, endMs FROM tasks WHERE endMs IS NOT NULL", null).use { c ->
                            while (c.moveToNext()) endMap[c.getInt(0)] = c.getLong(1)
                        }
                        for (h in list) {
                            val id = h["id"] as? Int
                            val e = if (id != null) endMap[id] else null
                            if (e != null && e > 0L) h["endMs"] = e
                        }
                    }
                } catch (_: Exception) {}
            } catch (_: Exception) {} finally { try { db.close() } catch (_: Exception) {} }
        }
        return list
    }

    // 小组件「我的库」每日一句池：从本地笔记库 chunks 随机抽取原文并附文档名出处
    fun queryNoteQuotes(context: Context): List<Pair<String, String>> {
        val out = ArrayList<Pair<String, String>>()
        synchronized(lock) {
            val db = openDb(context) ?: return out
            try {
                db.rawQuery(
                    "SELECT c.text, d.filename FROM chunks c LEFT JOIN docs d ON c.docId=d.id " +
                        "WHERE (d.filename IS NULL OR d.filename != '每日摘抄') ORDER BY RANDOM() LIMIT 160",
                    null
                ).use { c ->
                    while (c.moveToNext()) {
                        val raw = stripVoiceTag(c.getString(0) ?: "").replace(Regex("\\s+"), " ").trim()
                        if (raw.length >= 8) {
                            val full = if (raw.length > 420) raw.substring(0, 420) else raw
                            val fn = c.getString(1) ?: ""
                            out.add(Pair(full, if (fn.isNotEmpty()) "来自笔记库 · $fn" else "来自我的笔记库"))
                        }
                    }
                }
            } catch (_: Exception) {} finally { try { db.close() } catch (_: Exception) {} }
        }
        return out
    }

    fun completeTaskFromWidget(context: Context, taskId: Int): Boolean = synchronized(lock) {
        val db = openDb(context) ?: return false
        try {
            var title = ""; var note = ""; var catId = 0; var priority = 1; var dueMs: Long? = null; var repeat = "none"
            var color = 0; var subs = "[]"; var done = 0
            db.rawQuery("SELECT title, note, catId, priority, dueMs, repeat, done, color, subs FROM tasks WHERE id=? AND deletedAtMs IS NULL", arrayOf(taskId.toString())).use { c ->
                if (!c.moveToFirst()) return@synchronized false
                title = c.getString(0) ?: ""; note = c.getString(1) ?: ""; catId = c.getInt(2)
                priority = c.getInt(3); dueMs = if (c.isNull(4)) null else c.getLong(4)
                repeat = c.getString(5) ?: "none"; done = c.getInt(6); color = c.getInt(7); subs = c.getString(8) ?: "[]"
            }
            if (done == 1) return@synchronized true
            val now = System.currentTimeMillis()
            // 与 Flutter toggleDone 一致：重复任务生成下一次，旧任务 repeat 置 none 且 dueMs 置 null
            if (repeat != "none" && dueMs != null) {
                val cal = Calendar.getInstance(); cal.timeInMillis = dueMs!!
                when (repeat) {
                    "daily" -> cal.add(Calendar.DAY_OF_MONTH, 1)
                    "weekly" -> cal.add(Calendar.DAY_OF_MONTH, 7)
                    "monthly" -> cal.add(Calendar.MONTH, 1)
                }
                val ntCv = ContentValues()
                ntCv.put("title", title); ntCv.put("note", note); ntCv.put("catId", catId); ntCv.put("priority", priority)
                ntCv.put("dueMs", cal.timeInMillis); ntCv.put("repeat", repeat); ntCv.put("done", 0)
                ntCv.put("subs", subs); ntCv.put("color", color)
                db.insert("tasks", null, ntCv)
            }
            val cv = ContentValues()
            cv.put("done", 1); cv.put("doneAtMs", now)
            if (repeat != "none") { cv.put("repeat", "none"); cv.putNull("dueMs") }
            db.update("tasks", cv, "id=?", arrayOf(taskId.toString()))
            logHistory(db, "完成", "「$title」（桌面小组件）")
            cancelNativeAlarm(context, taskId)
            dismissFlutterNotifications(context, taskId)
            notifyDataChanged(context)
            true
        } catch (_: Exception) { false } finally { try { db.close() } catch (_: Exception) {} }
    }

    fun uncompleteTaskFromWidget(context: Context, taskId: Int): Boolean = synchronized(lock) {
        val db = openDb(context) ?: return false
        try {
            val cv = ContentValues()
            cv.put("done", 0); cv.putNull("doneAtMs")
            db.update("tasks", cv, "id=?", arrayOf(taskId.toString()))
            logHistory(db, "取消完成", "撤销桌面打勾 #$taskId")
            notifyDataChanged(context)
            true
        } catch (_: Exception) { false } finally { try { db.close() } catch (_: Exception) {} }
    }

    // ---------------- 原生精确闹钟 ----------------
    private fun alarmPI(context: Context, taskId: Int, repeatSlot: Boolean = false): PendingIntent {
        val req = if (repeatSlot) 2000000 + taskId else taskId
        val intent = Intent(context, FlashAlarmReceiver::class.java)
            .setAction(ACTION_FLASH_ALARM)
            .putExtra("taskId", taskId)
            .putExtra("round", 0)
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or
            (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
        return PendingIntent.getBroadcast(context, req, intent, flags)
    }

    private fun alarmPIWithRound(context: Context, taskId: Int, round: Int): PendingIntent {
        val intent = Intent(context, FlashAlarmReceiver::class.java)
            .setAction(ACTION_FLASH_ALARM)
            .putExtra("taskId", taskId)
            .putExtra("round", round)
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or
            (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
        return PendingIntent.getBroadcast(context, taskId, intent, flags)
    }

    fun addNativeAlarmId(context: Context, taskId: Int) {
        val p = pref(context)
        val set = p.getStringSet("alarm_ids", emptySet()) ?: emptySet()
        val n = HashSet(set); n.add(taskId.toString())
        p.edit().putStringSet("alarm_ids", n).apply()
    }

    private fun removeNativeAlarmId(context: Context, taskId: Int) {
        val p = pref(context)
        val set = p.getStringSet("alarm_ids", emptySet()) ?: emptySet()
        val n = HashSet(set); n.remove(taskId.toString())
        p.edit().putStringSet("alarm_ids", n).remove("alarm_ms_$taskId").remove("alarm_end_ms_$taskId").apply()
    }

    private fun endAlarmPI(context: Context, taskId: Int): PendingIntent {
        val intent = Intent(context, FlashAlarmReceiver::class.java)
            .setAction(ACTION_FLASH_ALARM)
            .putExtra("taskId", taskId)
            .putExtra("round", 0)
            .putExtra("endReminder", true)
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or
            (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
        return PendingIntent.getBroadcast(context, END_ALARM_OFFSET + taskId, intent, flags)
    }

    fun scheduleEndAlarm(context: Context, taskId: Int, triggerMs: Long) {
        try {
            val am = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            doSetExact(context, am, triggerMs, endAlarmPI(context, taskId))
        } catch (_: Exception) {}
    }

    fun cancelEndAlarmOnly(context: Context, taskId: Int) {
        try {
            val am = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            val base = Intent(context, FlashAlarmReceiver::class.java).setAction(ACTION_FLASH_ALARM)
            am.cancel(PendingIntent.getBroadcast(context, END_ALARM_OFFSET + taskId, base,
                PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)))
        } catch (_: Exception) {}
    }

    private fun doSetExact(context: Context, am: AlarmManager, atMs: Long, pi: PendingIntent) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                if (am.canScheduleExactAlarms()) am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, atMs, pi)
                else am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, atMs, pi)
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, atMs, pi)
            } else {
                am.setExact(AlarmManager.RTC_WAKEUP, atMs, pi)
            }
        } catch (_: Exception) {
            try { am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, atMs, pi) } catch (_: Exception) {}
        }
    }

    fun scheduleNativeAlarm(context: Context, taskId: Int, triggerMs: Long, round: Int) {
        try {
            val am = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            val effPi = alarmPIWithRound(context, taskId, round)
            doSetExact(context, am, triggerMs, effPi)
        } catch (_: Exception) {}
    }

    fun scheduleRepeatNext(context: Context, taskId: Int, triggerMs: Long) {
        try {
            val am = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            val pi = alarmPI(context, taskId, true)
            doSetExact(context, am, triggerMs, pi)
        } catch (_: Exception) {}
    }

    fun cancelNativeAlarmOnly(context: Context, taskId: Int) {
        try {
            val am = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            val base = Intent(context, FlashAlarmReceiver::class.java).setAction(ACTION_FLASH_ALARM)
            am.cancel(PendingIntent.getBroadcast(context, taskId, base, PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)))
            am.cancel(PendingIntent.getBroadcast(context, 2000000 + taskId, base, PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)))
            am.cancel(PendingIntent.getBroadcast(context, END_ALARM_OFFSET + taskId, base, PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)))
        } catch (_: Exception) {}
    }

    fun cancelNativeAlarm(context: Context, taskId: Int) {
        cancelNativeAlarmOnly(context, taskId)
        removeNativeAlarmId(context, taskId)
        try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.cancel(91000000 + taskId)
            nm.cancel(91000000 + END_NOTIF_OFFSET + taskId)
        } catch (_: Exception) {}
    }

    // 时间段任务「开始提醒」确认（点完成/知道了/停止本次）：
    // 只撤掉开始这一次的闹钟与通知，任务不划掉，结束闹钟与结束提醒原样保留。
    fun ackNativeStart(context: Context, taskId: Int) {
        try {
            val am = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            val base = Intent(context, FlashAlarmReceiver::class.java).setAction(ACTION_FLASH_ALARM)
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
            am.cancel(PendingIntent.getBroadcast(context, taskId, base, flags))
            am.cancel(PendingIntent.getBroadcast(context, 2000000 + taskId, base, flags))
        } catch (_: Exception) {}
        try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.cancel(91000000 + taskId)
            nm.cancel(91000000 + END_NOTIF_OFFSET + taskId)
        } catch (_: Exception) {}
        try {
            val p = pref(context)
            val endAt = p.getLong("alarm_end_ms_$taskId", -1L)
            val ed = p.edit().remove("alarm_ms_$taskId")
            if (endAt > System.currentTimeMillis()) {
                // 时间段还没结束：保留原生管理标记，结束闹钟继续有效
                ed.apply()
            } else {
                val set = p.getStringSet("alarm_ids", emptySet()) ?: emptySet()
                val n = HashSet(set); n.remove(taskId.toString())
                ed.putStringSet("alarm_ids", n).remove("alarm_end_ms_$taskId").apply()
            }
        } catch (_: Exception) {}
    }

    // Dart rescheduleAll 时调用：同步原生管理闹钟并返回原生管理的 taskId 列表（Dart 跳过防双响）
    fun syncNativeAlarms(context: Context, rawList: List<Any>): List<Int> = synchronized(lock) {
        val now = System.currentTimeMillis()
        val p = pref(context)
        val managed = HashSet(p.getStringSet("alarm_ids", emptySet()) ?: emptySet())
        val inputMap = HashMap<Int, Long>()
        for (it in rawList) {
            val m = it as? Map<*, *> ?: continue
            val id = (m["id"] as? Number)?.toInt() ?: continue
            val due = (m["dueMs"] as? Number)?.toLong() ?: continue
            inputMap[id] = due
        }
        val validDb = HashMap<Int, Pair<Long, Long?>>()
        val db = openDb(context)
        if (db != null) {
            try {
                db.rawQuery("SELECT id, dueMs, endMs FROM tasks WHERE dueMs IS NOT NULL AND done=0 AND deletedAtMs IS NULL", null).use { c ->
                    while (c.moveToNext()) validDb[c.getInt(0)] = Pair(c.getLong(1), if (c.isNull(2)) null else c.getLong(2))
                }
            } catch (_: Exception) {
                try {
                    db.rawQuery("SELECT id, dueMs FROM tasks WHERE dueMs IS NOT NULL AND done=0 AND deletedAtMs IS NULL", null).use { c ->
                        while (c.moveToNext()) validDb[c.getInt(0)] = Pair(c.getLong(1), null)
                    }
                } catch (_: Exception) {}
            } finally { try { db.close() } catch (_: Exception) {} }
        }
        for (s in ArrayList(managed)) {
            val id = s.toIntOrNull()
            if (id == null) { managed.remove(s); continue }
            val dbRow = validDb[id]
            if (dbRow == null) {
                cancelNativeAlarmOnly(context, id)
                try {
                    val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                    nm.cancel(91000000 + id)
                    nm.cancel(91000000 + END_NOTIF_OFFSET + id)
                } catch (_: Exception) {}
                managed.remove(s)
                p.edit().remove("alarm_ms_$id").remove("alarm_end_ms_$id").apply()
            } else {
                val dbDue = dbRow.first
                val target = inputMap[id] ?: dbDue
                if (target > now + 30000) {
                    val stored = p.getLong("alarm_ms_$id", -1L)
                    if (stored != target) {
                        scheduleNativeAlarm(context, id, target, 0)
                        p.edit().putLong("alarm_ms_$id", target).apply()
                    }
                }
                // 时间段任务的「结束提醒」：同一条任务、同一个 taskId，到结束时间再响一次
                // 注意：只要还没到结束时间就必须保留（哪怕只剩几秒），否则短时间段会被重排误取消
                val endMs = dbRow.second
                val storedEnd = p.getLong("alarm_end_ms_$id", -1L)
                if (endMs != null && endMs > now) {
                    if (storedEnd != endMs) {
                        scheduleEndAlarm(context, id, endMs)
                        p.edit().putLong("alarm_end_ms_$id", endMs).apply()
                    }
                } else if (storedEnd != -1L) {
                    cancelEndAlarmOnly(context, id)
                    p.edit().remove("alarm_end_ms_$id").apply()
                }
            }
        }
        p.edit().putStringSet("alarm_ids", HashSet(managed)).apply()
        managed.mapNotNull { it.toIntOrNull() }
    }

    fun nextRepeatMs(dueMs: Long, repeat: String, now: Long = System.currentTimeMillis()): Long? {
        if (repeat == "none") return null
        val c = Calendar.getInstance()
        c.timeInMillis = dueMs
        var guard = 0
        while (c.timeInMillis <= now && guard < 200) {
            when (repeat) {
                "daily" -> c.add(Calendar.DAY_OF_MONTH, 1)
                "weekly" -> c.add(Calendar.WEEK_OF_YEAR, 1)
                "monthly" -> c.add(Calendar.MONTH, 1)
                else -> return null
            }
            guard++
        }
        return c.timeInMillis
    }
}
