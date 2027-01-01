package com.zcode.mobile.engine

import java.io.File
import java.nio.file.Files
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class WorkspaceManagerTest {
    private lateinit var temp: File
    private lateinit var filesDir: File
    private lateinit var serverRoot: File
    private lateinit var workspaceRoot: File
    private lateinit var storage: FakeWorkspaceStorage

    @Before
    fun setUp() {
        temp = Files.createTempDirectory("zmo-ws-test").toFile()
        filesDir = File(temp, "files")
        serverRoot = File(filesDir, "zcode-server")
        workspaceRoot = File(File(serverRoot, ".zcode"), "workspace")
        storage = FakeWorkspaceStorage()
    }

    @After
    fun tearDown() {
        temp.deleteRecursively()
    }

    private fun manager(): WorkspaceManager = WorkspaceManager(workspaceRoot, storage)

    @Test
    fun `默认工作区始终存在并排在列表第一项`() {
        val manager = manager()
        val defaultDir = File(workspaceRoot, "default")
        assertTrue(defaultDir.isDirectory)
        val list = manager.list()
        assertEquals("default", list.first().name)
        assertTrue(list.first().isDefault)
        assertTrue(manager.current().isDefault)
        assertEquals("default", storage.get(WorkspaceManager.KEY_CURRENT))
    }

    @Test
    fun `名称校验限制字符长度并拒绝点与保留名`() {
        assertTrue(WorkspaceManager.isValidName("proj_1.a-b"))
        assertFalse(WorkspaceManager.isValidName(""))
        assertFalse(WorkspaceManager.isValidName("."))
        assertFalse(WorkspaceManager.isValidName(".."))
        assertFalse(WorkspaceManager.isValidName("a/b"))
        assertFalse(WorkspaceManager.isValidName("a b"))
        assertFalse(WorkspaceManager.isValidName("a".repeat(41)))
        assertFalse(WorkspaceManager.isValidName("a".repeat(40) + "").not())
        val manager = manager()
        assertThrowsCode("reserved_name") { manager.create("default") }
        assertThrowsCode("reserved_name") { manager.create("..") }
    }

    @Test
    fun `创建自建工作区后可列出并切换持久化相对名`() {
        val manager = manager()
        val created = manager.create("demo-1")
        assertEquals("demo-1", created.name)
        assertFalse(created.isDefault)
        assertTrue(File(workspaceRoot, "demo-1").isDirectory)
        assertTrue(manager.list().map { it.name }.containsAll(listOf("default", "demo-1")))

        val switched = manager.set("demo-1")
        assertEquals("demo-1", switched.name)
        assertEquals("demo-1", storage.get(WorkspaceManager.KEY_CURRENT))
        assertEquals("demo-1", manager().current().name)
        assertEquals(File(workspaceRoot, "demo-1").canonicalPath, File(manager().current().path).canonicalPath)

        // 重复创建被拒
        assertThrowsCode("exists") { manager.create("demo-1") }
    }

    @Test
    fun `路径校验拒绝根外、点点、符号链接逃逸与 serverRoot 其它目录`() {
        val manager = manager()
        val outside = File(temp, "outside").apply { mkdirs() }
        val runDir = File(serverRoot, "run").apply { mkdirs() }
        val escape = File(workspaceRoot, "escape").apply { createNewFile() }
        val linkFile = File(workspaceRoot, "link")
        val symlinkSupported = runCatching {
            java.nio.file.Files.createSymbolicLink(linkFile.toPath(), outside.toPath())
            true
        }.getOrDefault(false)

        assertThrowsCode("invalid_path") { manager.set("") }
        assertThrowsCode("invalid_path") { manager.set("a\u0000b") }
        assertThrowsCode("invalid_path") { manager.set("../outside") }
        assertThrowsCode("outside_root") { manager.set(outside.absolutePath) }
        assertThrowsCode("outside_root") { manager.set(runDir.absolutePath) }
        assertThrowsCode("outside_root") { manager.set(workspaceRoot.absolutePath) }
        if (File.separatorChar == '/') {
            assertThrowsCode("outside_root") { manager.set("/etc") }
        } else {
            assertThrowsCode("invalid_path") { manager.set("/etc") }
        }
        if (symlinkSupported) assertThrowsCode("outside_root") { manager.set(linkFile.absolutePath) }
        assertThrowsCode("not_directory") { manager.set(escape.absolutePath) }
        assertThrowsCode("not_found") { manager.set(File(workspaceRoot, "missing").absolutePath) }
        // 拒绝失败后当前值不变且未落盘
        assertEquals("default", manager.current().name)
        assertEquals("default", storage.get(WorkspaceManager.KEY_CURRENT))
    }

    @Test
    fun `绝对路径位于工作区根内时允许切换并记为相对名`() {
        val manager = manager()
        val custom = File(workspaceRoot, "alpha").apply { mkdirs() }
        val switched = manager.set(custom.absolutePath)
        assertEquals("alpha", switched.name)
        assertEquals("alpha", storage.get(WorkspaceManager.KEY_CURRENT))
    }

    @Test
    fun `不可写目录拒绝切换并保持原工作区`() {
        val manager = manager()
        manager.create("ro")
        val dir = File(workspaceRoot, "ro")
        dir.setWritable(false)
        try {
            if (dir.canWrite()) return // 某些宿主以 root 运行无法模拟不可写
            assertThrowsCode("not_writable") { manager.set("ro") }
            assertEquals("default", manager.current().name)
            assertEquals("default", storage.get(WorkspaceManager.KEY_CURRENT))
        } finally {
            dir.setWritable(true)
        }
    }

    @Test
    fun `冷启动失效目录回退默认并写回与记录原因`() {
        val defaultDir = File(workspaceRoot, "default").apply { mkdirs() }
        val gone = File(workspaceRoot, "gone").apply { mkdirs() }
        storage.put(WorkspaceManager.KEY_CURRENT, "gone")
        gone.deleteRecursively()

        val manager = manager()
        val current = manager.current()
        assertEquals("default", current.name)
        assertTrue(current.isDefault)
        assertEquals("default", storage.get(WorkspaceManager.KEY_CURRENT))
        assertNotNull(manager.fallbackReason())
        assertTrue(manager.fallbackReason()!!.contains("回退"))
        assertTrue("回退原因需持久化供设置页显示", manager().fallbackReason()!!.contains("回退"))
        // 默认目录仍可用
        assertTrue(defaultDir.isDirectory)

        // 指针本身非法（../ 或根外）同样回退默认
        storage.put(WorkspaceManager.KEY_CURRENT, "../escape")
        val manager2 = manager()
        assertEquals("default", manager2.current().name)
        assertEquals("default", storage.get(WorkspaceManager.KEY_CURRENT))
        assertNotNull(manager2.fallbackReason())
    }

    @Test
    fun `自建工作区移除只记隐藏不删文件并在当前时回退默认`() {
        val manager = manager()
        manager.create("custom")
        manager.set("custom")
        val dir = File(workspaceRoot, "custom")
        assertTrue(dir.isDirectory)

        manager.remove("custom")
        assertTrue(dir.isDirectory)
        assertFalse(manager.list().any { it.name == "custom" })
        assertEquals("default", manager.current().name)
        assertEquals("default", storage.get(WorkspaceManager.KEY_CURRENT))

        // 默认不可移除
        assertThrowsCode("reserved_name") { manager.remove("default") }
        // 新 manager 仍读到隐藏列表
        assertFalse(manager().list().any { it.name == "custom" })
        // 再次 set 可恢复使用
        manager.set("custom")
        assertEquals("custom", manager.current().name)
        assertTrue(manager.list().any { it.name == "custom" })
    }

    @Test
    fun `恢复默认重置当前与回退原因`() {
        val manager = manager()
        manager.create("x")
        manager.set("x")
        val back = manager.reset()
        assertTrue(back.isDefault)
        assertEquals("default", storage.get(WorkspaceManager.KEY_CURRENT))
        assertNull(manager.fallbackReason())
        assertNull(manager().fallbackReason())
    }

    @Test
    fun `通道层方法返回读写与错误码`() {
        val manager = manager()
        val read = WorkspaceApi.handle(manager, "workspace", null)
        assertTrue(read.success)
        assertEquals("default", read.data!!["name"])
        assertEquals(true, read.data!!["isDefault"])

        val created = WorkspaceApi.handle(manager, "workspace.create", mapOf("name" to "chan"))
        assertTrue(created.success)
        assertEquals("chan", created.data!!["name"])

        val listed = WorkspaceApi.handle(manager, "workspace.list", null)
        assertTrue(listed.success)
        val items = listed.data!!["items"] as List<*>
        assertEquals(2, items.size)
        assertEquals("default", (items[0] as Map<*, *>)["name"])

        val set = WorkspaceApi.handle(manager, "workspace.set", mapOf("name" to "chan"))
        assertTrue(set.success)
        assertEquals("chan", set.data!!["name"])

        val bad = WorkspaceApi.handle(manager, "workspace.set", mapOf("path" to "../x"))
        assertFalse(bad.success)
        assertEquals("invalid_path", bad.errorCode)

        val removed = WorkspaceApi.handle(manager, "workspace.remove", mapOf("name" to "chan"))
        assertTrue(removed.success)
        assertEquals("default", (removed.data!!["current"] as Map<*, *>)["name"])

        val reset = WorkspaceApi.handle(manager, "workspace.reset", null)
        assertTrue(reset.success)
        assertEquals(true, reset.data!!["isDefault"])
    }

    private fun assertThrowsCode(expected: String, block: () -> Unit) {
        try {
            block()
        } catch (error: WorkspaceValidationException) {
            assertEquals(expected, error.code)
            return
        }
        throw AssertionError("expected WorkspaceValidationException($expected)")
    }
}

internal class FakeWorkspaceStorage : WorkspaceStorage {
    private val values = mutableMapOf<String, String>()
    var writes = 0

    override fun get(key: String): String? = values[key]

    override fun put(key: String, value: String) {
        values[key] = value
        writes++
    }

    override fun remove(key: String) {
        values.remove(key)
        writes++
    }
}
