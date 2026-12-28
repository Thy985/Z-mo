package com.zcode.mobile

import android.content.Context
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * 外观偏好存储：沿用首启/设备检查的 SharedPreferences 习惯，Dart 只表达语义。
 *
 * 键为 `appearance.style / themeMode / glass / glassExplicit / fontScale / reduceMotion`；
 * 读取返回全部键值，Dart 侧逐项容错解析，新增字段不影响旧版本回滚。
 */
class AppearanceStore(private val context: Context) {
    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "read" -> result.success(prefs().all)
            "write" -> {
                val values = call.arguments as? Map<*, *>
                if (values == null) {
                    result.error("bad_args", "write 需要 Map 参数", null)
                    return
                }
                val editor = prefs().edit()
                values.forEach { (key, value) ->
                    if (key !is String) return@forEach
                    when (value) {
                        is String -> editor.putString(key, value)
                        is Boolean -> editor.putBoolean(key, value)
                        is Int -> editor.putInt(key, value)
                        is Long -> editor.putLong(key, value)
                        is Float -> editor.putFloat(key, value)
                        is Double -> editor.putFloat(key, value.toFloat())
                        null -> editor.remove(key)
                    }
                }
                editor.apply()
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun prefs() = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    companion object {
        const val CHANNEL = "zmo/appearance"
        private const val PREFS = "zmo_appearance"
    }
}
