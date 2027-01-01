package com.zcode.mobile

import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.zcode.mobile.engine.EnginePaths
import com.zcode.mobile.engine.ProcessTree
import com.zcode.mobile.engine.ProotSpec
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/**
 * ZCode 账号登录通道：在 proot 里跑官方 `zcode.cjs login zai --no-browser`。
 *
 * 不做自研 OAuth：CLI 自己完成 device flow 轮询并把凭据写进与引擎同一条路径
 * （`ZCODE_DATA_BASE_DIR` / `ZCODE_CREDENTIALS_FILE`）。原生只负责：
 * 起进程、把 stdout 逐行回给 Flutter（由 Dart 解析 authorize_url）、状态机、取消、打开浏览器。
 *
 * 日志与事件都不输出 token：授权码/密钥由 Dart 侧再统一脱敏，原生侧只回原始行。
 */
class AuthLogin(private val context: Context, private val channel: MethodChannel) {
    enum class State { IDLE, RUNNING, SUCCESS, FAILED, CANCELED }

    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val lock = Any()

    @Volatile private var state: State = State.IDLE
    @Volatile private var process: Process? = null
    @Volatile private var lastMessage: String = ""
    @Volatile private var exitCode: Int? = null
    @Volatile private var startedAt: Long = 0L
    @Volatile private var cancelled = false
    @Volatile private var timedOut = false
    @Volatile private var lastCliError: String? = null

    /** 登录流程代次：事件只对当前代次生效，旧进程的终态不能污染新流程。 */
    @Volatile private var flowId = 0

    /** 账号权益：离线快速路径 + 官方订阅查询；网络只在后台线程执行。 */
    private val planCoordinator: PlanEntitlementCoordinator by lazy {
        PlanEntitlementCoordinator(
            cache = PlanEntitlementCache(
                File(context.filesDir, "zmo-plan-entitlement-cache.json"),
            ),
            fetcher = { token ->
                val personalJson = providerConfigFile()
                    .takeIf { it.isFile }
                    ?.let { runCatching { it.readText(Charsets.UTF_8) }.getOrNull() }
                val providerId = runCatching {
                    AccountProfile.providerSelection(personalJson).providerId
                }.getOrNull()
                AccountEntitlement.fetchSubscription(
                    family = token.family,
                    authorization = token.value(),
                    defaultProviderId = providerId,
                )
            },
            onChanged = { emitState() },
        )
    }

    /** TTL 到期触发一次权益重查（只在前台进程内有效；冷启动由 coldStart 负责）。 */
    @Volatile private var scheduledTtlFor: Long? = null

    private val ttlRunnable = Runnable {
        val fetchedAt = scheduledTtlFor
        scheduledTtlFor = null
        ttlScheduler.onTimerFired(fetchedAt)
    }

    private val ttlScheduler: PlanEntitlementRefreshScheduler by lazy {
        PlanEntitlementRefreshScheduler(
            ttlMs = planCoordinator.cacheTtlMs(),
            clock = { System.currentTimeMillis() },
            schedule = { delay ->
                scheduledTtlFor = planCoordinator.fetchedAt()
                main.postDelayed(ttlRunnable, delay)
            },
            cancel = {
                main.removeCallbacks(ttlRunnable)
                scheduledTtlFor = null
            },
            refresh = { worker.execute { status(force = true) } },
        )
    }

    init {
        registerNetworkRecovery()
    }

    private fun registerNetworkRecovery() {
        val manager = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
        val callback = object : ConnectivityManager.NetworkCallback() {
            private var hadNetwork = manager.activeNetwork != null

            override fun onLost(network: Network) {
                hadNetwork = false
            }

            override fun onAvailable(network: Network) {
                // 网络恢复：触发一次权益重查，结果经 onChanged → emitState 回流 Dart。
                if (!hadNetwork) {
                    hadNetwork = true
                    worker.execute { status(force = true) }
                } else {
                    hadNetwork = true
                }
            }
        }
        runCatching { manager.registerDefaultNetworkCallback(callback) }
    }


    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "start" -> start(result)
            "status" -> result.success(status(force = call.argument<Boolean>("force") == true))
            "refreshPlan" -> {
                // 显式刷新：立即返回旧值，网络结果通过 authEvent 推送。
                worker.execute { status(force = true) }
                result.success(true)
            }
            "cancel" -> {
                cancel()
                result.success(true)
            }
            "openBrowser" -> {
                val url = call.argument<String>("url").orEmpty()
                result.success(openBrowser(url))
            }
            "paths" -> result.success(
                mapOf(
                    "serverRoot" to EnginePaths.serverRoot(context).absolutePath,
                    "providerConfig" to providerConfigFile().absolutePath,
                    "credentials" to credentialsFile().absolutePath,
                ),
            )
            else -> result.notImplemented()
        }
    }

    private fun start(result: MethodChannel.Result) {
        synchronized(lock) {
            if (state == State.RUNNING) {
                result.error("login-in-progress", "已有登录正在进行", null)
                return
            }
            val releaseDir = installedReleaseDir()
            val agentEntry = releaseDir?.let { File(File(it, "runtime"), "zcode.cjs") }
            val node = releaseDir?.let { File(File(it, "runtime"), "node") }
            if (releaseDir == null || agentEntry == null || !agentEntry.isFile || node == null || !node.isFile) {
                result.error("runtime-missing", "运行时未安装完整（先启动一次引擎）", null)
                return
            }
            val currentFlow = ++flowId
            state = State.RUNNING
            cancelled = false
            timedOut = false
            lastCliError = null
            exitCode = null
            lastMessage = "正在启动登录…"
            startedAt = System.currentTimeMillis()
            emitState()
            worker.execute { runLogin(node, agentEntry, currentFlow) }
            result.success(currentFlow)
        }
    }

    private fun runLogin(node: File, agentEntry: File, flow: Int) {
        val argv = buildArgv(node, agentEntry)
        Log.i(TAG, "[login] 启动 ${agentEntry.absolutePath}")
        try {
            val builder = ProcessBuilder(argv).directory(context.filesDir).redirectErrorStream(true)
            builder.environment().clear()
            val env = buildEnv()
            // 只打 key 列表，便于和引擎的 `[start] env=` 对照，不含任何值。
            Log.i(TAG, "[login] env=${env.keys.sorted().joinToString(",")}")
            builder.environment().putAll(env)
            val proc = builder.start()
            process = proc
            val reader = Thread({ pump(proc, flow) }, "zmo-auth-log")
            reader.isDaemon = true
            reader.start()
            val finished = proc.waitFor(TIMEOUT_SECONDS, TimeUnit.SECONDS)
            if (!finished && flow == flowId) {
                timedOut = true
                lastMessage = timeoutMessage()
                killTree()
            }
            val code = runCatching { proc.waitFor(3, TimeUnit.SECONDS); proc.exitValue() }.getOrNull()
            finish(code, flow)
        } catch (error: Throwable) {
            Log.w(TAG, "[login] 启动失败: ${error.javaClass.simpleName}: ${error.message}")
            if (flow == flowId) {
                exitCode = null
                lastMessage = "登录进程启动失败：${error.message ?: error.javaClass.simpleName}"
            }
            finish(null, flow)
        } finally {
            if (flow == flowId) process = null
        }
    }

    private fun finish(code: Int?, flow: Int) {
        // 旧流程迟到的退出不能改写新流程的状态或 UI。
        if (flow != flowId) {
            Log.i(TAG, "[login] 忽略旧流程结束 flow=$flow current=$flowId exit=$code")
            return
        }
        val ok = code == 0 && !cancelled
        state = when {
            ok -> State.SUCCESS
            cancelled -> State.CANCELED
            else -> State.FAILED
        }
        if (ok) {
            lastMessage = "登录成功"
            // 登录成功强制刷新权益；网络结果完成后通过 authEvent 推送。
            worker.execute { status(force = true) }
        } else if (cancelled) {
            lastMessage = "已取消登录"
        } else if (timedOut) {
            lastMessage = timeoutMessage()
        } else if (code == null) {
            // 保留 start 阶段写的失败原因。
        } else {
            val detail = lastCliError
            lastMessage = if (detail.isNullOrBlank()) {
                "登录失败（exit=$code）"
            } else {
                "登录失败（exit=$code）：$detail"
            }
        }
        Log.i(TAG, "[login] 结束 state=$state flow=$flow exit=$code")
        emitState()
    }

    private fun cancel() {
        synchronized(lock) {
            if (state != State.RUNNING) return
            cancelled = true
            lastMessage = "已取消登录"
            killTree()
            state = State.CANCELED
            emitState()
        }
    }

    /** 只结束「本次登录」的 proot：按 cmdline 里 zcode.cjs 定位直接子进程，避免误杀引擎。 */
    private fun killTree() {
        val rootPid = ProcessTree.findChild(android.os.Process.myPid(), "zcode.cjs") ?: -1
        val children = if (rootPid > 0) runCatching { ProcessTree.descendants(rootPid) }.getOrDefault(emptyList()) else emptyList()
        for (pid in children.asReversed()) runCatching { android.os.Process.sendSignal(pid, 15) }
        if (rootPid > 0) runCatching { android.os.Process.sendSignal(rootPid, 15) }
        process?.let { proc ->
            proc.destroy()
            if (!proc.waitFor(2, TimeUnit.SECONDS)) proc.destroyForcibly()
        }
        val survivors = children.filter { ProcessTree.isAlive(it) }
        survivors.forEach { pid -> runCatching { android.os.Process.killProcess(pid) } }
        Log.i(TAG, "[login] 已结束登录进程树 root=$rootPid 子进程=${children.size} 残留=${survivors.size}")
    }

    private fun pump(proc: Process, flow: Int) {
        try {
            proc.inputStream.bufferedReader().useLines { lines ->
                lines.forEach { line ->
                    Log.i(TAG, line)
                    if (flow == flowId) {
                        // 只留最后一条 Error/timeout 行，脱敏后随 status 回给 Dart。
                        if (LoginFailure.isErrorLine(line)) {
                            lastCliError = LoginFailure.redact(line)
                        }
                    }
                    // 行事件带 flowId：旧进程的 URL/输出不能进入新流程。
                    emit(mapOf("event" to "line", "line" to line, "flowId" to flow))
                }
            }
        } catch (error: Throwable) {
            Log.w(TAG, "登录输出管道中断: ${error.message}")
        }
    }

    /** 官方授权 flow 为 5 分钟：超时保留 timeout 关键字，由 Dart 映射为可操作文案。 */
    private fun timeoutMessage(): String {
        val detail = lastCliError
        return if (detail.isNullOrBlank()) "登录超时（timeout）" else "登录超时（timeout）：$detail"
    }

    private fun status(force: Boolean = false): Map<String, Any?> {
        val credentials = credentialsFile()
        val credentialsText = if (credentials.isFile) {
            runCatching { credentials.readText(Charsets.UTF_8) }.getOrNull()
        } else {
            null
        }
        val secret = credentialSecret()
        val identity = when {
            credentialsText != null -> runCatching {
                AccountProfile.identity(credentialsText, secret)
            }.getOrElse {
                AccountProfile.Identity(null, false, "读取凭据失败：${it.javaClass.simpleName}")
            }
            credentials.isFile -> AccountProfile.Identity(null, false, "读取凭据失败：IOException")
            else -> AccountProfile.Identity(null, false, "")
        }
        val personalConfig = providerConfigFile()
        val personalJson = personalConfig
            .takeIf { it.isFile }
            ?.let { runCatching { it.readText(Charsets.UTF_8) }.getOrNull() }
        val selection = runCatching {
            AccountProfile.providerSelection(personalJson)
        }.getOrElse { AccountProfile.ProviderSelection(null, null, false) }
        val modelProvidersJson = modelProvidersFile()
            .takeIf { it.isFile }
            ?.let { runCatching { it.readText(Charsets.UTF_8) }.getOrNull() }
        var offline = runCatching {
            AccountEntitlement.resolve(
                modelProvidersJson = modelProvidersJson,
                providerConfigJson = personalJson,
                credentialsPresent = credentials.isFile,
                credentialError = identity.error,
            )
        }.getOrElse {
            AccountEntitlement.Facts(AccountEntitlement.Status.UNKNOWN, "entitlement_read_failed")
        }
        val tokenResult = if (credentialsText != null) {
            AccountProfile.accessToken(credentialsText, secret)
        } else {
            AccountProfile.TokenResult(null, "")
        }
        if (tokenResult.error.isNotEmpty() && identity.signedIn) {
            offline = offline.copy(
                status = AccountEntitlement.Status.AUTH_FAILED,
                reason = tokenResult.error,
            )
        }
        val entitlement = tokenResult.token?.let { token ->
            planCoordinator.snapshot(offline, token, force).also {
                ttlScheduler.onFacts(planCoordinator.fetchedAt())
            }
        } ?: offline
        if (selection.accountActive && selection.providerId != null) {
            // 内部 provider id 只留在日志，UI 用账号身份展示。
            Log.i(TAG, "[account] 当前 Provider=${selection.providerId} model=${selection.defaultModelId}")
        }
        return mapOf(
            "state" to when (state) {
                State.IDLE -> "idle"
                State.RUNNING -> "running"
                State.SUCCESS -> "success"
                State.FAILED -> "failed"
                State.CANCELED -> "canceled"
            },
            "flowId" to flowId,
            "message" to lastMessage,
            "exitCode" to exitCode,
            "elapsedMs" to if (startedAt == 0L) 0L else System.currentTimeMillis() - startedAt,
            "accountLabel" to identity.label,
            "signedIn" to identity.signedIn,
            "accountError" to identity.error,
            "credentialsExists" to credentials.isFile,
            "defaultModelId" to selection.defaultModelId,
            "providerId" to selection.providerId,
            "accountActive" to selection.accountActive,
            "planStatus" to entitlement.status.wire,
            "planReason" to entitlement.reason,
            "planProviderId" to entitlement.providerId,
        )
    }

    /** 官方凭据容器的同目录私有密钥；读不到时账号身份只能标记为未知，不能当未登录。 */
    private fun credentialSecret(): String? {
        val file = File(File(EnginePaths.serverRoot(context), ".zcode/v2"), "credential-secret")
        if (!file.isFile) return null
        return runCatching { file.readText() }.getOrNull()
    }

    private fun openBrowser(url: String): Boolean {
        // 只打结构指纹（参数名/长度/分隔符计数/redirect 形态），不打任何参数值或 token。
        val inspection = AuthorizeUrl.inspect(url)
        val fixed = AuthorizeUrl.normalize(url)
        Log.i(TAG, "[login] authorize-url ${inspection.summary()} fixed=${fixed != url}")
        val uri = runCatching { Uri.parse(fixed) }.getOrNull() ?: return false
        val scheme = uri.scheme?.lowercase()
        if (scheme != "http" && scheme != "https") return false
        return runCatching {
            context.startActivity(
                Intent(Intent.ACTION_VIEW, uri).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            true
        }.getOrElse {
            Log.w(TAG, "打开浏览器失败: ${it.javaClass.simpleName}")
            false
        }
    }

    private fun emitState() {
        val snapshot = status()
        emit(mapOf("event" to "state") + snapshot)
    }

    private fun emit(payload: Map<String, Any?>) {
        main.post { runCatching { channel.invokeMethod("authEvent", payload) } }
    }

    /**
     * proot argv 与引擎共用 [ProotSpec]：loader/`-r rootfs`/`-w /`/`-b filesDir` 完全一致。
     * 不再依赖 guest 里的 `/usr/bin/env`（rootfs 没有它）。
     */
    private fun buildArgv(node: File, agentEntry: File): List<String> {
        val nativeDir = context.applicationInfo.nativeLibraryDir
        return ProotSpec.baseArgv(nativeDir, context.filesDir.absolutePath, rootfsDir().absolutePath) +
            listOf(
                node.absolutePath,
                agentEntry.absolutePath,
                "login",
                "zai",
                "--no-browser",
            )
    }

    private fun buildEnv(): Map<String, String> {
        val nativeDir = context.applicationInfo.nativeLibraryDir
        File(context.filesDir, "tmp").mkdirs()
        File(context.filesDir, "l2s").mkdirs()
        val base = ProotSpec.baseEnv(
            nativeDir = nativeDir,
            filesDir = context.filesDir.absolutePath,
            androidRoot = System.getenv("ANDROID_ROOT") ?: "/system",
            androidData = System.getenv("ANDROID_DATA") ?: "/data",
        )
        return ProotSpec.loginEnv(
            base = base,
            serverRoot = EnginePaths.serverRoot(context).absolutePath,
            credentialsFile = credentialsFile().absolutePath,
            personalConfigFile = providerConfigFile().absolutePath,
        )
    }

    private fun installedReleaseDir(): File? {
        val current = File(EnginePaths.serverRoot(context), "current.json")
        if (!current.isFile) return null
        val releaseId = runCatching { JSONObject(current.readText()).optString("releaseId") }.getOrNull()
        if (releaseId.isNullOrEmpty()) return null
        val dir = File(File(EnginePaths.serverRoot(context), "releases"), releaseId)
        return dir.takeIf { it.isDirectory }
    }

    private fun rootfsDir(): File = com.zcode.mobile.engine.Rootfs.dir(context)

    private fun providerConfigFile(): File =
        File(File(EnginePaths.serverRoot(context), ".zcode/v2"), "provider_config.json")

    /** 官方账号 Provider 权益文件；只读，不请求任何网络端点。 */
    private fun modelProvidersFile(): File =
        File(File(EnginePaths.serverRoot(context), ".zcode/v2"), "model-providers.json")

    private fun credentialsFile(): File =
        File(File(EnginePaths.serverRoot(context), ".zcode/v2"), "credentials.json")

    companion object {
        const val CHANNEL = "zmo/auth"
        private const val TAG = "ZmoAuth"
        // 官方授权 flow 只有 300 秒；这里只做 6 分钟兜底，真正的 5.5 分钟上限在 Dart。
        private const val TIMEOUT_SECONDS = 360L
    }
}
