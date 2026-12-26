package com.zcode.mobile.engine

import android.content.Context
import android.util.Log
import org.json.JSONObject
import java.io.File
import java.util.concurrent.TimeUnit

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
        private const val TAIL_LINES = 40
    }

    private var process: Process? = null
    private val tail = ArrayDeque<String>()

    val isRunning: Boolean get() = process?.isAlive == true

    fun start(timeoutMillis: Long = 240_000L): EngineHealth {
        if (isRunning) throw IllegalStateException("引擎已在运行")
        val runDir = File(root, "run").apply { mkdirs() }
        val statusFile = File(runDir, "status.json")
        val baselineUpdatedAt = readStatus(statusFile)?.optLong("updatedAt") ?: 0L

        val argv = buildArgv()
        log("[start] ${argv.joinToString(" ")}")
        val builder = ProcessBuilder(argv).directory(context.filesDir).redirectErrorStream(true)
        builder.environment().clear()
        builder.environment().putAll(buildEnv())
        val process = builder.start()
        this.process = process
        log("[start] proot 已启动")

        val reader = Thread({ pump(process) }, "zmo-engine-log")
        reader.isDaemon = true
        reader.start()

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
                        "引擎未能就绪: state=$state ${status.optString("lastExitReason")}${tailSuffix()}",
                    )
                }
            }
            if (!process.isAlive) {
                throw IllegalStateException(
                    "引擎进程退出（code=${process.exitValue()}）${tailSuffix()}",
                )
            }
            Thread.sleep(POLL_INTERVAL_MS)
        }
        throw IllegalStateException("等待 L0 健康超时 ${timeoutMillis / 1000}s${tailSuffix()}")
    }

    fun stop() {
        val process = process ?: return
        log("[stop] 结束引擎进程")
        process.destroy()
        if (!process.waitFor(10, TimeUnit.SECONDS)) process.destroyForcibly()
    }

    /** proot 自身的运行环境：它需要 nativeLibraryDir 里的 loader 与 libtalloc。 */
    private fun buildEnv(): Map<String, String> {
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
        )
    }

    private fun buildArgv(): List<String> {
        val nativeDir = context.applicationInfo.nativeLibraryDir
        val filesDir = context.filesDir.absolutePath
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

    private fun tailSuffix(): String {
        val lines = synchronized(tail) { tail.toList() }
        if (lines.isEmpty()) return ""
        return "；最后输出: " + lines.takeLast(8).joinToString(" | ")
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
