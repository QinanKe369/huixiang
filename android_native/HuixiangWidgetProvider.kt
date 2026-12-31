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
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.random.Random

/**
 * 三合一桌面小组件（速记条 + 今日待办 / 每日一句）
 * 今日待办改用固定 5 行纯 TextView 直接填充，不再使用 ListView/RemoteViewsService 跨进程绑定，
 * 并带全程异常兜底与极简保底布局，避免定制桌面报「加载窗口小工具时出现问题」。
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
                    try {
                        val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                        val poolStr = prefs.getString("flutter.widget_pool", null)
                        val cur = prefs.getString("flutter.widget_cur", "") ?: ""
                        if (!poolStr.isNullOrEmpty()) {
                            val arr = org.json.JSONArray(poolStr)
                            if (arr.length() > 0) {
                                var pick = cur
                                for (i in 0 until 12) {
                                    val cand = arr.getString(Random.nextInt(arr.length()))
                                    if (cand != cur || arr.length() == 1) { pick = cand; break }
                                }
                                prefs.edit().putString("flutter.widget_cur", pick).commit()
                            }
                        }
                    } catch (_: Exception) {}
                    statePrefs(context).edit().putInt("tab", 1).apply()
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
                                context.startActivity(launch)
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
        const val ACTION_UNDO_DONE = "com.huixiang.huixiang.WIDGET_UNDO_DONE"
        const val EXTRA_TASK_ID = "taskId"
        const val EXTRA_OP = "op"
        const val EXTRA_TAB = "tab"

        private val ROW_IDS = intArrayOf(R.id.hx_row_0, R.id.hx_row_1, R.id.hx_row_2, R.id.hx_row_3, R.id.hx_row_4)
        private val BAR_IDS = intArrayOf(R.id.hx_bar_0, R.id.hx_bar_1, R.id.hx_bar_2, R.id.hx_bar_3, R.id.hx_bar_4)
        private val CHECK_IDS = intArrayOf(R.id.hx_check_0, R.id.hx_check_1, R.id.hx_check_2, R.id.hx_check_3, R.id.hx_check_4)
        private val TITLE_IDS = intArrayOf(R.id.hx_title_0, R.id.hx_title_1, R.id.hx_title_2, R.id.hx_title_3, R.id.hx_title_4)
        private val META_IDS = intArrayOf(R.id.hx_meta_0, R.id.hx_meta_1, R.id.hx_meta_2, R.id.hx_meta_3, R.id.hx_meta_4)
        private val PRI_IDS = intArrayOf(R.id.hx_pri_0, R.id.hx_pri_1, R.id.hx_pri_2, R.id.hx_pri_3, R.id.hx_pri_4)

        fun statePrefs(context: Context) = context.getSharedPreferences("hx_widget_state", Context.MODE_PRIVATE)

        fun refreshAll(context: Context) {
            val mgr = try { AppWidgetManager.getInstance(context) } catch (_: Throwable) { null } ?: return
            val ids = try {
                mgr.getAppWidgetIds(ComponentName(context, HuixiangWidgetProvider::class.java))
            } catch (_: Throwable) { IntArray(0) }
            for (id in ids) {
                try {
                    updateOne(context, mgr, id)
                } catch (_: Throwable) {
                    showFallback(context, mgr, id)
                }
            }
        }

        private fun showFallback(context: Context, mgr: AppWidgetManager, id: Int) {
            try {
                val fb = RemoteViews(context.packageName, R.layout.hx_widget_fallback)
                val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                val quick = Intent(context, FlashQuickNoteActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                fb.setOnClickPendingIntent(R.id.hx_fallback_root, PendingIntent.getActivity(context, 929001, quick, flags))
                fb.setOnClickPendingIntent(R.id.hx_fallback_title, PendingIntent.getActivity(context, 929001, quick, flags))
                mgr.updateAppWidget(id, fb)
            } catch (_: Throwable) {}
        }

        private fun tabIntent(context: Context, tab: Int): Intent {
            return Intent(context, HuixiangWidgetProvider::class.java)
                .setAction(ACTION_TAB)
                .setData(Uri.parse("huixiang://widget_tab/$tab"))
                .putExtra(EXTRA_TAB, tab)
        }

        private fun immFlags(): Int = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE

        private fun itemPendingIntent(context: Context, op: String, taskId: Int, reqCode: Int): PendingIntent {
            val it = Intent(context, HuixiangWidgetProvider::class.java).apply {
                action = ACTION_ITEM
                data = Uri.parse("huixiang://widget_item/$op/$taskId")
                putExtra(EXTRA_OP, op)
                putExtra(EXTRA_TASK_ID, taskId)
            }
            return PendingIntent.getBroadcast(context, reqCode, it, immFlags())
        }

        fun updateOne(context: Context, mgr: AppWidgetManager, id: Int) {
            val sp = statePrefs(context)
            val tab = sp.getInt("tab", 0)
            val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val rawText = prefs.getString("flutter.widget_cur", "") ?: ""
            val text = if (rawText.isEmpty()) "在设置页选一句，或从笔记库随机抽一句" else rawText
            val src = prefs.getString("flutter.widget_src", "") ?: ""

            val views = RemoteViews(context.packageName, R.layout.hx_widget)

            val selBg = R.drawable.hx_tab_sel
            val unselBg = R.drawable.hx_tab_unsel
            views.setInt(R.id.hx_tab_today, "setBackgroundResource", if (tab == 0) selBg else unselBg)
            views.setTextColor(R.id.hx_tab_today, if (tab == 0) 0xFFFFFFFF.toInt() else 0xFF5B4B8A.toInt())
            views.setInt(R.id.hx_tab_quote, "setBackgroundResource", if (tab == 1) selBg else unselBg)
            views.setTextColor(R.id.hx_tab_quote, if (tab == 1) 0xFFFFFFFF.toInt() else 0xFF5B4B8A.toInt())

            views.setViewVisibility(R.id.hx_box_today, if (tab == 0) View.VISIBLE else View.GONE)
            views.setViewVisibility(R.id.hx_box_quote, if (tab == 1) View.VISIBLE else View.GONE)

            val lastId = sp.getLong("last_done_id", -1L)
            val lastMs = sp.getLong("last_done_ms", 0L)
            val canUndo = lastId > 0 && System.currentTimeMillis() - lastMs < 10 * 60 * 1000L
            views.setViewVisibility(R.id.hx_btn_undo_done, if (canUndo) View.VISIBLE else View.GONE)

            val flags = immFlags()

            val quickIntent = Intent(context, FlashQuickNoteActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            views.setOnClickPendingIntent(R.id.hx_btn_quick,
                PendingIntent.getActivity(context, 910001, quickIntent, flags))

            views.setOnClickPendingIntent(R.id.hx_tab_today,
                PendingIntent.getBroadcast(context, 910002, tabIntent(context, 0), flags))
            views.setOnClickPendingIntent(R.id.hx_tab_quote,
                PendingIntent.getBroadcast(context, 910003, tabIntent(context, 1), flags))

            val undoIntent = Intent(context, HuixiangWidgetProvider::class.java)
                .setAction(ACTION_UNDO_DONE)
                .setData(Uri.parse("huixiang://widget_undo"))
            views.setOnClickPendingIntent(R.id.hx_btn_undo_done,
                PendingIntent.getBroadcast(context, 910004, undoIntent, flags))

            // 今日待办：直接读前 5 条填入固定行
            val tasks = try { FlashStore.queryTodayTasks(context) } catch (_: Throwable) { emptyList() }
            for (i in 0 until ROW_IDS.size) {
                if (i < tasks.size) {
                    val t = tasks[i]
                    val tid = (t["id"] as? Int) ?: -1
                    val title = (t["title"] as? String)?.ifEmpty { "（无标题）" } ?: "（无标题）"
                    val catName = (t["catName"] as? String) ?: "未分类"
                    val dueMs = (t["dueMs"] as? Long) ?: 0L
                    val pri = (t["priority"] as? Int) ?: 1
                    val colorIdx = (t["color"] as? Int) ?: 0
                    val subInfo = (t["subInfo"] as? String) ?: ""

                    val barColor = when (colorIdx) {
                        1 -> 0xFF5B4B8A.toInt()
                        2 -> 0xFFA63A50.toInt()
                        3 -> 0xFFD9A441.toInt()
                        4 -> 0xFF4C7A5A.toInt()
                        5 -> 0xFF2F6F8F.toInt()
                        else -> 0xFFB7C4B7.toInt()
                    }
                    views.setViewVisibility(ROW_IDS[i], View.VISIBLE)
                    views.setInt(BAR_IDS[i], "setBackgroundColor", barColor)
                    views.setTextViewText(TITLE_IDS[i], title)
                    val hm = SimpleDateFormat("HH:mm", Locale.CHINA).format(Date(dueMs))
                    var meta = "$catName · $hm"
                    if (subInfo.isNotEmpty()) meta += " · $subInfo"
                    views.setTextViewText(META_IDS[i], meta)
                    views.setViewVisibility(PRI_IDS[i], if (pri == 2) View.VISIBLE else View.GONE)

                    if (tid > 0) {
                        val checkPi = itemPendingIntent(context, "check", tid, 920000 + i)
                        views.setOnClickPendingIntent(CHECK_IDS[i], checkPi)
                        val openPi = itemPendingIntent(context, "open", tid, 921000 + i)
                        views.setOnClickPendingIntent(TITLE_IDS[i], openPi)
                        views.setOnClickPendingIntent(META_IDS[i], openPi)
                    }
                } else {
                    views.setViewVisibility(ROW_IDS[i], View.GONE)
                }
            }
            views.setViewVisibility(R.id.hx_empty, if (tasks.isEmpty()) View.VISIBLE else View.GONE)

            views.setTextViewText(R.id.hx_text, text)
            views.setTextViewText(R.id.hx_src, src)
            val nextIntent = Intent(context, HuixiangWidgetProvider::class.java)
                .setAction(ACTION_NEXT)
                .setData(Uri.parse("huixiang://widget_next"))
            views.setOnClickPendingIntent(R.id.hx_btn_next,
                PendingIntent.getBroadcast(context, 910006, nextIntent, flags))
            val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
            if (launch != null) {
                launch.setPackage(context.packageName)
                views.setOnClickPendingIntent(R.id.hx_text,
                    PendingIntent.getActivity(context, 910007, launch, flags))
            }

            mgr.updateAppWidget(id, views)
        }
    }
}
