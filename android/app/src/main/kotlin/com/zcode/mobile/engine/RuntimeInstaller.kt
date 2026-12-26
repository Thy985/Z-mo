package com.zcode.mobile.engine

import android.content.Context
import android.util.Log
import com.zcode.mobile.TarGz
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.util.UUID

/** 已安装（并通过校验）的一次运行时。 */
internal data class InstalledRelease(
    val releaseId: String,
    val releaseDir: File,
    val nodeBinary: File,
    val cliEntry: File,
    val reused: Boolean,
)

/**
 * E1：运行时安装。
 *
 * 三层校验：归档 sha256（边解压边算）→ releaseId = `版本-target-归档sha12`（清单自称的 dir 名必须能被
 * 哈希推出来）→ 解压后的目录树哈希（与官方 hashReleaseTree 同算法，打包时就已算好写进 APK 清单）。
 * 校验通过才落 `releases/<releaseId>`，`current.json` 用"临时文件 + rename"原子切换，releases 只留两份。
 */
internal class RuntimeInstaller(
    private val context: Context,
    private val manifest: AssetsManifest,
    private val log: (String) -> Unit,
) {
    companion object {
        private const val TAG = "ZmoEngine"
        /** releases 里除 current 外最多保留的旧版本数：1 表示当前 + 上一份，共两份。 */
        private const val KEEP_ROLLBACK = 1
    }

    private val root = EnginePaths.serverRoot(context)
    private val releases = File(root, "releases")
    private val currentFile = File(root, "current.json")
    private val installFile = File(root, "install.json")
    private val runDir = File(root, "run")

    fun install(): InstalledRelease {
        if (manifest.releaseId != manifest.expectedReleaseId) {
            throw IllegalStateException(
                "releaseId 与归档哈希不一致: 清单 ${manifest.releaseId}, 推导 ${manifest.expectedReleaseId}",
            )
        }
        ensureLayout()
        val releaseId = manifest.releaseId
        val releaseDir = File(releases, releaseId)

        if (releaseDir.isDirectory && isIntact(releaseDir)) {
            val current = readCurrent()?.optString("releaseId")
            if (current != releaseId) {
                log("[install] 已存在的 ${releaseId} 通过校验，切换 current.json（原 current=$current）")
                writeCurrent(releaseId, releaseDir)
            } else {
                log("[install] 复用已安装运行时 ${releaseId}")
            }
            ensureOwnershipMarker()
            prune(releaseId)
            return installed(releaseDir, reused = true)
        }

        val staging = File(releases, ".staging-$releaseId")
        if (staging.exists() && !staging.deleteRecursively()) {
            throw IllegalStateException("无法清理上次残留: ${staging.absolutePath}")
        }
        if (!staging.mkdirs()) throw IllegalStateException("无法创建 ${staging.absolutePath}")
        try {
            verifyArchiveAndExtract(staging)
            log("[install] 层2/3：校验 releaseId 与目录树哈希")
            val tree = ReleaseTree.hash(staging)
            val expectedTree = manifest.runtime.treeSha256
                ?: throw IllegalStateException("APK 清单缺少 treeSha256，无法做目录树校验")
            if (tree.sha256 != expectedTree) {
                throw IllegalStateException("目录树哈希不匹配: 期望 $expectedTree 实际 ${tree.sha256}")
            }
            val expectedFiles = manifest.runtime.fileCount
            if (expectedFiles != null && tree.fileCount != expectedFiles) {
                throw IllegalStateException("文件数不匹配: 期望 $expectedFiles 实际 ${tree.fileCount}")
            }
            log(
                "[install] 目录树通过: ${tree.fileCount} 文件 / ${tree.totalBytes / 1024 / 1024} MiB, " +
                    "sha256=${tree.sha256.take(16)}",
            )
            writeIntegrityRecord(staging, tree.sha256)

            if (releaseDir.exists() && !releaseDir.deleteRecursively()) {
                throw IllegalStateException("无法移除旧的 ${releaseDir.absolutePath}")
            }
            if (!staging.renameTo(releaseDir)) {
                throw IllegalStateException("无法把暂存目录改名为 ${releaseDir.absolutePath}")
            }
        } catch (e: Throwable) {
            staging.deleteRecursively()
            throw e
        }

        writeCurrent(releaseId, releaseDir)
        ensureOwnershipMarker()
        prune(releaseId)
        return installed(releaseDir, reused = false)
    }

    private fun installed(releaseDir: File, reused: Boolean): InstalledRelease {
        val node = File(releaseDir, "runtime/node")
        val cli = File(releaseDir, "runtime/server-cli.js")
        if (!node.isFile) throw IllegalStateException("运行时缺少 runtime/node: ${node.absolutePath}")
        if (!cli.isFile) throw IllegalStateException("运行时缺少 runtime/server-cli.js")
        return InstalledRelease(
            releaseId = releaseDir.name,
            releaseDir = releaseDir,
            nodeBinary = node,
            cliEntry = cli,
            reused = reused,
        )
    }

    private fun ensureLayout() {
        for (dir in listOf(root, releases, runDir)) {
            if (!dir.isDirectory && !dir.mkdirs()) {
                throw IllegalStateException("无法创建目录 ${dir.absolutePath}")
            }
        }
        // 上次安装中途被打断会留下 .staging-*，不能当成有效 release 参与保留策略。
        releases.listFiles()?.filter { it.name.startsWith(".staging-") }?.forEach {
            log("[install] 清理残留暂存目录 ${it.name}")
            it.deleteRecursively()
        }
    }

    /** 层1：解压的同时算归档 sha256，读完立刻比对，不一致就整体丢弃。 */
    private fun verifyArchiveAndExtract(staging: File) {
        val started = System.currentTimeMillis()
        log("[install] 层1：解压并校验归档 sha256（${manifest.runtime.sizeBytes / 1024 / 1024} MiB）")
        val (sha256, entries) = context.assets.open(manifest.runtime.asset).use { asset ->
            val digesting = DigestingInputStream(asset)
            val entries = TarGz.extract(digesting, staging) { count, bytes ->
                if (count % 1000L == 0L) {
                    log("[install] 解压中: $count 项 / ${bytes / 1024 / 1024} MiB")
                }
            }
            digesting.sha256() to entries
        }
        if (sha256 != manifest.runtime.sha256) {
            throw IllegalStateException(
                "归档 sha256 不匹配: 期望 ${manifest.runtime.sha256} 实际 $sha256",
            )
        }
        log(
            "[install] 归档通过: $entries 项, 用时 ${(System.currentTimeMillis() - started) / 1000}s, " +
                "sha256=${sha256.take(12)}",
        )
    }

    /** 已安装目录的快速体检：完整性记录 + 文件数/字节数，避免每次启动都读 170MB 做全量哈希。 */
    private fun isIntact(releaseDir: File): Boolean {
        val record = File(releaseDir, ReleaseTree.INTEGRITY_FILE)
        if (!record.isFile) {
            log("[install] 缺少完整性记录，按未安装处理")
            return false
        }
        val json = try {
            JSONObject(record.readText())
        } catch (e: Exception) {
            Log.w(TAG, "完整性记录不可解析: ${e.message}")
            return false
        }
        if (json.optString("archiveSha256") != manifest.runtime.sha256 ||
            json.optString("contentSha256") != manifest.runtime.treeSha256
        ) {
            log("[install] 完整性记录与当前 APK 资产不一致")
            return false
        }
        val (files, bytes) = ReleaseTree.measure(releaseDir)
        val expectedFiles = manifest.runtime.fileCount
        val expectedBytes = manifest.runtime.treeBytes
        if ((expectedFiles != null && files != expectedFiles) ||
            (expectedBytes != null && bytes != expectedBytes)
        ) {
            log(
                "[install] 已安装目录体积不一致（$files 项/$bytes B，期望 " +
                    "$expectedFiles 项/$expectedBytes B），重新安装",
            )
            return false
        }
        return true
    }

    private fun writeIntegrityRecord(releaseDir: File, contentSha256: String) {
        val record = JSONObject()
            .put("archiveSha256", manifest.runtime.sha256)
            .put("contentSha256", contentSha256)
            .put("target", manifest.target)
            .put("version", manifest.version)
        File(releaseDir, ReleaseTree.INTEGRITY_FILE).writeText("${record.toString(2)}\n")
    }

    private fun readCurrent(): JSONObject? = try {
        if (currentFile.isFile) JSONObject(currentFile.readText()) else null
    } catch (e: Exception) {
        Log.w(TAG, "current.json 不可解析，按缺失处理: ${e.message}")
        null
    }

    private fun writeCurrent(releaseId: String, releaseDir: File) {
        val json = JSONObject()
            .put("version", manifest.version)
            .put("releaseDir", releaseDir.absolutePath)
            .put("nodeVersion", manifest.nodeVersion)
            .put("releaseId", releaseId)
            .put("appVersion", manifest.version)
            .put("target", manifest.target)
            .put("archiveSha256", manifest.runtime.sha256)
            .put("archiveSizeBytes", manifest.runtime.sizeBytes)
        val temporary = File(root, "current.json.tmp")
        FileOutputStream(temporary).use { out ->
            out.write("${json.toString(2)}\n".toByteArray())
            out.flush()
            out.fd.sync()
        }
        if (!temporary.renameTo(currentFile)) {
            temporary.delete()
            throw IllegalStateException("current.json 原子切换失败")
        }
        log("[install] current.json → $releaseId")
    }

    /**
     * Server CLI 在执行 Core 前会校验 install.json：缺这个 marker 或 canonicalServerRoot 对不上就拒绝启动。
     *
     * 口径必须与启动参数严格一致（官方 `validateServerInstallOwnership` 是 `ownership.canonicalServerRoot
     * !== realpath(serverRoot)` 的字符串比较）：这里写入的必须是**传进 `--server-root` 的同一个字符串**，
     * 也就是 `root.absolutePath`。不能写 `root.canonicalPath`——宿主上 `/data/user/0/...` 会被解析成
     * `/data/data/...`，而 PRoot guest 里只有我们 bind 进去的那条路径，realpath 原样返回
     * `/data/user/0/...`，两边字符串不等就直接拒绝启动（真机 DBR-W00 实测）。
     */
    private fun ensureOwnershipMarker() {
        val serverRoot = root.absolutePath
        val recorded = readOwnershipRoot()
        if (recorded == serverRoot) return
        if (recorded != null) {
            val sameDirectory = try {
                File(recorded).canonicalPath == root.canonicalPath
            } catch (e: Exception) {
                false
            }
            if (!sameDirectory) {
                throw IllegalStateException(
                    "install.json 指向另一个 server root（记录 $recorded，本次 $serverRoot）",
                )
            }
            log("[install] install.json 的 root 口径与启动参数不一致（记录 $recorded），按 $serverRoot 重写")
        }
        val json = JSONObject()
            .put("product", "zcode-server")
            .put("schemaVersion", 1)
            .put("canonicalServerRoot", serverRoot)
            .put("installationId", UUID.randomUUID().toString())
            .put("installedAt", System.currentTimeMillis())
        installFile.writeText("${json.toString(2)}\n")
        log("[install] 写入 install.json（server root=$serverRoot）")
    }

    private fun readOwnershipRoot(): String? {
        if (!installFile.isFile) return null
        return try {
            JSONObject(installFile.readText()).optString("canonicalServerRoot").takeIf { it.isNotEmpty() }
        } catch (e: Exception) {
            Log.w(TAG, "install.json 不可解析，按缺失处理: ${e.message}")
            null
        }
    }

    /** 只保留 current 与最近一份旧版本；其余 release 目录删除，保证可回滚但不无限增长。 */
    private fun prune(currentReleaseId: String) {
        val ids = releases.listFiles()
            ?.filter { it.isDirectory && !it.name.startsWith(".") }
            ?.map { it.name }
            ?.sortedDescending()
            ?: return
        val keep = buildSet {
            add(currentReleaseId)
            ids.filter { it != currentReleaseId }.take(KEEP_ROLLBACK).forEach { add(it) }
        }
        for (id in ids) {
            if (id in keep) continue
            val target = File(releases, id)
            log("[install] 清理旧运行时 $id")
            if (!target.deleteRecursively()) Log.w(TAG, "清理失败: ${target.absolutePath}")
        }
    }
}
