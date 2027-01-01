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

    /** 工作区根：仅允许在其下选择/新建工作区（PRoot 只 bind filesDir，根外 guest 不可见）。 */
    fun workspaceRoot(context: Context): File =
        File(File(serverRoot(context), ".zcode"), "workspace")

    /** 工作区持久化存储：与 SessionStore 无关的新 prefs 文件，只存根内相对名。 */
    fun workspaceManager(context: Context): WorkspaceManager = WorkspaceManager(
        root = workspaceRoot(context),
        storage = SharedPrefsWorkspaceStorage(context),
    )

    /** 当前生效工作区（冷启动校验失效时回退默认并写回）。 */
    fun currentWorkspace(context: Context): File = File(workspaceManager(context).current().path)

    /** 确保当前工作区目录存在；默认目录仍由 ensureWorkspace 维护 README，自建目录只 mkdirs。 */
    fun ensureCurrentWorkspace(context: Context): File {
        val manager = workspaceManager(context)
        val current = manager.current()
        val dir = File(current.path)
        if (current.isDefault) return ensureWorkspace(context)
        if (!dir.isDirectory) dir.mkdirs()
        return dir
    }

    /**
     * 确保默认工作区可用：目录存在，并放一个最小 README.md。
     *
     * 官方非项目会话共享这个目录，但首次创建时是空的，模型/工具（Read README.md）会直接报
     * "File does not exist"。这里只做最小初始化，不覆盖已有内容。
     */
    fun ensureWorkspace(context: Context): File = ensureWorkspaceAt(workspaceDir(context))

    /** 默认工作区目录初始化（纯文件逻辑，便于单测）：只在缺失/空 README 时写入，不覆盖已有内容。 */
    internal fun ensureWorkspaceAt(dir: File): File {
        dir.mkdirs()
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
