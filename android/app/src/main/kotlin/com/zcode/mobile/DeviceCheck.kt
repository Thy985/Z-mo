package com.zcode.mobile

import android.app.ActivityManager
import android.content.Context
import android.os.Build
import android.os.StatFs
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * 首启引导与设备检查的原生侧：只提供系统事实和完成标记，判定阈值在 Dart（可单测）。
 *
 * 存储取应用私有目录所在分区的可用字节：rootfs 与运行时都解压到这里，
 * 用 `/data` 总量会给出过于乐观的结论。
 */
class DeviceCheck(private val context: Context) {
    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "facts" -> result.success(facts())
            "isOnboarded" -> result.success(prefs().getBoolean(KEY_ONBOARDED, false))
            "markOnboarded" -> {
                prefs().edit().putBoolean(KEY_ONBOARDED, true).apply()
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun facts(): Map<String, Any> {
        val stat = StatFs(context.filesDir.absolutePath)
        val memory = ActivityManager.MemoryInfo()
        val manager = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        manager.getMemoryInfo(memory)
        return mapOf(
            "sdkInt" to Build.VERSION.SDK_INT,
            "abis" to Build.SUPPORTED_ABIS.toList(),
            "availableBytes" to stat.availableBytes,
            "totalMemBytes" to memory.totalMem,
        )
    }

    private fun prefs() = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    companion object {
        const val CHANNEL = "zmo/device"
        private const val PREFS = "zmo_onboarding"
        private const val KEY_ONBOARDED = "onboarded"
    }
}
