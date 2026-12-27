package com.zcode.mobile.engine

import org.json.JSONObject
import java.io.File

/**
 * 以引擎实际落盘状态判断「运行时是否已准备」，不假设上次运行中。
 *
 * 应用被强停后重新打开时，`run/status.json` 可能还留着上次的 `ready`，但 proot 子进程已经死了；
 * 这里只看 `current.json` 指向的 release 目录与两个入口文件是否真实存在，存在即「就绪」，
 * 不存在则回「未准备」，由前台自动启动流程重新准备。
 */
internal object RuntimeStateProbe {
    fun probe(serverRoot: File): InstalledRelease? {
        val currentFile = File(serverRoot, "current.json")
        if (!currentFile.isFile) return null
        val current = runCatching { JSONObject(currentFile.readText()) }.getOrNull() ?: return null
        val releaseId = current.optString("releaseId").takeIf { it.isNotBlank() } ?: return null
        val recordedDir = current.optString("releaseDir").takeIf { it.isNotBlank() }
        val releaseDir = if (recordedDir != null) File(recordedDir) else File(File(serverRoot, "releases"), releaseId)
        if (!releaseDir.isDirectory) return null
        val node = File(releaseDir, "runtime/node")
        val cli = File(releaseDir, "runtime/server-cli.js")
        if (!node.isFile || !cli.isFile) return null
        return InstalledRelease(
            releaseId = releaseId,
            releaseDir = releaseDir,
            nodeBinary = node,
            cliEntry = cli,
            reused = true,
        )
    }
}
