package com.zcode.mobile.engine

import android.system.Os
import java.io.File
import java.io.InputStream
import java.security.DigestInputStream
import java.security.MessageDigest

/** 十六进制摘要工具：归档与目录树都用 sha256，格式固定小写。 */
internal object Digest {
    fun new(): MessageDigest = MessageDigest.getInstance("SHA-256")

    fun hex(bytes: ByteArray): String = buildString(bytes.size * 2) {
        for (byte in bytes) {
            val value = byte.toInt() and 0xFF
            append(HEX[value ushr 4])
            append(HEX[value and 0x0F])
        }
    }

    fun sha256(file: File): String {
        val digest = new()
        file.inputStream().use { input -> digest.update(input) }
        return hex(digest.digest())
    }

    private fun MessageDigest.update(input: InputStream) {
        val buffer = ByteArray(1 shl 16)
        while (true) {
            val read = input.read(buffer)
            if (read < 0) return
            update(buffer, 0, read)
        }
    }

    private const val HEX = "0123456789abcdef"
}

/** 边读边算，用于"解压的同时校验归档 sha256"，避免二次读整份资产。 */
internal class DigestingInputStream(
    source: InputStream,
    private val digest: MessageDigest = Digest.new(),
) : InputStream() {
    private val delegate = DigestInputStream(source, digest)

    override fun read(): Int = delegate.read()

    override fun read(buffer: ByteArray, offset: Int, length: Int): Int =
        delegate.read(buffer, offset, length)

    override fun close() = delegate.close()

    /** 只有把底层流读到 EOF 之后调用才有意义；GZIP 解包会读完整个 gzip 流。 */
    fun sha256(): String = Digest.hex(digest.digest())
}

internal data class TreeDigest(val sha256: String, val fileCount: Int, val totalBytes: Long)

/**
 * 发行目录树哈希，与官方 `runtime/immutableRelease.ts` 的 hashReleaseTree 同一算法：
 * 逐目录按名字排序，目录写 `directory\0路径\0`，文件写 `file\0路径\0权限位\0` 再写内容。
 * `.release-integrity.json` 自身不参与哈希（它记录的就是这个哈希）。
 */
internal object ReleaseTree {
    const val INTEGRITY_FILE = ".release-integrity.json"

    fun hash(root: File): TreeDigest {
        val digest = Digest.new()
        var fileCount = 0
        var totalBytes = 0L

        fun visit(directory: File, prefix: String) {
            val entries = directory.listFiles()
                ?: throw IllegalStateException("无法读取目录: ${directory.absolutePath}")
            entries.sortBy { it.name }
            for (entry in entries) {
                val path = if (prefix.isEmpty()) entry.name else "$prefix/${entry.name}"
                if (path == INTEGRITY_FILE) continue
                if (entry.isDirectory) {
                    digest.update("directory\u0000$path\u0000".toByteArray(Charsets.UTF_8))
                    visit(entry, path)
                    continue
                }
                if (!entry.isFile) {
                    throw IllegalStateException("发行树里出现非常规文件: $path")
                }
                val mode = Os.lstat(entry.absolutePath).st_mode and 0x1FF
                digest.update("file\u0000$path\u0000$mode\u0000".toByteArray(Charsets.UTF_8))
                entry.inputStream().use { input ->
                    val buffer = ByteArray(1 shl 16)
                    while (true) {
                        val read = input.read(buffer)
                        if (read < 0) break
                        digest.update(buffer, 0, read)
                        totalBytes += read
                    }
                }
                fileCount++
            }
        }

        visit(root, "")
        return TreeDigest(Digest.hex(digest.digest()), fileCount, totalBytes)
    }

    /** 只数文件与字节数：用于"已安装"快速路径的体积一致性检查，不做全量读。 */
    fun measure(root: File): Pair<Int, Long> {
        var fileCount = 0
        var totalBytes = 0L

        fun visit(directory: File, prefix: String) {
            for (entry in directory.listFiles() ?: return) {
                val path = if (prefix.isEmpty()) entry.name else "$prefix/${entry.name}"
                if (path == INTEGRITY_FILE) continue
                if (entry.isDirectory) visit(entry, path) else {
                    fileCount++
                    totalBytes += entry.length()
                }
            }
        }

        visit(root, "")
        return fileCount to totalBytes
    }
}
