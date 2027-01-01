package com.huixiang.huixiang

import android.app.AlarmManager
import android.app.KeyguardManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.RemoteInput
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.os.Build
import android.provider.Settings
import android.widget.Toast
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

class FlashQuickReceiver : BroadcastReceiver() {
    companion object {
        const val ACTION_QUICK_INPUT = "com.huixiang.huixiang.ACTION_QUICK_INPUT"
        const val ACTION_QUICK_OPEN_PANEL = "com.huixiang.huixiang.ACTION_QUICK_OPEN_PANEL"
        const val EXTRA_QUICK_TEXT = "hx_quick_text"
    }

    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            ACTION_QUICK_INPUT -> {
                val pr = goAsync()
                Thread {
                    try {
                        val res = RemoteInput.getResultsFromIntent(intent)
                        val txt = res?.getCharSequence(EXTRA_QUICK_TEXT)?.toString()?.trim()
                        if (!txt.isNullOrEmpty()) {
                            val out = FlashStore.place(context, txt)
                            showResultNotification(context, txt, out.desc, out.ok)
                        }
                        val p = context.getSharedPreferences("hx_overlay", Context.MODE_PRIVATE)
                        if (p.getBoolean("enabled", false)) {
                            FlashOverlayService.launch(context, FlashOverlayService.ACTION_RELOAD)
                        }
                    } catch (_: Exception) {} finally {
                        try { pr.finish() } catch (_: Exception) {}
                    }
                }.start()
            }
            ACTION_QUICK_OPEN_PANEL -> {
                try {
                    val km = context.getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager
                    if (km.isKeyguardLocked) {
                        Toast.makeText(context, "回响：解锁后即可从侧边速记", Toast.LENGTH_SHORT).show()
                        return
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && !Settings.canDrawOverlays(context)) {
                        Toast.makeText(context, "请先给回响开启悬浮窗权限", Toast.LENGTH_SHORT).show()
                        return
                    }
                    FlashOverlayService.launch(context, FlashOverlayService.ACTION_OPEN_PANEL)
                } catch (_: Exception) {}
            }
        }
    }

    private fun showResultNotification(context: Context, raw: String, desc: String, ok: Boolean) {
        try {
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val chId = "hx_flash_result_low"
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val ch = NotificationChannel(chId, "闪念归位回执", NotificationManager.IMPORTANCE_LOW)
                ch.description = "记录闪念后显示归位结果，10秒自动消失"
                nm.createNotificationChannel(ch)
            }
            val shortT = if (raw.length > 24) raw.substring(0, 24) + "…" else raw
            val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
            val pi = if (launch != null) PendingIntent.getActivity(context, 8820, launch,
                PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0)) else null
            val iconRes = context.resources.getIdentifier("ic_launcher", "mipmap", context.packageName)
                .let { if (it != 0) it else android.R.drawable.ic_dialog_info }
            val b = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) Notification.Builder(context, chId) else @Suppress("DEPRECATION") Notification.Builder(context)
            b.setSmallIcon(iconRes)
                .setContentTitle(if (ok) "✓ 闪念已归位" else "闪念归位提示")
                .setContentText("「$shortT」→ $desc")
                .setStyle(Notification.BigTextStyle().bigText("「$shortT」\n$desc"))
                .setAutoCancel(true)
                .setVisibility(Notification.VISIBILITY_SECRET)
                .setTimeoutAfter(12000)
            if (pi != null) b.setContentIntent(pi)
            nm.notify(882099, b.build())
        } catch (_: Exception) {}
    }
}

class FlashAlarmReceiver : BroadcastReceiver() {
    companion object {
        const val CH_SOUND = "hx_fa_sound_v1"
        const val CH_SOUND_NV = "hx_fa_sound_nv_v1"
        const val CH_VIB = "hx_fa_vib_v1"
        const val CH_MUTE = "hx_fa_mute_v1"

        private fun ensureChannels(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            try {
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                val wave = buildWave(1000, 500, 60)
                val attr = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build()
                val sndUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
                val chSound = NotificationChannel(CH_SOUND, "闪念定时提醒（响铃+振动）", NotificationManager.IMPORTANCE_HIGH)
                chSound.enableVibration(true); chSound.vibrationPattern = wave
                chSound.setSound(sndUri, attr)
                chSound.lockscreenVisibility = Notification.VISIBILITY_SECRET
                val chSnv = NotificationChannel(CH_SOUND_NV, "闪念定时提醒（仅响铃）", NotificationManager.IMPORTANCE_HIGH)
                chSnv.enableVibration(false); chSnv.setSound(sndUri, attr)
                chSnv.lockscreenVisibility = Notification.VISIBILITY_SECRET
                nm.createNotificationChannel(chSnv)
                val chVib = NotificationChannel(CH_VIB, "闪念定时提醒（仅振动）", NotificationManager.IMPORTANCE_HIGH)
                chVib.enableVibration(true); chVib.vibrationPattern = wave; chVib.setSound(null, null)
                chVib.lockscreenVisibility = Notification.VISIBILITY_SECRET
                val chMute = NotificationChannel(CH_MUTE, "闪念定时提醒（静音）", NotificationManager.IMPORTANCE_LOW)
                chMute.enableVibration(false); chMute.setSound(null, null)
                chMute.lockscreenVisibility = Notification.VISIBILITY_SECRET
                nm.createNotificationChannel(chSound)
                nm.createNotificationChannel(chVib)
                nm.createNotificationChannel(chMute)
            } catch (_: Exception) {}
        }

        private fun buildWave(onMs: Int, offMs: Int, durSec: Int): LongArray {
            if (durSec <= 0) return longArrayOf(0L, onMs.toLong())
            val period = onMs + offMs
            var n = durSec * 1000 / period
            if (n < 1) n = 1
            if (n > 90) n = 90
            val list = LongArray(n * 2 + 1)
            list[0] = 0L
            var idx = 1
            for (i in 0 until n) { list[idx++] = onMs.toLong(); list[idx++] = offMs.toLong() }
            return list
        }

        private fun safeGetInt(sp: android.content.SharedPreferences, key: String, def: Int): Int {
            return try { sp.getInt(key, def) } catch (_: Exception) {
                try { sp.getLong(key, def.toLong()).toInt() } catch (_: Exception) { def }
            }
        }

        private fun safeGetBool(sp: android.content.SharedPreferences, key: String, def: Boolean): Boolean {
            return try { sp.getBoolean(key, def) } catch (_: Exception) { def }
        }
    }

    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        val taskId = intent.getIntExtra("taskId", 0)
        val endReminder = intent.getBooleanExtra("endReminder", false)
        if (taskId <= 0) return
        if (action == FlashStore.ACTION_STOP_FLASH_ALARM) {
            // 只停这一次：时间段任务若还没到结束时间，保留结束闹钟继续提醒
            FlashStore.ackNativeStart(context, taskId)
            return
        }
        if (action != FlashStore.ACTION_FLASH_ALARM) return

        val pr = goAsync()
        Thread {
            try {
                val now = System.currentTimeMillis()
                val path = context.getDatabasePath("huixiang.db").absolutePath
                var title = ""; var dueMs = 0L; var done = 0; var deleted: Long? = null
                var alertMode = 0; var repeat = "none"; var found = false; var endMs = 0L
                try {
                    val db = android.database.sqlite.SQLiteDatabase.openDatabase(path, null, android.database.sqlite.SQLiteDatabase.OPEN_READONLY)
                    try {
                        db.rawQuery("SELECT title, dueMs, done, deletedAtMs, alertMode, repeat, endMs FROM tasks WHERE id=?",
                            arrayOf(taskId.toString())).use { c ->
                            if (c.moveToFirst()) {
                                found = true
                                title = c.getString(0) ?: "闪念提醒"
                                dueMs = if (c.isNull(1)) 0L else c.getLong(1)
                                done = c.getInt(2)
                                deleted = if (c.isNull(3)) null else c.getLong(3)
                                alertMode = c.getInt(4)
                                repeat = c.getString(5) ?: "none"
                                endMs = if (c.isNull(6)) 0L else c.getLong(6)
                            }
                        }
                    } catch (_: Exception) {
                        db.rawQuery("SELECT title, dueMs, done, deletedAtMs, alertMode, repeat FROM tasks WHERE id=?",
                            arrayOf(taskId.toString())).use { c ->
                            if (c.moveToFirst()) {
                                found = true
                                title = c.getString(0) ?: "闪念提醒"
                                dueMs = if (c.isNull(1)) 0L else c.getLong(1)
                                done = c.getInt(2)
                                deleted = if (c.isNull(3)) null else c.getLong(3)
                                alertMode = c.getInt(4)
                                repeat = c.getString(5) ?: "none"
                            }
                        }
                    }
                    db.close()
                } catch (_: Exception) {}

                if (!found || done == 1 || deleted != null) {
                    FlashStore.cancelNativeAlarm(context, taskId)
                    pr.finish(); return@Thread
                }
                if (endReminder) {
                    // 时间段任务的「结束提醒」
                    if (endMs <= 0L) { FlashStore.cancelNativeAlarm(context, taskId); pr.finish(); return@Thread }
                    if (endMs > now + 60000) {
                        FlashStore.scheduleEndAlarm(context, taskId, endMs)
                        context.getSharedPreferences("hx_native", Context.MODE_PRIVATE).edit()
                            .putLong("alarm_end_ms_$taskId", endMs).apply()
                        pr.finish(); return@Thread
                    }
                } else if (dueMs > now + 60000) {
                    // 任务时间被改晚，旧闹钟不提前响，改到新时刻
                    FlashStore.scheduleNativeAlarm(context, taskId, dueMs, 0)
                    context.getSharedPreferences("hx_native", Context.MODE_PRIVATE).edit()
                        .putLong("alarm_ms_$taskId", dueMs).apply()
                    pr.finish(); return@Thread
                }

                ensureChannels(context)
                val fp = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                val globalVib = safeGetBool(fp, "flutter.vibrate", true)
                val durSec = safeGetInt(fp, "flutter.vibDurSec", 60)
                val chId = when {
                    alertMode == 3 -> CH_MUTE
                    alertMode == 1 -> CH_VIB
                    !globalVib -> CH_SOUND_NV
                    else -> CH_SOUND
                }
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                val iconRes = context.resources.getIdentifier("ic_launcher", "mipmap", context.packageName)
                    .let { if (it != 0) it else android.R.drawable.ic_dialog_info }

                val isRange = endMs > 0L && dueMs > 0L && endMs > dueMs
                val rangeStr = if (isRange) cnClock(dueMs) + "–" + cnClock(endMs) else ""
                val round = intent.getIntExtra("round", 0)
                val notifTitle: String
                val notifText: String
                if (endReminder) {
                    notifTitle = "结束啦 · $title"
                    notifText = "时间段 $rangeStr 已结束（点我打开回响）"
                } else if (round > 0) {
                    notifTitle = "还没处理 · $title"
                    notifText = "第 $round 次补提醒（点我打开回响）"
                } else if (isRange) {
                    notifTitle = "开始啦 · $title"
                    notifText = "时间段 $rangeStr 开始，到点还会再提醒一次结束（点我打开回响）"
                } else {
                    notifTitle = "该做啦 · $title"
                    notifText = "来自闪念速记（点我打开回响）"
                }

                val launchIntent = Intent(context, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                val contentPi = PendingIntent.getActivity(context, taskId, launchIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0))
                val stopReq = if (endReminder) 3000000 + FlashStore.END_ALARM_OFFSET + taskId else 3000000 + taskId
                val stopIntent = Intent(context, FlashAlarmReceiver::class.java)
                    .setAction(FlashStore.ACTION_STOP_FLASH_ALARM).putExtra("taskId", taskId)
                val stopPi = PendingIntent.getBroadcast(context, stopReq, stopIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0))

                val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) Notification.Builder(context, chId)
                    else @Suppress("DEPRECATION") Notification.Builder(context)
                builder.setSmallIcon(iconRes)
                    .setContentTitle(notifTitle)
                    .setContentText(notifText)
                    .setContentIntent(contentPi)
                    .setAutoCancel(true)
                    .setCategory(Notification.CATEGORY_ALARM)
                    .setVisibility(Notification.VISIBILITY_SECRET)
                    .setTimeoutAfter((if (durSec > 0) durSec + 2 else 15) * 1000L)
                @Suppress("DEPRECATION")
                builder.addAction(0, "停止本次", stopPi)
                val notifId = if (endReminder) 91000000 + FlashStore.END_NOTIF_OFFSET + taskId else 91000000 + taskId
                nm.notify(notifId, builder.build())

                // 结束提醒：只响这一次，不再补提醒、不再排重复
                if (endReminder) { pr.finish(); return@Thread }
                // 未处理补提醒（单 PI 链，停止本次即可全部停掉）；时间段任务只提醒开始与结束两次，不叠补提醒
                if (!isRange) {
                    val gapMin = safeGetInt(fp, "flutter.vibGapMin", 2)
                    val maxExtra = safeGetInt(fp, "flutter.vibMaxExtra", 2)
                    if (gapMin > 0 && maxExtra > 0 && round < minOf(maxExtra, 5)) {
                        FlashStore.scheduleNativeAlarm(context, taskId, now + gapMin * 60000L, round + 1)
                    }
                }
                // 重复任务：安排下一次原生闹钟（独立 requestCode 不覆盖补提醒）
                if (round == 0 && repeat != "none") {
                    val nextMs = FlashStore.nextRepeatMs(dueMs, repeat, now)
                    if (nextMs != null) {
                        FlashStore.scheduleRepeatNext(context, taskId, nextMs)
                        context.getSharedPreferences("hx_native", Context.MODE_PRIVATE).edit()
                            .putLong("alarm_ms_$taskId", nextMs).apply()
                    }
                }
            } catch (_: Exception) {} finally {
                try { pr.finish() } catch (_: Exception) {}
            }
        }.start()
    }
}

class FlashBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val a = intent.action ?: return
        if (a != Intent.ACTION_BOOT_COMPLETED && a != Intent.ACTION_MY_PACKAGE_REPLACED) return
        val pr = goAsync()
        Thread {
            try {
                // 1) 重启/覆盖安装后恢复原生管理的未到期闹钟
                try {
                    val now = System.currentTimeMillis()
                    val path = context.getDatabasePath("huixiang.db").absolutePath
                    val dueList = ArrayList<Triple<Int, Long, Long?>>()
                    val db = android.database.sqlite.SQLiteDatabase.openDatabase(path, null, android.database.sqlite.SQLiteDatabase.OPEN_READONLY)
                    try {
                        db.rawQuery("SELECT id, dueMs, endMs FROM tasks WHERE dueMs IS NOT NULL AND done=0 AND deletedAtMs IS NULL", null).use { c ->
                            while (c.moveToNext()) dueList.add(Triple(c.getInt(0), c.getLong(1), if (c.isNull(2)) null else c.getLong(2)))
                        }
                    } catch (_: Exception) {
                        db.rawQuery("SELECT id, dueMs FROM tasks WHERE dueMs IS NOT NULL AND done=0 AND deletedAtMs IS NULL", null).use { c ->
                            while (c.moveToNext()) dueList.add(Triple(c.getInt(0), c.getLong(1), null))
                        }
                    }
                    db.close()
                    val set = context.getSharedPreferences("hx_native", Context.MODE_PRIVATE)
                        .getStringSet("alarm_ids", emptySet()) ?: emptySet()
                    val ids = HashSet(set)
                    for ((id, due, end) in dueList) {
                        if (!ids.contains(id.toString())) continue
                        if (due > now) {
                            FlashStore.scheduleNativeAlarm(context, id, due, 0)
                            context.getSharedPreferences("hx_native", Context.MODE_PRIVATE).edit()
                                .putLong("alarm_ms_$id", due).apply()
                        }
                        if (end != null && end > now) {
                            FlashStore.scheduleEndAlarm(context, id, end)
                            context.getSharedPreferences("hx_native", Context.MODE_PRIVATE).edit()
                                .putLong("alarm_end_ms_$id", end).apply()
                        }
                    }
                } catch (_: Exception) {}

                // 2) 若开启了侧边速记则恢复服务
                val p = context.getSharedPreferences("hx_overlay", Context.MODE_PRIVATE)
                if (p.getBoolean("enabled", false) &&
                    (Build.VERSION.SDK_INT < Build.VERSION_CODES.M || Settings.canDrawOverlays(context))) {
                    FlashOverlayService.launch(context, FlashOverlayService.ACTION_START)
                }
            } catch (_: Exception) {} finally {
                try { pr.finish() } catch (_: Exception) {}
            }
        }.start()
    }
}

// 中文时段钟点（如 上午11:00 / 下午4:00），用于时间段提醒文案
private fun cnClock(ms: Long): String {
    val c = java.util.Calendar.getInstance()
    c.timeInMillis = ms
    val h = c.get(java.util.Calendar.HOUR_OF_DAY)
    val m = c.get(java.util.Calendar.MINUTE)
    val period = when {
        h < 6 -> "凌晨"; h < 9 -> "早上"; h < 12 -> "上午"; h == 12 -> "中午"; h < 18 -> "下午"; else -> "晚上"
    }
    val h12 = if (h % 12 == 0) 12 else h % 12
    return period + h12 + ":" + (if (m < 10) "0$m" else "$m")
}
