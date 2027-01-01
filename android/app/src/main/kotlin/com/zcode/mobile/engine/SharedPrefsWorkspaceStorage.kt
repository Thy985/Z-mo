package com.zcode.mobile.engine

import android.content.Context

/** 工作区当前名/隐藏列表的 SharedPreferences 实现；与 SessionStore.kt 完全独立。 */
internal class SharedPrefsWorkspaceStorage(context: Context) : WorkspaceStorage {
    private val prefs = context.applicationContext.getSharedPreferences(
        "zmo_workspace",
        Context.MODE_PRIVATE,
    )

    override fun get(key: String): String? = prefs.getString(key, null)

    override fun put(key: String, value: String) {
        prefs.edit().putString(key, value).commit()
    }

    override fun remove(key: String) {
        prefs.edit().remove(key).commit()
    }
}
