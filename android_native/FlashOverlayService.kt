package com.huixiang.huixiang

import android.Manifest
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
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.text.InputType
import android.text.TextUtils
import android.view.Gravity
import android.view.HapticFeedbackConstants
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

        fun launch(ctx: Context, action: String) {
            val i = Intent(ctx, FlashOverlayService::class.java).setAction(action)
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) ctx.startForegroundService(i)
                else ctx.startService(i)
            } catch (_: Exception) {
                try { ctx.startService(i) } catch (_: Exception) {}
            }
        }
    }

    private lateinit var wm: WindowManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val prefs by lazy { getSharedPreferences("hx_overlay", Context.MODE_PRIVATE) }

    private var handleView: View? = null
    private var handleParams: WindowManager.LayoutParams? = null

    private var panelRoot: LinearLayout? = null
    private var panelParams: WindowManager.LayoutParams? = null
    private var panelOpen = false
    private var inputEt: EditText? = null
    private var statusTv: TextView? = null
    private var micBtn: TextView? = null
    private var capsuleBox: LinearLayout? = null

    private var speech: SpeechRecognizer? = null
    private var listening = false

    private var screenReceiver: BroadcastReceiver? = null
    private var changeReceiver: BroadcastReceiver? = null

    private val watchdog = object : Runnable {
        override fun run() {
            try { applyHandleVisibility() } catch (_: Exception) {}
            mainHandler.postDelayed(this, 12000L)
        }
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density + 0.5f).toInt()

    private fun rounded(color: Int, radiusDp: Int, strokeColor: Int? = null): GradientDrawable {
        return GradientDrawable().apply {
            setColor(color)
            cornerRadius = dp(radiusDp).toFloat()
            if (strokeColor != null) setStroke(dp(1), strokeColor)
        }
    }

    private fun prefsEnabled(): Boolean = prefs.getBoolean("enabled", false)

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        running = true
        wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        ensureServiceChannel()
        try { startForegroundCompat(buildServiceNotification()) } catch (_: Exception) {}
        registerReceivers()
        mainHandler.postDelayed(watchdog, 12000L)
        applyHandleVisibility()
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
        // 划掉卡片时若仍开启则尽力拉起（华为深度清理仍需启动管理放行，设置页有引导）
        if (prefsEnabled()) {
            try { launch(applicationContext, ACTION_START) } catch (_: Exception) {}
        }
    }

    override fun onDestroy() {
        running = false
        try { mainHandler.removeCallbacksAndMessages(null) } catch (_: Exception) {}
        removeHandle()
        closePanel()
        try { speech?.destroy() } catch (_: Exception) {}
        speech = null
        try { if (screenReceiver != null) unregisterReceiver(screenReceiver) } catch (_: Exception) {}
        try { if (changeReceiver != null) unregisterReceiver(changeReceiver) } catch (_: Exception) {}
        screenReceiver = null; changeReceiver = null
        try { stopForeground(true) } catch (_: Exception) {}
        super.onDestroy()
    }

    // ---------------- 前台服务与通知栏速记入口 ----------------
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

        // 通知栏直接录入（RemoteInput 在 Android 12+ 必须 FLAG_MUTABLE，否则读不到文字）
        if (prefs.getBoolean("quickBarEnabled", true)) {
            val ri = RemoteInput.Builder(FlashQuickReceiver.EXTRA_QUICK_TEXT)
                .setLabel("写一句闪念，发送后自动归位")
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

    private fun registerReceivers() {
        try {
            screenReceiver = object : BroadcastReceiver() {
                override fun onReceive(context: Context, intent: Intent) {
                    when (intent.action) {
                        Intent.ACTION_SCREEN_OFF -> {
                            closePanel()
                            removeHandle()
                        }
                        Intent.ACTION_SCREEN_ON, Intent.ACTION_USER_PRESENT ->
                            mainHandler.postDelayed({ applyHandleVisibility() }, 500)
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
                    if (panelOpen) refreshCapsules()
                }
            }
            val f2 = IntentFilter(ACTION_INTERNAL_CHANGED)
            if (Build.VERSION.SDK_INT >= 33) registerReceiver(changeReceiver, f2, Context.RECEIVER_NOT_EXPORTED)
            else registerReceiver(changeReceiver, f2)
        } catch (_: Exception) {}
    }

    private fun overlayType(): Int =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY
        else @Suppress("DEPRECATION") WindowManager.LayoutParams.TYPE_PHONE

    // ---------------- 侧边胶囊把手 ----------------
    private fun applyHandleVisibility() {
        if (!prefsEnabled() || !canDraw() || !isInteractiveAndUnlocked()) {
            if (panelOpen) closePanel()
            removeHandle()
            return
        }
        val wantHandle = prefs.getBoolean("handleEnabled", true)
        if (!wantHandle || panelOpen) {
            removeHandle()
            return
        }
        if (handleView == null) addHandle() else updateHandlePosition()
    }

    private fun addHandle() {
        try {
            val side = prefs.getInt("side", 0) // 0 右侧, 1 左侧
            val dm = resources.displayMetrics
            val sw = dm.widthPixels; val sh = dm.heightPixels
            val w = dp(25); val h = dp(86)
            val ratio = prefs.getFloat("yRatio", 0.30f)
            val y = (sh * ratio).toInt().coerceIn(dp(70), (sh - dp(210)).coerceAtLeast(dp(70)))

            val p = WindowManager.LayoutParams(w, h, overlayType(),
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                    WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                    WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                PixelFormat.TRANSLUCENT)
            p.gravity = Gravity.TOP or Gravity.LEFT
            p.x = if (side == 1) 0 else (sw - w)
            p.y = y
            p.alpha = prefs.getFloat("alpha", 0.86f)

            val container = LinearLayout(this)
            container.orientation = LinearLayout.VERTICAL
            container.gravity = Gravity.CENTER
            container.background = rounded(0xFF5B4B8A.toInt(), 14, 0x55FFFFFF)

            val t1 = TextView(this)
            t1.text = "闪"; t1.textSize = 13f; t1.setTextColor(Color.WHITE); t1.typeface = Typeface.DEFAULT_BOLD; t1.gravity = Gravity.CENTER
            val t2 = TextView(this)
            t2.text = "记"; t2.textSize = 11f; t2.setTextColor(0xFFE4DEF5.toInt()); t2.gravity = Gravity.CENTER
            container.addView(t1)
            container.addView(t2)

            val touchSlop = dp(8)
            var downRawY = 0f; var startY = 0; var moved = false
            container.setOnTouchListener { v, ev ->
                when (ev.action) {
                    MotionEvent.ACTION_DOWN -> {
                        downRawY = ev.rawY; startY = p.y; moved = false
                        v.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                        return@setOnTouchListener true
                    }
                    MotionEvent.ACTION_MOVE -> {
                        val dy = ev.rawY - downRawY
                        if (kotlin.math.abs(dy) > touchSlop) moved = true
                        if (moved) {
                            p.y = (startY + dy.toInt()).coerceIn(dp(65), (sh - dp(200)).coerceAtLeast(dp(65)))
                            try { wm.updateViewLayout(container, p) } catch (_: Exception) {}
                        }
                        return@setOnTouchListener true
                    }
                    MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                        if (!moved && ev.action == MotionEvent.ACTION_UP) {
                            openPanel()
                        } else {
                            val newRatio = (p.y.toFloat() / sh.toFloat()).coerceIn(0.06f, 0.82f)
                            prefs.edit().putFloat("yRatio", newRatio).apply()
                        }
                        return@setOnTouchListener true
                    }
                }
                false
            }

            wm.addView(container, p)
            handleView = container
            handleParams = p
        } catch (_: Exception) {
            handleView = null; handleParams = null
        }
    }

    private fun updateHandlePosition() {
        val v = handleView ?: return
        val p = handleParams ?: return
        try {
            val dm = resources.displayMetrics
            val w = p.width
            p.x = if (prefs.getInt("side", 0) == 1) 0 else (dm.widthPixels - w)
            p.alpha = prefs.getFloat("alpha", 0.86f)
            wm.updateViewLayout(v, p)
        } catch (_: Exception) {}
    }

    private fun removeHandle() {
        val v = handleView
        handleView = null; handleParams = null
        if (v != null) {
            try { wm.removeView(v) } catch (_: Exception) {}
        }
    }

    // ---------------- 拉出式速记面板 ----------------
    private fun openPanel() {
        if (!canDraw()) {
            toast("请先给回响开启「悬浮窗」权限")
            return
        }
        if (!isInteractiveAndUnlocked()) {
            toast("请先解锁手机再记闪念")
            return
        }
        if (panelOpen && panelRoot != null) {
            refreshCapsules()
            return
        }
        removeHandle()

        try {
            val dm = resources.displayMetrics
            val sw = dm.widthPixels; val sh = dm.heightPixels
            val side = prefs.getInt("side", 0)
            val panelW = minOf(dp(318), sw - dp(16))
            val panelH = minOf(dp(430), (sh * 0.64).toInt())

            val p = WindowManager.LayoutParams(panelW, panelH, overlayType(),
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                    WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH or
                    WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                PixelFormat.TRANSLUCENT)
            p.gravity = Gravity.TOP or Gravity.LEFT
            p.x = if (side == 1) dp(8) else (sw - panelW - dp(8))
            p.y = dp(74)
            p.softInputMode = WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE

            val root = LinearLayout(this)
            root.orientation = LinearLayout.VERTICAL
            root.background = rounded(0xFFFBFDF9.toInt(), 22, 0xFFE2DAF2.toInt())
            val pad = dp(12)
            root.setPadding(pad, pad, pad, pad)

            // 顶栏
            val header = LinearLayout(this)
            header.orientation = LinearLayout.HORIZONTAL
            header.gravity = Gravity.CENTER_VERTICAL
            val title = TextView(this)
            title.text = "闪念胶囊"; title.textSize = 16f; title.setTextColor(0xFF5B4B8A.toInt()); title.typeface = Typeface.DEFAULT_BOLD
            header.addView(title, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

            header.addView(smallBtn("换边", 0xFF5B4B8A.toInt()) {
                val ns = if (prefs.getInt("side", 0) == 1) 0 else 1
                prefs.edit().putInt("side", ns).apply()
                closePanel()
                openPanel()
            })
            header.addView(smallBtn("打开App", 0xFF5B4B8A.toInt()) {
                closePanel()
                try {
                    val i = packageManager.getLaunchIntentForPackage(packageName)
                    if (i != null) { i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK); startActivity(i) }
                } catch (_: Exception) {}
            })
            val closeTv = TextView(this)
            closeTv.text = "收起"; closeTv.textSize = 11f; closeTv.setTextColor(Color.WHITE); closeTv.gravity = Gravity.CENTER
            closeTv.background = rounded(0xFF5B4B8A.toInt(), 12)
            closeTv.setPadding(dp(10), dp(5), dp(10), dp(5))
            closeTv.setOnClickListener { closePanel() }
            val clp = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT)
            clp.marginStart = dp(4)
            header.addView(closeTv, clp)
            root.addView(header)

            // 输入行：输入框 + 语音 + 存
            val inputRow = LinearLayout(this)
            inputRow.orientation = LinearLayout.HORIZONTAL
            inputRow.gravity = Gravity.CENTER_VERTICAL
            val irp = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
            irp.topMargin = dp(8)
            root.addView(inputRow, irp)

            val et = EditText(this)
            et.hint = "想到什么直接写…"; et.setHintTextColor(0xFF9A92B0.toInt()); et.setTextColor(0xFF24322A.toInt())
            et.textSize = 14f; et.minLines = 1; et.maxLines = 2
            et.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
            et.imeOptions = EditorInfo.IME_ACTION_SEND
            et.background = rounded(0xFFF2EFF9.toInt(), 13, 0xFFDDD4F2.toInt())
            et.setPadding(dp(10), dp(9), dp(10), dp(9))
            et.setOnEditorActionListener { _, actionId, ev ->
                if (actionId == EditorInfo.IME_ACTION_SEND || actionId == EditorInfo.IME_ACTION_DONE ||
                    (actionId == 0 && ev != null && ev.keyCode == android.view.KeyEvent.KEYCODE_ENTER && ev.action == android.view.KeyEvent.ACTION_DOWN)) {
                    saveCurrentInput(); true
                } else false
            }
            inputRow.addView(et, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
            inputEt = et

            val mic = TextView(this)
            mic.text = "语音"; mic.textSize = 11f; mic.setTextColor(0xFF5B4B8A.toInt()); mic.gravity = Gravity.CENTER
            mic.background = rounded(0xFFEDE7F8.toInt(), 13)
            mic.setOnClickListener { toggleSpeech() }
            val mlp = LinearLayout.LayoutParams(dp(38), dp(38))
            mlp.marginStart = dp(6)
            inputRow.addView(mic, mlp)
            micBtn = mic

            val save = TextView(this)
            save.text = "存"; save.textSize = 14f; save.setTextColor(Color.WHITE); save.typeface = Typeface.DEFAULT_BOLD; save.gravity = Gravity.CENTER
            save.background = rounded(0xFF5B4B8A.toInt(), 13)
            save.setOnClickListener { saveCurrentInput() }
            val slp = LinearLayout.LayoutParams(dp(44), dp(38))
            slp.marginStart = dp(6)
            inputRow.addView(save, slp)

            val st = TextView(this)
            st.text = "自动归位：像某条任务就挂子任务，其余按意思进分类；可写「晚上10点…」带提醒"
            st.textSize = 10f; st.setTextColor(0xFF7A887A.toInt())
            val stp = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
            stp.topMargin = dp(5)
            root.addView(st, stp)
            statusTv = st

            val capLabel = TextView(this)
            capLabel.text = "最近胶囊（「改归位」手动换分类，「撤销」撤回归位）"
            capLabel.textSize = 10f; capLabel.setTextColor(0xFF5B4B8A.toInt()); capLabel.typeface = Typeface.DEFAULT_BOLD
            val clp2 = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
            clp2.topMargin = dp(4)
            root.addView(capLabel, clp2)

            val sv = ScrollView(this)
            sv.isVerticalScrollBarEnabled = false
            val box = LinearLayout(this)
            box.orientation = LinearLayout.VERTICAL
            sv.addView(box, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            root.addView(sv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))
            capsuleBox = box

            root.setOnTouchListener { _, ev ->
                if (ev.action == MotionEvent.ACTION_OUTSIDE) {
                    closePanel()
                    false
                } else false
            }

            wm.addView(root, p)
            panelRoot = root
            panelParams = p
            panelOpen = true
            refreshCapsules()

            // 自动聚焦并弹键盘，打开就能写
            et.postDelayed({
                try {
                    if (panelOpen) {
                        et.requestFocus()
                        val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
                        imm.showSoftInput(et, InputMethodManager.SHOW_IMPLICIT)
                    }
                } catch (_: Exception) {}
            }, 150)
        } catch (e: Exception) {
            toast("打开速记面板失败：${e.message ?: ""}")
            panelOpen = false
            applyHandleVisibility()
        }
    }

    private fun smallBtn(text: String, color: Int, onClick: () -> Unit): TextView {
        val t = TextView(this)
        t.text = text; t.textSize = 11f; t.setTextColor(color); t.gravity = Gravity.CENTER
        t.setPadding(dp(7), dp(5), dp(7), dp(5))
        t.setOnClickListener { onClick() }
        return t
    }

    private fun closePanel() {
        try { speech?.cancel() } catch (_: Exception) {}
        listening = false
        val r = panelRoot
        panelOpen = false
        panelRoot = null
        panelParams = null
        inputEt = null; statusTv = null; micBtn = null; capsuleBox = null
        if (r != null) {
            try {
                val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
                imm.hideSoftInputFromWindow(r.windowToken, 0)
            } catch (_: Exception) {}
            try { wm.removeView(r) } catch (_: Exception) {}
        }
        applyHandleVisibility()
    }

    // ---------------- 小胶囊列表与改归位 ----------------
    private fun tagColors(cType: Int): Pair<Int, Int> = when (cType) {
        FlashStore.COLOR_SUB -> Pair(0xFFE3F2E6.toInt(), 0xFF2E7D32.toInt())
        FlashStore.COLOR_REMIND -> Pair(0xFFFBE4E8.toInt(), 0xFFA63A50.toInt())
        FlashStore.COLOR_NONE -> Pair(0xFFF6EEDC.toInt(), 0xFF8A6A14.toInt())
        else -> Pair(0xFFE7E1F5.toInt(), 0xFF5B4B8A.toInt())
    }

    private fun refreshCapsules() {
        val box = capsuleBox ?: return
        try {
            box.removeAllViews()
            val arr = FlashStore.capsulesArray(this)
            if (arr.length() == 0) {
                val empty = TextView(this)
                empty.text = "还没有胶囊，写下第一句试试～"
                empty.textSize = 11f; empty.setTextColor(0xFF9A92B0.toInt())
                val lp = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
                lp.topMargin = dp(10)
                box.addView(empty, lp)
                return
            }
            val cats = FlashStore.catList(this)
            val limit = minOf(arr.length(), 6)
            for (i in 0 until limit) {
                val o = arr.optJSONObject(i) ?: continue
                val token = o.optLong("token")
                val cType = o.optInt("color", FlashStore.COLOR_CAT)
                val tc = tagColors(cType)

                val card = LinearLayout(this)
                card.orientation = LinearLayout.VERTICAL
                card.background = rounded(0xFFF4F1FA.toInt(), 14)
                val cp = dp(9)
                card.setPadding(cp, cp, cp, cp)
                val clp = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
                clp.topMargin = dp(5)
                box.addView(card, clp)

                val row1 = LinearLayout(this)
                row1.orientation = LinearLayout.HORIZONTAL
                row1.gravity = Gravity.CENTER_VERTICAL
                card.addView(row1, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

                val tagTv = TextView(this)
                tagTv.text = o.optString("tag"); tagTv.textSize = 10f; tagTv.setTextColor(tc.second)
                tagTv.background = rounded(tc.first, 9)
                tagTv.setPadding(dp(7), dp(2), dp(7), dp(2))
                row1.addView(tagTv, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT))

                val spacer = View(this)
                row1.addView(spacer, LinearLayout.LayoutParams(0, 1, 1f))

                val optBox = LinearLayout(this)
                optBox.orientation = LinearLayout.VERTICAL
                optBox.visibility = View.GONE

                val mvBtn = smallBtn("改归位", 0xFF5B4B8A.toInt()) {
                    optBox.visibility = if (optBox.visibility == View.GONE) View.VISIBLE else View.GONE
                }
                row1.addView(mvBtn)
                val udBtn = smallBtn("撤销", 0xFFA63A50.toInt()) {
                    Thread {
                        val msg = FlashStore.deleteCapsule(this, token)
                        mainHandler.post { statusTv?.text = msg }
                    }.start()
                }
                row1.addView(udBtn)

                val tv = TextView(this)
                tv.text = o.optString("text"); tv.textSize = 13.5f; tv.setTextColor(0xFF24322A.toInt())
                tv.maxLines = 3; tv.ellipsize = TextUtils.TruncateAt.END
                val tvp = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
                tvp.topMargin = dp(4)
                card.addView(tv, tvp)

                val hsv = HorizontalScrollView(this)
                hsv.isHorizontalScrollBarEnabled = false
                val chipsRow = LinearLayout(this)
                chipsRow.orientation = LinearLayout.HORIZONTAL
                hsv.addView(chipsRow)

                val allCats = ArrayList<Pair<Int, String>>()
                allCats.add(Pair(0, "未分类"))
                for (c in cats) if (c.first != 0) allCats.add(c)
                for (c in allCats) {
                    val chip = TextView(this)
                    chip.text = c.second; chip.textSize = 11f
                    chip.setTextColor(if (c.first == 0) 0xFF8A6A14.toInt() else 0xFF5B4B8A.toInt())
                    chip.background = rounded(Color.WHITE, 11, 0xFFD9CFF0.toInt())
                    chip.setPadding(dp(8), dp(4), dp(8), dp(4))
                    chip.setOnClickListener {
                        Thread {
                            val msg = FlashStore.moveCapsule(this, token, c.first)
                            mainHandler.post {
                                statusTv?.text = msg
                                refreshCapsules()
                            }
                        }.start()
                    }
                    val chlp = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT)
                    chlp.marginEnd = dp(5)
                    chipsRow.addView(chip, chlp)
                }
                val olp = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
                olp.topMargin = dp(6)
                optBox.addView(hsv, olp)
                card.addView(optBox, olp)
            }
        } catch (_: Exception) {}
    }

    private fun saveCurrentInput() {
        val et = inputEt ?: return
        val txt = et.text.toString().trim()
        if (txt.isEmpty()) {
            statusTv?.text = "先写一句内容再点「存」"
            return
        }
        statusTv?.text = "归位中…"
        Thread {
            val out = try { FlashStore.place(this, txt) } catch (e: Exception) {
                FlashStore.PlaceOutcome(false, "归位异常：${e.message}", "", 0)
            }
            mainHandler.post {
                if (!panelOpen) {
                    toast(if (out.ok) "已归位：${out.desc}" else out.desc)
                    return@post
                }
                if (out.ok) {
                    et.setText("")
                    statusTv?.text = "✓ ${out.desc}"
                    statusTv?.setTextColor(0xFF5B4B8A.toInt())
                    refreshCapsules()
                    try { et.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY) } catch (_: Exception) {}
                    if (prefs.getBoolean("autoClose", false)) {
                        mainHandler.postDelayed({ if (panelOpen) closePanel() }, 750)
                    }
                } else {
                    statusTv?.text = out.desc
                    statusTv?.setTextColor(0xFFA63A50.toInt())
                }
            }
        }.start()
    }

    // ---------------- 语音听写（原生 SpeechRecognizer，失败时提示用键盘话筒） ----------------
    private fun updateMicUi() {
        val m = micBtn ?: return
        if (listening) {
            m.text = "停止"; m.setTextColor(0xFFA63A50.toInt()); m.background = rounded(0xFFFBE4E8.toInt(), 13)
        } else {
            m.text = "语音"; m.setTextColor(0xFF5B4B8A.toInt()); m.background = rounded(0xFFEDE7F8.toInt(), 13)
        }
    }

    private fun toggleSpeech() {
        try {
            if (Build.VERSION.SDK_INT >= 23 && checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                statusTv?.text = "麦克风权限未开：可点「打开App」时授权，或直接点键盘上的话筒说话"
                return
            }
            if (!SpeechRecognizer.isRecognitionAvailable(this)) {
                statusTv?.text = "系统识别服务不可用：可点输入框后，用手机键盘自带的话筒语音输入"
                return
            }
            if (speech == null) {
                val s = SpeechRecognizer.createSpeechRecognizer(this)
                s.setRecognitionListener(object : RecognitionListener {
                    override fun onReadyForSpeech(params: Bundle?) { statusTv?.text = "正在听，请说话…" }
                    override fun onBeginningOfSpeech() {}
                    override fun onRmsChanged(rmsdB: Float) {}
                    override fun onBufferReceived(buffer: ByteArray?) {}
                    override fun onEndOfSpeech() { statusTv?.text = "正在整理文字…" }
                    override fun onError(error: Int) {
                        listening = false
                        updateMicUi()
                        val tip = when (error) {
                            SpeechRecognizer.ERROR_NO_MATCH, SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> "没听清，再点「语音」试一次（靠近一点说）"
                            SpeechRecognizer.ERROR_AUDIO -> "录音被占用，稍后再试"
                            SpeechRecognizer.ERROR_NETWORK -> "语音识别需要网络或系统服务支持，也可直接用键盘话筒"
                            SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "缺少麦克风权限，可直接用键盘话筒"
                            else -> "语音没识别出来，可直接打字或点键盘话筒"
                        }
                        statusTv?.text = tip
                    }
                    override fun onResults(results: Bundle?) {
                        listening = false
                        updateMicUi()
                        val list = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                        val spoken = if (list != null && list.isNotEmpty()) list[0]?.trim() else null
                        if (!spoken.isNullOrEmpty()) {
                            val et = inputEt
                            if (et != null) {
                                val cur = et.text.toString().trim()
                                val merged = if (cur.isEmpty()) spoken else "$cur $spoken"
                                et.setText(merged)
                                et.setSelection(et.text.length)
                            }
                            statusTv?.text = "已识别填入，点「存」立即自动归位"
                        } else {
                            statusTv?.text = "没听清，点「语音」再试一次"
                        }
                    }
                    override fun onPartialResults(partialResults: Bundle?) {
                        val list = partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                        if (list != null && list.isNotEmpty()) statusTv?.text = "听到：${list[0]}"
                    }
                    override fun onEvent(eventType: Int, params: Bundle?) {}
                })
                speech = s
            }
            if (listening) {
                speech?.stopListening()
                statusTv?.text = "停止收音，正在识别…"
            } else {
                val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                    .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                    .putExtra(RecognizerIntent.EXTRA_LANGUAGE, "zh-CN")
                    .putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
                    .putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
                speech?.startListening(intent)
                listening = true
                updateMicUi()
            }
        } catch (e: Exception) {
            listening = false
            updateMicUi()
            statusTv?.text = "语音暂不可用，可直接打字或点键盘话筒"
        }
    }

    private fun toast(msg: String) {
        try { Toast.makeText(applicationContext, msg, Toast.LENGTH_SHORT).show() } catch (_: Exception) {}
    }
}
