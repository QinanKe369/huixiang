package com.huixiang.huixiang

import android.Manifest
import android.app.AlertDialog
import android.app.KeyguardManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.RemoteInput
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.media.MediaPlayer
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.text.InputType
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * 闪念胶囊侧边悬浮服务（v0.9.1 重写版）
 * 核心保障：
 * 1. 把手永不被删（面板打开时留在屏幕最边缘，面板右/左留出 26dp 给把手，不重叠不遮挡）；
 * 2. 面板每次打开都重建新窗口并统一清理历史窗口（零鬼影），拦截返回键、点外关闭、detach 同步状态；
 * 3. 语音只用 MediaRecorder 纯录音，无 SpeechRecognizer、无系统透明识别层；
 * 4. 小胶囊列表纯读 prefs JSON 渲染（主线程零数据库查询），改归位弹窗 setType(TYPE_APPLICATION_OVERLAY)。
 */
class FlashOverlayService : Service() {
    companion object {
        @Volatile var running = false
            private set

        const val ACTION_START = "com.huixiang.huixiang.flash.START"
        const val ACTION_RELOAD = "com.huixiang.huixiang.flash.RELOAD"
        const val ACTION_OPEN_PANEL = "com.huixiang.huixiang.flash.OPEN_PANEL"
        const val ACTION_STOP_ALL = "com.huixiang.huixiang.flash.STOP_ALL"
        const val ACTION_INTERNAL_CHANGED = "com.huixiang.huixiang.flash.INTERNAL_CHANGED"

        private const val SERVICE_NOTIF_ID = 881001
        private const val SERVICE_CH = "hx_capsule_service_v1"
        private const val PURPLE = 0xFF5B4B8A.toInt()
        private const val PURPLE_BG = 0xFFEAE5F7.toInt()
        private const val BG_GREEN = 0xFFF3F7F0.toInt()
        private const val INK = 0xFF26332A.toInt()
        private const val INK2 = 0xFF6E7A70.toInt()
        private const val RED = 0xFFC0392B.toInt()

        fun launch(ctx: Context, action: String) {
            val i = Intent(ctx, FlashOverlayService::class.java).setAction(action)
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) ctx.startForegroundService(i)
                else ctx.startService(i)
            } catch (_: Exception) {
                try { ctx.startService(i) } catch (_: Exception) {}
            }
        }

        fun colorForKind(colorType: Int): Int = when (colorType) {
            1 -> 0xFF5B4B8A.toInt()
            2 -> 0xFFC0392B.toInt()
            3 -> 0xFFC8961E.toInt()
            4 -> 0xFF3E8E5A.toInt()
            5 -> 0xFF3B6E9E.toInt()
            else -> 0xFF6E7A70.toInt()
        }
    }

    // 自定义根布局：必须是竖向 LinearLayout（误用 FrameLayout 会导致所有子 View 叠在左上角互相遮挡、透明 ScrollView 吞掉按钮点击）；
    // 在 dispatchKeyEvent 拦截返回键，确保按键焦点再深也不会漏
    private class PanelRootView(context: Context, private val onBackPress: () -> Unit) : LinearLayout(context) {
        init { orientation = LinearLayout.VERTICAL }
        override fun dispatchKeyEvent(event: KeyEvent): Boolean {
            if (event.keyCode == KeyEvent.KEYCODE_BACK) {
                if (event.action == KeyEvent.ACTION_UP) onBackPress()
                return true
            }
            return super.dispatchKeyEvent(event)
        }
    }

    private lateinit var wm: WindowManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val prefs by lazy { getSharedPreferences("hx_overlay", Context.MODE_PRIVATE) }

    private var handleView: View? = null
    private var handleParams: WindowManager.LayoutParams? = null

    // 面板窗口登记（防鬼影核心）
    private val allPanelViews = LinkedHashSet<View>()
    private var panelRoot: PanelRootView? = null
    private var panelParams: WindowManager.LayoutParams? = null
    private var panelOpen = false

    private var inputEt: EditText? = null
    private var statusTv: TextView? = null
    private var capsuleBox: LinearLayout? = null
    private var normalInputRow: View? = null
    private var recBox: LinearLayout? = null
    private var recTimerTv: TextView? = null
    private var recStopBtn: TextView? = null
    private var modeAutoBtn: TextView? = null
    private var modeNoteBtn: TextView? = null
    private var groupRow: LinearLayout? = null
    private var groupScroll: HorizontalScrollView? = null

    // 当前状态（面板开关内的临时状态）
    private var noteMode = false
    private var selectedNoteGroupId = 0
    private var voiceStartedByMe = false
    private var closeAfterSave = false

    private var screenReceiver: BroadcastReceiver? = null
    private var changeReceiver: BroadcastReceiver? = null

    // 试听播放
    private var player: MediaPlayer? = null
    private var playingBtn: TextView? = null
    private var playingPath: String? = null

    private val watchdog = object : Runnable {
        override fun run() {
            try { selfCheck() } catch (_: Exception) {}
            mainHandler.postDelayed(this, 5000L)
        }
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density + 0.5f).toInt()

    private fun rounded(color: Int, radiusDp: Int, strokeColor: Int? = null, strokeDp: Int = 1): GradientDrawable {
        return GradientDrawable().apply {
            setColor(color)
            cornerRadius = dp(radiusDp).toFloat()
            if (strokeColor != null) setStroke(dp(strokeDp), strokeColor)
        }
    }

    private fun applyAlphaColor(baseRgb: Int, alphaRatio: Float): Int {
        val a = (255f * alphaRatio.coerceIn(0.2f, 1f)).toInt()
        return Color.argb(a, Color.red(baseRgb), Color.green(baseRgb), Color.blue(baseRgb))
    }

    private fun prefsEnabled(): Boolean = prefs.getBoolean("enabled", false)

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        running = true
        wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        noteMode = prefs.getBoolean("noteMode", false)
        selectedNoteGroupId = prefs.getInt("noteGroupId", 0)
        ensureServiceChannel()
        try { startForegroundCompat(buildServiceNotification()) } catch (_: Exception) {}
        registerReceivers()
        mainHandler.postDelayed(watchdog, 5000L)
        mainHandler.post { try { applyHandleVisibility() } catch (_: Exception) {} }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val act = intent?.action
        if (act == ACTION_STOP_ALL || !prefsEnabled()) {
            try { stopSelf() } catch (_: Exception) {}
            return START_NOT_STICKY
        }
        mainHandler.post {
            try {
                startForegroundCompat(buildServiceNotification())
                applyHandleVisibility()
                if (act == ACTION_OPEN_PANEL) openPanel()
            } catch (_: Exception) {}
        }
        return START_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        super.onTaskRemoved(rootIntent)
        if (prefsEnabled()) {
            try { launch(applicationContext, ACTION_START) } catch (_: Exception) {}
        }
    }

    override fun onDestroy() {
        running = false
        try { mainHandler.removeCallbacksAndMessages(null) } catch (_: Exception) {}
        // 若服务销毁时还有未停的录音，尽力存下不丢
        if (voiceStartedByMe && VoiceRecorder.isActive) {
            voiceStartedByMe = false
            try { VoiceRecorder.stop(true) } catch (_: Exception) {}
        }
        stopPlayback()
        try { removeHandle() } catch (_: Exception) {}
        try { doClosePanel() } catch (_: Exception) {}
        try { if (screenReceiver != null) unregisterReceiver(screenReceiver) } catch (_: Exception) {}
        try { if (changeReceiver != null) unregisterReceiver(changeReceiver) } catch (_: Exception) {}
        screenReceiver = null; changeReceiver = null
        try { stopForeground(true) } catch (_: Exception) {}
        super.onDestroy()
    }

    // ---------------- 前台服务与通知栏速记 ----------------
    private fun ensureServiceChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val ch = NotificationChannel(SERVICE_CH, "闪念侧边速记入口", NotificationManager.IMPORTANCE_LOW)
            ch.description = "让侧边胶囊把手常驻可用；下拉这条通知也能直接输入闪念"
            ch.enableVibration(false)
            ch.setSound(null, null)
            ch.setShowBadge(false)
            ch.lockscreenVisibility = Notification.VISIBILITY_SECRET
            nm.createNotificationChannel(ch)
        } catch (_: Exception) {}
    }

    @Suppress("DEPRECATION")
    private fun buildServiceNotification(): Notification {
        val openPanelIntent = Intent(this, FlashQuickReceiver::class.java).setAction(FlashQuickReceiver.ACTION_QUICK_OPEN_PANEL)
        val openFlags = PendingIntent.FLAG_UPDATE_CURRENT or
            (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
        val openPi = PendingIntent.getBroadcast(this, 881102, openPanelIntent, openFlags)

        val iconRes = resources.getIdentifier("ic_launcher", "mipmap", packageName)
            .let { if (it != 0) it else android.R.drawable.ic_dialog_info }
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) Notification.Builder(this, SERVICE_CH)
            else @Suppress("DEPRECATION") Notification.Builder(this)
        builder.setSmallIcon(iconRes)
            .setContentTitle("回响 · 闪念速记")
            .setContentText("点我唤出侧边录入面板；点「写一句」下拉直接记")
            .setContentIntent(openPi)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setVisibility(Notification.VISIBILITY_SECRET)

        if (prefs.getBoolean("quickBarEnabled", true)) {
            val ri = RemoteInput.Builder(FlashQuickReceiver.EXTRA_QUICK_TEXT)
                .setLabel("写一句闪念，发送后自动归位（写「笔记：」进笔记库）")
                .build()
            val inputIntent = Intent(this, FlashQuickReceiver::class.java).setAction(FlashQuickReceiver.ACTION_QUICK_INPUT)
            val mutFlags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0)
            val inputPi = PendingIntent.getBroadcast(this, 881101, inputIntent, mutFlags)
            val action = Notification.Action.Builder(0, "写一句", inputPi).addRemoteInput(ri).build()
            builder.addAction(action)
            builder.addAction(Notification.Action.Builder(0, "侧边面板", openPi).build())
        } else {
            builder.addAction(Notification.Action.Builder(0, "侧边面板", openPi).build())
        }

        val pub = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) Notification.Builder(this, SERVICE_CH)
            else @Suppress("DEPRECATION") Notification.Builder(this)
        builder.setPublicVersion(pub.setSmallIcon(iconRes).setContentTitle("回响速记").setContentText("解锁后可快速记录").build())
        return builder.build()
    }

    private fun startForegroundCompat(n: Notification) {
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(SERVICE_NOTIF_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        } else {
            startForeground(SERVICE_NOTIF_ID, n)
        }
    }

    // ---------------- 锁屏 / 熄屏隐私保护 ----------------
    private fun isInteractiveAndUnlocked(): Boolean {
        return try {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            val km = getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager
            pm.isInteractive && !km.isKeyguardLocked
        } catch (_: Exception) { false }
    }

    private fun canDraw(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.M || Settings.canDrawOverlays(this)

    private fun overlayType(): Int =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        else @Suppress("DEPRECATION") WindowManager.LayoutParams.TYPE_PHONE

    private fun registerReceivers() {
        try {
            screenReceiver = object : BroadcastReceiver() {
                override fun onReceive(context: Context, intent: Intent) {
                    when (intent.action) {
                        Intent.ACTION_SCREEN_OFF -> {
                            // 锁屏/熄屏立即收面板、藏把手，不弹任何确认框
                            if (voiceStartedByMe && VoiceRecorder.isActive) {
                                voiceStartedByMe = false
                                try { VoiceRecorder.stop(true) } catch (_: Exception) {}
                            }
                            doClosePanel()
                            removeHandle()
                        }
                        Intent.ACTION_SCREEN_ON, Intent.ACTION_USER_PRESENT ->
                            mainHandler.postDelayed({ try { selfCheck() } catch (_: Exception) {} }, 600)
                    }
                }
            }
            val f1 = IntentFilter()
            f1.addAction(Intent.ACTION_SCREEN_OFF); f1.addAction(Intent.ACTION_SCREEN_ON); f1.addAction(Intent.ACTION_USER_PRESENT)
            if (Build.VERSION.SDK_INT >= 33) registerReceiver(screenReceiver, f1, Context.RECEIVER_NOT_EXPORTED)
            else registerReceiver(screenReceiver, f1)
        } catch (_: Exception) {}

        try {
            changeReceiver = object : BroadcastReceiver() {
                override fun onReceive(context: Context, intent: Intent) {
                    if (isPanelShowing()) refreshCapsules()
                }
            }
            val f2 = IntentFilter(ACTION_INTERNAL_CHANGED)
            if (Build.VERSION.SDK_INT >= 33) registerReceiver(changeReceiver, f2, Context.RECEIVER_NOT_EXPORTED)
            else registerReceiver(changeReceiver, f2)
        } catch (_: Exception) {}
    }

    // ---------------- 自检（每 5 秒纠偏，绝不主动删掉把手） ----------------
    private fun selfCheck() {
        if (!prefsEnabled()) {
            try { stopSelf() } catch (_: Exception) {}
            return
        }
        if (!isInteractiveAndUnlocked()) {
            if (handleView != null) removeHandle()
            if (panelOpen || allPanelViews.isNotEmpty()) {
                if (voiceStartedByMe && VoiceRecorder.isActive) {
                    voiceStartedByMe = false
                    try { VoiceRecorder.stop(true) } catch (_: Exception) {}
                }
                doClosePanel()
            }
            return
        }
        if (!canDraw()) return
        if (prefs.getBoolean("handleEnabled", true)) {
            if (handleView == null || handleView?.isAttachedToWindow != true) showHandle()
        } else if (handleView != null) {
            removeHandle()
        }
        // 面板状态纠偏：若记录为打开但实际窗口已被系统移除，重置状态并清干净历史窗口
        if (panelOpen && (panelRoot == null || panelRoot?.isAttachedToWindow != true)) {
            doClosePanel()
        }
    }

    private fun applyHandleVisibility() {
        if (!prefsEnabled() || !isInteractiveAndUnlocked() || !canDraw()) {
            removeHandle()
            return
        }
        if (prefs.getBoolean("handleEnabled", true)) {
            if (handleView == null || handleView?.isAttachedToWindow != true) showHandle()
        } else {
            removeHandle()
        }
    }

    // ---------------- 侧边胶囊把手（可上下拖动，点一下切换面板） ----------------
    private fun showHandle() {
        if (handleView != null && handleView?.isAttachedToWindow == true) return
        removeHandle()
        val side = prefs.getInt("side", 0) // 0 右 1 左
        val alphaRatio = prefs.getFloat("alpha", 0.86f)

        val tv = TextView(this)
        tv.text = "闪\n记"
        tv.gravity = Gravity.CENTER
        tv.textSize = 11f
        tv.setTextColor(Color.WHITE)
        tv.setTypeface(null, Typeface.BOLD)
        tv.setLineSpacing(0f, 1.05f)
        tv.background = rounded(applyAlphaColor(0xFF5B4B8A.toInt(), alphaRatio), 12)
        tv.contentDescription = "闪念胶囊速记"

        val lp = WindowManager.LayoutParams(
            dp(24), dp(82), overlayType(),
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT
        )
        lp.gravity = Gravity.TOP or (if (side == 1) Gravity.LEFT else Gravity.RIGHT)
        lp.x = 0
        val screenH = resources.displayMetrics.heightPixels
        lp.y = prefs.getInt("handleY_$side", screenH / 5)

        val lastClick = longArrayOf(0L)
        tv.setOnTouchListener(object : View.OnTouchListener {
            var downRawY = 0f
            var startY = 0
            var moved = false
            var downTime = 0L
            override fun onTouch(v: View, event: MotionEvent): Boolean {
                when (event.action) {
                    MotionEvent.ACTION_DOWN -> {
                        downRawY = event.rawY
                        startY = lp.y
                        moved = false
                        downTime = System.currentTimeMillis()
                        return true
                    }
                    MotionEvent.ACTION_MOVE -> {
                        val dy = event.rawY - downRawY
                        if (Math.abs(dy) > dp(7)) moved = true
                        if (moved) {
                            val maxY = (resources.displayMetrics.heightPixels - dp(200)).coerceAtLeast(dp(80))
                            lp.y = (startY + dy.toInt()).coerceIn(dp(40), maxY)
                            try { wm.updateViewLayout(v, lp) } catch (_: Exception) {}
                        }
                        return true
                    }
                    MotionEvent.ACTION_UP -> {
                        if (moved) {
                            prefs.edit().putInt("handleY_$side", lp.y).apply()
                        } else {
                            val now = System.currentTimeMillis()
                            if (now - lastClick[0] < 450) return true // 防连点防抖
                            lastClick[0] = now
                            if (System.currentTimeMillis() - downTime < 800) {
                                if (isPanelShowing()) requestClosePanel() else openPanel()
                            }
                        }
                        return true
                    }
                }
                return false
            }
        })

        try {
            wm.addView(tv, lp)
            handleView = tv
            handleParams = lp
        } catch (_: Exception) {}
    }

    private fun removeHandle() {
        val v = handleView
        handleView = null
        handleParams = null
        if (v != null) {
            try { wm.removeViewImmediate(v) } catch (_: Exception) {
                try { wm.removeView(v) } catch (_: Exception) {}
            }
        }
    }

    // ---------------- 面板管理（每次打开全新构建 + 全量清理历史窗口） ----------------
    private fun isPanelShowing(): Boolean {
        val r = panelRoot
        return panelOpen && r != null && r.isAttachedToWindow
    }

    private fun cleanupAllPanels() {
        val copy = ArrayList(allPanelViews)
        allPanelViews.clear()
        for (v in copy) {
            try { if (v.isAttachedToWindow) wm.removeViewImmediate(v) } catch (_: Exception) {
                try { wm.removeView(v) } catch (_: Exception) {}
            }
        }
        panelRoot = null
        panelParams = null
        inputEt = null
        statusTv = null
        capsuleBox = null
        normalInputRow = null
        recBox = null
        recTimerTv = null
        recStopBtn = null
        modeAutoBtn = null
        modeNoteBtn = null
        groupRow = null
        groupScroll = null
    }

    private fun doClosePanel() {
        panelOpen = false
        try {
            panelRoot?.let { hideKeyboard(it) }
        } catch (_: Exception) {}
        cleanupAllPanels()
    }

    private fun requestClosePanel() {
        if (!panelOpen && allPanelViews.isEmpty()) return
        if (voiceStartedByMe && VoiceRecorder.isActive) {
            confirmCloseWhileRecording()
        } else {
            doClosePanel()
        }
    }

    private fun confirmCloseWhileRecording() {
        try {
            val box = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(dp(20), dp(18), dp(20), dp(10))
            }
            val tv = TextView(this).apply {
                text = "正在录音中，收起面板前要怎么处理这段录音？"
                textSize = 15f; setTextColor(INK)
                setPadding(0, 0, 0, dp(12))
            }
            box.addView(tv)
            val d = AlertDialog.Builder(this).create()
            fun optBtn(label: String, color: Int, action: () -> Unit): TextView {
                val b = TextView(this).apply {
                    text = label; textSize = 15f; gravity = Gravity.CENTER
                    setTextColor(color); typeface = Typeface.DEFAULT_BOLD
                    setPadding(0, dp(12), 0, dp(12))
                    background = rounded(PURPLE_BG, 10)
                }
                val lp = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
                lp.setMargins(0, dp(5), 0, dp(5))
                b.layoutParams = lp
                b.setOnClickListener { d.dismiss(); action() }
                return b
            }
            box.addView(optBtn("存下录音并收起", PURPLE) {
                closeAfterSave = true
                voiceStartedByMe = false
                VoiceRecorder.stop(true)
            })
            box.addView(optBtn("丢弃这段录音并收起", RED) {
                voiceStartedByMe = false
                closeAfterSave = false
                VoiceRecorder.stop(false)
                doClosePanel()
            })
            box.addView(optBtn("继续录音", INK2) { })
            d.setView(box)
            d.window?.setType(overlayType())
            d.show()
        } catch (_: Exception) {
            // 兜底：直接存录音关面板，绝不卡住
            voiceStartedByMe = false
            VoiceRecorder.stop(true)
            doClosePanel()
        }
    }

    private fun openPanel() {
        if (!isInteractiveAndUnlocked()) {
            Toast.makeText(this, "回响：解锁后即可使用闪念胶囊", Toast.LENGTH_SHORT).show()
            return
        }
        if (!canDraw()) {
            Toast.makeText(this, "请先在系统设置里开启回响的「悬浮窗 / 显示在其他应用上层」权限", Toast.LENGTH_LONG).show()
            return
        }
        // 关键：每次打开前先全量清干净所有旧面板窗口（鬼影不可能存在）
        doClosePanel()

        try {
            val side = prefs.getInt("side", 0)
            val root = PanelRootView(this) { requestClosePanel() }
            root.background = rounded(BG_GREEN, 18, 0xFFB8A9E0.toInt(), 1)
            root.elevation = dp(12).toFloat()
            root.setPadding(dp(12), dp(8), dp(12), dp(10))
            // 焦点与触摸：点面板空白处不关闭，点外部由 ACTION_OUTSIDE 关闭
            root.isFocusable = true
            root.isFocusableInTouchMode = true
            root.setOnTouchListener { _, ev ->
                if (ev.action == MotionEvent.ACTION_OUTSIDE) {
                    requestClosePanel()
                    true
                } else false
            }

            // 1. 顶栏（按住上下拖动移位）
            val topBar = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(2), dp(4), 0, dp(8))
            }
            val gripTv = TextView(this).apply {
                text = "⠿ 闪念胶囊"
                textSize = 15f; typeface = Typeface.DEFAULT_BOLD; setTextColor(PURPLE)
            }
            topBar.addView(gripTv)
            val tipTv = TextView(this).apply {
                text = "（按住此栏可上下移）"
                textSize = 10f; setTextColor(INK2)
                setPadding(dp(6), 0, 0, 0)
            }
            topBar.addView(tipTv, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

            val closeBtn = TextView(this).apply {
                text = "收起"
                textSize = 12f; setTextColor(PURPLE)
                gravity = Gravity.CENTER
                setPadding(dp(10), dp(5), dp(10), dp(5))
                background = rounded(PURPLE_BG, 12)
            }
            closeBtn.setOnClickListener { requestClosePanel() }
            topBar.addView(closeBtn)

            // 顶栏拖动逻辑：改 panelParams.y
            topBar.setOnTouchListener(object : View.OnTouchListener {
                var downY = 0f
                var startParamY = 0
                var dragged = false
                override fun onTouch(v: View, ev: MotionEvent): Boolean {
                    val lp = panelParams ?: return false
                    when (ev.action) {
                        MotionEvent.ACTION_DOWN -> {
                            downY = ev.rawY; startParamY = lp.y; dragged = false; return true
                        }
                        MotionEvent.ACTION_MOVE -> {
                            val dy = ev.rawY - downY
                            if (Math.abs(dy) > dp(5)) dragged = true
                            if (dragged) {
                                val maxY = (resources.displayMetrics.heightPixels - dp(180)).coerceAtLeast(dp(80))
                                lp.y = (startParamY + dy.toInt()).coerceIn(dp(10), maxY)
                                try { root.layoutParams = lp; wm.updateViewLayout(root, lp) } catch (_: Exception) {}
                            }
                            return true
                        }
                        MotionEvent.ACTION_UP -> {
                            if (dragged) prefs.edit().putInt("panelY", lp.y).apply()
                            return true
                        }
                    }
                    return false
                }
            })
            root.addView(topBar, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

            // 2. 去向切换（输入框上方：自动归位 / 进笔记库）
            val modeRow = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(0, 0, 0, dp(6))
            }
            modeAutoBtn = makeModeChip("自动归位", !noteMode) {
                noteMode = false
                prefs.edit().putBoolean("noteMode", false).apply()
                refreshModeUi()
            }
            modeNoteBtn = makeModeChip("进笔记库", noteMode) {
                noteMode = true
                prefs.edit().putBoolean("noteMode", true).apply()
                refreshModeUi()
            }
            modeRow.addView(modeAutoBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { setMargins(0, 0, dp(6), 0) })
            modeRow.addView(modeNoteBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            val kbTip = TextView(this).apply {
                text = "打字点键盘话筒出字"
                textSize = 9f; setTextColor(INK2)
            }
            modeRow.addView(kbTip, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { gravity = Gravity.CENTER_VERTICAL })
            // 右侧小提示不被挤占
            kbTip.gravity = Gravity.END
            root.addView(modeRow, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

            // 笔记分组选择行（仅 noteMode 显示）
            groupScroll = HorizontalScrollView(this).apply { isHorizontalScrollBarEnabled = false }
            groupRow = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                setPadding(0, 0, 0, dp(6))
            }
            groupScroll?.addView(groupRow)
            root.addView(groupScroll, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

            // 3. 输入区（FrameLayout 叠放正常输入行与录音进行中状态条）
            val inputStack = FrameLayout(this)
            val rowIn = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
            }
            val et = EditText(this).apply {
                hint = "想到什么写一句…"
                textSize = 14f
                setTextColor(INK); setHintTextColor(0xFF9AA39B.toInt())
                minLines = 1; maxLines = 1
                inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
                imeOptions = EditorInfo.IME_ACTION_SEND
                background = rounded(Color.WHITE, 10, 0xFFD8D2EC.toInt())
                setPadding(dp(10), dp(9), dp(10), dp(9))
            }
            et.setOnEditorActionListener { _, actionId, _ ->
                if (actionId == EditorInfo.IME_ACTION_SEND || actionId == EditorInfo.IME_ACTION_DONE) {
                    saveCurrentText()
                    true
                } else false
            }
            rowIn.addView(et, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { setMargins(0, 0, dp(6), 0) })

            val voiceBtn = TextView(this).apply {
                text = "● 录音"
                textSize = 12f; typeface = Typeface.DEFAULT_BOLD; gravity = Gravity.CENTER
                setTextColor(RED)
                setPadding(dp(8), 0, dp(8), 0)
                background = rounded(0xFFFBEAE6.toInt(), 10)
            }
            val vlp = LinearLayout.LayoutParams(dp(68), dp(44))
            vlp.setMargins(0, 0, dp(6), 0)
            voiceBtn.layoutParams = vlp
            voiceBtn.setOnClickListener { onRecordButtonClicked() }
            rowIn.addView(voiceBtn)

            val saveBtn = TextView(this).apply {
                text = "存"
                textSize = 14f; typeface = Typeface.DEFAULT_BOLD; gravity = Gravity.CENTER
                setTextColor(Color.WHITE)
                background = rounded(PURPLE, 10)
            }
            val slp = LinearLayout.LayoutParams(dp(46), dp(44))
            saveBtn.layoutParams = slp
            saveBtn.setOnClickListener { saveCurrentText() }
            rowIn.addView(saveBtn)

            normalInputRow = rowIn
            inputStack.addView(rowIn, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

            // 录音状态条（默认隐藏，录音时盖住输入行）
            val rBox = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                background = rounded(0xFFFFF3F0.toInt(), 10, 0xFFE74C3C.toInt())
                setPadding(dp(10), dp(5), dp(6), dp(5))
                visibility = View.GONE
            }
            recTimerTv = TextView(this).apply {
                text = "● 录音中 0:00"
                textSize = 14f; typeface = Typeface.DEFAULT_BOLD; setTextColor(RED)
            }
            rBox.addView(recTimerTv, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            recStopBtn = TextView(this).apply {
                text = "■ 停止"
                textSize = 16f; typeface = Typeface.DEFAULT_BOLD; gravity = Gravity.CENTER
                setTextColor(Color.WHITE)
                background = rounded(0xFFD93025.toInt(), 12)
            }
            recStopBtn?.setOnClickListener { stopVoiceByUser() }
            rBox.addView(recStopBtn, LinearLayout.LayoutParams(dp(116), dp(50)))
            recBox = rBox
            inputStack.addView(rBox, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

            root.addView(inputStack, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

            // 4. 状态提示行
            statusTv = TextView(this).apply {
                text = "打字或点「录音」，写「笔记：」开头也会直接进笔记库"
                textSize = 11f; setTextColor(INK2)
                setPadding(0, dp(6), 0, dp(4))
            }
            root.addView(statusTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

            // 5. 最近小胶囊列表（ScrollView 限高 240dp，内部 ScrollView 可上下滑）
            val capHeader = TextView(this).apply {
                text = "最近闪念胶囊（可试听 / 改归位 / 撤销）"
                textSize = 11f; typeface = Typeface.DEFAULT_BOLD; setTextColor(INK2)
                setPadding(0, dp(2), 0, dp(4))
            }
            root.addView(capHeader)
            val sv = ScrollView(this).apply { isVerticalScrollBarEnabled = true }
            capsuleBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
            sv.addView(capsuleBox, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            root.addView(sv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(168)))

            // 窗口参数：右/左侧靠边，但留出 26dp 让把手始终露在外面！
            val width = minOf(dp(316), resources.displayMetrics.widthPixels - dp(34))
            val lp = WindowManager.LayoutParams(
                width, ViewGroup.LayoutParams.WRAP_CONTENT, overlayType(),
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                    WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH or
                    WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                PixelFormat.TRANSLUCENT
            )
            lp.gravity = Gravity.TOP or (if (side == 1) Gravity.LEFT else Gravity.RIGHT)
            lp.x = dp(26) // 把手宽 24dp，面板离屏幕边缘 26dp，互不遮挡
            lp.y = prefs.getInt("panelY", dp(80)).coerceIn(dp(10), (resources.displayMetrics.heightPixels - dp(200)).coerceAtLeast(dp(80)))
            lp.softInputMode = WindowManager.LayoutParams.SOFT_INPUT_ADJUST_PAN

            root.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
                override fun onViewAttachedToWindow(v: View) {}
                override fun onViewDetachedFromWindow(v: View) {
                    allPanelViews.remove(v)
                    if (panelRoot === v) {
                        panelOpen = false
                        panelRoot = null
                        panelParams = null
                    }
                }
            })

            wm.addView(root, lp)
            allPanelViews.add(root)
            panelRoot = root
            panelParams = lp
            panelOpen = true
            inputEt = et

            refreshModeUi()
            refreshGroupChips()
            refreshCapsules()
            if (VoiceRecorder.isActive && voiceStartedByMe) {
                updateRecordingUi(true)
            }

            // 自动聚焦弹键盘（若正在录音则不弹键盘抢焦点）
            if (!VoiceRecorder.isActive) {
                et.requestFocus()
                mainHandler.postDelayed({
                    try {
                        val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
                        imm.showSoftInput(et, InputMethodManager.SHOW_IMPLICIT)
                    } catch (_: Exception) {}
                }, 220)
            }
        } catch (e: Exception) {
            doClosePanel()
            Toast.makeText(this, "打开面板失败：${e.message}", Toast.LENGTH_SHORT).show()
        }
    }

    private fun makeModeChip(label: String, selected: Boolean, onClick: () -> Unit): TextView {
        val tv = TextView(this)
        tv.text = label
        tv.textSize = 12f
        tv.typeface = Typeface.DEFAULT_BOLD
        tv.gravity = Gravity.CENTER
        tv.setPadding(dp(11), dp(5), dp(11), dp(5))
        styleModeChip(tv, selected)
        tv.setOnClickListener { onClick() }
        return tv
    }

    private fun styleModeChip(tv: TextView, selected: Boolean) {
        if (selected) {
            tv.setTextColor(Color.WHITE)
            tv.background = rounded(PURPLE, 13)
        } else {
            tv.setTextColor(PURPLE)
            tv.background = rounded(PURPLE_BG, 13)
        }
    }

    private fun refreshModeUi() {
        modeAutoBtn?.let { styleModeChip(it, !noteMode) }
        modeNoteBtn?.let { styleModeChip(it, noteMode) }
        groupScroll?.visibility = if (noteMode) View.VISIBLE else View.GONE
        if (noteMode && (groupRow?.childCount ?: 0) == 0) refreshGroupChips()
        statusTv?.text = if (noteMode) "当前：直接存进笔记库（不建任务、不排闹钟）" else "当前：自动归位（子任务 / 分类 / 未分类，带时间建提醒）"
    }

    private fun refreshGroupChips() {
        val row = groupRow ?: return
        Thread {
            val groups = try { FlashStore.groupList(this) } catch (_: Exception) { emptyList() }
            mainHandler.post {
                val r = groupRow ?: return@post
                r.removeAllViews()
                val items = ArrayList<Pair<Int, String>>()
                // 固定第一项「闪念笔记」（若真实分组里还没有它，id 传 0 时存储层会自动建这个组）
                val realDefault = groups.firstOrNull { it.name == FlashStore.DEFAULT_NOTE_GROUP }
                if (realDefault != null) items.add(Pair(realDefault.id, realDefault.name))
                else items.add(Pair(0, FlashStore.DEFAULT_NOTE_GROUP))
                for (g in groups) {
                    if (g.name != FlashStore.DEFAULT_NOTE_GROUP) items.add(Pair(g.id, g.name))
                }
                // 选中项默认落到第一项
                if (items.none { it.first == selectedNoteGroupId } && items.isNotEmpty()) {
                    selectedNoteGroupId = items[0].first
                }
                for ((gid, gname) in items) {
                    val chip = TextView(this).apply {
                        text = "📝 $gname"
                        textSize = 11f
                        val sel = (gid == selectedNoteGroupId) || (selectedNoteGroupId == 0 && gid == items[0].first)
                        if (sel) { setTextColor(Color.WHITE); background = rounded(0xFF3B6E9E.toInt(), 11) }
                        else { setTextColor(0xFF3B6E9E.toInt()); background = rounded(0xFFE5EFF8.toInt(), 11) }
                        setPadding(dp(10), dp(4), dp(10), dp(4))
                    }
                    val lp = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT)
                    lp.setMargins(0, 0, dp(6), 0)
                    chip.layoutParams = lp
                    chip.setOnClickListener {
                        selectedNoteGroupId = gid
                        prefs.edit().putInt("noteGroupId", gid).apply()
                        refreshGroupChips()
                    }
                    r.addView(chip)
                }
            }
        }.start()
    }

    private fun saveCurrentText() {
        val txt = inputEt?.text?.toString()?.trim() ?: ""
        if (txt.isEmpty()) {
            statusTv?.text = "先写点什么，或直接点「● 录音」录一段声音"
            return
        }
        statusTv?.text = "正在保存…"
        val nm = noteMode
        val gid = selectedNoteGroupId
        Thread {
            val out = try {
                FlashStore.place(this, txt, forceNote = nm, noteGroupId = gid)
            } catch (e: Exception) {
                FlashStore.PlaceOutcome(false, "保存异常：${e.message ?: "未知错误"}", "", 0)
            }
            mainHandler.post {
                statusTv?.text = (if (out.ok) "✓ " else "⚠ ") + out.desc
                statusTv?.setTextColor(if (out.ok) 0xFF2E7D32.toInt() else RED)
                if (out.ok) {
                    try { inputEt?.setText("") } catch (_: Exception) {}
                    refreshCapsules()
                    Toast.makeText(this, out.desc, Toast.LENGTH_SHORT).show()
                    if (prefs.getBoolean("autoClose", false)) doClosePanel()
                } else {
                    Toast.makeText(this, out.desc, Toast.LENGTH_LONG).show()
                }
            }
        }.start()
    }

    // ---------------- 纯录音（MediaRecorder） ----------------
    private fun fmtSec(sec: Int): String = String.format(Locale.CHINA, "%d:%02d", sec / 60, sec % 60)

    private val voiceListener = object : VoiceRecorder.Listener {
        override fun onTick(sec: Int, maxSec: Int) {
            mainHandler.post {
                try { recTimerTv?.text = "● 录音中 ${fmtSec(sec)} / ${fmtSec(maxSec)}" } catch (_: Exception) {}
            }
        }
        override fun onStopped(filePath: String?, durationSec: Int, cancelled: Boolean, error: String?) {
            voiceStartedByMe = false
            mainHandler.post {
                updateRecordingUi(false)
                when {
                    cancelled -> {
                        statusTv?.setTextColor(INK2)
                        statusTv?.text = "已丢弃这段录音"
                    }
                    error != null || filePath.isNullOrEmpty() -> {
                        statusTv?.setTextColor(RED)
                        statusTv?.text = error ?: "录音未保存"
                    }
                    else -> {
                        val bodyText = inputEt?.text?.toString()?.trim() ?: ""
                        val nm = noteMode
                        val gid = selectedNoteGroupId
                        val shouldClose = closeAfterSave || prefs.getBoolean("autoClose", false)
                        closeAfterSave = false
                        statusTv?.setTextColor(INK2)
                        statusTv?.text = "语音已录好，正在存入…"
                        Thread {
                            val out = try {
                                FlashStore.place(
                                    applicationContext,
                                    bodyText,
                                    forceNote = nm,
                                    noteGroupId = gid,
                                    audioPath = filePath,
                                    durationSec = maxOf(1, durationSec)
                                )
                            } catch (e: Exception) {
                                FlashStore.PlaceOutcome(false, "语音入库异常：${e.message ?: "未知错误"}", "", 0)
                            }
                            mainHandler.post {
                                statusTv?.setTextColor(if (out.ok) 0xFF2E7D32.toInt() else RED)
                                statusTv?.text = (if (out.ok) "✓ " else "⚠ ") + out.desc + "（可点下方「▶ 试听」）"
                                if (out.ok) {
                                    try { inputEt?.setText("") } catch (_: Exception) {}
                                    refreshCapsules()
                                    if (shouldClose) doClosePanel()
                                }
                            }
                        }.start()
                    }
                }
            }
        }
    }

    private fun onRecordButtonClicked() {
        if (VoiceRecorder.isActive) {
            if (voiceStartedByMe) stopVoiceByUser()
            else Toast.makeText(this, "另一处正在录音，请先在那边点停止", Toast.LENGTH_SHORT).show()
            return
        }
        if (checkSelfPermissionOrCompat() != PackageManager.PERMISSION_GRANTED) {
            showMicPermissionDialog()
            return
        }
        val maxMin = prefs.getInt("maxRecMin", 5)
        voiceStartedByMe = true
        val res = VoiceRecorder.start(this, maxMin * 60, voiceListener)
        if (!res.first) {
            voiceStartedByMe = false
            Toast.makeText(this, res.second, Toast.LENGTH_SHORT).show()
            updateRecordingUi(false)
        } else {
            updateRecordingUi(true)
        }
    }

    private fun stopVoiceByUser() {
        statusTv?.setTextColor(INK2)
        statusTv?.text = "正在收尾保存…"
        VoiceRecorder.stop(true)
        // 立刻让停止按钮防连点，等回调恢复
        recStopBtn?.isEnabled = false
        recStopBtn?.text = "处理中…"
        mainHandler.postDelayed({ recStopBtn?.isEnabled = true }, 1200)
    }

    private fun checkSelfPermissionOrCompat(): Int {
        return if (Build.VERSION.SDK_INT >= 23) checkSelfPermission(Manifest.permission.RECORD_AUDIO)
        else PackageManager.PERMISSION_GRANTED
    }

    private fun updateRecordingUi(recording: Boolean) {
        if (recBox == null || normalInputRow == null) return
        try {
            recBox?.visibility = if (recording) View.VISIBLE else View.GONE
            normalInputRow?.visibility = if (recording) View.GONE else View.VISIBLE
            recStopBtn?.isEnabled = true
            recStopBtn?.text = "■ 停止"
            if (recording) {
                recTimerTv?.text = "● 录音准备中…"
            } else {
                recStopBtn?.isEnabled = true
            }
        } catch (_: Exception) {}
    }

    private fun showMicPermissionDialog() {
        try {
            val d = AlertDialog.Builder(this)
                .setTitle("需要麦克风权限才能录音")
                .setMessage("点「立即授权」直接弹系统授权框，允许后回来再点一次「● 录音」即可。想说话变文字也可以点输入框后用键盘话筒。")
                .setPositiveButton("立即授权") { _, _ ->
                    try {
                        val i = Intent(this, OverlayMicPermissionActivity::class.java)
                        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(i)
                    } catch (_: Exception) {
                        try {
                            startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        } catch (_: Exception) {}
                    }
                }
                .setNegativeButton("取消", null)
                .setNeutralButton("去设置页") { _, _ ->
                    try {
                        val i = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
                        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(i)
                    } catch (_: Exception) {}
                }
                .create()
            d.window?.setType(overlayType())
            d.show()
        } catch (_: Exception) {}
    }

    // ---------------- 最近小胶囊列表（纯读 prefs，不查数据库） ----------------
    private fun refreshCapsules() {
        val box = capsuleBox ?: return
        val arr = try { FlashStore.capsulesArray(this) } catch (_: Exception) { null } ?: return
        box.removeAllViews()
        if (arr.length() == 0) {
            box.addView(TextView(this).apply {
                text = "还没有闪念记录，写一句或录一段试试"
                textSize = 11f; setTextColor(INK2)
                setPadding(0, dp(8), 0, dp(8))
            })
            return
        }
        for (i in 0 until arr.length()) {
            val o = arr.optJSONObject(i) ?: continue
            val token = o.optLong("token")
            val tag = o.optString("tag", "")
            val colorType = o.optInt("color", 3)
            val textStr = o.optString("text", "")
            val audio = o.optString("audio", "")
            val dur = o.optInt("dur", 0)
            val moved = o.optBoolean("moved", false)

            val card = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                background = rounded(Color.WHITE, 10)
                setPadding(dp(9), dp(7), dp(8), dp(5))
            }
            val topRow = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
            }
            val tagTv = TextView(this).apply {
                text = tag
                textSize = 10f; typeface = Typeface.DEFAULT_BOLD
                val c = colorForKind(colorType)
                setTextColor(c)
                background = rounded(applyAlphaColor(c, 0.13f), 8)
                setPadding(dp(6), dp(2), dp(6), dp(2))
            }
            topRow.addView(tagTv)
            val ts = o.optLong("ts", 0L)
            val timeTv = TextView(this).apply {
                text = if (ts > 0) SimpleDateFormat("HH:mm", Locale.CHINA).format(Date(ts)) else ""
                textSize = 10f; setTextColor(INK2)
            }
            topRow.addView(View(this), LinearLayout.LayoutParams(0, 1, 1f))
            topRow.addView(timeTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            card.addView(topRow)

            val bodyTv = TextView(this).apply {
                text = textStr
                textSize = 13f; setTextColor(INK)
                maxLines = 2; ellipsize = android.text.TextUtils.TruncateAt.END
                setPadding(0, dp(4), 0, dp(2))
            }
            card.addView(bodyTv)

            val btnRow = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.END or Gravity.CENTER_VERTICAL
            }
            if (audio.isNotEmpty()) {
                val playBtn = TextView(this).apply {
                    text = if (playingPath == audio) "■ 停止" else "▶ 试听${if (dur > 0) "(${dur}s)" else ""}"
                    textSize = 11f; typeface = Typeface.DEFAULT_BOLD; setTextColor(0xFF2F6F8F.toInt())
                    setPadding(dp(6), dp(4), dp(8), dp(4))
                }
                if (playingPath == audio) playingBtn = playBtn
                playBtn.setOnClickListener { togglePlay(audio, playBtn) }
                btnRow.addView(playBtn)
            }
            val moveBtn = TextView(this).apply {
                text = "改归位"
                textSize = 11f; setTextColor(PURPLE)
                setPadding(dp(8), dp(4), dp(8), dp(4))
            }
            moveBtn.setOnClickListener { showMoveDialog(token, textStr) }
            btnRow.addView(moveBtn)

            val undoBtn = TextView(this).apply {
                text = if (moved) "撤回改动" else "撤销"
                textSize = 11f; setTextColor(if (moved) 0xFFB26A00.toInt() else INK2)
                setPadding(dp(8), dp(4), dp(2), dp(4))
            }
            undoBtn.setOnClickListener {
                Thread {
                    val msg = FlashStore.undoCapsule(applicationContext, token)
                    mainHandler.post {
                        statusTv?.text = msg
                        statusTv?.setTextColor(INK)
                        refreshCapsules()
                    }
                }.start()
            }
            btnRow.addView(undoBtn)
            card.addView(btnRow)

            val clp = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
            clp.setMargins(0, 0, 0, dp(6))
            card.layoutParams = clp
            box.addView(card)
        }
    }

    private fun togglePlay(path: String, btn: TextView) {
        try {
            if (playingPath == path && player != null) {
                stopPlayback()
                return
            }
            stopPlayback()
            val mp = MediaPlayer()
            player = mp
            mp.setDataSource(path)
            mp.prepare()
            mp.setOnCompletionListener { stopPlayback() }
            mp.start()
            playingPath = path
            playingBtn = btn
            btn.text = "■ 停止"
            refreshCapsules()
        } catch (e: Exception) {
            stopPlayback()
            Toast.makeText(this, "播放失败：${e.message}", Toast.LENGTH_SHORT).show()
        }
    }

    private fun stopPlayback() {
        try { player?.stop() } catch (_: Exception) {}
        try { player?.release() } catch (_: Exception) {}
        player = null
        playingPath = null
        playingBtn?.let { try { it.text = "▶ 试听" } catch (_: Exception) {} }
        playingBtn = null
    }

    private fun showMoveDialog(token: Long, preview: String) {
        Thread {
            val cats = try { FlashStore.catList(this) } catch (_: Exception) { emptyList<Pair<Int, String>>() }
            val groups = try { FlashStore.groupList(this) } catch (_: Exception) { emptyList<FlashStore.NoteGroupItem>() }
            mainHandler.post {
                if (!isInteractiveAndUnlocked()) return@post
                try {
                    val container = LinearLayout(this).apply {
                        orientation = LinearLayout.VERTICAL
                        setPadding(dp(18), dp(14), dp(18), dp(12))
                    }
                    val titleTv = TextView(this).apply {
                        text = "改归位到…"
                        textSize = 16f; typeface = Typeface.DEFAULT_BOLD; setTextColor(INK)
                    }
                    container.addView(titleTv)
                    val subTv = TextView(this).apply {
                        text = preview
                        textSize = 11f; setTextColor(INK2); maxLines = 2
                        setPadding(0, dp(3), 0, dp(6))
                    }
                    container.addView(subTv)

                    val d = AlertDialog.Builder(this).create()

                    fun addSectionHeader(t: String) {
                        container.addView(TextView(this@FlashOverlayService).apply {
                            text = t; textSize = 12f; typeface = Typeface.DEFAULT_BOLD; setTextColor(PURPLE)
                            setPadding(0, dp(8), 0, dp(4))
                        })
                    }
                    fun addOption(label: String, isCancel: Boolean = false, onPick: () -> String) {
                        val b = TextView(this@FlashOverlayService).apply {
                            text = label; textSize = 14f
                            setTextColor(if (isCancel) INK2 else INK)
                            setPadding(dp(10), dp(9), dp(10), dp(9))
                            background = rounded(0xFFFFFFFF.toInt(), 8)
                        }
                        val lp = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
                        lp.setMargins(0, dp(3), 0, dp(3))
                        b.layoutParams = lp
                        b.setOnClickListener {
                            d.dismiss()
                            if (isCancel) return@setOnClickListener
                            Thread {
                                val msg = onPick()
                                mainHandler.post {
                                    statusTv?.text = msg
                                    statusTv?.setTextColor(PURPLE)
                                    refreshCapsules()
                                }
                            }.start()
                        }
                        container.addView(b)
                    }

                    addSectionHeader("任务分类")
                    addOption("• 未分类(0)") { FlashStore.moveCapsule(this, token, "cat", 0) }
                    for (c in cats) {
                        addOption("• ${c.second}") { FlashStore.moveCapsule(this, token, "cat", c.first) }
                    }
                    addSectionHeader("笔记库分组")
                    addOption("📝 笔记库 · ${FlashStore.DEFAULT_NOTE_GROUP}") { FlashStore.moveCapsule(this, token, "note", 0) }
                    for (g in groups) {
                        if (g.name != FlashStore.DEFAULT_NOTE_GROUP) {
                            addOption("📝 笔记库 · ${g.name}") { FlashStore.moveCapsule(this, token, "note", g.id) }
                        }
                    }
                    addOption("取消（不改）", true) { "" }

                    val sv = ScrollView(this)
                    sv.addView(container)
                    d.setView(sv)
                    d.window?.setType(overlayType())
                    d.show()
                } catch (_: Exception) {}
            }
        }.start()
    }

    private fun hideKeyboard(v: View) {
        try {
            val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
            imm.hideSoftInputFromWindow(v.windowToken, 0)
        } catch (_: Exception) {}
    }
}
