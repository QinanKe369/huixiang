package com.huixiang.huixiang

import android.content.Context
import android.content.Intent
import android.view.View
import android.widget.RemoteViews
import android.widget.RemoteViewsService
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * 三合一小组件「今日待办」列表数据源（RemoteViewsService，系统在后台线程调用 onDataSetChanged）
 */
class WidgetTasksService : RemoteViewsService() {
    override fun onGetViewFactory(intent: Intent): RemoteViewsFactory {
        return WidgetTasksFactory(applicationContext)
    }
}

class WidgetTasksFactory(private val context: Context) : RemoteViewsService.RemoteViewsFactory {
    private var items: List<HashMap<String, Any?>> = emptyList()

    override fun onCreate() {}

    override fun onDataSetChanged() {
        items = try { FlashStore.queryTodayTasks(context) } catch (_: Exception) { emptyList() }
    }

    override fun onDestroy() {
        items = emptyList()
    }

    override fun getCount(): Int = items.size

    override fun getViewAt(position: Int): RemoteViews {
        val rv = RemoteViews(context.packageName, R.layout.hx_widget_item)
        if (position < 0 || position >= items.size) return rv
        val it = items[position]
        val id = (it["id"] as? Int) ?: -1
        val title = (it["title"] as? String)?.ifEmpty { "（无标题）" } ?: "（无标题）"
        val catName = (it["catName"] as? String) ?: "未分类"
        val dueMs = (it["dueMs"] as? Long) ?: 0L
        val endMs = (it["endMs"] as? Long) ?: 0L
        val pri = (it["priority"] as? Int) ?: 1
        val colorIdx = (it["color"] as? Int) ?: 0
        val subInfo = (it["subInfo"] as? String) ?: ""

        val barColor = when (colorIdx) {
            1 -> 0xFF5B4B8A.toInt()
            2 -> 0xFFA63A50.toInt()
            3 -> 0xFFD9A441.toInt()
            4 -> 0xFF4C7A5A.toInt()
            5 -> 0xFF2F6F8F.toInt()
            else -> 0xFFB7C4B7.toInt()
        }
        rv.setInt(R.id.hx_item_bar, "setBackgroundColor", barColor)
        rv.setTextViewText(R.id.hx_item_title, title)
        val hm = SimpleDateFormat("HH:mm", Locale.CHINA).format(Date(dueMs))
        var meta = if (endMs > dueMs) {
            val ehm = SimpleDateFormat("HH:mm", Locale.CHINA).format(Date(endMs))
            "$catName · $hm–$ehm"
        } else "$catName · $hm"
        if (subInfo.isNotEmpty()) meta += " · $subInfo"
        rv.setTextViewText(R.id.hx_item_meta, meta)

        if (pri == 2) rv.setViewVisibility(R.id.hx_item_pri, View.VISIBLE)
        else rv.setViewVisibility(R.id.hx_item_pri, View.GONE)

        // 点圆圈：打勾完成（广播后台处理）
        val checkFill = Intent().apply {
            putExtra(HuixiangWidgetProvider.EXTRA_OP, "check")
            putExtra(HuixiangWidgetProvider.EXTRA_TASK_ID, id)
        }
        rv.setOnClickFillInIntent(R.id.hx_item_check, checkFill)

        // 点任务标题或信息：打开 App 查看这条详情
        val openFill = Intent().apply {
            putExtra(HuixiangWidgetProvider.EXTRA_OP, "open")
            putExtra(HuixiangWidgetProvider.EXTRA_TASK_ID, id)
        }
        rv.setOnClickFillInIntent(R.id.hx_item_title, openFill)
        rv.setOnClickFillInIntent(R.id.hx_item_meta, openFill)
        return rv
    }

    private fun isToday(ms: Long): Boolean {
        val now = java.util.Calendar.getInstance()
        val c = java.util.Calendar.getInstance()
        c.timeInMillis = ms
        return now.get(java.util.Calendar.YEAR) == c.get(java.util.Calendar.YEAR) &&
            now.get(java.util.Calendar.DAY_OF_YEAR) == c.get(java.util.Calendar.DAY_OF_YEAR)
    }

    override fun getLoadingView(): RemoteViews? = null
    override fun getViewTypeCount(): Int = 1
    override fun getItemId(position: Int): Long = position.toLong()
    override fun hasStableIds(): Boolean = true
}
