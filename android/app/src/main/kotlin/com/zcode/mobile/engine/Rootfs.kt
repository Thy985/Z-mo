package com.zcode.mobile.engine

import android.content.Context
import com.zcode.mobile.TarGz
import java.io.File

/**
 * PRoot 的根文件系统：纯 Ubuntu base（不含 Node，Node 随运行时 release 分发）。
 *
 * 解压是幂等的：marker 里记着归档 sha256，命中就直接复用；与期望值不一致说明 APK 换了 rootfs
 * 资产，删掉重来，避免旧内容混进新版本。
 */
internal object Rootfs {
    const val ASSET = "rootfs-arm64.tar.gz.bin"
    private const val MARKER = ".zmo-rootfs-ok"

    fun dir(context: Context): File = File(context.filesDir, "rootfs")

    fun ensure(
        context: Context,
        expectedSha256: String?,
        log: (String) -> Unit,
    ): File {
        val rootfs = dir(context)
        val marker = File(rootfs, MARKER)
        if (rootfs.isDirectory && marker.isFile) {
            val recorded = marker.readText().trim()
            if (expectedSha256 == null || recorded == expectedSha256) {
                log("[rootfs] 复用已解压 rootfs（sha256=${recorded.take(12)}）")
                return rootfs
            }
            log("[rootfs] rootfs 与当前 APK 资产不一致，重新解压（记录 ${recorded.take(12)}）")
        }
        marker.delete()
        if (rootfs.exists() && !rootfs.deleteRecursively()) {
            throw IllegalStateException("无法清理旧 rootfs: ${rootfs.absolutePath}")
        }
        rootfs.mkdirs()
        log("[rootfs] 解压 assets/$ASSET → ${rootfs.absolutePath}")
        val started = System.currentTimeMillis()
        val (sha256, entries) = context.assets.open(ASSET).use { asset ->
            val digesting = DigestingInputStream(asset)
            val entries = TarGz.extract(digesting, rootfs) { count, bytes ->
                if (count % 1000L == 0L) {
                    log("[rootfs] 解压中: $count 项 / ${bytes / 1024 / 1024} MiB")
                }
            }
            digesting.sha256() to entries
        }
        if (expectedSha256 != null && sha256 != expectedSha256) {
            rootfs.deleteRecursively()
            throw IllegalStateException("rootfs 归档 sha256 不匹配: 期望 $expectedSha256 实际 $sha256")
        }
        marker.writeText("$sha256\n")
        log(
            "[rootfs] 就绪: $entries 项, 用时 ${(System.currentTimeMillis() - started) / 1000}s, " +
                "sha256=${sha256.take(12)}",
        )
        return rootfs
    }
}
