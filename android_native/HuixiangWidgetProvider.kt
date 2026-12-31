package com.huixiang.huixiang

import android.app.KeyguardManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.view.View
import android.widget.RemoteViews
import kotlin.random.Random

/**
 * 三合一桌面小组件（方案 A：顶部常驻速记条 + 「今日待办 / 每日一句」标签切换）
 */
class HuixiangWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray) {
        for (id in appWidgetIds) updateOne(context, appWidgetManager, id)
    }

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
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
                    // 先存下要定位的任务 id（万一系统拦截后台跳转，手动进 App 也会自动弹出详情）
                    statePrefs(context).edit().putInt("pending_open_task", taskId).apply()
                    try {
                        val km = context.getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager
                        if (km.isKeyguardLocked) return // 锁屏不拉起、不显示内容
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
    }

    companion object {
        const val ACTION_NEXT = "com.huixiang.huixiang.WIDGET_NEXT"
        const val ACTION_TAB = "com.huixiang.huixiang.WIDGET_TAB"
        const val ACTION_ITEM = "com.huixiang.huixiang.WIDGET_ITEM"
        const val ACTION_UNDO_DONE = "com.huixiang.huixiang.WIDGET_UNDO_DONE"
        const val EXTRA_TASK_ID = "taskId"
        const val EXTRA_OP = "op"
        const val EXTRA_TAB = "tab"

        fun statePrefs(context: Context) = context.getSharedPreferences("hx_widget_state", Context.MODE_PRIVATE)

        fun refreshAll(context: Context) {
            try {
                val mgr = AppWidgetManager.getInstance(context)
                val ids = mgr.getAppWidgetIds(ComponentName(context, HuixiangWidgetProvider::class.java))
                for (id in ids) updateOne(context, mgr, id)
            } catch (_: Exception) {}
        }

        private fun tabIntent(context: Context, tab: Int): Intent {
            return Intent(context, HuixiangWidgetProvider::class.java)
                .setAction(ACTION_TAB)
                .setData(Uri.parse("huixiang://widget_tab/$tab"))
                .putExtra(EXTRA_TAB, tab)
        }

        fun updateOne(context: Context, mgr: AppWidgetManager, id: Int) {
            val sp = statePrefs(context)
            val tab = sp.getInt("tab", 0)
            val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val rawText = prefs.getString("flutter.widget_cur", "") ?: ""
            val text = if (rawText.isEmpty()) "在设置页选一句，或从笔记库随机抽一句" else rawText
            val src = prefs.getString("flutter.widget_src", "") ?: ""

            val views = RemoteViews(context.packageName, R.layout.hx_widget)

            // 标签高亮切换
            val selBg = R.drawable.hx_tab_sel
            val unselBg = R.drawable.hx_tab_unsel
            views.setInt(R.id.hx_tab_today, "setBackgroundResource", if (tab == 0) selBg else unselBg)
            views.setTextColor(R.id.hx_tab_today, if (tab == 0) 0xFFFFFFFF.toInt() else 0xFF5B4B8A.toInt())
            views.setInt(R.id.hx_tab_quote, "setBackgroundResource", if (tab == 1) selBg else unselBg)
            views.setTextColor(R.id.hx_tab_quote, if (tab == 1) 0xFFFFFFFF.toInt() else 0xFF5B4B8A.toInt())

            views.setViewVisibility(R.id.hx_box_today, if (tab == 0) View.VISIBLE else View.GONE)
            views.setViewVisibility(R.id.hx_box_quote, if (tab == 1) View.VISIBLE else View.GONE)

            // 撤销打勾（10 分钟内可撤）
            val lastId = sp.getLong("last_done_id", -1L)
            val lastMs = sp.getLong("last_done_ms", 0L)
            val canUndo = lastId > 0 && System.currentTimeMillis() - lastMs < 10 * 60 * 1000L
            views.setViewVisibility(R.id.hx_btn_undo_done, if (canUndo) View.VISIBLE else View.GONE)

            val immFlags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)

            // 顶部速记条 → 弹出速记小窗 Activity
            val quickIntent = Intent(context, FlashQuickNoteActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            views.setOnClickPendingIntent(R.id.hx_btn_quick,
                PendingIntent.getActivity(context, 910001, quickIntent, immFlags))

            // 两个标签切换
            views.setOnClickPendingIntent(R.id.hx_tab_today,
                PendingIntent.getBroadcast(context, 910002, tabIntent(context, 0), immFlags))
            views.setOnClickPendingIntent(R.id.hx_tab_quote,
                PendingIntent.getBroadcast(context, 910003, tabIntent(context, 1), immFlags))

            // 撤销打勾按钮
            val undoIntent = Intent(context, HuixiangWidgetProvider::class.java).setAction(ACTION_UNDO_DONE)
            views.setOnClickPendingIntent(R.id.hx_btn_undo_done,
                PendingIntent.getBroadcast(context, 910004, undoIntent, immFlags))

            // 列表 RemoteAdapter + fillInIntent 模板（Android 12+ 必须 FLAG_MUTABLE 才能合并每项的 extras）
            val svcIntent = Intent(context, WidgetTasksService::class.java).apply {
                data = Uri.parse("huixiang://widget_tasks/$id")
            }
            views.setRemoteAdapter(R.id.hx_list, svcIntent)
            views.setEmptyView(R.id.hx_list, R.id.hx_empty)
            val templateIntent = Intent(context, HuixiangWidgetProvider::class.java).setAction(ACTION_ITEM)
            val mutFlags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0)
            val templatePi = PendingIntent.getBroadcast(context, 910005, templateIntent, mutFlags)
            views.setPendingIntentTemplate(R.id.hx_list, templatePi)

            // 每日一句
            views.setTextViewText(R.id.hx_text, text)
            views.setTextViewText(R.id.hx_src, src)
            val nextIntent = Intent(context, HuixiangWidgetProvider::class.java).setAction(ACTION_NEXT)
            views.setOnClickPendingIntent(R.id.hx_btn_next,
                PendingIntent.getBroadcast(context, 910006, nextIntent, immFlags))
            val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
            if (launch != null) {
                views.setOnClickPendingIntent(R.id.hx_text,
                    PendingIntent.getActivity(context, 910007, launch, immFlags))
            }

            mgr.updateAppWidget(id, views)
            try { mgr.notifyAppWidgetViewDataChanged(intArrayOf(id), R.id.hx_list) } catch (_: Exception) {}
        }
    }
}
