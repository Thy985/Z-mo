package com.zcode.mobile

import android.content.Context
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * 会话快照存储：Dart 侧把整个会话列表编码为 JSON，这里按单键写入 SharedPreferences。
 *
 * B1 只做本地单机持久化，量级是几十条会话、每条几十个消息块；整份 JSON 写入足够，
 * 避免为对话历史引入数据库或新依赖。流式回答由 Dart 侧去抖保存，落到这里不截断。
 */
class SessionStore(context: Context) {
    companion object {
        const val CHANNEL = "zmo/sessions"
        private const val PREFS = "zmo_sessions"
        private const val KEY = "sessions.v1"
    }

    private val prefs = context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "read" -> result.success(prefs.getString(KEY, null))
            "write" -> {
                val json = (call.arguments as? Map<*, *>)?.get("json") as? String
                if (json.isNullOrEmpty()) {
                    result.error("bad_args", "json is required", null)
                    return
                }
                prefs.edit().putString(KEY, json).apply()
                result.success(true)
            }
            "clear" -> {
                prefs.edit().remove(KEY).apply()
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }
}
