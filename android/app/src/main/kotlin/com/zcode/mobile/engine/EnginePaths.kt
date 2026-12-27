package com.zcode.mobile.engine

import android.content.Context
import java.io.File

/**
 * Server root 的唯一定义处。
 *
 * 安装（写 install.json / current.json）、启动（`--server-root` 与 `ZCODE_SERVER_ROOT` 等环境变量）
 * 必须拿到**同一个字符串**：官方 Core 用 `ownership.canonicalServerRoot !== realpath(serverRoot)`
 * 做字符串比较，任何一处换成 realpath/其它拼法都会被判成 "ownership root mismatch"。
 */
internal object EnginePaths {
    private const val SERVER_DIR = "zcode-server"

    fun serverRoot(context: Context): File = File(context.filesDir, SERVER_DIR)

    /**
     * 默认会话工作目录：官方 `getConversationWorkspaceDir()` 同款（`{dataBaseDir}/.zcode/workspace/default`）。
     * Agent 以它为 cwd 运行，L2 客户端也用它作为 workspacePath。
     */
    fun workspaceDir(context: Context): File =
        File(File(serverRoot(context), ".zcode"), "workspace/default")
}
