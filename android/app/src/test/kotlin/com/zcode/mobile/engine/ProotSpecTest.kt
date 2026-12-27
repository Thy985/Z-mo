package com.zcode.mobile.engine

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** proot 环境与 argv 的纯逻辑单测：引擎与登录必须共用同一份构造。 */
class ProotSpecTest {
    private val nativeDir = "/data/app/com.zcode.mobile/lib/arm64"
    private val filesDir = "/data/user/0/com.zcode.mobile/files"
    private val rootfs = "$filesDir/rootfs"
    private val serverRoot = "$filesDir/zcode-server"

    private fun base(): Map<String, String> =
        ProotSpec.baseEnv(nativeDir, filesDir, "/system", "/data")

    @Test
    fun `base env 覆盖 proot 必需的 key`() {
        val env = base()
        assertTrue(env.keys.containsAll(ProotSpec.REQUIRED_ENV_KEYS))
        assertEquals("$nativeDir/${ProotSpec.PROOT_LOADER_NAME}", env["PROOT_LOADER"])
        assertEquals("$filesDir/tmp", env["PROOT_TMP_DIR"])
        assertEquals("$filesDir/l2s", env["PROOT_L2S_DIR"])
        assertEquals(nativeDir, env["LD_LIBRARY_PATH"])
        assertEquals("1", env["PROOT_NO_SECCOMP"])
    }

    @Test
    fun `引擎与登录环境都从同一份 base 派生`() {
        val engine = ProotSpec.engineEnv(base(), serverRoot, "$serverRoot/run/core.log", "--require x")
        val login = ProotSpec.loginEnv(
            base(),
            serverRoot,
            "$serverRoot/.zcode/v2/credentials.json",
            "$serverRoot/.zcode/v2/provider_config.json",
        )
        for (key in ProotSpec.REQUIRED_ENV_KEYS) {
            assertTrue("engine 缺 $key", engine.containsKey(key))
            assertTrue("login 缺 $key", login.containsKey(key))
            assertEquals("engine/login 的 $key 不一致", engine[key], login[key])
        }
        assertEquals(serverRoot, login["ZCODE_DATA_BASE_DIR"])
        assertEquals("$serverRoot/.zcode/v2/credentials.json", login["ZCODE_CREDENTIALS_FILE"])
        assertEquals("--require x", engine["NODE_OPTIONS"])
    }

    @Test
    fun `引擎端口可由宿主强制为回环随机端口`() {
        val env = ProotSpec.engineEnv(
            base(),
            serverRoot,
            "$serverRoot/run/core.log",
            "--require x",
            forcedPort = 44_329,
        )
        assertEquals("44329", env["ZMO_FORCE_PORT"])
        assertFalse(
            ProotSpec.engineEnv(base(), serverRoot, "$serverRoot/run/core.log", "--require x")
                .containsKey("ZMO_FORCE_PORT"),
        )
    }

    @Test
    fun `argv 形状固定且不依赖 guest 的 usr bin env`() {
        val argv = ProotSpec.baseArgv(nativeDir, filesDir, rootfs)
        assertEquals("$nativeDir/${ProotSpec.PROOT_LIBRARY_NAME}", argv.first())
        assertEquals("-0", argv[3])
        assertEquals("-r", argv[4])
        assertEquals(rootfs, argv[5])
        assertEquals("-w", argv[6])
        assertEquals("/", argv[7])
        assertEquals(filesDir, argv.last())
        assertTrue("进程被杀时必须让 proot 带走 guest 进程", argv.contains("--kill-on-exit"))
        assertTrue(argv.contains("-b"))
        assertFalse("argv 里不应出现 /usr/bin/env", argv.any { it == "/usr/bin/env" })
    }
}
