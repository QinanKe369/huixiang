package com.huixiang.huixiang

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.database.sqlite.SQLiteDatabase
import android.os.Build
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.LinkedHashMap
import java.util.Locale
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * 闪念本地存储与自动归位（原生 SQLite 直写 huixiang.db，与 Flutter sqflite 共用同一数据库）
 * 不依赖 Flutter 引擎启动，不开 App 也能秒记、自动归位、写改动历史。
 */
object FlashStore {
    private val lock = Any()
    private const val DB_NAME = "huixiang.db"
    const val ACTION_FLASH_ALARM = "com.huixiang.huixiang.FLASH_ALARM"
    const val ACTION_STOP_FLASH_ALARM = "com.huixiang.huixiang.STOP_FLASH_ALARM"

    const val COLOR_CAT = 1
    const val COLOR_REMIND = 2
    const val COLOR_NONE = 3
    const val COLOR_SUB = 4

    data class QuickParsed(val title: String, val priority: Int, val dueMs: Long?, val repeat: String)
    data class PlaceOutcome(val ok: Boolean, val desc: String, val kind: String, val targetId: Int)
    data class SimpleTask(val id: Int, val title: String, val note: String, val catId: Int, val subs: String)

    // ---------------- 数据库打开 ----------------
    private fun openDb(context: Context): SQLiteDatabase? {
        return try {
            val f = context.getDatabasePath(DB_NAME)
            if (!f.exists()) return null
            val d = SQLiteDatabase.openDatabase(f.absolutePath, null, SQLiteDatabase.OPEN_READWRITE)
            try { d.rawQuery("PRAGMA busy_timeout = 3000", null)?.close() } catch (_: Exception) {}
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

    private fun catNameOf(cats: List<Pair<Int, String>>, id: Int): String {
        for (c in cats) if (c.first == id) return c.second
        return "未分类"
    }

    fun catList(context: Context): List<Pair<Int, String>> = synchronized(lock) {
        val out = ArrayList<Pair<Int, String>>()
        val db = openDb(context) ?: return out
        try {
            db.rawQuery("SELECT id, name FROM cats ORDER BY ord, id", null).use { c ->
                while (c.moveToNext()) out.add(Pair(c.getInt(0), c.getString(1) ?: ""))
            }
        } catch (_: Exception) {} finally { try { db.close() } catch (_: Exception) {} }
        out
    }

    // ---------------- 一句话时间/优先级解析（与 lib/nlp.dart 修复版一致） ----------------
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

        if (Regex("(^|\\s)p0(\\s|$)|p1|重要|紧急|立刻|马上", RegexOption.IGNORE_CASE).containsMatchIn(s) ||
            Regex("重要|紧急|立刻|马上").containsMatchIn(s)) priority = 2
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

        var hh: Int? = null
        var mm = 0
        val tRe = Regex("""(早上|上午|中午|下午|晚上|凌晨)?\s*(\d{1,2})[点时:：]\s*(半|(\d{1,2})分?)?""")
        val tm = tRe.find(s)
        if (tm != null) {
            var h = tm.groupValues[2].toIntOrNull() ?: 0
            if (tm.groupValues[3] == "半") mm = 30
            else if (tm.groupValues[4].isNotEmpty()) mm = tm.groupValues[4].toIntOrNull() ?: 0
            val period = tm.groupValues[1]
            if (h < 12 && period.isNotEmpty()) {
                if (period == "下午" || period == "晚上") h += 12
                if (period == "中午") h += 12
            }
            if (mm !in 0..59) mm = 0
            if (h in 0..23) {
                hh = h
                s = s.removeRange(tm.range)
            }
        }

        var dueMs: Long? = null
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

        var title = Regex("每天|每日|每周|每星期|每月|重要|紧急|立刻|马上|不重要|随便|有空").replace(s, "")
        title = Regex("""(^|\s)[pP][0-3](\s|$)""").replace(title, " ")
        title = Regex("""\s+""").replace(title, " ").trim()
        if (title.isEmpty()) title = raw.trim()
        return QuickParsed(title, priority, dueMs, repeat)
    }

    // ---------------- 相似度（与 notes.dart 一致：二元+单字指纹余弦） ----------------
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

    // ---------------- 任务读写辅助 ----------------
    private fun insertTask(db: SQLiteDatabase, title: String, catId: Int, priority: Int, dueMs: Long?, repeat: String): Long {
        val cv = ContentValues()
        cv.put("title", title); cv.put("note", ""); cv.put("catId", catId); cv.put("priority", priority)
        if (dueMs != null) cv.put("dueMs", dueMs) else cv.putNull("dueMs")
        cv.put("repeat", repeat); cv.put("done", 0); cv.putNull("doneAtMs"); cv.putNull("deletedAtMs")
        cv.put("subs", "[]"); cv.put("color", 0); cv.put("alertMode", 0); cv.putNull("taskSound")
        cv.put("vibProfile", 0); cv.put("vibOnMs", -1); cv.put("vibOffMs", -1); cv.put("vibDurSec", -1); cv.put("leadMin", 0)
        return db.insert("tasks", null, cv)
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
        for (i in 0 until src.length()) {
            val item = src.optJSONObject(i) ?: continue
            if (item.optString("t") != text) out.put(item)
        }
        val cv = ContentValues(); cv.put("subs", out.toString())
        db.update("tasks", cv, "id=?", arrayOf(taskId.toString()))
    }

    // ---------------- 主入口：记一条闪念并自动归位 ----------------
    fun place(context: Context, raw: String): PlaceOutcome = synchronized(lock) {
        val text = raw.trim()
        if (text.isEmpty()) return@synchronized PlaceOutcome(false, "内容为空", "", 0)
        val db = openDb(context) ?: return@synchronized PlaceOutcome(false, "打不开本地数据库", "", 0)
        try {
            val cats = ArrayList<Pair<Int, String>>()
            db.rawQuery("SELECT id, name FROM cats ORDER BY ord, id", null).use { c ->
                while (c.moveToNext()) cats.add(Pair(c.getInt(0), c.getString(1) ?: ""))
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
                logHistory(db, "闪念归位", "「$text」→ 归入任务「${bt.title}」子任务（贴合度 ${pct}%）[侧边速记]")
                addCapsule(context, text, cleanTitle, "sub", bt.id, cleanTitle,
                    "子任务 · ${bt.title}", COLOR_SUB, bt.catId, 0L)
                sendChangedBroadcast(context)
                return@synchronized PlaceOutcome(true, "已挂到任务「${bt.title}」的子任务里", "sub", bt.id)
            }

            val targetCatId = if (bestCat != null && bestCatScore >= 0.12) bestCat!!.first else 0
            val newIdLong = insertTask(db, cleanTitle, targetCatId, p.priority, p.dueMs, p.repeat)
            val newId = newIdLong.toInt()
            var where = "新建任务到「${catNameOf(cats, targetCatId)}」"
            var tag = (if (targetCatId == 0) "未分类" else "分类 · ${catNameOf(cats, targetCatId)}")
            var cType = if (targetCatId == 0) COLOR_NONE else COLOR_CAT
            if (p.dueMs != null) {
                val sdf = SimpleDateFormat("M月d日 HH:mm", Locale.CHINA)
                where += "（${sdf.format(Date(p.dueMs))} 提醒）"
                tag = "提醒 · " + SimpleDateFormat("M-d HH:mm", Locale.CHINA).format(Date(p.dueMs))
                cType = COLOR_REMIND
                addNativeAlarmId(context, newId)
                scheduleNativeAlarm(context, newId, p.dueMs, 0)
                context.getSharedPreferences("hx_native", Context.MODE_PRIVATE).edit()
                    .putLong("alarm_ms_$newId", p.dueMs).apply()
            }
            logHistory(db, "闪念归位", "「$text」→ $where [侧边速记]")
            addCapsule(context, text, cleanTitle, "task", newId, "", tag, cType, targetCatId, p.dueMs ?: 0L)
            sendChangedBroadcast(context)
            PlaceOutcome(true, where, "task", newId)
        } catch (e: Exception) {
            PlaceOutcome(false, "归位失败：${e.message ?: "异常"}", "", 0)
        } finally {
            try { db.close() } catch (_: Exception) {}
        }
    }

    // ---------------- 最近胶囊（存原生 prefs，最多 8 条） ----------------
    private const val PREF_CAPS = "capsules"

    private fun pref(context: Context) = context.getSharedPreferences("hx_native", Context.MODE_PRIVATE)

    fun capsulesArray(context: Context): JSONArray {
        val s = pref(context).getString(PREF_CAPS, "[]") ?: "[]"
        return try { JSONArray(s) } catch (_: Exception) { JSONArray() }
    }

    private fun saveCapsules(context: Context, arr: JSONArray) {
        pref(context).edit().putString(PREF_CAPS, arr.toString()).apply()
    }

    private fun addCapsule(context: Context, text: String, clean: String, kind: String, targetId: Int,
                           subText: String, tag: String, color: Int, catId: Int, dueMs: Long) {
        val old = capsulesArray(context)
        val out = JSONArray()
        val o = JSONObject()
        o.put("token", System.currentTimeMillis() + (0..99).random())
        o.put("ts", System.currentTimeMillis())
        o.put("text", text); o.put("clean", clean); o.put("kind", kind)
        o.put("targetId", targetId); o.put("subText", subText); o.put("tag", tag)
        o.put("color", color); o.put("catId", catId); o.put("dueMs", dueMs)
        out.put(o)
        for (i in 0 until minOf(old.length(), 7)) {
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

    fun moveCapsule(context: Context, token: Long, newCatId: Int): String = synchronized(lock) {
        val arr = capsulesArray(context)
        var found: JSONObject? = null
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i)
            if (o != null && o.optLong("token") == token) { found = o; break }
        }
        if (found == null) return@synchronized "这条胶囊已不存在"
        val db = openDb(context) ?: return@synchronized "打不开数据库"
        try {
            val cats = catListInner(db)
            val cname = catNameOf(cats, newCatId)
            val kind = found.optString("kind")
            val clean = found.optString("clean").ifEmpty { found.optString("text") }
            if (kind == "sub") {
                val tid = found.optInt("targetId")
                val subT = found.optString("subText")
                removeSub(db, tid, subT)
                val newId = insertTask(db, clean, newCatId, 1, null, "none").toInt()
                found.put("kind", "task"); found.put("targetId", newId); found.put("catId", newCatId)
                val tg = catTag(newCatId, cname, 0L)
                found.put("tag", tg.first); found.put("color", tg.second)
                logHistory(db, "手动归位", "「$clean」从子任务改为独立任务归入「$cname」")
            } else {
                val tid = found.optInt("targetId")
                val cv = ContentValues(); cv.put("catId", newCatId)
                db.update("tasks", cv, "id=?", arrayOf(tid.toString()))
                var due = found.optLong("dueMs")
                db.rawQuery("SELECT dueMs FROM tasks WHERE id=?", arrayOf(tid.toString())).use { c ->
                    if (c.moveToFirst() && !c.isNull(0)) due = c.getLong(0)
                }
                found.put("catId", newCatId)
                val tg = catTag(newCatId, cname, due)
                found.put("tag", tg.first); found.put("color", tg.second)
                logHistory(db, "手动归位", "「$clean」改放到「$cname」")
            }
            saveCapsules(context, arr)
            sendChangedBroadcast(context)
            "已改放到「$cname」"
        } catch (e: Exception) {
            "改归位失败：${e.message}"
        } finally { try { db.close() } catch (_: Exception) {} }
    }

    private fun catListInner(db: SQLiteDatabase): List<Pair<Int, String>> {
        val out = ArrayList<Pair<Int, String>>()
        db.rawQuery("SELECT id, name FROM cats ORDER BY ord, id", null).use { c ->
            while (c.moveToNext()) out.add(Pair(c.getInt(0), c.getString(1) ?: ""))
        }
        return out
    }

    fun deleteCapsule(context: Context, token: Long): String = synchronized(lock) {
        val arr = capsulesArray(context)
        val out = JSONArray()
        var found: JSONObject? = null
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            if (o.optLong("token") == token) found = o else out.put(o)
        }
        if (found == null) return@synchronized "这条已不存在"
        val db = openDb(context) ?: return@synchronized "打不开数据库"
        try {
            if (found.optString("kind") == "task") {
                val tid = found.optInt("targetId")
                val cv = ContentValues(); cv.put("deletedAtMs", System.currentTimeMillis())
                db.update("tasks", cv, "id=?", arrayOf(tid.toString()))
                logHistory(db, "删除(进回收站)", "移除闪念「${found.optString("clean")}」（任务 #$tid）")
                cancelNativeAlarm(context, tid)
                saveCapsules(context, out)
                sendChangedBroadcast(context)
                "已删除该任务（进回收站，可恢复）"
            } else {
                removeSub(db, found.optInt("targetId"), found.optString("subText"))
                logHistory(db, "撤销闪念归位", "移除子任务「${found.optString("subText")}」")
                saveCapsules(context, out)
                sendChangedBroadcast(context)
                "已移除这条子任务归位"
            }
        } catch (e: Exception) {
            "删除失败：${e.message}"
        } finally { try { db.close() } catch (_: Exception) {} }
    }

    fun sendChangedBroadcast(context: Context) {
        try {
            context.sendBroadcast(Intent(FlashOverlayService.ACTION_INTERNAL_CHANGED).setPackage(context.packageName))
        } catch (_: Exception) {}
    }

    // ---------------- 原生精确闹钟（给侧边栏录的「带时间闪念」用，避免依赖 App 打开） ----------------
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
        p.edit().putStringSet("alarm_ids", n).remove("alarm_ms_$taskId").apply()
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
        } catch (_: Exception) {}
    }

    fun cancelNativeAlarm(context: Context, taskId: Int) {
        cancelNativeAlarmOnly(context, taskId)
        removeNativeAlarmId(context, taskId)
        try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as android.app.NotificationManager
            nm.cancel(91000000 + taskId)
        } catch (_: Exception) {}
    }

    // Dart rescheduleAll 时调用：同步原生管理闹钟的时间/删除已完成或已删任务，返回原生管理的 taskId 列表（Dart 不再重复排程）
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
        val validDb = HashMap<Int, Long>()
        val db = openDb(context)
        if (db != null) {
            try {
                db.rawQuery("SELECT id, dueMs FROM tasks WHERE dueMs IS NOT NULL AND done=0 AND deletedAtMs IS NULL", null).use { c ->
                    while (c.moveToNext()) validDb[c.getInt(0)] = c.getLong(1)
                }
            } catch (_: Exception) {} finally { try { db.close() } catch (_: Exception) {} }
        }
        for (s in ArrayList(managed)) {
            val id = s.toIntOrNull()
            if (id == null) { managed.remove(s); continue }
            val dbDue = validDb[id]
            if (dbDue == null) {
                cancelNativeAlarmOnly(context, id)
                try {
                    val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as android.app.NotificationManager
                    nm.cancel(91000000 + id)
                } catch (_: Exception) {}
                managed.remove(s)
                p.edit().remove("alarm_ms_$id").apply()
            } else {
                val target = inputMap[id] ?: dbDue
                if (target > now + 30000) {
                    val stored = p.getLong("alarm_ms_$id", -1L)
                    if (stored != target) {
                        scheduleNativeAlarm(context, id, target, 0)
                        p.edit().putLong("alarm_ms_$id", target).apply()
                    }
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
