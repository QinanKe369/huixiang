package com.huixiang.huixiang

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.widget.RemoteViews
import kotlin.random.Random

class HuixiangWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray) {
        for (id in appWidgetIds) updateOne(context, appWidgetManager, id)
    }

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        if (intent.action == ACTION_NEXT) {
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
            val mgr = AppWidgetManager.getInstance(context)
            val ids = mgr.getAppWidgetIds(ComponentName(context, HuixiangWidgetProvider::class.java))
            for (id in ids) updateOne(context, mgr, id)
        }
    }

    companion object {
        const val ACTION_NEXT = "com.huixiang.huixiang.WIDGET_NEXT"

        fun refreshAll(context: Context) {
            try {
                val mgr = AppWidgetManager.getInstance(context)
                val ids = mgr.getAppWidgetIds(ComponentName(context, HuixiangWidgetProvider::class.java))
                for (id in ids) updateOne(context, mgr, id)
            } catch (_: Exception) {}
        }

        fun updateOne(context: Context, mgr: AppWidgetManager, id: Int) {
            val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val rawText = prefs.getString("flutter.widget_cur", "") ?: ""
            val text = if (rawText.isEmpty()) "长按桌面添加回响小组件，在设置页选一句每日一句" else rawText
            val src = prefs.getString("flutter.widget_src", "") ?: ""
            val views = RemoteViews(context.packageName, R.layout.hx_widget)
            views.setTextViewText(R.id.hx_text, text)
            views.setTextViewText(R.id.hx_src, src)
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
            val nextIntent = Intent(context, HuixiangWidgetProvider::class.java).setAction(ACTION_NEXT)
            views.setOnClickPendingIntent(R.id.hx_btn_next, PendingIntent.getBroadcast(context, id, nextIntent, flags))
            val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
            if (launch != null) {
                views.setOnClickPendingIntent(R.id.hx_text, PendingIntent.getActivity(context, id, launch, flags))
            }
            mgr.updateAppWidget(id, views)
        }
    }
}
