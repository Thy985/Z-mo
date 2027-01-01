package com.zcode.mobile.engine

import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class EnginePathsTest {
    @Test
    fun ensureWorkspaceAtCreatesReadmeForDefaultDir() {
        val dir = Files.createTempDirectory("zmo-ws-default").toFile()
        val out = EnginePaths.ensureWorkspaceAt(dir)
        val readme = java.io.File(out, "README.md")
        assertTrue(readme.isFile)
        assertTrue(readme.readText().contains("ZMO 工作区"))
    }

    @Test
    fun ensureWorkspaceAtDoesNotOverwriteExistingReadme() {
        val dir = Files.createTempDirectory("zmo-ws-default").toFile()
        val readme = java.io.File(dir, "README.md")
        readme.writeText("custom content")
        EnginePaths.ensureWorkspaceAt(dir)
        assertEquals("custom content", readme.readText())
    }
}
