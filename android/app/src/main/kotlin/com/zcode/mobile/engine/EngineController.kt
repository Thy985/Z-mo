package com.zcode.mobile.engine

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/**
 * 本机引擎生命周期控制器（M2 第一批）。
 *
 * 状态机：未准备 → 准备中 → 就绪 → 启动中 → 运行中 → 停止中 → 已停止，任一阶段可进异常。
 * 所有重活在单线程 executor 上跑；状态通过 MethodChannel 事件回给 Flutter，同时写 logcat。
 *
 * 本批新增：
 * - 只监听 127.0.0.1，端口由宿主随机分配，端口冲突自动换端口（连续 3 次失败进入异常）；
 * - 非用户停止的进程退出按 1s、3s 自动重启两次，仍失败进入异常；
 * - 轮询 status.json 的 `runningTaskCount`（官方 Supervisor 已提供的真实字段）判断运行中回合；
 * - 应用被强停后重开只以 `current.json` + release 目录的实际状态为准，不假设上次运行中。
 */
class EngineController(private val context: Context) {
    companion object {
        const val CHANNEL = "zmo/engine"
        private const val TAG = "ZmoEngine"
        /** 日志回传上限：解压进度行很多，UI 不需要全量，logcat 仍保留全部。 */
        private const val LOG_EVENT_LIMIT = 600
        /** 引擎稳定运行这么久后清空崩溃预算，避免「重启成功一秒又崩」无限循环。 */
        private const val STABLE_RESET_MS = 60_000L
        private const val TASK_POLL_MS = 1_000L

        /**
         * 控制器按进程唯一：Activity 因旋转等配置变化重建时 Flutter 引擎会重新注册通道，
         * 但已经在跑的 proot supervisor 不能因为换了控制器再被拉起一次（会锁冲突）。
         */
        @Volatile
        private var shared: EngineController? = null

        fun obtain(context: Context): EngineController =
            shared ?: synchronized(this) {
                shared ?: EngineController(context.applicationContext).also { shared = it }
            }

        /** 只以落盘事实判断初始状态：运行时存在 = 就绪，不存在 = 未准备。 */
        private fun detectInitialSnapshot(context: Context): EngineSnapshot {
            val installed = runCatching {
                RuntimeStateProbe.probe(EnginePaths.serverRoot(context))
            }.getOrNull()
            return if (installed != null) {
                EngineSnapshot(
                    EnginePhase.PREPARED,
                    "运行时已就绪，等待启动",
                    releaseId = installed.releaseId,
                )
            } else {
                EngineSnapshot(EnginePhase.NOT_PREPARED, "运行时未准备")
            }
        }
    }

    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "zmo-engine").apply { isDaemon = true }
    }

    /** 进程级空闲计时：不随 EngineService 销毁而取消。 */
    private val idleTimer = EngineIdleTimer(
        scheduler = EngineIdleTimer.HandlerScheduler(main),
        onExpire = { onIdleTimeout() },
    )

    @Volatile
    private var appForeground = false

    private val busy = AtomicBoolean(false)
    private val logEvents = AtomicInteger(0)
    private val crashRecovery = CrashRecoveryPolicy()

    /** 用户/通知/后台策略触发过停止：install 与启动之间的检查点据此中止。 */
    @Volatile
    private var stopRequested = false

    /** 用户手动停止后，回到前台不自动拉起；后台空闲停止则不设置。 */
    @Volatile
    private var autoStartSuppressed = false

    @Volatile
    private var snapshot = detectInitialSnapshot(context)

    @Volatile
    private var launcher: EngineLauncher? = null

    /** 最近一次从 status.json 读到的运行中回合数；崩溃时用它判断是否要标「已中断」。 */
    @Volatile
    private var activeTurnCount = 0

    /** Dart 侧上报的活跃回合（AppShell active/background controller 的 turnActive）。 */
    @Volatile
    private var clientTurnActive = false

    /** 最近一次进入运行中的时刻；稳定运行后清空崩溃预算。 */
    @Volatile
    private var stableSince = 0L

    /** 取消已排队但还没执行的崩溃重启。 */
    @Volatile
    private var restartGeneration = 0

    private val root: File get() = EnginePaths.serverRoot(context)

    @Volatile
    private var channel: MethodChannel? = null

    init {
        log("info", "初始状态: ${snapshot.phase.wire}（${snapshot.detail}）")
    }

    /** Flutter 引擎重建后重新绑定通道；状态与进程都保留。 */
    fun bind(channel: MethodChannel) {
        this.channel = channel
        channel.setMethodCallHandler(::handle)
    }

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            // 生命周期统一交给前台服务：Activity 只触发，不直接拉起/结束引擎。
            "start" -> {
                try {
                    EngineService.start(context)
                    result.success(true)
                } catch (error: Exception) {
                    // Android 12+：应用在后台时系统拒绝 startForegroundService（FGS 限制）。
                    // 引擎仍是「已停止」而不是「未准备」，UI 可等回到前台后重试。
                    val detail = if (error is IllegalStateException) {
                        "应用在后台，系统拒绝启动前台服务（Android 12+），请回到应用后重试"
                    } else {
                        "启动引擎前台服务失败：${error.message ?: error.javaClass.simpleName}"
                    }
                    Log.w(TAG, "startForegroundService 被拒绝: ${error.javaClass.simpleName}: ${error.message}")
                    result.error("start-blocked", detail, null)
                }
            }
            "status" -> result.success(snapshot.toMap())
            "connection" -> {
                try {
                    result.success(connectionInfo())
                } catch (e: Throwable) {
                    result.error("not_ready", e.message ?: "引擎未就绪", null)
                }
            }
            // 工作区读数不依赖引擎运行态：首页抬头即使引擎停止也要显示真实目录。
            "workspace" -> handleWorkspace("workspace", call, result)
            "workspace.list" -> handleWorkspace("workspace.list", call, result)
            "workspace.set" -> handleWorkspace("workspace.set", call, result)
            "workspace.create" -> handleWorkspace("workspace.create", call, result)
            "workspace.remove" -> handleWorkspace("workspace.remove", call, result)
            "workspace.reset" -> handleWorkspace("workspace.reset", call, result)
            "stop" -> {
                EngineService.requestStop(context, EngineService.REASON_USER)
                result.success(true)
            }
            "turnActive" -> {
                val args = call.arguments
                val active = when (args) {
                    is Boolean -> args
                    is Map<*, *> -> args["active"] == true
                    else -> false
                }
                clientTurnActive = active
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun handleWorkspace(method: String, call: MethodCall, result: MethodChannel.Result) {
        val args = (call.arguments as? Map<*, *>)?.entries?.associate { it.key.toString() to it.value }
        val outcome = WorkspaceApi.handle(EnginePaths.workspaceManager(context), method, args)
        if (outcome.success) {
            result.success(outcome.data)
        } else {
            result.error(outcome.errorCode ?: "workspace_error", outcome.errorMessage ?: "工作区操作失败", null)
        }
    }

    /** L2 客户端连接信息：端口来自 status.json 快照，token 是 Core 写在 run/ingress-token 的一次性凭据。 */
    private fun connectionInfo(): Map<String, Any?> {
        val port = snapshot.port
        if (snapshot.phase != EnginePhase.RUNNING || port == null) {
            throw IllegalStateException("引擎未运行（state=${snapshot.phase.wire}）")
        }
        val tokenFile = File(File(root, "run"), "ingress-token")
        val token = if (tokenFile.isFile) tokenFile.readText().trim() else ""
        if (token.isEmpty()) throw IllegalStateException("缺少 run/ingress-token，无法鉴权")
        return mapOf(
            "host" to LoopbackPorts.HOST,
            "port" to port,
            "token" to token,
            // Agent 与 Core 视角的当前工作目录；PRoot 内与宿主同路径。
            "workspacePath" to EnginePaths.currentWorkspace(context).absolutePath,
        )
    }

    /** 供前台服务读取当前快照（通知与后台策略用）。 */
    internal fun currentSnapshot(): EngineSnapshot = snapshot

    internal fun isAppForeground(): Boolean = appForeground

    /** 服务被回收：计时属于进程，服务不在时再确保一次 5 分钟计时仍然有效。 */
    internal fun onServiceDetached() {
        idleTimer.onServiceDetached()
        refreshIdleTimer()
    }

    /** Activity/Service 前后台入口：空闲计时归控制器，服务销毁不会影响它。 */
    fun setAppForeground(foreground: Boolean) {
        appForeground = foreground
        refreshIdleTimer()
    }

    private fun refreshIdleTimer() {
        val current = snapshot
        if (current.phase == EnginePhase.STARTING || current.phase == EnginePhase.RUNNING) {
            idleTimer.update(appForeground, current.hasRunningTurn)
        } else {
            idleTimer.cancel()
        }
    }

    /** 到点仍满足「后台 + 无回合」才停，避免计时期间状态变化造成误杀。 */
    private fun onIdleTimeout() {
        val current = snapshot
        if (appForeground || current.hasRunningTurn) {
            refreshIdleTimer()
            return
        }
        if (current.phase != EnginePhase.STARTING && current.phase != EnginePhase.RUNNING) {
            idleTimer.cancel()
            return
        }
        log("info", "进程级计时到点：应用在后台且无运行中回合，停止引擎")
        stopEngine(EngineService.REASON_IDLE)
    }

    /** 应用回到前台：引擎还在跑但 service 缺失时先重建服务，再决定是否自动启动。 */
    fun onAppForeground() {
        setAppForeground(true)
        val current = snapshot
        if (EngineForegroundGuard.onAppForeground(current.phase, EngineService.isAlive()) ==
            EngineServiceAction.ENSURE_SERVICE
        ) {
            log("info", "引擎状态为 ${current.phase.wire} 但前台服务缺失，重建服务")
            runCatching { EngineService.start(context) }
                .onFailure { log("warn", "重建前台服务失败：${it.message ?: it.javaClass.simpleName}") }
        }
        val phase = current.phase
        if (phase != EnginePhase.PREPARED && phase != EnginePhase.STOPPED) return
        if (autoStartSuppressed) {
            log("info", "用户手动停止过引擎，回到前台不自动启动")
            return
        }
        if (busy.get() || launcher?.isRunning == true) return
        log("info", "应用回到前台且运行时就绪，自动启动引擎")
        startEngine("foreground")
    }

    /** 幂等启动：进行中重复调用只重播当前状态，真正的失败由状态事件告知。由前台服务调用。 */
    fun startEngine(trigger: String = "start") {
        val running = launcher
        if (running != null && running.isRunning) {
            // 包括 Core 崩溃后官方 Supervisor 正在自愈的 STARTING：同进程已有引擎，不能再拉一个。
            publish(snapshot)
            return
        }
        if (!busy.compareAndSet(false, true)) {
            if (stopRequested) {
                // 停止还在清理进程树：排到停止任务之后再启动，避免旧实例未死就抢端口。
                log("info", "等待停止完成后再启动")
                worker.execute { startEngine(trigger) }
                return
            }
            log("info", "已在进行中，重播当前状态")
            publish(snapshot)
            return
        }
        stopRequested = false
        autoStartSuppressed = false
        restartGeneration += 1
        crashRecovery.reset()
        stableSince = 0L
        log("info", "开始启动引擎（触发：$trigger）")
        worker.execute {
            try {
                executeStart()
            } catch (error: Throwable) {
                onStartFailure(error)
            } finally {
                busy.set(false)
            }
        }
    }

    /**
     * 结束引擎：先进入「停止中」，清完整棵进程树与端口后进入「已停止」。
     * 用户停止会抑制前台自动启动；后台空闲停止不会。
     */
    fun stopEngine(reason: String = EngineService.REASON_USER) {
        stopRequested = true
        autoStartSuppressed = reason == EngineService.REASON_USER
        restartGeneration += 1
        crashRecovery.reset()
        idleTimer.cancel()
        val current = launcher
        launcher = null
        val interrupted = shouldMarkTurnInterrupted(activeTurnCount, clientTurnActive)
        activeTurnCount = 0
        clientTurnActive = false

        val stopping = EngineSnapshot(
            phase = EnginePhase.STOPPING,
            detail = "正在停止引擎…",
            port = snapshot.port,
            releaseId = snapshot.releaseId,
            turnInterrupted = interrupted,
            autoStartAllowed = !autoStartSuppressed,
        )
        if (current == null) {
            if (!busy.get()) {
                publish(stopping)
                publish(
                    EngineSnapshot(
                        phase = EnginePhase.STOPPED,
                        detail = stopDetail(reason),
                        port = snapshot.port,
                        releaseId = snapshot.releaseId,
                        turnInterrupted = interrupted,
                        autoStartAllowed = !autoStartSuppressed,
                    ),
                )
            } else {
                publish(stopping)
            }
            return
        }
        if (!busy.compareAndSet(false, true)) {
            // 启动还没收口：单独线程杀掉当前 candidate，start 的健康等待会立刻抛错，
            // 再由 start 的 checkpoint 发布「已停止」，不能被 240s 超时拖住。
            Thread({ runCatching { current.stop() } }, "zmo-engine-stop").apply {
                isDaemon = true
                start()
            }
            publish(stopping)
            return
        }
        publish(stopping)
        worker.execute {
            try {
                current.stop()
                publish(
                    EngineSnapshot(
                        phase = EnginePhase.STOPPED,
                        detail = stopDetail(reason),
                        port = snapshot.port,
                        releaseId = snapshot.releaseId,
                        turnInterrupted = interrupted,
                        autoStartAllowed = !autoStartSuppressed,
                    ),
                )
            } catch (error: Throwable) {
                val detail = "引擎停止失败：${error.message ?: error.javaClass.simpleName}"
                log("fail", detail)
                publish(
                    EngineSnapshot(
                        phase = EnginePhase.ABNORMAL,
                        detail = detail,
                        reasonCode = EngineReason.STOP_FAILED,
                        lastExitReason = detail,
                        turnInterrupted = interrupted,
                        autoStartAllowed = !autoStartSuppressed,
                    ),
                )
            } finally {
                busy.set(false)
            }
        }
    }

    private fun executeStart() {
        val manifest = try {
            AssetsManifest.load(context)
        } catch (error: Throwable) {
            throw EngineStartException(
                "读取内置运行时清单失败：${error.message ?: error.javaClass.simpleName}",
                EngineReason.INSTALL_FAILED,
            )
        }
        log(
            "info",
            "运行时清单: version=${manifest.version} target=${manifest.target} " +
                "node=${manifest.nodeVersion} releaseId=${manifest.releaseId}",
        )

        var release = RuntimeStateProbe.probe(root)
        val needsPrepare = release == null || release.releaseId != manifest.releaseId
        if (needsPrepare) {
            publish(
                EngineSnapshot(
                    EnginePhase.PREPARING,
                    "校验并准备运行时 ${manifest.releaseId}",
                    releaseId = release?.releaseId,
                ),
            )
            release = try {
                RuntimeInstaller(context, manifest, { line -> log("info", line) }).install()
            } catch (error: Throwable) {
                throw EngineStartException(
                    "运行时准备失败：${error.message ?: error.javaClass.simpleName}",
                    EngineReason.INSTALL_FAILED,
                )
            }
            if (stopRequested) {
                publishStoppedAfterCheckpoint("准备期间收到停止请求，放弃启动")
                return
            }
        } else if (snapshot.phase != EnginePhase.STARTING) {
            publish(
                EngineSnapshot(
                    EnginePhase.PREPARED,
                    "运行时已就绪",
                    releaseId = release.releaseId,
                ),
            )
        }

        val rootfs = try {
            Rootfs.ensure(context, manifest.rootfs.sha256, { line -> log("info", line) })
        } catch (error: Throwable) {
            throw EngineStartException(
                "rootfs 准备失败：${error.message ?: error.javaClass.simpleName}",
                EngineReason.INSTALL_FAILED,
            )
        }
        if (stopRequested) {
            publishStoppedAfterCheckpoint("准备 rootfs 期间收到停止请求，放弃启动")
            return
        }
        if (needsPrepare && snapshot.phase != EnginePhase.STARTING) {
            publish(
                EngineSnapshot(
                    EnginePhase.PREPARED,
                    "运行时已准备完成",
                    releaseId = release.releaseId,
                ),
            )
        }

        publish(
            EngineSnapshot(
                EnginePhase.STARTING,
                "分配回环端口并启动 Server CLI",
                releaseId = release.releaseId,
            ),
        )
        val started = startWithPortRetry(release, rootfs)
        if (stopRequested) {
            // 启动过程中用户已点停止：连刚拉起的实例一起清掉，避免留下“幽灵引擎”。
            log("info", "启动完成时收到停止请求，回收本次实例")
            started.launcher.stop()
            this.launcher = null
            publishStoppedAfterCheckpoint("启动完成时收到停止请求，引擎已停止")
            return
        }

        this.launcher = started.launcher
        val runtime = started.launcher.readRuntimeStatus()
        activeTurnCount = runtime?.runningTaskCount ?: 0
        stableSince = System.currentTimeMillis()
        publish(
            EngineSnapshot(
                EnginePhase.RUNNING,
                "127.0.0.1:${started.health.port} · v${started.health.version}",
                port = started.health.port,
                releaseId = release.releaseId,
                runningTaskCount = activeTurnCount,
                restartCount = crashRecovery.restartCount,
                turnInterrupted = snapshot.turnInterrupted,
                autoStartAllowed = true,
            ),
        )
        log(
            "info",
            "===== 引擎运行中: host=${started.health.host} port=${started.health.port} " +
                "pid=${started.health.pid} =====",
        )
        watch(started.launcher)
    }

    private data class StartedEngine(val launcher: EngineLauncher, val health: EngineHealth)

    /**
     * 端口重试：每次先挑一个可绑定的 127.0.0.1 随机端口，再让 Core 绑同一个端口。
     * 只有 lastExitReason / core.log 明确是 EADDRINUSE 时才换端口；其它失败立即上报，
     * 避免把运行时坏了也拖成 3 次长等待。连续 3 次失败进入异常（port_unavailable）。
     */
    private fun startWithPortRetry(release: InstalledRelease, rootfs: File): StartedEngine {
        val excluded = mutableSetOf<Int>()
        var lastError: EngineStartException? = null
        for (attempt in 1..LoopbackPorts.MAX_ATTEMPTS) {
            if (stopRequested) throw EngineStartException("用户停止", EngineReason.STOP_FAILED)
            val port = LoopbackPorts.choose(excluded)
            if (port == null) {
                lastError = EngineStartException(
                    EngineReason.human(EngineReason.PORT_UNAVAILABLE),
                    EngineReason.PORT_UNAVAILABLE,
                    portConflict = true,
                )
                break
            }
            publish(
                EngineSnapshot(
                    EnginePhase.STARTING,
                    "分配本机端口 127.0.0.1:$port（$attempt/${LoopbackPorts.MAX_ATTEMPTS}）",
                    port = port,
                    releaseId = release.releaseId,
                ),
            )
            val candidate = EngineLauncher(
                context = context,
                root = root,
                rootfs = rootfs,
                release = release,
                log = { line -> log("info", line) },
                forcedPort = port,
            )
            this.launcher = candidate
            try {
                publish(
                    EngineSnapshot(
                        EnginePhase.STARTING,
                        "启动 Core 并等待健康检查（127.0.0.1:$port）",
                        port = port,
                        releaseId = release.releaseId,
                    ),
                )
                val health = candidate.start()
                log("info", "[start] 端口 127.0.0.1:$port 第 $attempt 次尝试成功")
                return StartedEngine(candidate, health)
            } catch (error: EngineStartException) {
                lastError = error
                runCatching { candidate.stop() }
                this.launcher = null
                if (stopRequested) throw error
                if (!error.portConflict) throw error
                log("warn", "端口 $port 冲突，换端口重试（$attempt/${LoopbackPorts.MAX_ATTEMPTS}）")
                publish(
                    EngineSnapshot(
                        EnginePhase.STARTING,
                        "端口 $port 被占用，正在换端口（$attempt/${LoopbackPorts.MAX_ATTEMPTS}）",
                        releaseId = release.releaseId,
                    ),
                )
            }
        }
        log("fail", "连续 ${LoopbackPorts.MAX_ATTEMPTS} 次端口失败：${lastError?.message ?: "没有可用端口"}")
        throw EngineStartException(
            EngineReason.human(EngineReason.PORT_UNAVAILABLE),
            EngineReason.PORT_UNAVAILABLE,
            portConflict = true,
        )
    }

    private fun onStartFailure(error: Throwable) {
        this.launcher?.stop()
        this.launcher = null
        activeTurnCount = 0
        if (stopRequested) {
            publishStoppedAfterCheckpoint("停止请求已生效，引擎未启动")
            return
        }
        val startError = error as? EngineStartException
        val code = startError?.reasonCode ?: EngineReason.START_FAILED
        // UI 只放一句人话；完整诊断（含 core.log 尾部）进 lastExitReason 与 logcat。
        val detail = EngineReason.human(code)
        val diagnostic = startError?.message?.takeIf { it.isNotBlank() }
            ?: "${error.javaClass.simpleName}: ${error.message ?: ""}"
        log("fail", "引擎启动失败（$code）：$diagnostic")
        publish(
            EngineSnapshot(
                EnginePhase.ABNORMAL,
                detail,
                reasonCode = code,
                lastExitReason = diagnostic,
                restartCount = crashRecovery.restartCount,
                turnInterrupted = snapshot.turnInterrupted,
            ),
        )
    }

    /** 运行后就绪态不再是终态：进程死了要如实翻转；非用户停止则按 1s、3s 自动重启。 */
    private fun watch(launcher: EngineLauncher) {
        Thread {
            var lastCount = activeTurnCount
            while (this.launcher === launcher) {
                try {
                    Thread.sleep(TASK_POLL_MS)
                } catch (error: InterruptedException) {
                    return@Thread
                }
                if (this.launcher !== launcher) return@Thread
                val runtime = launcher.readRuntimeStatus()
                if (runtime != null) {
                    // 必须在把 runningTaskCount 归零前抓住「刚才有没有回合」，否则 Core 崩溃丢中断标记。
                    val hadRunningTurn = activeTurnCount > 0 || snapshot.runningTaskCount > 0
                    if (runtime.runningTaskCount != lastCount) {
                        lastCount = runtime.runningTaskCount
                        activeTurnCount = runtime.runningTaskCount
                        publish(
                            snapshot.copy(
                                runningTaskCount = runtime.runningTaskCount,
                                turnInterrupted = if (runtime.runningTaskCount > 0) false else snapshot.turnInterrupted,
                            ),
                        )
                    }
                    if (snapshot.phase == EnginePhase.RUNNING) {
                        when (runtime.state) {
                            "ready" -> Unit
                            "crashed", "starting" -> {
                                val interrupted = hadRunningTurn || snapshot.turnInterrupted
                                activeTurnCount = 0
                                lastCount = 0
                                publish(
                                    snapshot.copy(
                                        phase = EnginePhase.STARTING,
                                        detail = "Core 异常退出，等待官方 Supervisor 自愈…",
                                        port = null,
                                        runningTaskCount = 0,
                                        lastExitReason = runtime.lastExitReason,
                                        turnInterrupted = interrupted,
                                    ),
                                )
                            }
                            "crash-loop-stopped" -> {
                                onUnexpectedExit(
                                    launcher,
                                    EngineReason.CORE_CRASH_LOOP,
                                    "Core 反复崩溃，Supervisor 已停止自愈" +
                                        (runtime.lastExitReason?.let { "：$it" } ?: ""),
                                )
                                return@Thread
                            }
                            "stopped", "stop-failed" -> {
                                onUnexpectedExit(
                                    launcher,
                                    EngineReason.START_FAILED,
                                    "Core 意外停止（state=${runtime.state}）" +
                                        (runtime.lastExitReason?.let { "：$it" } ?: ""),
                                )
                                return@Thread
                            }
                        }
                    } else if (snapshot.phase == EnginePhase.STARTING) {
                        when (runtime.state) {
                            "ready" -> {
                                // 官方 Supervisor 自愈成功：同一 proot 进程换了新端口，回到运行中。
                                val port = runtime.port ?: 0
                                if (port > 0) {
                                    launcher.adoptPort(port)
                                    activeTurnCount = runtime.runningTaskCount
                                    lastCount = activeTurnCount
                                    stableSince = System.currentTimeMillis()
                                    publish(
                                        EngineSnapshot(
                                            EnginePhase.RUNNING,
                                            "127.0.0.1:$port",
                                            port = port,
                                            releaseId = snapshot.releaseId,
                                            runningTaskCount = activeTurnCount,
                                            restartCount = crashRecovery.restartCount,
                                            turnInterrupted = snapshot.turnInterrupted,
                                        ),
                                    )
                                }
                            }
                            "crash-loop-stopped" -> {
                                onUnexpectedExit(
                                    launcher,
                                    EngineReason.CORE_CRASH_LOOP,
                                    "Core 反复崩溃，Supervisor 已停止自愈" +
                                        (runtime.lastExitReason?.let { "：$it" } ?: ""),
                                )
                                return@Thread
                            }
                            "stopped", "stop-failed" -> {
                                onUnexpectedExit(
                                    launcher,
                                    EngineReason.START_FAILED,
                                    "Core 意外停止（state=${runtime.state}）" +
                                        (runtime.lastExitReason?.let { "：$it" } ?: ""),
                                )
                                return@Thread
                            }
                        }
                    }
                }
                if (!launcher.isRunning) {
                    onUnexpectedExit(
                        launcher,
                        EngineReason.CRASH_RESTART_EXHAUSTED,
                        "引擎进程异常退出",
                    )
                    return@Thread
                }
                if (stableSince > 0 && System.currentTimeMillis() - stableSince >= STABLE_RESET_MS) {
                    stableSince = 0L
                    if (crashRecovery.restartCount > 0) {
                        crashRecovery.reset()
                        log("info", "引擎稳定运行 ${STABLE_RESET_MS / 1000}s，重置崩溃重启次数")
                        publish(snapshot.copy(restartCount = 0))
                    }
                }
            }
        }.apply {
            name = "zmo-engine-watch"
            isDaemon = true
            start()
        }
    }

    private fun onUnexpectedExit(
        launcher: EngineLauncher,
        exhaustedReason: String,
        message: String,
    ) {
        if (stopRequested || this.launcher !== launcher) return
        if (!busy.compareAndSet(false, true)) return
        try {
            this.launcher = null
            val runtime = launcher.readRuntimeStatus()
            runCatching { launcher.stop() }
            val interrupted =
                shouldMarkTurnInterrupted(activeTurnCount, clientTurnActive) ||
                    snapshot.runningTaskCount > 0 ||
                    snapshot.turnInterrupted
            activeTurnCount = 0
            clientTurnActive = false
            val lastExit = message + (runtime?.lastExitReason?.let { "：$it" } ?: "")
            if (stopRequested) return
            if (exhaustedReason == EngineReason.CORE_CRASH_LOOP) {
                val detail = EngineReason.human(exhaustedReason)
                log("fail", "$detail（$lastExit）")
                publish(
                    EngineSnapshot(
                        EnginePhase.ABNORMAL,
                        detail,
                        reasonCode = exhaustedReason,
                        lastExitReason = lastExit,
                        restartCount = crashRecovery.restartCount,
                        turnInterrupted = interrupted,
                    ),
                )
                return
            }
            val delay = crashRecovery.nextDelayMs()
            if (delay == null) {
                val detail = EngineReason.human(EngineReason.CRASH_RESTART_EXHAUSTED)
                log("fail", "$detail（$lastExit）")
                publish(
                    EngineSnapshot(
                        EnginePhase.ABNORMAL,
                        detail,
                        reasonCode = EngineReason.CRASH_RESTART_EXHAUSTED,
                        lastExitReason = lastExit,
                        restartCount = crashRecovery.restartCount,
                        turnInterrupted = interrupted,
                    ),
                )
                return
            }
            val attempt = crashRecovery.restartCount
            log("warn", "引擎进程异常退出，${delay / 1000}s 后自动重启（$attempt/${CrashRecoveryPolicy.MAX_RESTARTS}）: $lastExit")
            publish(
                EngineSnapshot(
                    EnginePhase.STARTING,
                    "引擎异常退出，${delay / 1000}s 后自动重启（$attempt/${CrashRecoveryPolicy.MAX_RESTARTS}）",
                    lastExitReason = lastExit,
                    restartCount = attempt,
                    turnInterrupted = interrupted,
                ),
            )
            scheduleCrashRestart(delay)
        } finally {
            busy.set(false)
        }
    }

    private fun scheduleCrashRestart(delayMs: Long) {
        val generation = ++restartGeneration
        Thread {
            try {
                Thread.sleep(delayMs)
            } catch (error: InterruptedException) {
                return@Thread
            }
            if (stopRequested || generation != restartGeneration) return@Thread
            if (!busy.compareAndSet(false, true)) {
                log("warn", "崩溃重启时引擎正忙，跳过本次自动重启")
                return@Thread
            }
            log("info", "执行崩溃后的自动重启")
            worker.execute {
                try {
                    executeStart()
                } catch (error: Throwable) {
                    onStartFailure(error)
                } finally {
                    busy.set(false)
                }
            }
        }.apply {
            name = "zmo-engine-restart"
            isDaemon = true
            start()
        }
    }

    private fun publishStoppedAfterCheckpoint(detail: String) {
        publish(
            EngineSnapshot(
                EnginePhase.STOPPED,
                detail,
                releaseId = snapshot.releaseId,
                turnInterrupted = snapshot.turnInterrupted,
                autoStartAllowed = !autoStartSuppressed,
            ),
        )
    }

    private fun publish(next: EngineSnapshot) {
        val previous = snapshot
        if (previous.phase != next.phase && !previous.phase.canMoveTo(next.phase)) {
            log("warn", "状态迁移 ${previous.phase.wire} → ${next.phase.wire} 不在主路径，按实际状态发布")
        }
        snapshot = next
        log(
            "info",
            "状态 → ${next.phase.wire}（${next.detail}）" +
                (next.reasonCode?.let { " reason=$it" } ?: ""),
        )
        // 通知与后台策略跟着状态/回合数走；先发状态再刷新计时，
        // 避免计时器恰好到期时 STOPPING 被本次 RUNNING 事件反向覆盖。
        EngineService.onEngineState(context, next)
        main.post {
            channel?.invokeMethod("state", next.toMap())
        }
        refreshIdleTimer()
    }

    private fun stopDetail(reason: String): String = when (reason) {
        EngineService.REASON_IDLE -> "后台无任务满 5 分钟，引擎已停止"
        else -> "引擎已停止"
    }

    private fun log(level: String, text: String) {
        if (level == "fail") Log.e(TAG, text) else Log.i(TAG, text)
        if (logEvents.get() >= LOG_EVENT_LIMIT) return
        logEvents.incrementAndGet()
        main.post { channel?.invokeMethod("log", mapOf("level" to level, "text" to text)) }
    }
}
