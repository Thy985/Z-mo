package com.zcode.mobile.engine

import java.io.File
import java.nio.file.Files

/** 工作区持久化抽象：Android 侧落 SharedPreferences，单测用内存实现。 */
internal interface WorkspaceStorage {
    fun get(key: String): String?
    fun put(key: String, value: String)
    fun remove(key: String)
}

internal data class WorkspaceOption(
    val name: String,
    val path: String,
    val isDefault: Boolean,
)

internal class WorkspaceValidationException(val code: String, message: String) :
    IllegalArgumentException(message)

/**
 * 工作区根内的目录管理：默认工作区 + 自建/选择目录、相对名持久化、冷启动校验回退。
 *
 * - 根固定为 `{serverRoot}/.zcode/workspace`（PRoot 只 bind filesDir，根外目录 guest 不可见）；
 * - prefs 只存根内相对名（default 或目录名），不落绝对路径；
 * - 路径/名称校验拒绝 `..`、NUL、根外、符号链接逃逸、指向 serverRoot 其它目录；
 * - 冷启动当前工作区失效时回退默认并写回，同时记录一次原因供 UI 展示。
 */
internal class WorkspaceManager(
    private val root: File,
    private val storage: WorkspaceStorage,
) {
    companion object {
        const val DEFAULT_NAME = "default"
        const val KEY_CURRENT = "workspace.name"
        const val KEY_HIDDEN = "workspace.hidden"
        const val KEY_FALLBACK_REASON = "workspace.fallbackReason"
        private val NAME_REGEX = Regex("^[A-Za-z0-9._-]{1,40}$")

        fun isValidName(name: String): Boolean {
            if (name == "." || name == "..") return false
            return NAME_REGEX.matches(name)
        }
    }

    private var fallbackReasonValue: String? = storage.get(KEY_FALLBACK_REASON)

    init {
        ensureRoot()
        ensureDefaultDir()
    }

    fun fallbackReason(): String? = fallbackReasonValue

    fun rootDir(): File = root

    fun current(): WorkspaceOption {
        ensureRoot()
        val stored = storage.get(KEY_CURRENT)?.trim().orEmpty()
        if (stored.isEmpty()) {
            persistCurrent(DEFAULT_NAME)
            ensureDefaultDir()
            return optionFor(DEFAULT_NAME)
        }
        return try {
            val option = resolveExisting(stored)
            if (option.name == DEFAULT_NAME) ensureDefaultDir() else ensureDir(File(root, option.name))
            option
        } catch (error: WorkspaceValidationException) {
            fallbackReasonValue = "原工作区不可用，已回退默认工作区（${error.message}）"
            storage.put(KEY_FALLBACK_REASON, fallbackReasonValue!!)
            persistCurrent(DEFAULT_NAME)
            ensureDefaultDir()
            optionFor(DEFAULT_NAME)
        }
    }

    fun list(): List<WorkspaceOption> {
        ensureRoot()
        ensureDefaultDir()
        val hidden = hiddenNames()
        val names = mutableListOf<String>()
        root.listFiles()?.forEach { file ->
            if (!file.isDirectory) return@forEach
            val name = file.name
            if (name == DEFAULT_NAME || hidden.contains(name) || !isValidName(name)) return@forEach
            if (!isInsideRoot(file.canonicalFile)) return@forEach
            names.add(name)
        }
        names.sort()
        return listOf(optionFor(DEFAULT_NAME)) + names.map { optionFor(it) }
    }

    fun create(rawName: String): WorkspaceOption {
        ensureRoot()
        val name = rawName.trim()
        if (name == DEFAULT_NAME || name == "." || name == "..") {
            throw WorkspaceValidationException("reserved_name", "default / . / .. 为保留名称，不能新建")
        }
        if (!isValidName(name)) {
            throw WorkspaceValidationException("invalid_name", "名称仅支持字母、数字、点、下划线、连字符，长度 1-40")
        }
        val dir = File(root, name)
        val canonical = dir.canonicalFile
        if (!isInsideRoot(canonical)) {
            throw WorkspaceValidationException("outside_root", "工作区路径必须位于工作区根内")
        }
        if (dir.exists()) {
            throw WorkspaceValidationException("exists", "已存在同名工作区：$name")
        }
        if (!dir.mkdirs()) {
            throw WorkspaceValidationException("not_writable", "无法创建工作区目录")
        }
        unhide(name)
        return optionFor(name)
    }

    fun set(raw: String): WorkspaceOption {
        ensureRoot()
        val option = resolveExisting(raw)
        persistCurrent(option.name)
        unhide(option.name)
        fallbackReasonValue = null
        storage.remove(KEY_FALLBACK_REASON)
        if (option.isDefault) ensureDefaultDir() else ensureDir(File(root, option.name))
        return option
    }

    fun remove(rawName: String): WorkspaceOption {
        ensureRoot()
        val name = rawName.trim()
        if (name == DEFAULT_NAME) {
            throw WorkspaceValidationException("reserved_name", "默认工作区不可移除")
        }
        if (!isValidName(name)) {
            throw WorkspaceValidationException("invalid_name", "名称不合法")
        }
        hide(name)
        if (storage.get(KEY_CURRENT)?.trim() == name) {
            persistCurrent(DEFAULT_NAME)
            ensureDefaultDir()
        }
        return current()
    }

    fun reset(): WorkspaceOption {
        ensureRoot()
        persistCurrent(DEFAULT_NAME)
        ensureDefaultDir()
        fallbackReasonValue = null
        storage.remove(KEY_FALLBACK_REASON)
        return optionFor(DEFAULT_NAME)
    }

    /** 确保当前工作区目录存在（引擎启动前调用）；默认目录 README 仍由 ensureWorkspace 维护。 */
    fun ensureCurrentDir(): File {
        val current = current()
        val dir = File(current.path)
        if (current.isDefault) return dir
        ensureDir(dir)
        return dir
    }

    private fun optionFor(name: String): WorkspaceOption = WorkspaceOption(
        name = name,
        path = File(root, name).absolutePath,
        isDefault = name == DEFAULT_NAME,
    )

    private fun resolveExisting(rawInput: String): WorkspaceOption {
        val raw = rawInput.trim()
        if (raw.isEmpty()) throw WorkspaceValidationException("invalid_path", "工作区路径不能为空")
        if (raw.contains('\u0000')) throw WorkspaceValidationException("invalid_path", "路径包含非法字符")
        val segments = raw.split('/', '\\')
        if (segments.any { it == ".." }) {
            throw WorkspaceValidationException("invalid_path", "路径不能包含 ..")
        }
        val looksLikePath = raw.contains('/') || raw.contains('\\')
        val dir: File
        val name: String
        if (looksLikePath) {
            val candidate = File(raw)
            if (!candidate.isAbsolute) {
                throw WorkspaceValidationException("invalid_path", "请输入工作区根内的绝对路径或目录名")
            }
            val canonicalRoot = root.canonicalFile
            val canonical = candidate.canonicalFile
            if (!isInsideRoot(canonical)) {
                throw WorkspaceValidationException("outside_root", "工作区路径必须位于工作区根内")
            }
            dir = candidate
            name = canonical.name
            if (!isValidName(name)) {
                throw WorkspaceValidationException("invalid_name", "工作区目录名不合法")
            }
            if (!candidate.exists()) {
                throw WorkspaceValidationException("not_found", "工作区目录不存在")
            }
            if (!candidate.isDirectory) {
                throw WorkspaceValidationException("not_directory", "该路径不是目录")
            }
            if (candidate.canonicalPath != canonicalRoot.path && candidate.parentFile?.canonicalPath != canonicalRoot.path) {
                throw WorkspaceValidationException("outside_root", "工作区必须是工作区根下的直接子目录")
            }
        } else {
            if (!isValidName(raw)) {
                throw WorkspaceValidationException("invalid_name", "名称仅支持字母、数字、点、下划线、连字符，长度 1-40")
            }
            name = raw
            dir = File(root, raw)
            val canonicalRoot = root.canonicalFile
            val canonical = dir.canonicalFile
            if (!isInsideRoot(canonical)) {
                throw WorkspaceValidationException("outside_root", "工作区路径必须位于工作区根内")
            }
            if (!dir.exists()) {
                throw WorkspaceValidationException("not_found", "工作区目录不存在")
            }
            if (!dir.isDirectory) {
                throw WorkspaceValidationException("not_directory", "该路径不是目录")
            }
            if (dir.canonicalFile.parentFile?.canonicalPath != canonicalRoot.path) {
                throw WorkspaceValidationException("outside_root", "工作区必须是工作区根下的直接子目录")
            }
        }
        if (isSymbolicLink(dir)) {
            throw WorkspaceValidationException("outside_root", "工作区不能是符号链接")
        }
        if (!isWritableDir(dir)) {
            throw WorkspaceValidationException("not_writable", "工作区目录不可写")
        }
        return WorkspaceOption(name = name, path = dir.absolutePath, isDefault = name == DEFAULT_NAME)
    }

    private fun ensureRoot() {
        if (!root.isDirectory && !root.mkdirs() && !root.isDirectory) {
            throw WorkspaceValidationException("not_writable", "无法创建工作区根目录")
        }
    }

    private fun ensureDefaultDir() {
        val dir = File(root, DEFAULT_NAME)
        if (!dir.isDirectory) {
            dir.mkdirs()
        }
    }

    private fun ensureDir(dir: File) {
        if (!dir.isDirectory && !dir.mkdirs() && !dir.isDirectory) {
            throw WorkspaceValidationException("not_writable", "无法创建工作区目录")
        }
    }

    private fun isInsideRoot(canonical: File): Boolean {
        val canonicalRoot = runCatching { root.canonicalFile }.getOrElse { root.absoluteFile }
        val rootPath = canonicalRoot.path
        val path = canonical.path
        if (path == rootPath) return false
        return path.startsWith(rootPath + File.separator)
    }

    private fun isSymbolicLink(file: File): Boolean = runCatching {
        Files.isSymbolicLink(file.toPath())
    }.getOrDefault(false)

    private fun isWritableDir(dir: File): Boolean {
        if (!dir.canWrite()) return false
        val probe = File(dir, ".zmo-write-probe-${System.nanoTime()}")
        return try {
            probe.createNewFile()
            probe.delete()
            true
        } catch (error: Exception) {
            false
        }
    }

    private fun persistCurrent(name: String) {
        storage.put(KEY_CURRENT, name)
    }

    private fun hiddenNames(): Set<String> {
        val raw = storage.get(KEY_HIDDEN)?.trim().orEmpty()
        if (raw.isEmpty()) return emptySet()
        return raw.split(',').map { it.trim() }.filter { it.isNotEmpty() }.toSet()
    }

    private fun hide(name: String) {
        val hidden = hiddenNames() + name
        storage.put(KEY_HIDDEN, hidden.sorted().joinToString(","))
    }

    private fun unhide(name: String) {
        val hidden = hiddenNames()
        if (!hidden.contains(name)) return
        val next = hidden - name
        if (next.isEmpty()) storage.remove(KEY_HIDDEN) else storage.put(KEY_HIDDEN, next.sorted().joinToString(","))
    }
}

/** 通道层纯逻辑：供 EngineController 路由 `workspace` / `workspace.*`，便于 JVM 单测。 */
internal data class WorkspaceCallResult(
    val success: Boolean,
    val data: Map<String, Any?>? = null,
    val errorCode: String? = null,
    val errorMessage: String? = null,
)

internal object WorkspaceApi {
    fun handle(manager: WorkspaceManager, method: String, args: Map<String, Any?>?): WorkspaceCallResult {
        return try {
            when (method) {
                "workspace" -> WorkspaceCallResult(true, currentMap(manager))
                "workspace.list" -> {
                    val current = manager.current()
                    val items = manager.list().map { optionMap(it) }
                    WorkspaceCallResult(
                        true,
                        mapOf(
                            "items" to items,
                            "current" to optionMap(current),
                            "fallbackReason" to manager.fallbackReason(),
                        ),
                    )
                }
                "workspace.set" -> {
                    val raw = (args?.get("path") as? String)?.takeIf { it.isNotBlank() }
                        ?: (args?.get("name") as? String).orEmpty()
                    WorkspaceCallResult(true, optionMap(manager.set(raw)))
                }
                "workspace.create" -> {
                    val name = (args?.get("name") as? String).orEmpty()
                    WorkspaceCallResult(true, optionMap(manager.create(name)))
                }
                "workspace.remove" -> {
                    val name = (args?.get("name") as? String).orEmpty()
                    val current = manager.remove(name)
                    WorkspaceCallResult(true, mapOf("current" to optionMap(current)))
                }
                "workspace.reset" -> WorkspaceCallResult(true, optionMap(manager.reset()))
                else -> WorkspaceCallResult(false, errorCode = "unsupported", errorMessage = "未知工作区方法：$method")
            }
        } catch (error: WorkspaceValidationException) {
            WorkspaceCallResult(false, errorCode = error.code, errorMessage = error.message)
        } catch (error: Exception) {
            WorkspaceCallResult(false, errorCode = "workspace_error", errorMessage = error.message ?: "工作区操作失败")
        }
    }

    private fun currentMap(manager: WorkspaceManager): Map<String, Any?> {
        val current = manager.current()
        return mapOf(
            "path" to current.path,
            "name" to current.name,
            "isDefault" to current.isDefault,
            "fallbackReason" to manager.fallbackReason(),
        )
    }

    private fun optionMap(option: WorkspaceOption): Map<String, Any?> = mapOf(
        "path" to option.path,
        "name" to option.name,
        "isDefault" to option.isDefault,
    )
}
