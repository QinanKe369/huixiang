package com.huixiang.huixiang

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.media.MediaPlayer
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.text.InputType
import android.view.Gravity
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
import android.widget.TextView
import android.widget.Toast
import java.io.File
import java.util.Locale

/**
 * 从三合一桌面小组件弹出的「速记一笔」半透明小窗 Activity
 * 支持打字、录音（录完可试听再存）、自动归位/进笔记库切换；锁屏时绝不弹出。
 */
class FlashQuickNoteActivity : Activity() {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val PURPLE = 0xFF5B4B8A.toInt()
    private val PURPLE_BG = 0xFFEAE5F7.toInt()
    private val INK = 0xFF26332A.toInt()
    private val INK2 = 0xFF6E7A70.toInt()
    private val RED = 0xFFC0392B.toInt()

    private var et: EditText? = null
    private var statusTv: TextView? = null
    private var recBtn: TextView? = null
    private var saveBtn: TextView? = null
    private var audioBar: LinearLayout? = null
    private var audioLabel: TextView? = null
    private var modeAutoBtn: TextView? = null
    private var modeNoteBtn: TextView? = null
    private var groupRow: LinearLayout? = null
    private var groupScroll: HorizontalScrollView? = null

    private var noteMode = false
    private var selectedNoteGroupId = 0

    private var voiceStartedHere = false
    private var saveAfterStop = false
    private var pendingAudioPath: String? = null
    private var pendingAudioDur = 0
    private var saved = false
    private var player: MediaPlayer? = null

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density + 0.5f).toInt()

    private fun rounded(color: Int, r: Int, stroke: Int? = null): GradientDrawable =
        GradientDrawable().apply {
            setColor(color); cornerRadius = dp(r).toFloat()
            if (stroke != null) setStroke(dp(1), stroke)
        }

    private fun isLocked(): Boolean {
        return try {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            val km = getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager
            (!pm.isInteractive || km.isKeyguardLocked)
        } catch (_: Exception) { true }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (isLocked()) { finish(); return }
        val hp = getSharedPreferences("hx_overlay", Context.MODE_PRIVATE)
        noteMode = hp.getBoolean("noteMode", false)
        selectedNoteGroupId = hp.getInt("noteGroupId", 0)

        window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE or WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE)
        buildUi()
        mainHandler.postDelayed({
            et?.let { v ->
                try {
                    val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
                    imm.showSoftInput(v, InputMethodManager.SHOW_IMPLICIT)
                } catch (_: Exception) {}
            }
        }, 260)
    }

    override fun onResume() {
        super.onResume()
        if (isLocked()) {
            discardUnsavedTemp()
            finish()
        }
    }

    private fun buildUi() {
        val root = FrameLayout(this).apply {
            setBackgroundColor(0x66000000.toInt())
            setOnTouchListener { _, ev ->
                if (ev.action == MotionEvent.ACTION_DOWN) {
                    requestCancelClose()
                    true
                } else false
            }
        }

        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = rounded(0xFFF4F8F1.toInt(), 20)
            setPadding(dp(18), dp(16), dp(18), dp(16))
            elevation = dp(10).toFloat()
            isClickable = true
            isFocusable = true
        }
        val cardLp = FrameLayout.LayoutParams(
            (resources.displayMetrics.widthPixels - dp(44)).coerceAtMost(dp(400)),
            ViewGroup.LayoutParams.WRAP_CONTENT
        )
        cardLp.gravity = Gravity.CENTER
        card.layoutParams = cardLp

        // 标题行
        val titleRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
        titleRow.addView(TextView(this).apply {
            text = "回响 · 速记一笔"; textSize = 16f; typeface = android.graphics.Typeface.DEFAULT_BOLD; setTextColor(PURPLE)
        }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        titleRow.addView(TextView(this).apply {
            text = "关闭"; textSize = 12f; setTextColor(INK2); setPadding(dp(10), dp(4), dp(4), dp(4))
            setOnClickListener { requestCancelClose() }
        })
        card.addView(titleRow)

        // 去向切换
        val modeRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(10), 0, dp(8))
        }
        modeAutoBtn = makeModeChip("自动归位", !noteMode) {
            noteMode = false; refreshModeUi()
        }
        modeNoteBtn = makeModeChip("进笔记库", noteMode) {
            noteMode = true; refreshModeUi()
        }
        modeRow.addView(modeAutoBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { setMargins(0, 0, dp(6), 0) })
        modeRow.addView(modeNoteBtn)
        card.addView(modeRow)

        // 分组 chips
        groupScroll = HorizontalScrollView(this).apply { isHorizontalScrollBarEnabled = false; visibility = if (noteMode) View.VISIBLE else View.GONE }
        groupRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; setPadding(0, 0, 0, dp(6)) }
        groupScroll?.addView(groupRow)
        card.addView(groupScroll, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

        // 输入框
        et = EditText(this).apply {
            hint = "想到什么写一句…（点键盘话筒说话出文字）"
            textSize = 14f; setTextColor(INK); setHintTextColor(0xFF9AA39B.toInt())
            minLines = 2; maxLines = 4
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE
            imeOptions = EditorInfo.IME_ACTION_NONE
            background = rounded(Color.WHITE, 10, 0xFFD8D2EC.toInt())
            setPadding(dp(11), dp(9), dp(11), dp(9))
        }
        card.addView(et, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))

        // 录好待存的音频条
        audioBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            background = rounded(0xFFE7F0F7.toInt(), 10)
            setPadding(dp(10), dp(6), dp(8), dp(6))
            visibility = View.GONE
        }
        audioLabel = TextView(this).apply { textSize = 12f; setTextColor(0xFF2F6F8F.toInt()) }
        audioBar?.addView(audioLabel, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        audioBar?.addView(TextView(this).apply {
            text = "▶ 试听"; textSize = 12f; typeface = android.graphics.Typeface.DEFAULT_BOLD; setTextColor(0xFF2F6F8F.toInt())
            setPadding(dp(8), dp(4), dp(8), dp(4))
            setOnClickListener { playPendingAudio() }
        })
        audioBar?.addView(TextView(this).apply {
            text = "重录"; textSize = 12f; setTextColor(RED)
            setPadding(dp(8), dp(4), dp(4), dp(4))
            setOnClickListener { clearPendingAudio() }
        })
        val abLp = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT)
        abLp.setMargins(0, dp(8), 0, 0)
        card.addView(audioBar, abLp)

        // 状态提示
        statusTv = TextView(this).apply {
            text = if (noteMode) "将直接存入笔记库「闪念笔记」（也可选其他分组）" else "自动归位：挂子项 / 进分类 / 进未分类，不乱塞"
            textSize = 11f; setTextColor(INK2); setPadding(0, dp(8), 0, dp(4))
        }
        card.addView(statusTv)

        // 操作按钮行：● 录音 + 保存并收起
        val btnRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(8), 0, 0)
        }
        recBtn = TextView(this).apply {
            text = "● 录音"
            textSize = 13f; typeface = android.graphics.Typeface.DEFAULT_BOLD; gravity = Gravity.CENTER
            setTextColor(RED); background = rounded(0xFFFBEAE6.toInt(), 11)
            setPadding(dp(12), dp(11), dp(12), dp(11))
        }
        recBtn?.setOnClickListener { onRecClicked() }
        btnRow.addView(recBtn, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { setMargins(0, 0, dp(10), 0) })

        saveBtn = TextView(this).apply {
            text = "保存并收起"
            textSize = 14f; typeface = android.graphics.Typeface.DEFAULT_BOLD; gravity = Gravity.CENTER
            setTextColor(Color.WHITE); background = rounded(PURPLE, 11)
            setPadding(dp(12), dp(11), dp(12), dp(11))
        }
        saveBtn?.setOnClickListener { onSaveClicked() }
        btnRow.addView(saveBtn, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        card.addView(btnRow)

        root.addView(card)
        setContentView(root)
        refreshModeUi()
        refreshGroupChips()
    }

    private fun makeModeChip(label: String, sel: Boolean, onClick: () -> Unit): TextView {
        val tv = TextView(this)
        tv.text = label; tv.textSize = 12f; tv.typeface = android.graphics.Typeface.DEFAULT_BOLD
        tv.gravity = Gravity.CENTER
        tv.setPadding(dp(12), dp(5), dp(12), dp(5))
        styleChip(tv, sel)
        tv.setOnClickListener { onClick() }
        return tv
    }

    private fun styleChip(tv: TextView, sel: Boolean) {
        if (sel) { tv.setTextColor(Color.WHITE); tv.background = rounded(PURPLE, 12) }
        else { tv.setTextColor(PURPLE); tv.background = rounded(PURPLE_BG, 12) }
    }

    private fun refreshModeUi() {
        modeAutoBtn?.let { styleChip(it, !noteMode) }
        modeNoteBtn?.let { styleChip(it, noteMode) }
        groupScroll?.visibility = if (noteMode) View.VISIBLE else View.GONE
        statusTv?.text = if (noteMode) "当前：直接存进笔记库，不建任务不排闹钟" else "当前：自动归位（不进笔记库）；也可开头写「笔记：」直达笔记库"
        if (noteMode) refreshGroupChips()
    }

    private fun refreshGroupChips() {
        val r = groupRow ?: return
        Thread {
            val groups = try { FlashStore.groupList(this) } catch (_: Exception) { emptyList() }
            mainHandler.post {
                val row = groupRow ?: return@post
                row.removeAllViews()
                val items = ArrayList<Pair<Int, String>>()
                val realDef = groups.firstOrNull { it.name == FlashStore.DEFAULT_NOTE_GROUP }
                items.add(Pair(realDef?.id ?: 0, FlashStore.DEFAULT_NOTE_GROUP))
                for (g in groups) if (g.name != FlashStore.DEFAULT_NOTE_GROUP) items.add(Pair(g.id, g.name))
                if (items.none { it.first == selectedNoteGroupId }) selectedNoteGroupId = items[0].first
                for ((gid, gname) in items) {
                    val chip = TextView(this).apply {
                        text = "📝 $gname"; textSize = 11f
                        val sel = (gid == selectedNoteGroupId) || (selectedNoteGroupId == 0 && gid == items[0].first)
                        if (sel) { setTextColor(Color.WHITE); background = rounded(0xFF3B6E9E.toInt(), 11) }
                        else { setTextColor(0xFF3B6E9E.toInt()); background = rounded(0xFFE5EFF8.toInt(), 11) }
                        setPadding(dp(10), dp(4), dp(10), dp(4))
                    }
                    chip.layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { setMargins(0, 0, dp(6), 0) }
                    chip.setOnClickListener {
                        selectedNoteGroupId = gid
                        refreshGroupChips()
                    }
                    row.addView(chip)
                }
            }
        }.start()
    }

    // ---------------- 录音与保存 ----------------
    private fun fmtSec(sec: Int) = String.format(Locale.CHINA, "%d:%02d", sec / 60, sec % 60)

    private val voiceListener = object : VoiceRecorder.Listener {
        override fun onTick(sec: Int, maxSec: Int) {
            mainHandler.post { recBtn?.text = "■ 停止 ${fmtSec(sec)}" }
        }
        override fun onStopped(filePath: String?, durationSec: Int, cancelled: Boolean, error: String?) {
            voiceStartedHere = false
            mainHandler.post {
                recBtn?.text = "● 录音"
                if (cancelled) return@post
                if (error != null || filePath.isNullOrEmpty()) {
                    saveAfterStop = false
                    statusTv?.setTextColor(RED)
                    statusTv?.text = error ?: "录音失败"
                    return@post
                }
                pendingAudioPath = filePath
                pendingAudioDur = maxOf(1, durationSec)
                audioLabel?.text = "🎙 已录 ${fmtSec(pendingAudioDur)}（可试听，点保存一起入库）"
                audioBar?.visibility = View.VISIBLE
                if (saveAfterStop) {
                    saveAfterStop = false
                    performSave()
                }
            }
        }
    }

    private fun onRecClicked() {
        if (isLocked()) { finish(); return }
        if (VoiceRecorder.isActive) {
            if (voiceStartedHere) VoiceRecorder.stop(true)
            else Toast.makeText(this, "另一处正在录音", Toast.LENGTH_SHORT).show()
            return
        }
        if (Build.VERSION.SDK_INT >= 23 && checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            try {
                val d = AlertDialog.Builder(this)
                    .setTitle("需要麦克风权限")
                    .setMessage("授权后即可直接录音；想说话变文字也可以直接用键盘上的话筒键。")
                    .setPositiveButton("去授权") { _, _ ->
                        try {
                            startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
                        } catch (_: Exception) {}
                        finish()
                    }
                    .setNegativeButton("取消", null)
                    .create()
                d.show()
            } catch (_: Exception) {}
            return
        }
        clearPendingAudio()
        val maxMin = getSharedPreferences("hx_overlay", Context.MODE_PRIVATE).getInt("maxRecMin", 5)
        voiceStartedHere = true
        val r = VoiceRecorder.start(this, maxMin * 60, voiceListener)
        if (!r.first) {
            voiceStartedHere = false
            Toast.makeText(this, r.second, Toast.LENGTH_SHORT).show()
        } else {
            recBtn?.text = "■ 停止 0:00"
            statusTv?.setTextColor(RED)
            statusTv?.text = "录音中…说完点「停止」试听，再点「保存并收起」入库"
        }
    }

    private fun playPendingAudio() {
        val path = pendingAudioPath ?: return
        try {
            player?.let { try { it.stop(); it.release() } catch (_: Exception) {} }
            val mp = MediaPlayer()
            player = mp
            mp.setDataSource(path); mp.prepare(); mp.start()
            mp.setOnCompletionListener { try { it.release() } catch (_: Exception) {}; if (player === it) player = null }
        } catch (_: Exception) {}
    }

    private fun clearPendingAudio() {
        val p = pendingAudioPath
        pendingAudioPath = null
        pendingAudioDur = 0
        audioBar?.visibility = View.GONE
        if (p != null && !saved) {
            try { File(p).delete() } catch (_: Exception) {}
        }
    }

    private fun onSaveClicked() {
        if (VoiceRecorder.isActive && voiceStartedHere) {
            saveAfterStop = true
            statusTv?.setTextColor(INK2)
            statusTv?.text = "正在收尾录音并保存…"
            recBtn?.isEnabled = false
            mainHandler.postDelayed({ recBtn?.isEnabled = true }, 1000)
            VoiceRecorder.stop(true)
            return
        }
        performSave()
    }

    private fun performSave() {
        val text = et?.text?.toString()?.trim() ?: ""
        val audio = pendingAudioPath
        val dur = pendingAudioDur
        if (text.isEmpty() && audio.isNullOrEmpty()) {
            Toast.makeText(this, "先写一句或录一段再保存", Toast.LENGTH_SHORT).show()
            return
        }
        saveBtn?.text = "保存中…"
        saveBtn?.isEnabled = false
        val nm = noteMode
        val gid = selectedNoteGroupId
        // 记住用户这次选择的去向
        getSharedPreferences("hx_overlay", Context.MODE_PRIVATE).edit()
            .putBoolean("noteMode", nm).putInt("noteGroupId", gid).apply()
        Thread {
            val out = FlashStore.place(applicationContext, text, forceNote = nm, noteGroupId = gid, audioPath = audio, durationSec = dur)
            mainHandler.post {
                if (out.ok) {
                    saved = true
                    pendingAudioPath = null // 已正式入库，清理时不删除
                    HuixiangWidgetProvider.refreshAll(this)
                    Toast.makeText(this, "✓ ${out.desc}", Toast.LENGTH_SHORT).show()
                    finish()
                } else {
                    saveBtn?.text = "保存并收起"
                    saveBtn?.isEnabled = true
                    statusTv?.setTextColor(RED)
                    statusTv?.text = out.desc
                    Toast.makeText(this, out.desc, Toast.LENGTH_SHORT).show()
                }
            }
        }.start()
    }

    private fun discardUnsavedTemp() {
        if (voiceStartedHere && VoiceRecorder.isActive) {
            voiceStartedHere = false
            try { VoiceRecorder.stop(false) } catch (_: Exception) {}
        }
        clearPendingAudio()
    }

    private fun requestCancelClose() {
        discardUnsavedTemp()
        finish()
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        requestCancelClose()
    }

    override fun finish() {
        try {
            et?.let { v ->
                val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager
                imm.hideSoftInputFromWindow(v.windowToken, 0)
            }
        } catch (_: Exception) {}
        super.finish()
        overridePendingTransition(0, 0)
    }

    override fun onDestroy() {
        try { player?.release() } catch (_: Exception) {}
        player = null
        if (!isChangingConfigurations) {
            if (!saved) discardUnsavedTemp()
        }
        super.onDestroy()
    }
}
