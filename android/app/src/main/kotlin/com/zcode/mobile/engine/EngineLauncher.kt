package com.zcode.mobile.engine

import android.content.Context
import android.util.Log
import org.json.JSONObject
import java.io.File
import java.io.RandomAccessFile
import java.net.InetSocketAddress
import java.net.Socket
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** L0 健康结果：status.json 里 state=ready 且只监听 127.0.0.1。 */
internal data class EngineHealth(val host: String, val port: Int, val pid: Int, val version: String)

/** 启动失败分类：端口冲突值得换端口重试，其它失败直接进异常。 */
internal class EngineStartException(
    message: String,
    val reasonCode: String = EngineReason.START_FAILED,
    val portConflict: Boolean = false,
) : IllegalStateException(message)

/** status.json 里与生命周期/后台策略相关的实时字段。 */
internal data class EngineRuntimeStatus(
    val state: String,
    val host: String?,
    val port: Int?,
    val runningTaskCount: Int,
    val lastExitReason: String?,
)

/**
 * E2：在 PRoot 里启动官方 Server CLI 并做 L0 健康检查。
 *
 * 为什么是这套参数：
 * - `libproot.so` 必须从 nativeLibraryDir 执行（filesDir 直接 exec 被内核拒绝，G1 结论）；
 * - 把 filesDir 按同路径 bind 进 rootfs，运行时目录在宿主与 guest 里是同一个绝对路径，
 *   current.json 的 releaseDir、status.json 的位置都不用做路径翻译；
 * - `serve --prepare-credentials` 让 CLI 先准备凭据密钥文件，否则 Core 启动即报
 *   "Remote credential storage unavailable"（宿主实测结论）；
 * - `ZCODE_SERVER_SKIP_SERVICE_REGISTRATION=1`：手机端没有 systemd/launchd，只能走前台 supervisor。
 *
 * 诊断：Core 的 stdio 被官方 supervisor 设成 ignore，崩溃时看不到原因。这里通过
 * `NODE_OPTIONS=--require <core-tap.cjs>` 在 supervisor/core 两个进程内做 stdout/stderr 落盘 +
 * 环境审计，再由本类的 tail 线程实时转进 logcat（tag ZmoEngine）。
 */
internal class EngineLauncher(
    private val context: Context,
    private val root: File,
    private val rootfs: File,
    private val release: InstalledRelease,
    private val log: (String) -> Unit,
    private val forcedPort: Int? = null,
) {
    companion object {
        private const val TAG = "ZmoEngine"
        private const val POLL_INTERVAL_MS = 400L
        private const val TAIL_INTERVAL_MS = 300L
        private const val TAIL_LINES = 200
        private const val LOG_EVENT_LIMIT = 2000
    }

    private var process: Process? = null

    /** 最近一次就绪端口：停止时用它确认端口真的释放，而不是只看 proot 主进程是否退出。 */
    @Volatile
    private var healthPort: Int? = null
    private val tail = ArrayDeque<String>()
    private val tailing = AtomicBoolean(true)
    private val forwarded = java.util.concurrent.atomic.AtomicInteger(0)

    val isRunning: Boolean get() = process?.isAlive == true

    /** 官方 Supervisor 自愈后 Core 可能换端口；停止时按新端口做释放确认。 */
    fun adoptPort(port: Int) {
        if (port > 0) healthPort = port
    }

    fun start(timeoutMillis: Long = 240_000L): EngineHealth {
        if (isRunning) throw IllegalStateException("引擎已在运行")
        // Agent 以当前会话工作目录为 cwd；确保当前工作区存在（默认目录仍维护 README）。
        EnginePaths.ensureCurrentWorkspace(context)
        val runDir = File(root, "run").apply { mkdirs() }
        val statusFile = File(runDir, "status.json")
        val baselineUpdatedAt = readStatus(statusFile)?.optLong("updatedAt") ?: 0L

        val coreLog = CoreLogTap.prepare(root)
        log("[start] Core 日志: ${coreLog.absolutePath}")
        log("[start] 本机端口: ${forcedPort?.let { "127.0.0.1:$it" } ?: "由 Core 随机分配（仍限回环）"}")

        importProviderConfig()

        val argv = buildArgv()
        log("[start] ${argv.joinToString(" ")}")
        // Bash 工具会用 guest 里的 /usr/bin/bash 起 shell：先把实际解压结果记进日志，
        // 下次出现 spawn ENOENT 时能直接区分「文件缺失」和「spawn 的 cwd 不存在」。
        val guestBins = listOf("usr/bin/bash", "usr/bin/sh", "usr/bin/ls", "usr/bin/cat", "usr/bin/echo")
        val missingBins = guestBins.filterNot { File(rootfs, it).exists() }
        val binAudit = "guestBins=${guestBins.size - missingBins.size}/${guestBins.size}" +
            (if (missingBins.isEmpty()) "" else " 缺失=${missingBins.joinToString(",")}")
        log(
            "[start] 审计: prepare-credentials=${if (argv.contains("--prepare-credentials")) "yes" else "NO"} " +
                "skip-service-registration=yes serverRoot=${root.absolutePath} " +
                "rootfs=${rootfs.absolutePath} release=${release.releaseId} $binAudit",
        )

        val builder = ProcessBuilder(argv).directory(context.filesDir).redirectErrorStream(true)
        builder.environment().clear()
        builder.environment().putAll(buildEnv(coreLog))
        val process = builder.start()
        this.process = process
        log("[start] proot 已启动")

        val reader = Thread({ pump(process) }, "zmo-engine-log")
        reader.isDaemon = true
        reader.start()

        val tailThread = Thread({ tailCoreLog(coreLog) }, "zmo-core-tail")
        tailThread.isDaemon = true
        tailThread.start()

        val startedAt = System.currentTimeMillis()
        while (System.currentTimeMillis() - startedAt < timeoutMillis) {
            val status = readStatus(statusFile)
            if (status != null && status.optLong("updatedAt") > baselineUpdatedAt) {
                val state = status.optString("state")
                if (state == "ready") {
                    val host = status.optString("host", LoopbackPorts.HOST)
                    if (host != LoopbackPorts.HOST) {
                        throw EngineStartException(
                            "Server Core 监听了非回环地址 $host，已中止",
                            EngineReason.NON_LOOPBACK_BIND,
                        )
                    }
                    val port = status.optInt("port")
                    if (port <= 0) {
                        throw EngineStartException("status.json 报 ready 但端口无效: $port")
                    }
                    if (forcedPort != null && forcedPort != port) {
                        log("[start] 警告：期望端口 $forcedPort，Core 实际绑定 $port（仍为回环随机端口）")
                    }
                    val health = EngineHealth(
                        host = host,
                        port = port,
                        pid = status.optInt("pid"),
                        version = status.optString("version"),
                    )
                    healthPort = port
                    log("[start] L0 通过: $host:$port version=${health.version}")
                    return health
                }
                if (state == "crash-loop-stopped" || state == "stopped" || state == "crashed") {
                    val reason = status.optString("lastExitReason")
                    val detail = "引擎未能就绪: state=$state $reason${diagSuffix()}"
                    throw EngineStartException(
                        detail,
                        EngineReason.START_FAILED,
                        portConflict = LoopbackPorts.looksLikePortConflict("$reason $detail"),
                    )
                }
            }
            if (!process.isAlive) {
                val detail = "引擎进程退出（code=${process.exitValue()}）${diagSuffix()}"
                throw EngineStartException(
                    detail,
                    EngineReason.START_FAILED,
                    portConflict = LoopbackPorts.looksLikePortConflict(detail),
                )
            }
            Thread.sleep(POLL_INTERVAL_MS)
        }
        throw EngineStartException("等待 L0 健康超时 ${timeoutMillis / 1000}s${diagSuffix()}")
    }

    /** 只读 status.json：completion/controller 用它看 runningTaskCount，不修改引擎。 */
    fun readRuntimeStatus(): EngineRuntimeStatus? {
        val status = readStatus(File(File(root, "run"), "status.json")) ?: return null
        return EngineRuntimeStatus(
            state = status.optString("state"),
            host = status.optString("host").takeIf { it.isNotEmpty() },
            port = if (status.isNull("port")) null else status.optInt("port").takeIf { it > 0 },
            runningTaskCount = status.optInt("runningTaskCount", 0),
            lastExitReason = status.optString("lastExitReason").takeIf { it.isNotEmpty() },
        )
    }

    fun stop() {
        tailing.set(false)
        val process = process ?: return
        this.process = null
        val rootPid = ProcessTree.findChild(android.os.Process.myPid(), "libproot.so") ?: -1
        val children = if (rootPid > 0) runCatching { ProcessTree.descendants(rootPid) }.getOrDefault(emptyList()) else emptyList()
        log("[stop] 结束引擎进程树 pid=$rootPid，子进程 ${children.size} 个")

        // 先子后父发 SIGTERM，让 node 有机会关闭端口；proot 先死会把子进程留给 init 收养。
        for (pid in children.asReversed()) runCatching { android.os.Process.sendSignal(pid, 15) }
        if (rootPid > 0) runCatching { android.os.Process.sendSignal(rootPid, 15) }
        if (!process.waitFor(3, TimeUnit.SECONDS)) {
            process.destroy()
            process.waitFor(2, TimeUnit.SECONDS)
        }
        if (process.isAlive) process.destroyForcibly()

        // SIGTERM 不生效的残留（含已被收养的）直接 SIGKILL，再按端口做最终判据。
        val survivors = children.filter { ProcessTree.isAlive(it) }
        survivors.forEach { pid ->
            log("[stop] 强制结束残留子进程 pid=$pid")
            runCatching { android.os.Process.killProcess(pid) }
        }
        process.waitFor(2, TimeUnit.SECONDS)

        val port = healthPort
        healthPort = null
        if (rootPid <= 0) {
            log("[stop] 未找到 proot 子进程，直接按 cmdline 兜底清理")
            killByEngineCmdline(port ?: 0)
        } else if (port != null && port > 0) {
            val closed = waitPortClosed(port, 8_000)
            log(if (closed) "[stop] 端口 $port 已释放" else "[stop] 警告：端口 $port 仍被占用，开始兜底清理")
            if (!closed) killByEngineCmdline(port)
        }
    }

    /** TCP 连得上就说明还有进程在 LISTEN；不能只依赖进程退出。 */
    private fun isPortOpen(port: Int): Boolean = runCatching {
        Socket().use { it.connect(InetSocketAddress("127.0.0.1", port), 200) }
    }.isSuccess

    private fun waitPortClosed(port: Int, timeoutMillis: Long): Boolean {
        val deadline = System.currentTimeMillis() + timeoutMillis
        while (System.currentTimeMillis() < deadline) {
            if (!isPortOpen(port)) return true
            Thread.sleep(200)
        }
        return !isPortOpen(port)
    }

    /**
     * 兜底：端口仍被占用时按 cmdline 找本应用目录下启动的引擎进程（server-cli / server-core / agent），
     * 只能命中同一 uid 且带我们 root 路径的进程，不会误杀别的应用。
     */
    private fun killByEngineCmdline(port: Int) {
        val markers = listOf(root.absolutePath, "server-cli.js", "server-core.js", "zcode.cjs")
        var killed = 0
        File("/proc").listFiles()?.forEach { dir ->
            val pid = dir.name.toIntOrNull() ?: return@forEach
            if (pid == android.os.Process.myPid()) return@forEach
            val cmdline = runCatching {
                File(dir, "cmdline").readBytes().toString(Charsets.UTF_8)
            }.getOrNull() ?: return@forEach
            if (cmdline.isBlank() || markers.none { cmdline.contains(it) }) return@forEach
            log("[stop] 端口 $port 兜底结束 pid=$pid ${cmdline.replace('\u0000', ' ').trim().take(120)}")
            runCatching { android.os.Process.killProcess(pid) }
            killed++
        }
        log("[stop] 兜底清理 $killed 个残留进程")
    }

    /**
     * 把 run/ 下的诊断文件复制到外部应用目录（`/sdcard/Android/data/<pkg>/files/zmo-diag`），
     * 非 debuggable 包也能用 `adb pull` 拿到；返回目录路径，失败返回 null。
     */
    fun exportDiagnostics(): String? {
        val external = context.getExternalFilesDir(null) ?: return null
        val dir = File(external, "zmo-diag").apply { mkdirs() }
        val sources = listOf(
            File(root, "run/${CoreLogTap.LOG_NAME}") to "core.log",
            File(root, "run/status.json") to "status.json",
            File(root, "current.json") to "current.json",
            File(root, "install.json") to "install.json",
        )
        var copied = 0
        for ((source, name) in sources) {
            if (!source.isFile) continue
            try {
                source.copyTo(File(dir, name), overwrite = true)
                copied++
            } catch (e: Exception) {
                Log.w(TAG, "导出 $name 失败: ${e.message}")
            }
        }
        return if (copied > 0) dir.absolutePath else null
    }

    /**
     * BYOK 导入：把外部应用目录里的 `provider_config.json` 同步到官方读取位置
     * `{dataBaseDir}/.zcode/v2/provider_config.json`，内容相同则不动。
     *
     * 这样 release 包也能用 `adb push` 投递模型凭据（外部应用目录无需 run-as），
     * 日志只记录路径与字节数，绝不打 apiKey。
     */
    private fun importProviderConfig() {
        // 应用内保存过配置就以它为准：外部导入只作为兜底，避免每次启动把界面里保存的覆盖回去。
        if (com.zcode.mobile.ByokStore(context).hasInAppConfig()) {
            log("[start] 已存在应用内模型配置，跳过 /sdcard 导入")
            return
        }
        val source = context.getExternalFilesDir(null)?.let { File(File(it, "zmo-provider"), "provider_config.json") }
        if (source == null || !source.isFile) return
        val v2 = File(File(root, ".zcode"), "v2")
        val target = File(v2, "provider_config.json")
        val bytes = source.readBytes()
        if (target.isFile && target.readBytes().contentEquals(bytes)) {
            log("[start] 模型配置与已导入的一致，跳过")
            return
        }
        if (!v2.isDirectory && !v2.mkdirs()) {
            log("[start] 无法创建 ${v2.absolutePath}，模型配置未导入")
            return
        }
        val temporary = File(v2, "provider_config.json.tmp")
        temporary.writeBytes(bytes)
        if (!temporary.renameTo(target)) {
            temporary.delete()
            log("[start] 模型配置导入失败（rename）")
            return
        }
        log("[start] 已导入模型配置：${bytes.size} 字节 → ${target.absolutePath}")
    }

    /** proot 自身的运行环境：与账号登录共用 [ProotSpec]，禁止各自手拼。 */
    private fun buildEnv(coreLog: File): Map<String, String> {
        val nativeDir = context.applicationInfo.nativeLibraryDir
        // ProotSpec 只算路径；目录仍需在这里确保存在。
        File(context.filesDir, "tmp").mkdirs()
        File(context.filesDir, "l2s").mkdirs()
        val base = ProotSpec.baseEnv(
            nativeDir = nativeDir,
            filesDir = context.filesDir.absolutePath,
            androidRoot = System.getenv("ANDROID_ROOT") ?: "/system",
            androidData = System.getenv("ANDROID_DATA") ?: "/data",
        )
        val shim = File(File(root, "run"), CoreLogTap.SHIM_NAME).absolutePath
        return ProotSpec.engineEnv(
            base = base,
            serverRoot = root.absolutePath,
            coreLogPath = coreLog.absolutePath,
            nodeOptions = "--require $shim",
            forcedPort = forcedPort,
        ).also { log("[start] env=${it.keys.sorted().joinToString(",")}") }
    }

    private fun buildArgv(): List<String> {
        val nativeDir = context.applicationInfo.nativeLibraryDir
        val filesDir = context.filesDir.absolutePath
        return ProotSpec.baseArgv(nativeDir, filesDir, rootfs.absolutePath) + listOf(
            release.nodeBinary.absolutePath,
            release.cliEntry.absolutePath,
            "serve",
            "--prepare-credentials",
            "--server-root",
            root.absolutePath,
        )
    }

    private fun pump(process: Process) {
        try {
            process.inputStream.bufferedReader().useLines { lines ->
                lines.forEach { line ->
                    synchronized(tail) {
                        tail.addLast(line)
                        while (tail.size > TAIL_LINES) tail.removeFirst()
                    }
                    Log.i(TAG, line)
                    log(line)
                }
            }
        } catch (e: Throwable) {
            Log.w(TAG, "日志管道中断: ${e.message}")
        }
    }

    /** 跟随 core.log：supervisor / core 两个进程写的 stderr/stdout 都从这里进 logcat。 */
    private fun tailCoreLog(file: File) {
        var position = 0L
        while (tailing.get()) {
            try {
                if (file.isFile && file.length() > position) {
                    RandomAccessFile(file, "r").use { handle ->
                        handle.seek(position)
                        while (true) {
                            val raw = handle.readLine() ?: break
                            position = handle.filePointer
                            val line = String(raw.toByteArray(Charsets.ISO_8859_1), Charsets.UTF_8)
                            if (line.isBlank()) continue
                            Log.i(TAG, "[core] $line")
                            if (forwarded.getAndIncrement() < LOG_EVENT_LIMIT) log("[core] $line")
                        }
                    }
                }
                Thread.sleep(TAIL_INTERVAL_MS)
            } catch (e: InterruptedException) {
                return
            } catch (e: Throwable) {
                Log.w(TAG, "跟随 core.log 失败: ${e.message}")
                Thread.sleep(TAIL_INTERVAL_MS)
            }
        }
    }

    private fun diagSuffix(): String {
        val exported = exportDiagnostics()
        val lines = synchronized(tail) { tail.toList() }
        val coreTail = recentCoreLog()
        val hint = if (exported != null) {
            "；诊断已导出: $exported（adb pull 该目录，core.log 含 Core stderr/异常栈）"
        } else {
            "；诊断导出失败，改看 logcat tag $TAG 的 [core] 行"
        }
        val proot = if (lines.isEmpty()) "" else "；proot 最后输出: " + lines.takeLast(6).joinToString(" | ")
        val core = if (coreTail.isEmpty()) "" else "；core 最后输出: $coreTail"
        return hint + proot + core
    }

    /** 只读 core.log 尾部，用来识别 EADDRINUSE 这类只在 Core 里的失败原因。 */
    private fun recentCoreLog(maxBytes: Long = 4_096): String {
        val file = CoreLogTap.logFile(root)
        if (!file.isFile) return ""
        return runCatching {
            RandomAccessFile(file, "r").use { handle ->
                val length = handle.length()
                val start = (length - maxBytes).coerceAtLeast(0)
                handle.seek(start)
                val bytes = ByteArray((length - start).toInt())
                handle.readFully(bytes)
                String(bytes, Charsets.UTF_8)
                    .lineSequence()
                    .filter { it.isNotBlank() }
                    .toList()
                    .takeLast(4)
                    .joinToString(" | ")
            }
        }.getOrDefault("")
    }

    private fun readStatus(file: File): JSONObject? {
        if (!file.isFile) return null
        return try {
            JSONObject(file.readText())
        } catch (e: Exception) {
            // status.json 用"临时文件 + rename"写入，读到半截属于正常竞争，下一轮再试。
            null
        }
    }
}
