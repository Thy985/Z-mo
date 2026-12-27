package com.zcode.mobile.engine

import java.io.File

/**
 * 进程树清理：proot 会把 node / zcode-cli 拉成子进程，只 `destroy()` proot 主进程会把它们留给 init 收养，
 * 端口继续 LISTEN。这里按 `/proc/<pid>/stat` 的 PPID 关系自底向上结束整棵树。
 *
 * 纯解析函数与 /proc 读取分开：宿主环境可直接用同样算法做可复现验证。
 */
internal object ProcessTree {
    /** 解析 `/proc/<pid>/stat`，返回 (pid, ppid)；进程名可能含空格/括号，用最后一个 ')' 定位。 */
    fun parseParent(stat: String): Pair<Int, Int>? {
        val pid = stat.substringBefore(' ').toIntOrNull() ?: return null
        val close = stat.lastIndexOf(')')
        if (close < 0 || close + 2 >= stat.length) return null
        val fields = stat.substring(close + 1).trim().split(Regex("\\s+"))
        val ppid = fields.getOrNull(1)?.toIntOrNull() ?: return null
        return pid to ppid
    }

    /** 返回 root 的全部后代（不含 root），叶子在前：先杀子再杀父，避免父进程退出后孤儿被收养。 */
    fun descendants(rootPid: Int): List<Int> {
        val children = HashMap<Int, MutableList<Int>>()
        File("/proc").listFiles()?.forEach { dir ->
            val pid = dir.name.toIntOrNull() ?: return@forEach
            val stat = runCatching { File(dir, "stat").readText() }.getOrNull() ?: return@forEach
            val parsed = parseParent(stat) ?: return@forEach
            children.getOrPut(parsed.second) { mutableListOf() }.add(parsed.first)
        }
        val result = mutableListOf<Int>()
        fun walk(pid: Int) {
            children[pid]?.forEach { child ->
                walk(child)
                result.add(child)
            }
        }
        walk(rootPid)
        return result
    }

    /** `kill(2)` 的存在性检查，避免对已退出 pid 发信号。 */
    fun isAlive(pid: Int): Boolean = File("/proc/$pid").isDirectory

    /**
     * 找 parentPid 下 cmdline 含 marker 的子进程（Android 的 java.lang.Process 不暴露 pid()，
     * 这里用 /proc 反查）。返回最后启动的一个，找不到返回 null。
     */
    fun findChild(parentPid: Int, marker: String): Int? {
        var found: Int? = null
        File("/proc").listFiles()?.forEach { dir ->
            val pid = dir.name.toIntOrNull() ?: return@forEach
            val stat = runCatching { File(dir, "stat").readText() }.getOrNull() ?: return@forEach
            val parsed = parseParent(stat) ?: return@forEach
            if (parsed.second != parentPid) return@forEach
            val cmdline = runCatching { File(dir, "cmdline").readBytes().toString(Charsets.UTF_8) }
                .getOrNull() ?: return@forEach
            if (cmdline.contains(marker)) found = pid
        }
        return found
    }
}
