package com.huixiang.huixiang

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.media.MediaRecorder
import android.os.Build
import android.os.Handler
import android.os.Looper
import java.io.File

/**
 * 纯录音管理器（MediaRecorder 录制 m4a 原声，不走 SpeechRecognizer，不弹任何系统识别界面）。
 * start / stop / release 全在后台线程执行并加锁防重入，主线程只做计时与结果回调。
 * 采用「单一发起者回调」模式：只有发起本次 start 的 listener 会收到 tick / stopped，杜绝重复保存。
 */
object VoiceRecorder {
    private val lock = Any()
    private val mainHandler = Handler(Looper.getMainLooper())

    private enum class State { IDLE, STARTING, RECORDING, STOPPING }
    private var state = State.IDLE
    private var recorder: MediaRecorder? = null
    private var currentFile: File? = null
    private var startMs: Long = 0L
    private var maxDurSec: Int = 300

    @Volatile private var activeListener: Listener? = null

    val isActive: Boolean
        get() = synchronized(lock) { state == State.RECORDING || state == State.STARTING }

    val isRecording: Boolean
        get() = synchronized(lock) { state == State.RECORDING }

    interface Listener {
        /** 录音中回调（主线程） */
        fun onTick(sec: Int, maxSec: Int)
        /**
         * 录音结束回调（主线程）：
         * filePath 非 null 表示有可保存录音；cancelled=true 表示主动丢弃；error 非 null 表示失败原因
         */
        fun onStopped(filePath: String?, durationSec: Int, cancelled: Boolean, error: String?)
    }

    fun hasMicPermission(context: Context): Boolean {
        return if (Build.VERSION.SDK_INT >= 23)
            context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        else true
    }

    fun start(context: Context, maxDurSecInput: Int, listener: Listener): Pair<Boolean, String> {
        synchronized(lock) {
            if (state != State.IDLE) return Pair(false, "当前有一段录音正在进行，请先点「停止」")
            if (!hasMicPermission(context)) return Pair(false, "麦克风权限未开启")
            state = State.STARTING
            activeListener = listener
            maxDurSec = if (maxDurSecInput in 10..1800) maxDurSecInput else 300
            startMs = System.currentTimeMillis()
        }
        Thread {
            try {
                val dir = File(context.applicationContext.filesDir, "voice_notes")
                if (!dir.exists()) dir.mkdirs()
                val f = File(dir, "v_${System.currentTimeMillis()}.m4a")
                currentFile = f
                val mr: MediaRecorder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    MediaRecorder(context.applicationContext)
                } else {
                    @Suppress("DEPRECATION")
                    MediaRecorder()
                }
                synchronized(lock) { recorder = mr }
                mr.setAudioSource(MediaRecorder.AudioSource.MIC)
                mr.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
                mr.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
                mr.setAudioEncodingBitRate(64000)
                mr.setAudioSamplingRate(44100)
                mr.setOutputFile(f.absolutePath)
                mr.prepare()
                synchronized(lock) {
                    if (state != State.STARTING) {
                        try { mr.release() } catch (_: Exception) {}
                        recorder = null
                        f.delete()
                        state = State.IDLE
                        return@Thread
                    }
                    mr.start()
                    state = State.RECORDING
                    startMs = System.currentTimeMillis()
                }
                startTicker()
            } catch (e: Exception) {
                synchronized(lock) {
                    try { recorder?.release() } catch (_: Exception) {}
                    recorder = null
                    state = State.IDLE
                    try { currentFile?.delete() } catch (_: Exception) {}
                    currentFile = null
                }
                notifyStopped(null, 0, false, "录音启动失败：${e.message ?: "设备麦克风正被占用"}")
            }
        }.start()
        return Pair(true, "开始录音")
    }

    private fun startTicker() {
        mainHandler.post(object : Runnable {
            override fun run() {
                val snapshot: Pair<Boolean, Int> = synchronized(lock) {
                    if (state != State.RECORDING) Pair(false, 0)
                    else Pair(true, ((System.currentTimeMillis() - startMs) / 1000L).toInt())
                }
                if (!snapshot.first) return
                activeListener?.let { l -> try { l.onTick(snapshot.second, maxDurSec) } catch (_: Exception) {} }
                if (snapshot.second >= maxDurSec) {
                    // 到达最长时长自动停并保存
                    stop(true)
                    return
                }
                mainHandler.postDelayed(this, 500L)
            }
        })
    }

    /**
     * 停止录音（立即返回，不阻塞 UI）。save=true 保存并回调；save=false 丢弃并回调 cancelled=true。
     */
    fun stop(save: Boolean) {
        val r: MediaRecorder?
        val f: File?
        val dur: Int
        synchronized(lock) {
            if (state != State.RECORDING && state != State.STARTING) return
            dur = maxOf(0, ((System.currentTimeMillis() - startMs) / 1000L).toInt())
            r = recorder
            f = currentFile
            recorder = null
            currentFile = null
            state = State.STOPPING
        }
        Thread {
            var ok = false
            var err: String? = null
            try {
                if (r != null) {
                    try {
                        r.stop()
                        ok = true
                    } catch (e: Exception) {
                        err = "录音时间太短未存下（请至少录满 1 秒）"
                        ok = false
                    }
                    try { r.release() } catch (_: Exception) {}
                }
            } catch (_: Exception) {}

            synchronized(lock) { state = State.IDLE }

            val outPath: String?
            var finalErr: String? = err
            if (save && ok && f != null && f.exists() && f.length() > 128L) {
                outPath = f.absolutePath
            } else {
                outPath = null
                try { f?.delete() } catch (_: Exception) {}
                if (save && ok && finalErr == null) finalErr = "录音文件为空，未保存"
            }
            val cancelled = !save
            if (cancelled) finalErr = null
            notifyStopped(outPath, dur, cancelled, finalErr)
        }.start()
    }

    private fun notifyStopped(filePath: String?, dur: Int, cancelled: Boolean, err: String?) {
        mainHandler.post {
            val l = activeListener
            activeListener = null
            if (l != null) {
                try { l.onStopped(filePath, dur, cancelled, err) } catch (_: Exception) {}
            }
        }
    }

    /** 强制复位（自救用）：释放 recorder 并回到 IDLE */
    fun forceReset() {
        synchronized(lock) {
            try { recorder?.release() } catch (_: Exception) {}
            recorder = null
            try { currentFile?.delete() } catch (_: Exception) {}
            currentFile = null
            state = State.IDLE
        }
        activeListener = null
    }
}
