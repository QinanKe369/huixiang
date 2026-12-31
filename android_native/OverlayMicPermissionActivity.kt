package com.huixiang.huixiang

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.widget.Toast

/**
 * 透明权限申请跳板：供悬浮侧边栏在未授权麦克风时直接弹出系统授权框（无需先跳回 App 设置页）。
 */
class OverlayMicPermissionActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= 23 &&
            checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            try {
                requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), 7722)
            } catch (e: Exception) {
                Toast.makeText(this, "弹出授权框失败，请到系统设置里开启麦克风权限", Toast.LENGTH_LONG).show()
                finish()
            }
        } else {
            Toast.makeText(this, "麦克风权限已开启，点侧边栏「● 录音」即可", Toast.LENGTH_SHORT).show()
            finish()
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == 7722) {
            val ok = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
            Toast.makeText(this,
                if (ok) "麦克风已授权，回到面板点「● 录音」即可" else "未获得麦克风权限，可在系统设置里手动开启",
                Toast.LENGTH_LONG).show()
            try {
                val p = applicationContext.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                val cur = p.getLong("flutter.native_rev", 0L)
                p.edit().putLong("flutter.native_rev", cur + 1).apply()
            } catch (_: Exception) {}
            Handler(Looper.getMainLooper()).postDelayed({ try { finish() } catch (_: Exception) {} }, 400)
        }
    }
}
