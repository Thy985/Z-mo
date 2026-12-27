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
 * 本机引擎状态机：未安装 → 安装中 → 启动中 → 就绪 / 失败。
 *
 * 所有重活都在单线程 executor 上跑；状态与日志通过 MethodChannel 事件回给 Flutter，
 * 同时写 logcat（tag: ZmoEngine），真机排查以 logcat 为准。
 */
class EngineController(private val context: Context) {
    companion object {
        const val CHANNEL = "zmo/engine"
        private const val TAG = "ZmoEngine"
        /** 日志回传上限：解压进度行很多，UI 不需要全量，logcat 仍保留全部。 */
        private const val LOG_EVENT_LIMIT = 600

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
    }

    private data class Snapshot(
        val state: String,
        val detail: String,
        val port: Int? = null,
        val releaseId: String? = null,
    ) {
        fun toMap(): Map<String, Any?> = mapOf(
            "state" to state,
            "detail" to detail,
            "port" to port,
            "releaseId" to releaseId,
        )
    }

    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "zmo-engine").apply { isDaemon = true }
    }
    private val busy = AtomicBoolean(false)
    private val logEvents = AtomicInteger(0)

    /** 用户/通知触发过停止：install 与启动之间的检查点据此中止，避免停完又冒出实例。 */
    @Volatile
    private var stopRequested = false

    @Volatile
    private var snapshot = Snapshot("not_installed", "运行时未安装")

    @Volatile
    private var launcher: EngineLauncher? = null

    private val root: File get() = EnginePaths.serverRoot(context)

    @Volatile
    private var channel: MethodChannel? = null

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
                    // 引擎仍是「已停止」而不是「未安装」，UI 可等回到前台后重试。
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
            "stop" -> {
                EngineService.requestStop(context)
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    /** L2 客户端连接信息：端口来自 status.json 快照，token 是 Core 写在 run/ingress-token 的一次性凭据。 */
    private fun connectionInfo(): Map<String, Any?> {
        val port = snapshot.port
        if (snapshot.state != "ready" || port == null) {
            throw IllegalStateException("引擎未就绪（state=${snapshot.state}）")
        }
        val tokenFile = File(File(root, "run"), "ingress-token")
        val token = if (tokenFile.isFile) tokenFile.readText().trim() else ""
        if (token.isEmpty()) throw IllegalStateException("缺少 run/ingress-token，无法鉴权")
        return mapOf(
            "host" to "127.0.0.1",
            "port" to port,
            "token" to token,
            // Agent 与 Core 视角的默认工作目录；PRoot 内与宿主同路径。
            "workspacePath" to EnginePaths.workspaceDir(context).absolutePath,
        )
    }

    /** 幂等启动：进行中重复调用只重播当前状态，真正的失败由状态事件告知。由前台服务调用。 */
    fun startEngine() {
        val running = launcher
        if (running != null && running.isRunning && snapshot.state == "ready") {
            publish(snapshot)
            return
        }
        if (!busy.compareAndSet(false, true)) {
            if (stopRequested) {
                // 停止还在清理进程树：排到停止任务之后再启动，避免旧实例未死就抢端口。
                log("info", "等待停止完成后再启动")
                worker.execute { startEngine() }
                return
            }
            log("info", "已在进行中，重播当前状态")
            publish(snapshot)
            return
        }
        stopRequested = false
        publish(Snapshot("installing", "读取内置运行时清单…"))
        worker.execute {
            try {
                execute()
            } catch (e: Throwable) {
                val detail = e.message ?: e.javaClass.simpleName
                log("fail", "引擎启动失败: ${e.javaClass.simpleName}: $detail")
                publish(Snapshot("failed", detail))
            } finally {
                busy.set(false)
            }
        }
    }

    /**
     * 结束引擎：标记 stopRequested 后先占住 busy，等整棵进程树清理与端口释放完成才允许再次启动；
     * stopForeground/stopSelf 由服务在调用后立即处理。
     */
    fun stopEngine() {
        stopRequested = true
        val current = launcher
        launcher = null
        if (current == null) {
            // 安装/启动进行中：execute 会在下一个检查点自行退出并发布 stopped。
            if (!busy.get()) publish(Snapshot("stopped", "引擎未在运行"))
            return
        }
        busy.set(true)
        worker.execute {
            try {
                current.stop()
                publish(Snapshot("stopped", "引擎已停止"))
            } finally {
                busy.set(false)
            }
        }
    }

    private fun execute() {
        val manifest = AssetsManifest.load(context)
        log(
            "info",
            "运行时清单: version=${manifest.version} target=${manifest.target} " +
                "node=${manifest.nodeVersion} releaseId=${manifest.releaseId}",
        )
        publish(Snapshot("installing", "校验并安装运行时 ${manifest.releaseId}"))
        val release = RuntimeInstaller(context, manifest, { line -> log("info", line) }).install()
        if (stopRequested) {
            log("info", "安装期间收到停止请求，放弃启动")
            publish(Snapshot("stopped", "引擎已停止"))
            return
        }

        val rootfs = Rootfs.ensure(context, manifest.rootfs.sha256, { line -> log("info", line) })
        if (stopRequested) {
            log("info", "准备 rootfs 期间收到停止请求，放弃启动")
            publish(Snapshot("stopped", "引擎已停止"))
            return
        }

        publish(
            Snapshot(
                "starting",
                "启动 Server CLI（${if (release.reused) "复用已安装运行时" else "首次安装完成"}）",
                releaseId = release.releaseId,
            ),
        )
        val launcher = EngineLauncher(context, root, rootfs, release, { line ->
            log("info", line)
        })
        this.launcher = launcher
        val health = launcher.start()
        if (stopRequested) {
            // 启动过程中用户已点停止：连刚拉起的实例一起清掉，避免留下“幽灵引擎”。
            log("info", "启动完成时收到停止请求，回收本次实例")
            launcher.stop()
            this.launcher = null
            publish(Snapshot("stopped", "引擎已停止"))
            return
        }
        publish(
            Snapshot(
                "ready",
                "127.0.0.1:${health.port} · v${health.version}",
                port = health.port,
                releaseId = release.releaseId,
            ),
        )
        log("info", "===== 引擎就绪: port=${health.port} pid=${health.pid} =====")
        watch(launcher)
    }

    /** L0 之后就绪态不再是终态：进程死了要如实翻成失败，而不是继续显示"就绪"。 */
    private fun watch(launcher: EngineLauncher) {
        Thread {
            while (this.launcher === launcher) {
                Thread.sleep(3_000)
                if (this.launcher !== launcher) return@Thread
                if (!launcher.isRunning) {
                    log("fail", "引擎进程已退出，状态回落到失败")
                    if (this.launcher === launcher) this.launcher = null
                    publish(Snapshot("failed", "引擎进程已退出（详见 logcat: $TAG）"))
                    return@Thread
                }
            }
        }.apply {
            name = "zmo-engine-watch"
            isDaemon = true
            start()
        }
    }

    private fun publish(next: Snapshot) {
        snapshot = next
        log("info", "状态 → ${next.state}（${next.detail}）")
        // 通知文案跟着状态走：服务前台常驻，用户在任何界面都能看到引擎是否就绪。
        EngineService.updateNotification(context, next.state, next.detail)
        main.post {
            channel?.invokeMethod(
                "state",
                mapOf(
                    "state" to next.state,
                    "detail" to next.detail,
                    "port" to next.port,
                    "releaseId" to next.releaseId,
                ),
            )
        }
    }

    private fun log(level: String, text: String) {
        if (level == "fail") Log.e(TAG, text) else Log.i(TAG, text)
        if (logEvents.get() >= LOG_EVENT_LIMIT) return
        logEvents.incrementAndGet()
        main.post { channel?.invokeMethod("log", mapOf("level" to level, "text" to text)) }
    }
}
