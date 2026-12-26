package com.zcode.mobile

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.system.Os
import android.util.Log
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.zip.GZIPInputStream

/**
 * M0 真机门禁自检。
 *
 * G1: targetSdk 29+ 下从 filesDir 直接 exec 应被内核拒绝（W^X），记录 errno。
 * G2: PRoot 以 lib*.so 打进 jniLibs（nativeLibraryDir 可执行），用它启动 filesDir 里的
 *     rootfs，并在 PRoot 内运行 Node 22.16.0。
 *
 * 所有输出同时写 logcat（tag: ZmoSelfCheck）与 Flutter 界面。
 */
class SelfCheck(private val context: Context, private val channel: MethodChannel) {
    companion object {
        const val CHANNEL = "zmo/selfcheck"
        private const val TAG = "ZmoSelfCheck"
        private const val ROOTFS_ASSET = "rootfs-arm64.tar.gz.bin"
        private const val ROOTFS_DIR = "rootfs"
        private const val MARKER = ".zmo-rootfs-ok"
        private const val NODE = "/opt/zcode/node/bin/node"
        private const val EXPECTED_NODE = "v22.16.0"
        private const val TIMEOUT_SECONDS = 300L
    }

    private val main = Handler(Looper.getMainLooper())
    private val running = AtomicBoolean(false)

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "run" -> {
                if (!running.compareAndSet(false, true)) {
                    result.success(false)
                    return
                }
                result.success(true)
                Thread({ execute() }, "zmo-selfcheck").start()
            }
            else -> result.notImplemented()
        }
    }

    // ---- 事件输出 ----

    private fun log(level: String, text: String) {
        when (level) {
            "fail" -> Log.e(TAG, text)
            "ok" -> Log.i(TAG, text)
            else -> Log.i(TAG, text)
        }
        main.post { channel.invokeMethod("log", mapOf("level" to level, "text" to text)) }
    }

    private fun phase(id: String, status: String, detail: String) {
        main.post {
            channel.invokeMethod("phase", mapOf("id" to id, "status" to status, "detail" to detail))
        }
    }

    private fun finish(passed: Boolean) {
        running.set(false)
        main.post { channel.invokeMethod("done", mapOf("passed" to passed)) }
    }

    // ---- 主流程 ----

    private fun execute() {
        try {
            val pkg = context.packageName
            log("info", "===== M0 自检开始 =====")
            log("info", "package=$pkg targetSdk=${context.applicationInfo.targetSdkVersion} " +
                "minSdk=${context.applicationInfo.minSdkVersion}")
            log("info", "abi=${Build.SUPPORTED_ABIS.joinToString(",")} " +
                "device=${Build.MANUFACTURER} ${Build.MODEL} android=${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})")
            log("info", "filesDir=${context.filesDir.absolutePath}")
            log("info", "nativeLibraryDir=${context.applicationInfo.nativeLibraryDir}")

            var passed = true
            passed = gate1() && passed
            passed = gate2() && passed

            log(if (passed) "ok" else "fail", "===== M0 自检结束: ${if (passed) "通过" else "存在失败项"} =====")
            finish(passed)
        } catch (e: Throwable) {
            log("fail", "自检异常终止: ${e.javaClass.simpleName}: ${e.message}")
            finish(false)
        }
    }

    private fun jni(name: String): File = File(context.applicationInfo.nativeLibraryDir, name)

    // ---- G1 ----

    private fun gate1(): Boolean {
        phase("G1", "running", "exec filesDir 探针")
        val source = jni("libproot.so")
        if (!source.isFile) {
            phase("G1", "fail", "缺少 libproot.so")
            log("fail", "[G1] nativeLibraryDir 里没有 libproot.so，无法做 exec 对比测试")
            return false
        }

        // 基线：同一个 ELF 从 nativeLibraryDir（系统按可执行方式解压）启动应当成功
        val baseline = runCapture(listOf(source.absolutePath, "--version"), emptyMap(), 60)
        val baselineOk = baseline.exitCode == 0 && baseline.output.contains("PROOT")
        log(if (baselineOk) "ok" else "fail",
            "[G1][基线] nativeLibraryDir exec 退出码=${baseline.exitCode} 输出=${baseline.output.trim().lines().joinToString(" | ")}")

        // 探针：把同一个 ELF 复制到 filesDir 再 exec
        val probe = File(context.filesDir, "g1-probe")
        source.copyTo(probe, overwrite = true)
        probe.setExecutable(true, false)
        log("info", "[G1] 探针=${probe.absolutePath} 可执行位=${probe.canExecute()}")

        val failure = try {
            val process = ProcessBuilder(probe.absolutePath, "--version")
                .redirectErrorStream(true)
                .start()
            val output = process.inputStream.bufferedReader().readText().trim()
            val code = process.waitFor()
            log("fail", "[G1] 意外成功：filesDir exec 未被拒绝（退出码=$code 输出=$output）")
            phase("G1", "fail", "filesDir exec 未被拒绝")
            return false
        } catch (e: IOException) {
            e
        }

        val message = failure.message ?: failure.javaClass.name
        val errno = Regex("error=(\\d+)").find(message)?.groupValues?.get(1)
        val errnoText = errno?.let { "$it (${errnoName(it.toInt())})" } ?: "未在异常里解析到 errno"
        log("info", "[G1] exec 被拒绝: ${failure.javaClass.simpleName}: $message")
        log("ok", "[G1] errno=$errnoText")

        val expected = errno == "13" || errno == "1"
        val enforced = context.applicationInfo.targetSdkVersion >= 29
        if (!enforced) {
            log("fail", "[G1] targetSdk=${context.applicationInfo.targetSdkVersion} < 29，W^X 不生效，本机门禁结论不适用")
        }
        val status = if (expected && enforced) "pass" else "fail"
        phase("G1", status, "errno=$errnoText (EACCES=13/EPERM=1)")
        return status == "pass"
    }

    private fun errnoName(value: Int): String = when (value) {
        1 -> "EPERM"
        2 -> "ENOENT"
        8 -> "ENOEXEC"
        13 -> "EACCES"
        else -> "unknown"
    }

    // ---- G2 ----

    private fun gate2(): Boolean {
        phase("G2", "running", "准备 rootfs")
        val rootfs = try {
            ensureRootfs()
        } catch (e: Throwable) {
            log("fail", "[G2] rootfs 准备失败: ${e.javaClass.simpleName}: ${e.message}")
            phase("G2", "fail", "rootfs 准备失败")
            return false
        }

        val node = File(rootfs, NODE.removePrefix("/"))
        if (!node.isFile) {
            log("fail", "[G2] rootfs 内缺少 $NODE")
            phase("G2", "fail", "rootfs 缺少 node")
            return false
        }
        log("info", "[G2] rootfs=${rootfs.absolutePath} node=${node.length()}B")

        val env = prootEnv(rootfs)
        val argv = prootArgv(rootfs, listOf(NODE, "--version"))
        log("info", "[G2] 启动: ${argv.joinToString(" ")}")

        val version = runCapture(argv, env, TIMEOUT_SECONDS)
        version.output.trim().lines().forEach { if (it.isNotBlank()) log("info", "[G2][node] $it") }
        val versionOk = version.exitCode == 0 && version.output.contains(EXPECTED_NODE)

        if (!versionOk) {
            log("fail", "[G2] node -v 未通过（退出码=${version.exitCode}，期望 $EXPECTED_NODE）")
            phase("G2", "fail", "proot 内 node -v 失败")
            return false
        }
        log("ok", "[G2] node -v = ${version.output.trim()}")

        val script = "console.log('zmo-g2', process.version, process.arch, '6*7=' + (6 * 7))"
        val js = runCapture(
            prootArgv(rootfs, listOf(NODE, "-e", script)),
            env,
            TIMEOUT_SECONDS,
        )
        js.output.trim().lines().forEach { if (it.isNotBlank()) log("info", "[G2][js] $it") }
        val jsOk = js.exitCode == 0 && js.output.contains("6*7=42")
        if (!jsOk) {
            log("fail", "[G2] JS 执行失败（退出码=${js.exitCode}）")
            phase("G2", "fail", "proot 内 JS 执行失败")
            return false
        }
        log("ok", "[G2] JS 结果: ${js.output.trim()}")
        phase("G2", "pass", "${EXPECTED_NODE} / JS 42")
        return true
    }

    private fun prootEnv(rootfs: File): Map<String, String> {
        val tmp = File(context.filesDir, "tmp").apply { mkdirs() }
        val l2s = File(context.filesDir, "l2s").apply { mkdirs() }
        return mapOf(
            "PATH" to "/system/bin:/system/xbin",
            "HOME" to context.filesDir.absolutePath,
            "TMPDIR" to tmp.absolutePath,
            "ANDROID_ROOT" to (System.getenv("ANDROID_ROOT") ?: "/system"),
            "ANDROID_DATA" to (System.getenv("ANDROID_DATA") ?: "/data"),
            "PROOT_LOADER" to jni("libproot-loader.so").absolutePath,
            // proot 自身依赖 nativeLibraryDir 里的 libtalloc.so，直接 exec 时需显式给出搜索路径
            "LD_LIBRARY_PATH" to context.applicationInfo.nativeLibraryDir,
            "PROOT_TMP_DIR" to tmp.absolutePath,
            "PROOT_L2S_DIR" to l2s.absolutePath,
            "PROOT_NO_SECCOMP" to "1",
            "_ZMO_ROOTFS" to rootfs.absolutePath,
        )
    }

    private fun prootArgv(rootfs: File, command: List<String>): List<String> = buildList {
        add(jni("libproot.so").absolutePath)
        add("--kill-on-exit")
        add("--link2symlink")
        add("-0")
        add("-r")
        add(rootfs.absolutePath)
        add("-w")
        add("/")
        add("-b")
        add("/dev")
        add("-b")
        add("/proc")
        add("-b")
        add("/sys")
        add("/usr/bin/env")
        add("-i")
        add("HOME=/root")
        add("PATH=/opt/zcode/node/bin:/usr/local/bin:/usr/bin:/bin")
        add("TERM=dumb")
        addAll(command)
    }

    private fun ensureRootfs(): File {
        val rootfs = File(context.filesDir, ROOTFS_DIR)
        val marker = File(rootfs, MARKER)
        val node = File(rootfs, NODE.removePrefix("/"))
        if (marker.isFile && node.isFile) {
            log("info", "[G2] 复用已解压 rootfs（marker 存在）")
            return rootfs
        }
        marker.delete()
        // 上次中途失败可能留下半套 rootfs（符号链接重复创建会直接抛错），重来前清空
        if (rootfs.exists()) rootfs.deleteRecursively()
        rootfs.mkdirs()
        log("info", "[G2] 解压 assets/$ROOTFS_ASSET → ${rootfs.absolutePath}")
        val started = System.currentTimeMillis()
        context.assets.open(ROOTFS_ASSET).use { asset ->
            TarGz.extract(asset, rootfs) { entries, bytes ->
                if (entries % 500L == 0L) log("info", "[G2] 解压中: $entries 项 / ${bytes / 1024 / 1024} MiB")
            }
        }
        if (!node.isFile) throw IllegalStateException("解压后仍缺少 $NODE")
        node.setExecutable(true, false)
        marker.writeText("node=${node.length()} entries=${rootfs.listFiles()?.size ?: 0}\n")
        log("ok", "[G2] rootfs 就绪，用时 ${(System.currentTimeMillis() - started) / 1000}s")
        return rootfs
    }

    // ---- 子进程 ----

    private class Result(val exitCode: Int, val output: String)

    private fun runCapture(argv: List<String>, env: Map<String, String>, timeoutSeconds: Long): Result {
        val builder = ProcessBuilder(argv).directory(context.filesDir).redirectErrorStream(true)
        builder.environment().clear()
        builder.environment().putAll(env)
        val process = builder.start()
        val output = StringBuilder()
        val reader = Thread {
            process.inputStream.bufferedReader().useLines { lines ->
                lines.forEach { line ->
                    synchronized(output) { output.append(line).append('\n') }
                }
            }
        }
        reader.isDaemon = true
        reader.start()
        val finished = process.waitFor(timeoutSeconds, TimeUnit.SECONDS)
        if (!finished) {
            process.destroyForcibly()
            reader.join(2000)
            synchronized(output) { output.append("[timeout ${timeoutSeconds}s]") }
            return Result(-1, output.toString())
        }
        reader.join(2000)
        return Result(process.exitValue(), synchronized(output) { output.toString() })
    }
}

/** 极简 tar.gz 解包：只覆盖 rootfs 里出现的类型，失败即抛，不做静默兜底。 */
internal object TarGz {
    fun extract(raw: InputStream, dest: File, progress: (Long, Long) -> Unit) {
        if (!dest.isDirectory && !dest.mkdirs()) throw IOException("cannot create ${dest.absolutePath}")
        var entries = 0L
        var bytes = 0L
        var pendingName: String? = null
        GZIPInputStream(BufferedInputStream(raw, 1 shl 16), 1 shl 16).use { gz ->
            while (true) {
                val header = readBlock(gz, 512) ?: break
                if (header.all { it.toInt() == 0 }) break
                val name = pendingName ?: readName(header)
                pendingName = null
                val size = readOctal(header, 124, 12)
                val mode = readOctal(header, 100, 8).toInt()
                val type = header[156].toInt().toChar()
                when (type) {
                    'L' -> { // GNU 长文件名
                        pendingName = readBlock(gz, size.toInt())?.toString(Charsets.UTF_8)?.trimEnd('\u0000')
                        skipPadding(gz, size)
                        entries++
                        continue
                    }
                    'x', 'g', 'K' -> { // pax / 长链接名：内容与 rootfs 运行无关
                        skip(gz, size)
                        skipPadding(gz, size)
                        continue
                    }
                }
                val target = safeResolve(dest, name)
                when (type) {
                    '5' -> if (!target.isDirectory && !target.mkdirs()) throw IOException("mkdir ${target.absolutePath}")
                    '2' -> {
                        val linkTarget = readName(header, 157, 100)
                        target.parentFile?.mkdirs()
                        Os.symlink(linkTarget, target.absolutePath)
                    }
                    '1' -> { // 硬链接：rootfs 里少量存在，按源文件复制
                        val source = safeResolve(dest, readName(header, 157, 100))
                        if (source.isFile) {
                            target.parentFile?.mkdirs()
                            source.copyTo(target, overwrite = true)
                        }
                    }
                    '0', '\u0000' -> {
                        // 目标就是 rootfs 目录本身时只能是归档里的 "." 条目，不能当文件写
                        if (target != dest) {
                            target.parentFile?.mkdirs()
                            target.outputStream().use { out -> copyLimited(gz, out, size) }
                            applyMode(target, mode)
                        } else {
                            skip(gz, size)
                        }
                        skipPadding(gz, size)
                        bytes += size
                    }
                    else -> {
                        skip(gz, size) // 设备节点/管道等 rootfs 用不到的条目
                        skipPadding(gz, size)
                    }
                }
                entries++
                if (entries % 500 == 0L) progress(entries, bytes)
            }
        }
        progress(entries, bytes)
    }

    private fun applyMode(file: File, mode: Int) {
        file.setReadable(true, false)
        file.setWritable(mode and 0b010000000 != 0, false)
        file.setExecutable(mode and 0b001001001 != 0, false)
    }

    private fun safeResolve(root: File, name: String): File {
        val cleaned = name.removePrefix("./")
        if (cleaned.isEmpty()) return root
        require(!cleaned.startsWith("/") && !cleaned.split('/').contains("..")) { "unsafe tar entry: $name" }
        return File(root, cleaned)
    }

    private fun readBlock(input: InputStream, size: Int): ByteArray? {
        val buffer = ByteArray(size)
        var read = 0
        while (read < size) {
            val n = input.read(buffer, read, size - read)
            if (n < 0) return if (read == 0) null else throw IOException("truncated tar header")
            read += n
        }
        return buffer
    }

    private fun readName(header: ByteArray, offset: Int = 0, length: Int = 100): String {
        val slice = header.copyOfRange(offset, offset + length)
        val end = slice.indexOf(0.toByte())
        return String(if (end >= 0) slice.copyOf(end) else slice, Charsets.UTF_8)
    }

    private fun readOctal(header: ByteArray, offset: Int, length: Int): Long {
        val text = String(header, offset, length, Charsets.US_ASCII).trim('\u0000', ' ')
        if (text.isEmpty()) return 0
        return text.toLong(8)
    }

    private fun skip(input: InputStream, size: Long) {
        var left = size
        val buffer = ByteArray(8192)
        while (left > 0) {
            val n = input.read(buffer, 0, minOf(left, buffer.size.toLong()).toInt())
            if (n < 0) throw IOException("truncated tar payload")
            left -= n
        }
    }

    /** tar 每条数据段补齐到 512 字节，漏跳会让后续头部错位。 */
    private fun skipPadding(input: InputStream, size: Long) {
        val pad = (512 - size % 512) % 512
        if (pad > 0) skip(input, pad)
    }

    private fun copyLimited(input: InputStream, out: OutputStream, size: Long) {
        var left = size
        val buffer = ByteArray(1 shl 16)
        while (left > 0) {
            val n = input.read(buffer, 0, minOf(left, buffer.size.toLong()).toInt())
            if (n < 0) throw IOException("truncated tar payload")
            out.write(buffer, 0, n)
            left -= n
        }
    }
}
