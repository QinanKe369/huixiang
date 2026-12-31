package com.huixiang.huixiang

import android.app.KeyguardManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.view.View
import android.widget.RemoteViews
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.random.Random

data class WidgetQuote(val text: String, val zh: String, val src: String, val mode: Int, val tag: String = "")

/**
 * 三合一桌面小组件（方案 A）：顶部常驻速记 + 今日待办列表（可滑动/打勾/撤销/点详情） + 每日一句。
 * 每日一句三来源互不串库：
 * - 我的库：严格只取用户自己导入/写入的笔记；0 条时显示空提示，绝不拿古诗名言兜底。
 * - 经典：中华文化古籍哲理库（四书五经/道德经/老庄/道藏丹道/佛藏/中医/史书），联网从仓库精校大库增量更新。
 * - 英文：日常对话口语库（900 句方向，由易到难分级，配中文意思）。
 */
class HuixiangWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray) {
        for (id in appWidgetIds) {
            try {
                updateOne(context, appWidgetManager, id)
            } catch (_: Throwable) {
                showFallback(context, appWidgetManager, id)
            }
        }
        try { appWidgetManager.notifyAppWidgetViewDataChanged(appWidgetIds, R.id.hx_task_list) } catch (_: Throwable) {}
        maybeFetchOnlineClassic(context)
    }

    override fun onEnabled(context: Context) {
        try { refreshAll(context) } catch (_: Throwable) {}
    }

    override fun onReceive(context: Context, intent: Intent) {
        try {
            super.onReceive(context, intent)
        } catch (_: Throwable) {
            try { refreshAll(context) } catch (_: Throwable) {}
        }
        try {
            when (intent.action) {
                ACTION_NEXT -> {
                    val curMode = currentMode(context)
                    // 点「换一句」在当前来源内换一句；「我的库」为空时保持空提示不跨库
                    removeManualDay(context)
                    pickAndStoreQuote(context, curMode)
                    refreshAll(context)
                }
                ACTION_SRC -> {
                    val m = intent.getIntExtra(EXTRA_SRC, 0)
                    if (enabledModes(context).contains(m)) {
                        statePrefs(context).edit().putInt("quote_mode", m).apply()
                        removeManualDay(context)
                        pickAndStoreQuote(context, m)
                    }
                    refreshAll(context)
                }
                ACTION_TAB -> {
                    val tab = intent.getIntExtra(EXTRA_TAB, 0)
                    statePrefs(context).edit().putInt("tab", tab).apply()
                    refreshAll(context)
                }
                ACTION_UNDO_DONE -> {
                    val pr = goAsync()
                    Thread {
                        try {
                            val sp = statePrefs(context)
                            val lastId = sp.getLong("last_done_id", -1L)
                            val lastMs = sp.getLong("last_done_ms", 0L)
                            if (lastId > 0 && System.currentTimeMillis() - lastMs < 10 * 60 * 1000L) {
                                FlashStore.uncompleteTaskFromWidget(context, lastId.toInt())
                            }
                            sp.edit().remove("last_done_id").remove("last_done_ms").apply()
                            refreshAll(context)
                        } catch (_: Exception) {} finally { try { pr.finish() } catch (_: Exception) {} }
                    }.start()
                }
                ACTION_ITEM -> {
                    val op = intent.getStringExtra(EXTRA_OP) ?: ""
                    val taskId = intent.getIntExtra(EXTRA_TASK_ID, -1)
                    if (taskId <= 0) return
                    if (op == "check") {
                        val pr = goAsync()
                        Thread {
                            try {
                                val ok = FlashStore.completeTaskFromWidget(context, taskId)
                                if (ok) {
                                    statePrefs(context).edit()
                                        .putLong("last_done_id", taskId.toLong())
                                        .putLong("last_done_ms", System.currentTimeMillis())
                                        .putInt("tab", 0)
                                        .apply()
                                }
                                refreshAll(context)
                            } catch (_: Exception) {} finally { try { pr.finish() } catch (_: Exception) {} }
                        }.start()
                    } else if (op == "open") {
                        statePrefs(context).edit().putInt("pending_open_task", taskId).apply()
                        try {
                            val km = context.getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager
                            if (km.isKeyguardLocked) return
                            val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
                            if (launch != null) {
                                launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                                launch.putExtra("open_task_id", taskId)
                                val pi = PendingIntent.getActivity(context, 920900 + (taskId % 1000), launch, immFlags())
                                pi.send()
                            }
                        } catch (_: Exception) {}
                    }
                }
            }
        } catch (_: Throwable) {}
    }

    companion object {
        const val ACTION_NEXT = "com.huixiang.huixiang.WIDGET_NEXT"
        const val ACTION_TAB = "com.huixiang.huixiang.WIDGET_TAB"
        const val ACTION_ITEM = "com.huixiang.huixiang.WIDGET_ITEM"
        const val ACTION_SRC = "com.huixiang.huixiang.WIDGET_SRC"
        const val ACTION_UNDO_DONE = "com.huixiang.huixiang.WIDGET_UNDO_DONE"
        const val EXTRA_TASK_ID = "taskId"
        const val EXTRA_OP = "op"
        const val EXTRA_TAB = "tab"
        const val EXTRA_SRC = "srcMode"

        @Volatile private var builtinClassic: List<WidgetQuote>? = null
        @Volatile private var builtinEng: List<WidgetQuote>? = null
        @Volatile private var classicCache: List<WidgetQuote>? = null
        @Volatile private var engCache: List<WidgetQuote>? = null
        @Volatile private var fetchingOnline = false

        fun statePrefs(context: Context) = context.getSharedPreferences("hx_widget_state", Context.MODE_PRIVATE)
        private fun flutterPrefs(context: Context) = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        private fun todayKey(): String = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Date())
        private fun immFlags(): Int = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE

        fun enabledModes(context: Context): List<Int> {
            val fp = flutterPrefs(context)
            val out = ArrayList<Int>()
            if (fp.getBoolean("flutter.widget_show_lib", true)) out.add(0)
            if (fp.getBoolean("flutter.widget_show_classic", true)) out.add(1)
            if (fp.getBoolean("flutter.widget_show_eng", true)) out.add(2)
            return if (out.isEmpty()) listOf(0) else out
        }

        private fun parsePoolJson(txt: String, outC: ArrayList<WidgetQuote>, outE: ArrayList<WidgetQuote>) {
            val root = JSONObject(txt)
            val ca = root.optJSONArray("classics")
            if (ca != null) {
                for (i in 0 until ca.length()) {
                    val t: String; val s: String; val tag: String
                    val item = ca.opt(i)
                    if (item is JSONObject) {
                        t = item.optString("t", "").trim()
                        s = item.optString("s", "").trim()
                        tag = item.optString("c", "").trim()
                    } else if (item is JSONArray) {
                        t = item.optString(0, "").trim()
                        s = item.optString(1, "").trim()
                        tag = ""
                    } else continue
                    if (t.length >= 4) outC.add(WidgetQuote(t, "", s, 1, tag))
                }
            }
            val ea = root.optJSONArray("english")
            if (ea != null) {
                for (i in 0 until ea.length()) {
                    val t: String; val z: String; val s: String; val tag: String
                    val item = ea.opt(i)
                    if (item is JSONObject) {
                        t = item.optString("t", "").trim()
                        z = item.optString("z", "").trim()
                        val lv = item.optInt("l", 1).coerceIn(1, 4)
                        val sc = item.optString("sc", "日常口语").trim()
                        tag = "口语 L$lv · $sc"
                        s = "日常英语口语 L$lv" + (if (sc.isNotEmpty()) " · $sc" else "")
                    } else if (item is JSONArray) {
                        t = item.optString(0, "").trim()
                        z = item.optString(1, "").trim()
                        s = item.optString(2, "日常英语口语").trim()
                        tag = "口语"
                    } else continue
                    if (t.length >= 2) outE.add(WidgetQuote(t, z, s, 2, tag))
                }
            }
        }

        private fun ensureBuiltinLoaded(context: Context) {
            if (builtinClassic != null && builtinEng != null) return
            try {
                val txt = context.resources.openRawResource(R.raw.hx_widget_quotes)
                    .bufferedReader(Charsets.UTF_8).use { it.readText() }
                val bc = ArrayList<WidgetQuote>()
                val be = ArrayList<WidgetQuote>()
                parsePoolJson(txt, bc, be)
                builtinClassic = bc
                builtinEng = be
            } catch (_: Throwable) {
                if (builtinClassic == null) builtinClassic = emptyList()
                if (builtinEng == null) builtinEng = emptyList()
            }
        }

        private fun onlinePoolFile(context: Context): File = File(context.filesDir, "hx_online_quotes.json")

        private fun reloadPools(context: Context) {
            ensureBuiltinLoaded(context)
            val bc = builtinClassic ?: emptyList()
            val be = builtinEng ?: emptyList()
            val mc = LinkedHashMap<String, WidgetQuote>()
            val me = LinkedHashMap<String, WidgetQuote>()
            for (q in bc) mc[q.text] = q
            for (q in be) me[q.text] = q
            try {
                val f = onlinePoolFile(context)
                if (f.exists() && f.length() > 10000) {
                    val oc = ArrayList<WidgetQuote>()
                    val oe = ArrayList<WidgetQuote>()
                    parsePoolJson(f.readText(Charsets.UTF_8), oc, oe)
                    for (q in oc) mc[q.text] = q
                    for (q in oe) me[q.text] = q
                }
            } catch (_: Throwable) {}
            classicCache = ArrayList(mc.values)
            engCache = ArrayList(me.values)
        }

        private fun classicPool(context: Context): List<WidgetQuote> {
            if (classicCache == null) reloadPools(context)
            return classicCache ?: emptyList()
        }

        private fun englishPool(context: Context): List<WidgetQuote> {
            if (engCache == null) reloadPools(context)
            return engCache ?: emptyList()
        }

        private fun notePool(context: Context): List<WidgetQuote> {
            return try {
                FlashStore.queryNoteQuotes(context).map { WidgetQuote(it.first, "", it.second, 0, "我的笔记") }
            } catch (_: Throwable) { emptyList() }
        }

        private fun poolFor(context: Context, mode: Int): List<WidgetQuote> = when (mode) {
            0 -> notePool(context)
            2 -> englishPool(context)
            else -> classicPool(context)
        }

        private fun currentMode(context: Context): Int {
            val sp = statePrefs(context)
            val m = sp.getInt("quote_mode", -1)
            val enabled = enabledModes(context)
            if (m in enabled) return m
            return enabled.first()
        }

        private fun removeManualDay(context: Context) {
            try { flutterPrefs(context).edit().remove("flutter.widget_manual_day").apply() } catch (_: Exception) {}
        }

        private fun storeQuoteEverywhere(context: Context, q: WidgetQuote, autoDay: String) {
            val sp = statePrefs(context)
            val recentArr = JSONArray()
            try {
                val old = JSONArray(sp.getString("recent_quotes", "[]") ?: "[]")
                for (i in 0 until old.length()) {
                    val s = old.getString(i)
                    if (s != q.text) recentArr.put(s)
                }
            } catch (_: Throwable) {}
            if (q.text.isNotEmpty()) recentArr.put(q.text)
            val keep = JSONArray()
            val start = (recentArr.length() - 16).coerceAtLeast(0)
            for (i in start until recentArr.length()) keep.put(recentArr.getString(i))
            sp.edit()
                .putString("cur_text", q.text)
                .putString("cur_zh", q.zh)
                .putString("cur_src", q.src)
                .putString("cur_tag", q.tag)
                .putInt("cur_mode", q.mode)
                .putString("auto_day", autoDay)
                .putString("recent_quotes", keep.toString())
                .apply()
            try {
                flutterPrefs(context).edit()
                    .putString("flutter.widget_cur", q.text)
                    .putString("flutter.widget_src", q.src)
                    .commit()
            } catch (_: Exception) {}
        }

        private fun storeEmptyLibState(context: Context) {
            val sp = statePrefs(context)
            sp.edit()
                .putString("cur_text", "")
                .putString("cur_zh", "")
                .putString("cur_src", "")
                .putString("cur_tag", "")
                .putInt("cur_mode", 0)
                .putString("auto_day", todayKey())
                .apply()
            try {
                flutterPrefs(context).edit()
                    .putString("flutter.widget_cur", "")
                    .putString("flutter.widget_src", "笔记库 0 条")
                    .commit()
            } catch (_: Exception) {}
        }

        /** 严格只在指定来源抽句；「我的库」0 条时存空状态并返回 null，绝不跨库塞经典。 */
        private fun pickAndStoreQuote(context: Context, preferredMode: Int): WidgetQuote? {
            statePrefs(context).edit().putInt("quote_mode", preferredMode).apply()
            val pool = poolFor(context, preferredMode)
            if (pool.isEmpty()) {
                if (preferredMode == 0) storeEmptyLibState(context)
                return null
            }
            val sp = statePrefs(context)
            val recent = HashSet<String>()
            try {
                val arr = JSONArray(sp.getString("recent_quotes", "[]") ?: "[]")
                for (i in 0 until arr.length()) recent.add(arr.getString(i))
            } catch (_: Throwable) {}
            val fresh = pool.filter { !recent.contains(it.text) }
            val candidates = if (fresh.isNotEmpty()) fresh else pool
            val q = candidates[Random.nextInt(candidates.size)]
            storeQuoteEverywhere(context, q, todayKey())
            return q
        }

        /** 供详情弹窗内「换一句」调用：只换当前来源，刷新桌面小组件，绝不自动朗读。 */
        fun nextQuoteInMode(context: Context, mode: Int): WidgetQuote? {
            removeManualDay(context)
            return pickAndStoreQuote(context, mode)
        }

        /** 供 App 设置页切换小组件来源：立刻切到指定来源并抽句。 */
        fun switchSourceNow(context: Context, mode: Int) {
            statePrefs(context).edit().putInt("quote_mode", mode).apply()
            removeManualDay(context)
            pickAndStoreQuote(context, mode)
            refreshAll(context)
        }

        private fun ensureQuoteForToday(context: Context) {
            val today = todayKey()
            val fp = flutterPrefs(context)
            val manualDay = try { fp.getString("flutter.widget_manual_day", "") ?: "" } catch (_: Throwable) { "" }
            val sp = statePrefs(context)
            val curMode = currentMode(context)
            if (manualDay == today) {
                val mText = try { fp.getString("flutter.widget_cur", "") ?: "" } catch (_: Throwable) { "" }
                val mSrc = try { fp.getString("flutter.widget_src", "") ?: "" } catch (_: Throwable) { "" }
                if (mText.isNotEmpty()) {
                    val prevZh = if (sp.getString("cur_text", "") == mText) sp.getString("cur_zh", "") ?: "" else ""
                    val prevMode = if (sp.getString("cur_text", "") == mText) sp.getInt("cur_mode", curMode) else curMode
                    val prevTag = if (sp.getString("cur_text", "") == mText) sp.getString("cur_tag", "") ?: "" else ""
                    sp.edit().putString("cur_text", mText).putString("cur_zh", prevZh)
                        .putString("cur_src", mSrc).putInt("cur_mode", prevMode).putString("cur_tag", prevTag).apply()
                    return
                }
            }
            val curText = sp.getString("cur_text", "") ?: ""
            val savedCurMode = sp.getInt("cur_mode", curMode)
            if (sp.getString("auto_day", "") == today && curText.isNotEmpty() && savedCurMode == curMode) {
                val fpCur = try { fp.getString("flutter.widget_cur", "") ?: "" } catch (_: Throwable) { "" }
                if (fpCur != curText) {
                    try {
                        fp.edit().putString("flutter.widget_cur", curText)
                            .putString("flutter.widget_src", sp.getString("cur_src", "") ?: "").apply()
                    } catch (_: Exception) {}
                }
                return
            }
            // 「我的库」已显示空提示且仍为空：保持空提示；若刚导入了笔记则抽第一句
            if (curMode == 0 && curText.isEmpty() && savedCurMode == 0) {
                if (notePool(context).isEmpty()) {
                    storeEmptyLibState(context)
                    return
                }
            }
            pickAndStoreQuote(context, curMode)
        }

        private fun httpGetText(urlStr: String, rawApi: Boolean, timeoutMs: Int): String? {
            val conn = URL(urlStr).openConnection() as HttpURLConnection
            conn.connectTimeout = timeoutMs
            conn.readTimeout = timeoutMs
            conn.instanceFollowRedirects = true
            conn.setRequestProperty("User-Agent", "HuixiangWidget/1.0")
            if (rawApi) conn.setRequestProperty("Accept", "application/vnd.github.raw")
            try {
                if (conn.responseCode != 200) return null
                return conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
            } finally { conn.disconnect() }
        }

        /** 联网更新语料大库：多镜像拉取仓库 widget_pools/quotes.json 并缓存到本地；失败时自动用内置大库。 */
        private fun maybeFetchOnlineClassic(context: Context) {
            val sp = statePrefs(context)
            val now = System.currentTimeMillis()
            val lastOk = sp.getLong("online_pool_ok_ms", 0L)
            if (now - lastOk < 12 * 60 * 60 * 1000L) return
            val lastTry = sp.getLong("online_pool_try_ms", 0L)
            if (now - lastTry < 2 * 60 * 60 * 1000L) return
            if (fetchingOnline) return
            fetchingOnline = true
            sp.edit().putLong("online_pool_try_ms", now).apply()
            Thread {
                try {
                    val urls = listOf(
                        Pair("https://api.github.com/repos/QinanKe369/huixiang/contents/widget_pools/quotes.json?ref=main", true),
                        Pair("https://raw.githubusercontent.com/QinanKe369/huixiang/main/widget_pools/quotes.json", false),
                        Pair("https://cdn.jsdelivr.net/gh/QinanKe369/huixiang@main/widget_pools/quotes.json", false)
                    )
                    for ((u, rawApi) in urls) {
                        try {
                            val raw = httpGetText(u, rawApi, 7000) ?: continue
                            if (raw.length < 50000 || !raw.contains("\"classics\"") || !raw.contains("\"english\"")) continue
                            // 先验证可解析再落盘
                            val testC = ArrayList<WidgetQuote>()
                            val testE = ArrayList<WidgetQuote>()
                            parsePoolJson(raw, testC, testE)
                            if (testC.size < 200 || testE.size < 200) continue
                            val target = onlinePoolFile(context)
                            val tmp = File(context.filesDir, "hx_online_quotes.json.tmp")
                            tmp.writeText(raw, Charsets.UTF_8)
                            if (target.exists()) target.delete()
                            if (tmp.renameTo(target) || (tmp.exists() && target.exists())) {
                                sp.edit().putLong("online_pool_ok_ms", System.currentTimeMillis()).apply()
                                reloadPools(context)
                            }
                            break
                        } catch (_: Throwable) {}
                    }
                } finally { fetchingOnline = false }
            }.start()
        }

        private fun tabBroadcast(context: Context, tab: Int, req: Int): PendingIntent {
            val it = Intent(context, HuixiangWidgetProvider::class.java)
                .setAction(ACTION_TAB)
                .setData(Uri.parse("huixiang://widget_tab/$tab"))
                .putExtra(EXTRA_TAB, tab)
            return PendingIntent.getBroadcast(context, req, it, immFlags())
        }

        private fun srcBroadcast(context: Context, mode: Int, req: Int): PendingIntent {
            val it = Intent(context, HuixiangWidgetProvider::class.java)
                .setAction(ACTION_SRC)
                .setData(Uri.parse("huixiang://widget_src/$mode"))
                .putExtra(EXTRA_SRC, mode)
            return PendingIntent.getBroadcast(context, req, it, immFlags())
        }

        private fun detailPendingIntent(context: Context, qText: String, zh: String, src: String, mode: Int, autoSpeak: Boolean, tag: String): PendingIntent {
            val it = Intent(context, WidgetQuoteDetailActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                putExtra("text", qText)
                putExtra("zh", zh)
                putExtra("src", src)
                putExtra("mode", mode)
                putExtra("tag", tag)
                putExtra("auto_speak", autoSpeak)
            }
            return PendingIntent.getActivity(context, 930001, it, immFlags())
        }

        private fun showFallback(context: Context, mgr: AppWidgetManager, id: Int) {
            try {
                val fb = RemoteViews(context.packageName, R.layout.hx_widget_fallback)
                val quick = Intent(context, FlashQuickNoteActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                fb.setOnClickPendingIntent(R.id.hx_fallback_root, PendingIntent.getActivity(context, 929001, quick, immFlags()))
                fb.setOnClickPendingIntent(R.id.hx_fallback_title, PendingIntent.getActivity(context, 929001, quick, immFlags()))
                mgr.updateAppWidget(id, fb)
            } catch (_: Throwable) {}
        }

        fun refreshAll(context: Context) {
            val mgr = try { AppWidgetManager.getInstance(context) } catch (_: Throwable) { null } ?: return
            val ids = try {
                mgr.getAppWidgetIds(ComponentName(context, HuixiangWidgetProvider::class.java))
            } catch (_: Throwable) { IntArray(0) }
            if (ids.isEmpty()) return
            for (id in ids) {
                try {
                    updateOne(context, mgr, id)
                } catch (_: Throwable) {
                    showFallback(context, mgr, id)
                }
            }
            try { mgr.notifyAppWidgetViewDataChanged(ids, R.id.hx_task_list) } catch (_: Throwable) {}
            try { maybeFetchOnlineClassic(context) } catch (_: Throwable) {}
        }

        fun updateOne(context: Context, mgr: AppWidgetManager, id: Int) {
            val sp = statePrefs(context)
            val tab = sp.getInt("tab", 0)
            val views = RemoteViews(context.packageName, R.layout.hx_widget)

            val selBg = R.drawable.hx_tab_sel
            val unselBg = R.drawable.hx_tab_unsel
            val purple = 0xFF5B4B8A.toInt()
            val white = 0xFFFFFFFF.toInt()

            val taskCount = try { FlashStore.queryTodayTasks(context).size } catch (_: Throwable) { 0 }
            views.setTextViewText(R.id.hx_tab_today, "今日 $taskCount")

            views.setInt(R.id.hx_tab_today, "setBackgroundResource", if (tab == 0) selBg else unselBg)
            views.setTextColor(R.id.hx_tab_today, if (tab == 0) white else purple)
            views.setInt(R.id.hx_tab_quote, "setBackgroundResource", if (tab == 1) selBg else unselBg)
            views.setTextColor(R.id.hx_tab_quote, if (tab == 1) white else purple)

            views.setViewVisibility(R.id.hx_box_today, if (tab == 0) View.VISIBLE else View.GONE)
            views.setViewVisibility(R.id.hx_box_quote, if (tab == 1) View.VISIBLE else View.GONE)

            val lastId = sp.getLong("last_done_id", -1L)
            val lastMs = sp.getLong("last_done_ms", 0L)
            val canUndo = lastId > 0 && System.currentTimeMillis() - lastMs < 10 * 60 * 1000L
            views.setViewVisibility(R.id.hx_btn_undo_done, if (canUndo) View.VISIBLE else View.GONE)

            val quickIntent = Intent(context, FlashQuickNoteActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            views.setOnClickPendingIntent(R.id.hx_btn_quick,
                PendingIntent.getActivity(context, 910001, quickIntent, immFlags()))
            views.setOnClickPendingIntent(R.id.hx_tab_today, tabBroadcast(context, 0, 910002))
            views.setOnClickPendingIntent(R.id.hx_tab_quote, tabBroadcast(context, 1, 910003))

            val undoIntent = Intent(context, HuixiangWidgetProvider::class.java)
                .setAction(ACTION_UNDO_DONE)
                .setData(Uri.parse("huixiang://widget_undo"))
            views.setOnClickPendingIntent(R.id.hx_btn_undo_done,
                PendingIntent.getBroadcast(context, 910004, undoIntent, immFlags()))

            val svc = Intent(context, WidgetTasksService::class.java).apply {
                putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
                data = Uri.parse("huixiang://widget_list/$id")
            }
            views.setRemoteAdapter(R.id.hx_task_list, svc)
            views.setEmptyView(R.id.hx_task_list, R.id.hx_empty)
            val tpl = Intent(context, HuixiangWidgetProvider::class.java)
                .setAction(ACTION_ITEM)
                .setData(Uri.parse("huixiang://widget_item_tpl"))
            val tplFlags = PendingIntent.FLAG_UPDATE_CURRENT or 0x02000000
            views.setPendingIntentTemplate(R.id.hx_task_list,
                PendingIntent.getBroadcast(context, 920500 + id, tpl, tplFlags))

            ensureQuoteForToday(context)
            val curMode = currentMode(context)
            val enabled = enabledModes(context)
            val libEmpty = curMode == 0 && notePool(context).isEmpty()
            val curText = if (libEmpty) "笔记库暂无笔记（0 条）" else (sp.getString("cur_text", "") ?: "")
            val curZh = sp.getString("cur_zh", "") ?: ""
            val curSrc = if (libEmpty) "只摘你自己的笔记 · 导入或写下笔记后自动出现" else (sp.getString("cur_src", "") ?: "")
            val curTag = sp.getString("cur_tag", "") ?: ""
            val dispMode = if (libEmpty) 0 else sp.getInt("cur_mode", curMode)

            views.setViewVisibility(R.id.hx_src_chip_lib, if (enabled.contains(0)) View.VISIBLE else View.GONE)
            views.setViewVisibility(R.id.hx_src_chip_classic, if (enabled.contains(1)) View.VISIBLE else View.GONE)
            views.setViewVisibility(R.id.hx_src_chip_eng, if (enabled.contains(2)) View.VISIBLE else View.GONE)
            views.setInt(R.id.hx_src_chip_lib, "setBackgroundResource", if (curMode == 0) selBg else unselBg)
            views.setTextColor(R.id.hx_src_chip_lib, if (curMode == 0) white else purple)
            views.setInt(R.id.hx_src_chip_classic, "setBackgroundResource", if (curMode == 1) selBg else unselBg)
            views.setTextColor(R.id.hx_src_chip_classic, if (curMode == 1) white else purple)
            views.setInt(R.id.hx_src_chip_eng, "setBackgroundResource", if (curMode == 2) selBg else unselBg)
            views.setTextColor(R.id.hx_src_chip_eng, if (curMode == 2) white else purple)

            views.setOnClickPendingIntent(R.id.hx_src_chip_lib, srcBroadcast(context, 0, 910010))
            views.setOnClickPendingIntent(R.id.hx_src_chip_classic, srcBroadcast(context, 1, 910011))
            views.setOnClickPendingIntent(R.id.hx_src_chip_eng, srcBroadcast(context, 2, 910012))

            views.setTextViewText(R.id.hx_text, curText)
            views.setTextViewText(R.id.hx_src, curSrc)
            views.setViewVisibility(R.id.hx_btn_speak, if (libEmpty) View.GONE else View.VISIBLE)

            // 点正文：打开放大详情弹窗，默认静音绝不自动朗读
            views.setOnClickPendingIntent(R.id.hx_text,
                detailPendingIntent(context, if (libEmpty) "" else curText, curZh, curSrc, dispMode, false, curTag))
            // 点卡片上的「朗读」按钮：同样只打开详情弹窗，绝不自动出声；想听在弹窗里点「🔊 朗读」
            views.setOnClickPendingIntent(R.id.hx_btn_speak,
                detailPendingIntent(context, curText, curZh, curSrc, dispMode, false, curTag))

            val nextIntent = Intent(context, HuixiangWidgetProvider::class.java)
                .setAction(ACTION_NEXT)
                .setData(Uri.parse("huixiang://widget_next"))
            views.setOnClickPendingIntent(R.id.hx_btn_next,
                PendingIntent.getBroadcast(context, 910006, nextIntent, immFlags()))

            mgr.updateAppWidget(id, views)
        }
    }
}
