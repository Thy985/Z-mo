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

    /**
     * 确保默认工作区可用：目录存在，并放一个最小 README.md。
     *
     * 官方非项目会话共享这个目录，但首次创建时是空的，模型/工具（Read README.md）会直接报
     * "File does not exist"。这里只做最小初始化，不覆盖已有内容。
     */
    fun ensureWorkspace(context: Context): File {
        val dir = workspaceDir(context).apply { mkdirs() }
        val readme = File(dir, "README.md")
        if (!readme.isFile || readme.length() == 0L) {
            readme.writeText(
                """
                # ZMO 工作区

                这是手机端 Agent 的默认会话工作目录（非项目对话共享）。
                文件工具与 Bash 的相对路径都以本目录为根。

                - 可以在此新建/编辑文件做验证；
                - 停止并重启引擎不会清空本目录。
                """.trimIndent() + "\n",
                Charsets.UTF_8,
            )
        }
        return dir
    }
}
