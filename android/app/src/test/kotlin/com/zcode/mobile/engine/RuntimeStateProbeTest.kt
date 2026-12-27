package com.zcode.mobile.engine

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** 应用被强停后重开：只认 current.json 与实际 release 文件，不认旧 status.json。 */
class RuntimeStateProbeTest {
    private fun tempRoot(): File = Files.createTempDirectory("zmo-runtime-probe").toFile()

    private fun install(root: File, releaseId: String = "4.2.0-arm64-abc123", withNode: Boolean = true): File {
        val releaseDir = File(File(root, "releases"), releaseId).apply { mkdirs() }
        val runtime = File(releaseDir, "runtime").apply { mkdirs() }
        if (withNode) File(runtime, "node").writeText("node")
        File(runtime, "server-cli.js").writeText("cli")
        val current = JSONObject()
            .put("releaseId", releaseId)
            .put("releaseDir", releaseDir.absolutePath)
        File(root, "current.json").writeText(current.toString())
        return releaseDir
    }

    @Test
    fun `current 与入口文件齐全时认为运行时已就绪`() {
        val root = tempRoot()
        try {
            val releaseDir = install(root)
            val release = RuntimeStateProbe.probe(root)
            assertEquals("4.2.0-arm64-abc123", release?.releaseId)
            assertEquals(releaseDir, release?.releaseDir)
            assertTrue(release?.nodeBinary?.isFile == true)
            assertTrue(release?.cliEntry?.isFile == true)
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun `缺少 current json 时按未准备处理`() {
        val root = tempRoot()
        try {
            assertNull(RuntimeStateProbe.probe(root))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun `入口文件缺失时不认旧 current`() {
        val root = tempRoot()
        try {
            install(root, withNode = false)
            assertNull(RuntimeStateProbe.probe(root))
        } finally {
            root.deleteRecursively()
        }
    }

    @Test
    fun `current 没写 releaseDir 时回落到 releases 目录`() {
        val root = tempRoot()
        try {
            val releaseDir = install(root)
            File(root, "current.json").writeText(JSONObject().put("releaseId", releaseDir.name).toString())
            val release = RuntimeStateProbe.probe(root)
            assertEquals(releaseDir, release?.releaseDir)
        } finally {
            root.deleteRecursively()
        }
    }
}
