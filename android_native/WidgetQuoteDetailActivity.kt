package com.huixiang.huixiang

import android.app.Activity
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.StateListDrawable
import android.os.Bundle
import android.speech.tts.TextToSpeech
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import java.util.Locale

/**
 * 桌面小组件点正文弹出的「放大详情卡片」：
 * - 点正文打开默认静音，绝不自动朗读；只有用户点「朗读」或桌面「朗读」按钮才发声。
 * - 大字清晰显示，长文可上下滑动；提供「朗读」「慢速跟读」「静音/停止」「换一句」。
 * - 弹窗内「换一句」只换当前来源，并同步刷新桌面小组件；换完依然不自动朗读。
 */
class WidgetQuoteDetailActivity : Activity() {
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var speakText: String = ""
    private var zhText: String = ""
    private var srcText: String = ""
    private var tagText: String = ""
    private var curMode: Int = 0
    private var isEnglish = false
    private var pendingSpeak = false
    private var speakCancelled = false
    private var pendingRate = 0.48f

    private var headTv: TextView? = null
    private var tagTv: TextView? = null
    private var bodyTv: TextView? = null
    private var zhTv: TextView? = null
    private var srcTv: TextView? = null
    private var speakBtn: TextView? = null
    private var slowBtn: TextView? = null

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density + 0.5f).toInt()

    private fun rounded(color: Int, r: Int): GradientDrawable =
        GradientDrawable().apply { setColor(color); cornerRadius = dp(r).toFloat() }

    /** 把颜色整体调深/调浅，用于按钮按压态。 */
    private fun shaded(color: Int, factor: Float): Int {
        val r = ((color shr 16 and 0xFF) * factor).toInt().coerceIn(0, 255)
        val g = ((color shr 8 and 0xFF) * factor).toInt().coerceIn(0, 255)
        val b = ((color and 0xFF) * factor).toInt().coerceIn(0, 255)
        return 0xFF000000.toInt() or (r shl 16) or (g shl 8) or b
    }

    /** 按压反馈：手指按住时明显变深，松手恢复原色，一眼能看出按到了。 */
    private fun pressableBg(color: Int, r: Int): StateListDrawable = StateListDrawable().apply {
        addState(intArrayOf(android.R.attr.state_pressed), rounded(shaded(color, 0.72f), r))
        addState(intArrayOf(), rounded(color, r))
    }

    private fun makeButton(label: String, bg: Int, fg: Int, onClick: () -> Unit): TextView =
        TextView(this).apply {
            text = label
            textSize = 14.5f
            gravity = Gravity.CENTER
            setTextColor(fg)
            background = pressableBg(bg, 12)
            setPadding(dp(8), dp(12), dp(8), dp(12))
            setOnClickListener { onClick() }
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        curMode = intent.getIntExtra("mode", 0)
        speakText = intent.getStringExtra("text") ?: ""
        zhText = intent.getStringExtra("zh") ?: ""
        srcText = intent.getStringExtra("src") ?: ""
        tagText = intent.getStringExtra("tag") ?: ""
        val forceSpeak = intent.getBooleanExtra("auto_speak", false)
        isEnglish = curMode == 2

        val root = FrameLayout(this).apply {
            setBackgroundColor(0x66000000.toInt())
            setOnClickListener { finish() }
        }
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = rounded(0xFFF4F8F1.toInt(), 22)
            setPadding(dp(20), dp(18), dp(20), dp(20))
            setOnClickListener { }
        }
        val cardLp = FrameLayout.LayoutParams(
            (resources.displayMetrics.widthPixels - dp(40)).coerceAtMost(dp(420)),
            (resources.displayMetrics.heightPixels * 0.76f).toInt().coerceAtMost(dp(620))
        )
        cardLp.gravity = Gravity.CENTER
        card.layoutParams = cardLp

        val titleRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
        val tvHead = TextView(this).apply {
            textSize = 15f; typeface = android.graphics.Typeface.DEFAULT_BOLD
            setTextColor(0xFF5B4B8A.toInt())
        }
        headTv = tvHead
        titleRow.addView(tvHead, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        titleRow.addView(TextView(this).apply {
            text = "关闭"; textSize = 14f; setTextColor(0xFF6E7A70.toInt())
            setPadding(dp(12), dp(6), dp(4), dp(6))
            setOnClickListener { finish() }
        })
        card.addView(titleRow)

        tagTv = TextView(this).apply {
            textSize = 12f; setTextColor(0xFF6B5BA6.toInt())
            setPadding(0, dp(6), 0, 0)
        }
        card.addView(tagTv)

        val scroll = ScrollView(this)
        val inner = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(0, dp(8), 0, dp(4))
        }
        bodyTv = TextView(this).apply {
            typeface = android.graphics.Typeface.DEFAULT_BOLD
            setTextColor(0xFF24322A.toInt())
            setLineSpacing(0f, 1.45f)
        }
        zhTv = TextView(this).apply {
            setTextColor(0xFF3B4A40.toInt())
            setLineSpacing(0f, 1.45f)
            setPadding(0, dp(12), 0, dp(2))
        }
        srcTv = TextView(this).apply {
            textSize = 13f; setTextColor(0xFF5B4B8A.toInt())
            setLineSpacing(0f, 1.3f)
            setPadding(0, dp(14), 0, dp(4))
        }
        inner.addView(bodyTv)
        inner.addView(zhTv)
        inner.addView(srcTv)
        scroll.addView(inner)
        card.addView(scroll, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1f))

        val hint = TextView(this).apply {
            text = "默认静音 · 点「朗读」才发声 · 「换一句」不自动朗读"
            textSize = 11.5f; gravity = Gravity.CENTER
            setTextColor(0xFF7A857C.toInt())
            setPadding(0, dp(8), 0, dp(4))
        }
        card.addView(hint)

        val btnRow1 = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; setPadding(0, dp(4), 0, 0)
        }
        val bSpeak = makeButton("🔊 朗读", 0xFF5B4B8A.toInt(), Color.WHITE) {
            requestSpeak(0.48f)
        }
        val bSlow = makeButton("🐢 慢速跟读", 0xFFE4DEF5.toInt(), 0xFF5B4B8A.toInt()) {
            requestSpeak(0.30f)
        }
        speakBtn = bSpeak
        slowBtn = bSlow
        btnRow1.addView(bSpeak, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        btnRow1.addView(bSlow, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { marginStart = dp(10) })
        card.addView(btnRow1)

        val btnRow2 = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; setPadding(0, dp(10), 0, 0)
        }
        val bStop = makeButton("⏹ 静音 / 停止", 0xFFE8ECE6.toInt(), 0xFF3B4A40.toInt()) {
            stopSpeak()
        }
        val bNext = makeButton("🔄 换一句", 0xFFEFEAFB.toInt(), 0xFF5B4B8A.toInt()) {
            changeNext()
        }
        btnRow2.addView(bStop, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        btnRow2.addView(bNext, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { marginStart = dp(10) })
        card.addView(btnRow2)

        root.addView(card)
        setContentView(root)
        refreshUi()

        try {
            tts = TextToSpeech(this) { status ->
                if (status == TextToSpeech.SUCCESS) {
                    ttsReady = true
                    if (forceSpeak && !speakCancelled) pendingSpeak = true
                    if (pendingSpeak && speakText.isNotEmpty()) {
                        pendingSpeak = false
                        speak(pendingRate)
                    }
                } else {
                    pendingSpeak = false
                    if (forceSpeak) Toast.makeText(this, "本机 TTS 引擎未就绪，可在系统设置中检查语音朗读", Toast.LENGTH_SHORT).show()
                }
            }
        } catch (_: Exception) {}
    }

    private fun refreshUi() {
        val emptyLib = curMode == 0 && speakText.isEmpty()
        headTv?.text = when (curMode) {
            2 -> "每日英文 · 口语跟读"
            1 -> "每日经典 · 古籍瑰宝"
            else -> "我的库 · 我的笔记"
        }
        val tagLabel = when {
            tagText.isNotEmpty() -> tagText
            curMode == 2 -> "日常英语口语"
            curMode == 1 -> "中华文化古籍"
            else -> "来自我的笔记库"
        }
        tagTv?.text = tagLabel

        if (emptyLib) {
            bodyTv?.text = "笔记库暂无笔记（0 条）"
            bodyTv?.textSize = 21f
            zhTv?.visibility = View.VISIBLE
            zhTv?.textSize = 15f
            zhTv?.text = "「我的库」只摘取你自己导入或写下的笔记，不会自动塞入古诗、名言或经典。导入笔记或写下笔记后，回到这里点「换一句」即可抽取。"
            srcTv?.text = "当前笔记 0 条"
        } else {
            bodyTv?.text = speakText
            bodyTv?.textSize = 21f
            if (zhText.isNotEmpty()) {
                zhTv?.visibility = View.VISIBLE
                zhTv?.text = zhText
                zhTv?.textSize = 16f
            } else {
                zhTv?.visibility = View.GONE
                zhTv?.text = ""
            }
            srcTv?.text = srcText
        }
        val alpha = if (speakText.isNotEmpty()) 1.0f else 0.4f
        speakBtn?.alpha = alpha
        slowBtn?.alpha = alpha
    }

    private fun requestSpeak(rate: Float) {
        if (speakText.isEmpty()) {
            Toast.makeText(this, "笔记库暂无内容可朗读", Toast.LENGTH_SHORT).show()
            return
        }
        speakCancelled = false
        if (!ttsReady || tts == null) {
            pendingSpeak = true
            pendingRate = rate
            Toast.makeText(this, "语音引擎正在初始化，就绪后自动朗读", Toast.LENGTH_SHORT).show()
            return
        }
        pendingSpeak = false
        pendingRate = rate
        speak(rate)
    }

    private fun stopSpeak() {
        pendingSpeak = false
        speakCancelled = true
        try { tts?.stop() } catch (_: Exception) {}
    }

    private fun changeNext() {
        stopSpeak()
        val q = try { HuixiangWidgetProvider.nextQuoteInMode(this, curMode) } catch (_: Throwable) { null }
        if (q == null) {
            if (curMode == 0) {
                speakText = ""
                zhText = ""
                srcText = "当前笔记 0 条"
            } else {
                Toast.makeText(this, "当前来源暂时没有更多句子", Toast.LENGTH_SHORT).show()
            }
        } else {
            curMode = q.mode
            isEnglish = curMode == 2
            speakText = q.text
            zhText = q.zh
            srcText = q.src
            tagText = q.tag
        }
        refreshUi()
        try { HuixiangWidgetProvider.refreshAll(this) } catch (_: Throwable) {}
    }

    private fun speak(rate: Float) {
        if (speakText.isEmpty()) return
        val engine = tts
        if (!ttsReady || engine == null) {
            Toast.makeText(this, "语音引擎正在初始化，请稍候再点一次", Toast.LENGTH_SHORT).show()
            return
        }
        try {
            engine.stop()
            engine.language = if (isEnglish) Locale.US else Locale.CHINA
            engine.setSpeechRate(rate)
            engine.speak(speakText, TextToSpeech.QUEUE_FLUSH, Bundle(), "hx_widget_quote_tts")
        } catch (_: Exception) {
            Toast.makeText(this, "本机朗读引擎暂不可用", Toast.LENGTH_SHORT).show()
        }
    }

    override fun onDestroy() {
        try { tts?.stop(); tts?.shutdown() } catch (_: Exception) {}
        tts = null
        super.onDestroy()
    }
}
