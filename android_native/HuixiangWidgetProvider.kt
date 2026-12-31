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
import java.net.HttpURLConnection
import java.net.URL
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.random.Random

private data class WidgetQuote(val text: String, val zh: String, val src: String, val mode: Int)

/**
 * 三合一桌面小组件（方案 A）：顶部常驻速记 + 今日待办列表（可滑动/打勾/撤销/点详情） + 每日一句。
 * 每日一句支持：我的库每日自动随机（手动改当天优先）、每日经典（含联网补充）、每日英文（点开发音跟读）。
 * 所有 RemoteViews 布局只含带 @RemoteView 的 LinearLayout/FrameLayout/ListView/TextView，兼容华为桌面。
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
                    val sp = statePrefs(context)
                    val curMode = sp.getInt("quote_mode", 0)
                    // 点「换一句」表示用户想立刻换当前来源的一句，解除今天的旧锁定
                    removeManualDay(context)
                    pickAndStoreQuote(context, curMode)
                    refreshAll(context)
                }
                ACTION_SRC -> {
                    val m = intent.getIntExtra(EXTRA_SRC, 0)
                    if (enabledModes(context).contains(m)) {
                        statePrefs(context).edit().putInt("quote_mode", m).apply()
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

        private fun loadBuiltinPools(context: Context) {
            if (classicCache != null && engCache != null) return
            try {
                val txt = context.resources.openRawResource(R.raw.hx_widget_quotes).bufferedReader(Charsets.UTF_8).use { it.readText() }
                val root = JSONObject(txt)
                val ca = root.getJSONArray("classics")
                val cl = ArrayList<WidgetQuote>()
                for (i in 0 until ca.length()) {
                    val row = ca.getJSONArray(i)
                    cl.add(WidgetQuote(row.getString(0), "", row.getString(1), 1))
                }
                val ea = root.getJSONArray("english")
                val el = ArrayList<WidgetQuote>()
                for (i in 0 until ea.length()) {
                    val row = ea.getJSONArray(i)
                    el.add(WidgetQuote(row.getString(0), row.optString(1, ""), row.optString(2, ""), 2))
                }
                if (classicCache == null) classicCache = cl
                if (engCache == null) engCache = el
            } catch (_: Throwable) {}
        }

        private fun classicPool(context: Context): List<WidgetQuote> {
            loadBuiltinPools(context)
            val list = ArrayList<WidgetQuote>()
            val sp = statePrefs(context)
            val onText = sp.getString("online_classic_text", "") ?: ""
            val onSrc = sp.getString("online_classic_src", "") ?: ""
            if (onText.isNotEmpty()) list.add(WidgetQuote(onText, "", if (onSrc.isNotEmpty()) "今日诗词 · $onSrc" else "联网每日经典", 1))
            classicCache?.let { list.addAll(it) }
            return list
        }

        private fun englishPool(context: Context): List<WidgetQuote> {
            loadBuiltinPools(context)
            return engCache ?: emptyList()
        }

        private fun notePool(context: Context): List<WidgetQuote> {
            return try {
                FlashStore.queryNoteQuotes(context).map { WidgetQuote(it.first, "", it.second, 0) }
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
            // 未设置时默认读 Flutter 设置的来源偏好（String 类型安全，不碰类型不同的 getInt）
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
            recentArr.put(q.text)
            val keep = JSONArray()
            val start = (recentArr.length() - 16).coerceAtLeast(0)
            for (i in start until recentArr.length()) keep.put(recentArr.getString(i))
            sp.edit()
                .putString("cur_text", q.text)
                .putString("cur_zh", q.zh)
                .putString("cur_src", q.src)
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

        private fun pickAndStoreQuote(context: Context, preferredMode: Int) {
            val enabled = enabledModes(context)
            val order = ArrayList<Int>()
            if (preferredMode in enabled) order.add(preferredMode)
            for (m in enabled) if (!order.contains(m)) order.add(m)
            if (!order.contains(1)) order.add(1) // 最终兜底到内置公版经典，绝不显示空占位

            val sp = statePrefs(context)
            val recent = HashSet<String>()
            try {
                val arr = JSONArray(sp.getString("recent_quotes", "[]") ?: "[]")
                for (i in 0 until arr.length()) recent.add(arr.getString(i))
            } catch (_: Throwable) {}

            for (m in order) {
                val pool = poolFor(context, m)
                if (pool.isEmpty()) continue
                val fresh = pool.filter { !recent.contains(it.text) }
                val candidates = if (fresh.isNotEmpty()) fresh else pool
                val q = candidates[Random.nextInt(candidates.size)]
                storeQuoteEverywhere(context, q, todayKey())
                return
            }
        }

        private fun ensureQuoteForToday(context: Context) {
            val today = todayKey()
            val fp = flutterPrefs(context)
            val manualDay = try { fp.getString("flutter.widget_manual_day", "") ?: "" } catch (_: Throwable) { "" }
            val sp = statePrefs(context)
            if (manualDay == today) {
                val mText = try { fp.getString("flutter.widget_cur", "") ?: "" } catch (_: Throwable) { "" }
                val mSrc = try { fp.getString("flutter.widget_src", "") ?: "" } catch (_: Throwable) { "" }
                if (mText.isNotEmpty()) {
                    val prevZh = if (sp.getString("cur_text", "") == mText) sp.getString("cur_zh", "") ?: "" else ""
                    val prevMode = if (sp.getString("cur_text", "") == mText) sp.getInt("cur_mode", 0) else 0
                    sp.edit().putString("cur_text", mText).putString("cur_zh", prevZh)
                        .putString("cur_src", mSrc).putInt("cur_mode", prevMode).apply()
                    return
                }
            }
            val curText = sp.getString("cur_text", "") ?: ""
            if (sp.getString("auto_day", "") == today && curText.isNotEmpty()) {
                // 确保 Flutter 侧预览与桌面显示一致
                val fpCur = try { fp.getString("flutter.widget_cur", "") ?: "" } catch (_: Throwable) { "" }
                if (fpCur != curText) {
                    try {
                        fp.edit().putString("flutter.widget_cur", curText)
                            .putString("flutter.widget_src", sp.getString("cur_src", "") ?: "").apply()
                    } catch (_: Exception) {}
                }
                return
            }
            // 首次放置或跨天：按当前来源抽今日句（我的库为空时自动回退其它可用来源）
            pickAndStoreQuote(context, currentMode(context))
        }

        private fun maybeFetchOnlineClassic(context: Context) {
            val sp = statePrefs(context)
            val today = todayKey()
            if (sp.getString("online_classic_day", "") == today) return
            val lastTry = sp.getLong("online_try_ms", 0L)
            if (System.currentTimeMillis() - lastTry < 30 * 60 * 1000L) return
            if (fetchingOnline) return
            fetchingOnline = true
            sp.edit().putLong("online_try_ms", System.currentTimeMillis()).apply()
            Thread {
                try {
                    val conn = URL("https://v1.jinrishici.com/all.json").openConnection() as HttpURLConnection
                    conn.connectTimeout = 4000
                    conn.readTimeout = 4000
                    conn.setRequestProperty("User-Agent", "HuixiangWidget/1.0")
                    try {
                        if (conn.responseCode == 200) {
                            val raw = conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
                            val obj = JSONObject(raw)
                            val content = obj.optString("content", "").trim()
                            val origin = obj.optString("origin", "").trim()
                            val author = obj.optString("author", "").trim()
                            if (content.length >= 4 && origin.isNotEmpty()) {
                                val srcLabel = origin + (if (author.isNotEmpty()) " · $author" else "")
                                sp.edit().putString("online_classic_day", today)
                                    .putString("online_classic_text", content)
                                    .putString("online_classic_src", srcLabel).apply()
                                if (statePrefs(context).getInt("quote_mode", 0) == 1) {
                                    // 若当前正是经典来源，今天未手动改则把联网今日一句推为今日首句
                                    val fp = flutterPrefs(context)
                                    val mDay = fp.getString("flutter.widget_manual_day", "") ?: ""
                                    if (mDay != today) {
                                        val q = WidgetQuote(content, "", "今日诗词 · $srcLabel", 1)
                                        storeQuoteEverywhere(context, q, today)
                                    }
                                }
                                refreshAll(context)
                            }
                        }
                    } finally { conn.disconnect() }
                } catch (_: Throwable) {} finally { fetchingOnline = false }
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

        private fun detailPendingIntent(context: Context, qText: String, zh: String, src: String, mode: Int, autoSpeak: Boolean): PendingIntent {
            val it = Intent(context, WidgetQuoteDetailActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                putExtra("text", qText)
                putExtra("zh", zh)
                putExtra("src", src)
                putExtra("mode", mode)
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

            // 今日待办：可上下滑动的 ListView，绑定已有 RemoteViewsService 与 FillInIntent 打勾/查看详情
            val svc = Intent(context, WidgetTasksService::class.java).apply {
                putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
                data = Uri.parse("huixiang://widget_list/$id")
            }
            views.setRemoteAdapter(R.id.hx_task_list, svc)
            views.setEmptyView(R.id.hx_task_list, R.id.hx_empty)
            val tpl = Intent(context, HuixiangWidgetProvider::class.java)
                .setAction(ACTION_ITEM)
                .setData(Uri.parse("huixiang://widget_item_tpl"))
            // FLAG_MUTABLE (0x02000000) 让 ListView 子项的 FillInIntent extras 能合并进模板
            val tplFlags = PendingIntent.FLAG_UPDATE_CURRENT or 0x02000000
            views.setPendingIntentTemplate(R.id.hx_task_list,
                PendingIntent.getBroadcast(context, 920500 + id, tpl, tplFlags))

            // 每日一句：确保今天有自动/手动句子，绑定三来源开关与切换
            ensureQuoteForToday(context)
            val curMode = currentMode(context)
            val enabled = enabledModes(context)
            val curText = sp.getString("cur_text", "") ?: ""
            val curZh = sp.getString("cur_zh", "") ?: ""
            val curSrc = sp.getString("cur_src", "") ?: ""
            val dispMode = sp.getInt("cur_mode", curMode)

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

            // 点句子正文：打开完整原文/出处详情（英文同时自动发音）
            views.setOnClickPendingIntent(R.id.hx_text,
                detailPendingIntent(context, curText, curZh, curSrc, dispMode, dispMode == 2))
            // 点「朗读」按钮：直接打开详情并立即朗读
            views.setOnClickPendingIntent(R.id.hx_btn_speak,
                detailPendingIntent(context, curText, curZh, curSrc, dispMode, true))

            val nextIntent = Intent(context, HuixiangWidgetProvider::class.java)
                .setAction(ACTION_NEXT)
                .setData(Uri.parse("huixiang://widget_next"))
            views.setOnClickPendingIntent(R.id.hx_btn_next,
                PendingIntent.getBroadcast(context, 910006, nextIntent, immFlags()))

            mgr.updateAppWidget(id, views)
        }
    }
}
