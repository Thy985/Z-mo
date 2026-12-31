package com.zcode.mobile.engine

/**
 * proot 启动环境的唯一构造处：引擎与账号登录必须完全一致。
 *
 * 这些变量（尤其 `PROOT_LOADER` / `PROOT_TMP_DIR` / `PROOT_L2S_DIR` / `PROOT_NO_SECCOMP`）
 * 是 proot 自己 execve guest 程序的前提；少了任何一个，guest 侧都会表现成
 * `.../runtime/node: No such file or directory`。抽成纯函数（不碰 Android API）便于单测。
 */
internal object ProotSpec {
    const val PROOT_LOADER_NAME = "libproot-loader.so"
    const val PROOT_LIBRARY_NAME = "libproot.so"

    /**
     * Android guest/宿主路径恒为 POSIX 绝对路径；纯字符串拼接避免 Windows 宿主
     * 上 File.absolutePath 把 `/data/...` 改写成 `D:\data\...`，不改变 Android 行为。
     */
    private fun posixJoin(dir: String, name: String): String =
        if (dir.endsWith('/')) "$dir$name" else "$dir/$name"

    /** proot 自身与 guest 共用的基础环境（宿主 key 集合固定）。 */
    fun baseEnv(
        nativeDir: String,
        filesDir: String,
        androidRoot: String,
        androidData: String,
    ): LinkedHashMap<String, String> {
        val tmp = posixJoin(filesDir, "tmp")
        val link2Symlink = posixJoin(filesDir, "l2s")
        return linkedMapOf(
            "PATH" to "/system/bin:/system/xbin:/usr/local/bin:/usr/bin:/bin",
            "TMPDIR" to tmp,
            "ANDROID_ROOT" to androidRoot,
            "ANDROID_DATA" to androidData,
            "LD_LIBRARY_PATH" to nativeDir,
            "PROOT_LOADER" to posixJoin(nativeDir, PROOT_LOADER_NAME),
            "PROOT_TMP_DIR" to tmp,
            "PROOT_L2S_DIR" to link2Symlink,
            "PROOT_NO_SECCOMP" to "1",
        )
    }

    /**
     * proot 的固定参数（到 binds 为止，不含 guest 程序及其参数）。
     * `-b filesDir` 是同路径 bind：宿主 files 目录在 guest 里路径不变，node 绝对路径可直接 execve。
     *
     * `--kill-on-exit` 是应用进程被系统结束时避免 guest 继续裸跑的兜底；SIGKILL 下 Java 清理
     * 无法执行，只能依赖该标志与系统回收应用进程组。双 fork 守护进程等极端场景仍是边界。
     */
    fun baseArgv(nativeDir: String, filesDir: String, rootfs: String): List<String> = listOf(
        posixJoin(nativeDir, PROOT_LIBRARY_NAME),
        "--kill-on-exit",
        "--link2symlink",
        "-0",
        "-r",
        rootfs,
        "-w",
        "/",
        "-b",
        "/dev",
        "-b",
        "/proc",
        "-b",
        "/sys",
        "-b",
        filesDir,
    )

    /** 引擎 guest 环境：在 base 上补 ZCode 运行参数与 Core 日志 shim。 */
    fun engineEnv(
        base: Map<String, String>,
        serverRoot: String,
        coreLogPath: String,
        nodeOptions: String,
        forcedPort: Int? = null,
    ): LinkedHashMap<String, String> = LinkedHashMap(base).apply {
        put("HOME", "/root")
        put("TERM", "dumb")
        put("ZCODE_DATA_BASE_DIR", serverRoot)
        put("ZCODE_SERVER_ROOT", serverRoot)
        put("ZCODE_SERVER_SKIP_SERVICE_REGISTRATION", "1")
        put("ZMO_CORE_LOG", coreLogPath)
        put("NODE_OPTIONS", nodeOptions)
        // Core 默认 listen(0, "127.0.0.1")；由宿主先挑好回环端口，再让 core-tap 强制绑定。
        if (forcedPort != null) put("ZMO_FORCE_PORT", forcedPort.toString())
    }

    /** 登录 guest 环境：与引擎同一份 base，额外指定凭据与个人配置路径。 */
    fun loginEnv(
        base: Map<String, String>,
        serverRoot: String,
        credentialsFile: String,
        personalConfigFile: String,
    ): LinkedHashMap<String, String> = LinkedHashMap(base).apply {
        put("HOME", "/root")
        put("TERM", "dumb")
        put("ZCODE_DATA_BASE_DIR", serverRoot)
        put("ZCODE_SERVER_ROOT", serverRoot)
        put("ZCODE_CREDENTIALS_FILE", credentialsFile)
        put("ZCODE_PERSONAL_PROVIDER_CONFIG_FILE", personalConfigFile)
        put("ZCODE_SERVER_SKIP_SERVICE_REGISTRATION", "1")
    }

    /** 引擎与登录都必须具备的 proot 环境 key（单测用）。 */
    val REQUIRED_ENV_KEYS: Set<String> = setOf(
        "PATH",
        "TMPDIR",
        "ANDROID_ROOT",
        "ANDROID_DATA",
        "LD_LIBRARY_PATH",
        "PROOT_LOADER",
        "PROOT_TMP_DIR",
        "PROOT_L2S_DIR",
        "PROOT_NO_SECCOMP",
    )
}
