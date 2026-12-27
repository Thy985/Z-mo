package com.zcode.mobile.engine

import android.content.Context
import android.util.Log
import org.json.JSONObject
import java.io.File
import java.io.RandomAccessFile
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** L0 健康结果：status.json 里 state=ready 且端口有效。 */
internal data class EngineHealth(val port: Int, val pid: Int, val version: String)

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
) {
    companion object {
        private const val TAG = "ZmoEngine"
        private const val POLL_INTERVAL_MS = 400L
        private const val TAIL_INTERVAL_MS = 300L
        private const val TAIL_LINES = 200
        private const val LOG_EVENT_LIMIT = 2000
    }

    private var process: Process? = null
    private val tail = ArrayDeque<String>()
    private val tailing = AtomicBoolean(true)
    private val forwarded = java.util.concurrent.atomic.AtomicInteger(0)

    val isRunning: Boolean get() = process?.isAlive == true

    fun start(timeoutMillis: Long = 240_000L): EngineHealth {
        if (isRunning) throw IllegalStateException("引擎已在运行")
        // Agent 以默认会话工作目录为 cwd；先建好，避免首次 createSession 因 cwd 不存在失败。
        EnginePaths.workspaceDir(context).mkdirs()
        val runDir = File(root, "run").apply { mkdirs() }
        val statusFile = File(runDir, "status.json")
        val baselineUpdatedAt = readStatus(statusFile)?.optLong("updatedAt") ?: 0L

        val coreLog = CoreLogTap.prepare(root)
        log("[start] Core 日志: ${coreLog.absolutePath}")

        importProviderConfig()

        val argv = buildArgv(coreLog)
        log("[start] ${argv.joinToString(" ")}")
        log(
            "[start] 审计: prepare-credentials=${if (argv.contains("--prepare-credentials")) "yes" else "NO"} " +
                "skip-service-registration=yes serverRoot=${root.absolutePath} " +
                "rootfs=${rootfs.absolutePath} release=${release.releaseId}",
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
                    val port = status.optInt("port")
                    if (port <= 0) throw IllegalStateException("status.json 报 ready 但端口无效: $port")
                    val health = EngineHealth(
                        port = port,
                        pid = status.optInt("pid"),
                        version = status.optString("version"),
                    )
                    log("[start] L0 通过: ${status.optString("host")}:$port version=${health.version}")
                    return health
                }
                if (state == "crash-loop-stopped" || state == "stopped" || state == "crashed") {
                    throw IllegalStateException(
                        "引擎未能就绪: state=$state ${status.optString("lastExitReason")}${diagSuffix()}",
                    )
                }
            }
            if (!process.isAlive) {
                throw IllegalStateException(
                    "引擎进程退出（code=${process.exitValue()}）${diagSuffix()}",
                )
            }
            Thread.sleep(POLL_INTERVAL_MS)
        }
        throw IllegalStateException("等待 L0 健康超时 ${timeoutMillis / 1000}s${diagSuffix()}")
    }

    fun stop() {
        tailing.set(false)
        val process = process ?: return
        log("[stop] 结束引擎进程")
        process.destroy()
        if (!process.waitFor(10, TimeUnit.SECONDS)) process.destroyForcibly()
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

    /** proot 自身的运行环境：它需要 nativeLibraryDir 里的 loader 与 libtalloc。 */
    private fun buildEnv(coreLog: File): Map<String, String> {
        val nativeDir = context.applicationInfo.nativeLibraryDir
        val tmp = File(context.filesDir, "tmp").apply { mkdirs() }
        val link2Symlink = File(context.filesDir, "l2s").apply { mkdirs() }
        return mapOf(
            "PATH" to "/system/bin:/system/xbin",
            "TMPDIR" to tmp.absolutePath,
            "ANDROID_ROOT" to (System.getenv("ANDROID_ROOT") ?: "/system"),
            "ANDROID_DATA" to (System.getenv("ANDROID_DATA") ?: "/data"),
            "PROOT_LOADER" to File(nativeDir, "libproot-loader.so").absolutePath,
            "LD_LIBRARY_PATH" to nativeDir,
            "PROOT_TMP_DIR" to tmp.absolutePath,
            "PROOT_L2S_DIR" to link2Symlink.absolutePath,
            "PROOT_NO_SECCOMP" to "1",
            "ZMO_CORE_LOG" to coreLog.absolutePath,
        )
    }

    private fun buildArgv(coreLog: File): List<String> {
        val nativeDir = context.applicationInfo.nativeLibraryDir
        val filesDir = context.filesDir.absolutePath
        val shim = File(File(root, "run"), CoreLogTap.SHIM_NAME).absolutePath
        return listOf(
            File(nativeDir, "libproot.so").absolutePath,
            "--kill-on-exit",
            "--link2symlink",
            "-0",
            "-r",
            rootfs.absolutePath,
            "-w",
            "/",
            "-b",
            "/dev",
            "-b",
            "/proc",
            "-b",
            "/sys",
            // 同路径 bind：宿主 /data/.../files 在 guest 里仍是 /data/.../files
            "-b",
            filesDir,
            "/usr/bin/env",
            "-i",
            "HOME=/root",
            "PATH=/usr/local/bin:/usr/bin:/bin",
            "TERM=dumb",
            "TMPDIR=/tmp",
            "ZCODE_DATA_BASE_DIR=${root.absolutePath}",
            "ZCODE_SERVER_ROOT=${root.absolutePath}",
            "ZCODE_SERVER_SKIP_SERVICE_REGISTRATION=1",
            "ZMO_CORE_LOG=${coreLog.absolutePath}",
            // Core 的 stdio 被 supervisor 设成 ignore，只能从进程内预载脚本落盘
            "NODE_OPTIONS=--require $shim",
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
        val hint = if (exported != null) {
            "；诊断已导出: $exported（adb pull 该目录，core.log 含 Core stderr/异常栈）"
        } else {
            "；诊断导出失败，改看 logcat tag $TAG 的 [core] 行"
        }
        if (lines.isEmpty()) return hint
        return hint + "；proot 最后输出: " + lines.takeLast(6).joinToString(" | ")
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
