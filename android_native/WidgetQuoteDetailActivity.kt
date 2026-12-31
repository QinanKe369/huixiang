package com.huixiang.huixiang

import android.app.Activity
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.os.Bundle
import android.speech.tts.TextToSpeech
import android.view.Gravity
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import java.util.Locale

/**
 * 桌面小组件「每日一句」详情与发音页：
 * 经典展开看完整原文 + 出处；英文显示原句 + 中文意思 + 出处，并支持离线 TTS 正常朗读与慢速跟读。
 */
class WidgetQuoteDetailActivity : Activity() {
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var speakText: String = ""
    private var isEnglish = false

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density + 0.5f).toInt()

    private fun rounded(color: Int, r: Int): GradientDrawable =
        GradientDrawable().apply { setColor(color); cornerRadius = dp(r).toFloat() }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val bodyText = intent.getStringExtra("text") ?: ""
        val zhBody = intent.getStringExtra("zh") ?: ""
        val srcLabel = intent.getStringExtra("src") ?: ""
        val mode = intent.getIntExtra("mode", 0)
        val autoSpeak = intent.getBooleanExtra("auto_speak", false)
        isEnglish = mode == 2
        speakText = bodyText

        val root = FrameLayout(this).apply {
            setBackgroundColor(0x66000000.toInt())
            setOnClickListener { finish() }
        }
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = rounded(0xFFF4F8F1.toInt(), 20)
            setPadding(dp(20), dp(18), dp(20), dp(18))
            setOnClickListener { }
        }
        val cardLp = FrameLayout.LayoutParams(
            (resources.displayMetrics.widthPixels - dp(44)).coerceAtMost(dp(400)),
            ViewGroup.LayoutParams.WRAP_CONTENT
        )
        cardLp.gravity = Gravity.CENTER
        card.layoutParams = cardLp

        val titleRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL }
        val titleLabel = when (mode) {
            2 -> "每日英文 · 发音跟读"
            1 -> "每日经典 · 原文与出处"
            else -> "每日一句 · 我的笔记"
        }
        titleRow.addView(TextView(this).apply {
            text = titleLabel; textSize = 15f; typeface = android.graphics.Typeface.DEFAULT_BOLD
            setTextColor(0xFF5B4B8A.toInt())
        }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        titleRow.addView(TextView(this).apply {
            text = "关闭"; textSize = 13f; setTextColor(0xFF6E7A70.toInt())
            setPadding(dp(10), dp(4), dp(4), dp(4))
            setOnClickListener { finish() }
        })
        card.addView(titleRow)

        card.addView(TextView(this).apply {
            text = bodyText; textSize = if (mode == 2) 20f else 19f
            typeface = android.graphics.Typeface.DEFAULT_BOLD
            setTextColor(0xFF24322A.toInt()); setLineSpacing(0f, 1.45f)
            setPadding(0, dp(14), 0, dp(4))
        })

        if (zhBody.isNotEmpty()) {
            card.addView(TextView(this).apply {
                text = zhBody; textSize = 15f; setTextColor(0xFF3B4A40.toInt())
                setLineSpacing(0f, 1.4f); setPadding(0, dp(6), 0, dp(4))
            })
        }

        if (srcLabel.isNotEmpty()) {
            card.addView(TextView(this).apply {
                text = srcLabel; textSize = 13f; setTextColor(0xFF5B4B8A.toInt())
                setPadding(0, dp(10), 0, dp(4))
            })
        }

        val btnRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; setPadding(0, dp(16), 0, 0)
        }
        btnRow.addView(TextView(this).apply {
            text = "🔊 朗读发音"; textSize = 14f; gravity = Gravity.CENTER
            setTextColor(Color.WHITE); background = rounded(0xFF5B4B8A.toInt(), 12)
            setPadding(dp(12), dp(11), dp(12), dp(11))
            setOnClickListener { speak(0.48f) }
        }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        btnRow.addView(TextView(this).apply {
            text = "慢速跟读"; textSize = 14f; gravity = Gravity.CENTER
            setTextColor(0xFF5B4B8A.toInt()); background = rounded(0xFFE4DEF5.toInt(), 12)
            setPadding(dp(12), dp(11), dp(12), dp(11))
            setOnClickListener { speak(0.30f) }
        }, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply { marginStart = dp(10) })
        card.addView(btnRow)

        root.addView(card)
        setContentView(root)

        try {
            tts = TextToSpeech(this) { status ->
                if (status == TextToSpeech.SUCCESS) {
                    ttsReady = true
                    if (autoSpeak && speakText.isNotEmpty()) speak(0.48f)
                } else if (autoSpeak) {
                    Toast.makeText(this, "本机 TTS 引擎未就绪，可在系统设置中检查语音朗读", Toast.LENGTH_SHORT).show()
                }
            }
        } catch (_: Exception) {}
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
