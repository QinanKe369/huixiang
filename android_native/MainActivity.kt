package com.huixiang.huixiang

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.Ringtone
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.Settings
import android.view.WindowManager
import java.io.File
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var ringtone: Ringtone? = null
    private var vibrator: Vibrator? = null
    private var pendingAudioResult: MethodChannel.Result? = null
    private var hxChannel: MethodChannel? = null
    private var taskVoiceChannel: MethodChannel? = null
    private var taskVoiceMaxSec: Int = 300
    private var taskVoiceStartMs: Long = 0L

    private val taskVoiceListener = object : VoiceRecorder.Listener {
        override fun onTick(sec: Int, maxSec: Int) {
            try {
                taskVoiceChannel?.invokeMethod("onTaskVoiceTick", hashMapOf("sec" to sec, "maxSec" to maxSec))
            } catch (_: Exception) {}
        }
        override fun onStopped(filePath: String?, durationSec: Int, cancelled: Boolean, error: String?) {
            val payload = hashMapOf<String, Any?>()
            val ok = !cancelled && error == null && !filePath.isNullOrEmpty()
            payload["ok"] = ok
            payload["filePath"] = filePath ?: ""
            payload["sec"] = maxOf(1, durationSec)
            payload["cancelled"] = cancelled
            payload["msg"] = error ?: (if (cancelled) "已丢弃这段录音" else "")
            runOnUiThread {
                try { taskVoiceChannel?.invokeMethod("onTaskVoiceStopped", payload) } catch (_: Exception) {}
            }
        }
    }

    private var homeVoiceExtraText: String = ""
    private var homeVoiceForceNote: Boolean = false

    private val homeVoiceListener = object : VoiceRecorder.Listener {
        override fun onTick(sec: Int, maxSec: Int) {
            try {
                hxChannel?.invokeMethod("onHomeVoiceTick", mapOf("sec" to sec, "maxSec" to maxSec))
            } catch (_: Exception) {}
        }
        override fun onStopped(filePath: String?, durationSec: Int, cancelled: Boolean, error: String?) {
            Thread {
                val payload = hashMapOf<String, Any?>()
                when {
                    cancelled -> {
                        payload["ok"] = false
                        payload["cancelled"] = true
                        payload["msg"] = "已丢弃这段录音"
                    }
                    error != null || filePath.isNullOrEmpty() -> {
                        payload["ok"] = false
                        payload["cancelled"] = false
                        payload["msg"] = error ?: "录音未保存"
                    }
                    else -> {
                        val out = try {
                            FlashStore.place(
                                applicationContext,
                                homeVoiceExtraText,
                                forceNote = homeVoiceForceNote,
                                audioPath = filePath,
                                durationSec = maxOf(1, durationSec)
                            )
                        } catch (e: Exception) {
                            FlashStore.PlaceOutcome(false, "语音入库异常：${e.message ?: "未知错误"}", "", 0)
                        }
                        payload["ok"] = out.ok
                        payload["cancelled"] = false
                        payload["msg"] = out.desc
                    }
                }
                runOnUiThread {
                    try { hxChannel?.invokeMethod("onHomeVoiceStopped", payload) } catch (_: Exception) {}
                }
            }.start()
        }
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        captureOpenTask(intent)
        try { HuixiangWidgetProvider.refreshAll(this) } catch (_: Throwable) {}
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        captureOpenTask(intent)
    }

    private fun captureOpenTask(it: Intent?) {
        try {
            val tid = it?.getIntExtra("open_task_id", -1) ?: -1
            if (tid > 0) {
                getSharedPreferences("hx_widget_state", Context.MODE_PRIVATE)
                    .edit().putInt("pending_open_task", tid).apply()
            }
        } catch (_: Exception) {}
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        taskVoiceChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "hx/task_voice")
        taskVoiceChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "startTaskVoice" -> {
                    if (!VoiceRecorder.hasMicPermission(this)) {
                        result.success(hashMapOf("ok" to false, "msg" to "麦克风权限未开启"))
                    } else if (VoiceRecorder.isActive) {
                        result.success(hashMapOf("ok" to false, "msg" to "已有一段录音正在进行，请先停止"))
                    } else {
                        val maxMin = getSharedPreferences("hx_overlay", Context.MODE_PRIVATE).getInt("maxRecMin", 5)
                        taskVoiceStartMs = System.currentTimeMillis()
                        val res = VoiceRecorder.start(this, maxMin * 60, taskVoiceListener)
                        result.success(hashMapOf("ok" to res.first, "msg" to res.second))
                    }
                }
                "stopTaskVoice" -> {
                    val save = call.argument<Boolean>("save") ?: true
                    if (VoiceRecorder.isActive) VoiceRecorder.stop(save)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "hx/alert")
        hxChannel = ch
        ch.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "startAlert" -> {
                        val onMs = (call.argument<Number>("onMs") ?: 1000).toLong()
                        val offMs = (call.argument<Number>("offMs") ?: 500).toLong()
                        val soundPath = call.argument<String>("soundPath")
                        val loopSound = call.argument<Boolean>("loopSound") ?: true
                        startLoop(onMs, offMs, soundPath, loopSound)
                        result.success(true)
                    }
                    "stopAlert" -> {
                        stopLoop()
                        result.success(true)
                    }
                    "updateWidget" -> {
                        HuixiangWidgetProvider.refreshAll(this)
                        result.success(true)
                    }
                    "switchWidgetSource" -> {
                        val m = call.argument<Int>("mode") ?: 1
                        HuixiangWidgetProvider.switchSourceNow(this, m)
                        result.success(true)
                    }
                    "canDrawOverlays" -> {
                        val ok = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) Settings.canDrawOverlays(this) else true
                        result.success(ok)
                    }
                    "openOverlaySettings" -> {
                        val ok = openOverlaySettingsPage()
                        result.success(ok)
                    }
                    "openAppDetails" -> {
                        try {
                            startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                Uri.parse("package:$packageName")))
                            result.success(true)
                        } catch (_: Exception) { result.success(false) }
                    }
                    "openBatterySettings" -> {
                        try {
                            startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                            result.success(true)
                        } catch (_: Exception) {
                            try {
                                startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                    Uri.parse("package:$packageName")))
                                result.success(true)
                            } catch (_: Exception) { result.success(false) }
                        }
                    }
                    "ensureMicPermission" -> {
                        if (Build.VERSION.SDK_INT >= 23 &&
                            checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                            pendingAudioResult?.success(false)
                            pendingAudioResult = result
                            requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), 7721)
                        } else {
                            result.success(true)
                        }
                    }
                    "startHomeVoice" -> {
                        if (!VoiceRecorder.hasMicPermission(this)) {
                            result.success(hashMapOf("ok" to false, "msg" to "麦克风权限未开启"))
                        } else if (VoiceRecorder.isActive) {
                            result.success(hashMapOf("ok" to false, "msg" to "已有一段录音正在进行，请先停止"))
                        } else {
                            homeVoiceExtraText = call.argument<String>("text") ?: ""
                            homeVoiceForceNote = call.argument<Boolean>("forceNote") ?: false
                            val maxMin = getSharedPreferences("hx_overlay", Context.MODE_PRIVATE).getInt("maxRecMin", 5)
                            val res = VoiceRecorder.start(this, maxMin * 60, homeVoiceListener)
                            result.success(hashMapOf("ok" to res.first, "msg" to res.second))
                        }
                    }
                    "stopHomeVoice" -> {
                        val save = call.argument<Boolean>("save") ?: true
                        if (VoiceRecorder.isActive) VoiceRecorder.stop(save)
                        result.success(true)
                    }
                    "getOverlayState" -> {
                        val p = getSharedPreferences("hx_overlay", Context.MODE_PRIVATE)
                        val canOv = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) Settings.canDrawOverlays(this) else true
                        val map = hashMapOf<String, Any>(
                            "canOverlay" to canOv,
                            "running" to FlashOverlayService.running,
                            "enabled" to p.getBoolean("enabled", false),
                            "handleEnabled" to p.getBoolean("handleEnabled", true),
                            "quickBarEnabled" to p.getBoolean("quickBarEnabled", true),
                            "side" to p.getInt("side", 0),
                            "alpha" to p.getFloat("alpha", 0.86f).toDouble(),
                            "autoClose" to p.getBoolean("autoClose", false),
                            "maxRecMin" to p.getInt("maxRecMin", 5),
                            "micGranted" to (if (Build.VERSION.SDK_INT >= 23)
                                checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED else true)
                        )
                        result.success(map)
                    }
                    "setOverlayConfig" -> {
                        val args = (call.arguments as? Map<*, *>) ?: emptyMap<Any, Any>()
                        val p = getSharedPreferences("hx_overlay", Context.MODE_PRIVATE)
                        val ed = p.edit()
                        (args["enabled"] as? Boolean)?.let { ed.putBoolean("enabled", it) }
                        (args["handleEnabled"] as? Boolean)?.let { ed.putBoolean("handleEnabled", it) }
                        (args["quickBarEnabled"] as? Boolean)?.let { ed.putBoolean("quickBarEnabled", it) }
                        (args["side"] as? Number)?.let { ed.putInt("side", it.toInt()) }
                        (args["alpha"] as? Number)?.let { ed.putFloat("alpha", it.toFloat()) }
                        (args["autoClose"] as? Boolean)?.let { ed.putBoolean("autoClose", it) }
                        (args["maxRecMin"] as? Number)?.let { ed.putInt("maxRecMin", it.toInt()) }
                        ed.commit()
                        val enabled = p.getBoolean("enabled", false)
                        if (enabled) {
                            FlashOverlayService.launch(this, FlashOverlayService.ACTION_RELOAD)
                        } else {
                            try { stopService(Intent(this, FlashOverlayService::class.java)) } catch (_: Exception) {}
                        }
                        result.success(true)
                    }
                    "showOverlayPanelNow" -> {
                        FlashOverlayService.launch(this, FlashOverlayService.ACTION_OPEN_PANEL)
                        result.success(true)
                    }
                    "syncNativeAlarms" -> {
                        val rawList = call.argument<List<Any>>("tasks") ?: emptyList()
                        val out = FlashStore.syncNativeAlarms(this, rawList)
                        result.success(out)
                    }
                    "cancelNativeAlarm" -> {
                        val id = (call.argument<Number>("id") ?: 0).toInt()
                        FlashStore.cancelNativeAlarm(this, id)
                        result.success(true)
                    }
                    "ackNativeStart" -> {
                        val id = (call.argument<Number>("id") ?: 0).toInt()
                        FlashStore.ackNativeStart(this, id)
                        result.success(true)
                    }
                    "restartSidebar" -> {
                        val ctx = applicationContext
                        Thread {
                            try {
                                try { ctx.sendBroadcast(Intent("com.huixiang.huixiang.flash.STOP_ALL").setPackage(ctx.packageName)) } catch (_: Exception) {}
                                try { ctx.stopService(Intent(ctx, FlashOverlayService::class.java)) } catch (_: Exception) {}
                                try { VoiceRecorder.forceReset() } catch (_: Exception) {}
                                Thread.sleep(600)
                                val p = ctx.getSharedPreferences("hx_overlay", Context.MODE_PRIVATE)
                                if (p.getBoolean("enabled", false) &&
                                    (Build.VERSION.SDK_INT < Build.VERSION_CODES.M || Settings.canDrawOverlays(ctx))) {
                                    FlashOverlayService.launch(ctx, FlashOverlayService.ACTION_START)
                                }
                            } catch (_: Exception) {}
                        }.start()
                        result.success(true)
                    }
                    "consumePendingOpenTask" -> {
                        try {
                            val sp = getSharedPreferences("hx_widget_state", Context.MODE_PRIVATE)
                            val id = sp.getInt("pending_open_task", -1)
                            if (id > 0) {
                                sp.edit().remove("pending_open_task").apply()
                                result.success(id)
                            } else result.success(null)
                        } catch (_: Exception) { result.success(null) }
                    }
                    "launchAppByPackage" -> {
                        try {
                            val pkg = call.argument<String>("pkg") ?: ""
                            val lm = packageManager.getLaunchIntentForPackage(pkg)
                            if (lm != null) {
                                lm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(lm)
                                result.success(true)
                            } else result.success(false)
                        } catch (_: Exception) { result.success(false) }
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("hx_error", e.message ?: "操作异常", null)
            }
        }
    }

    private fun openOverlaySettingsPage(): Boolean {
        return try {
            startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                Uri.parse("package:$packageName")))
            true
        } catch (_: Exception) {
            try { startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION)); true }
            catch (_: Exception) { false }
        }
    }

    override fun onResume() {
        super.onResume()
        // 若侧边速记已开启但被系统清理过后台，回到 App 时自动恢复把手
        try {
            val p = getSharedPreferences("hx_overlay", Context.MODE_PRIVATE)
            if (p.getBoolean("enabled", false) &&
                (Build.VERSION.SDK_INT < Build.VERSION_CODES.M || Settings.canDrawOverlays(this))) {
                FlashOverlayService.launch(this, FlashOverlayService.ACTION_RELOAD)
            }
        } catch (_: Exception) {}
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == 7721) {
            val ok = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingAudioResult?.success(ok)
            pendingAudioResult = null
        }
    }

    private fun startLoop(onMs: Long, offMs: Long, soundPath: String?, loopSound: Boolean) {
        try {
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            val v: Vibrator = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val vm = getSystemService(VibratorManager::class.java)
                vm.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                getSystemService(Vibrator::class.java)
            }
            vibrator = v
            if (onMs > 0) {
                val pattern = longArrayOf(0L, onMs, maxOf(50L, offMs))
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    v.vibrate(VibrationEffect.createWaveform(pattern, 0))
                } else {
                    @Suppress("DEPRECATION")
                    v.vibrate(pattern, 0)
                }
            }
        } catch (_: Exception) {}
        if (loopSound) {
            try {
                ringtone?.let { try { it.stop() } catch (_: Exception) {} }
                ringtone = null
                val uri: Uri = if (!soundPath.isNullOrEmpty() && File(soundPath).exists()) {
                    Uri.fromFile(File(soundPath))
                } else if (!soundPath.isNullOrEmpty()) {
                    Uri.parse(soundPath)
                } else {
                    RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
                        ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
                }
                val r = RingtoneManager.getRingtone(this, uri)
                if (r != null) {
                    try {
                        r.audioAttributes = AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_ALARM)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                            .build()
                    } catch (_: Exception) {}
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) r.isLooping = true
                    r.play()
                    ringtone = r
                }
            } catch (_: Exception) {}
        }
    }

    private fun stopLoop() {
        try { vibrator?.cancel() } catch (_: Exception) {}
        try { ringtone?.stop() } catch (_: Exception) {}
        ringtone = null
        try { window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) } catch (_: Exception) {}
    }

    override fun onDestroy() {
        stopLoop()
        super.onDestroy()
    }
}
