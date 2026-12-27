package com.zcode.mobile.engine

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import com.zcode.mobile.MainActivity
import com.zcode.mobile.R

/**
 * 前台服务：托管本机引擎的安装/启动/停止，并在「有运行中回合」时用 specialUse 前台服务保活。
 *
 * 分工：
 * - 本服务只做生命周期入口、通知与后台空闲计时，真正的状态机在 [EngineController]；
 * - 有运行中回合（官方 status.json 的 `runningTaskCount > 0`）时保持前台服务与
 *   「ZCode 正在执行任务」通知，通知里带停止入口；
 * - 应用在后台且没有运行中回合时开始 5 分钟计时，到点停引擎并清除通知；
 * - `stopWithTask=false`：划掉最近任务只结束 Activity，引擎继续。
 */
class EngineService : Service() {
    companion object {
        private const val TAG = "ZmoEngine"
        private const val CHANNEL_ID = "zmo-engine"
        private const val NOTIFICATION_ID = 0x5A01
        private const val ACTION_START = "com.zcode.mobile.engine.START"
        private const val ACTION_STOP = "com.zcode.mobile.engine.STOP"
        private const val EXTRA_REASON = "reason"

        const val REASON_USER = "user"
        const val REASON_IDLE = "idle"

        private val main = Handler(Looper.getMainLooper())
        private val idlePolicy = EngineIdlePolicy()

        @Volatile
        private var appForeground = false

        @Volatile
        private var appContext: Context? = null

        @Volatile
        private var instance: EngineService? = null

        /** 停止收口期间又收到启动：不要把服务 stopSelf 掉，否则排队的启动会失去前台服务。 */
        @Volatile
        private var startRequested = false

        /** 后台无任务满 5 分钟：停引擎、清通知；单测直接测 [EngineIdlePolicy]，这里只做调度。 */
        private val idleStop = Runnable {
            val context = appContext ?: return@Runnable
            val now = SystemClock.elapsedRealtime()
            if (!idlePolicy.shouldStop(now)) {
                applyPolicy(context, EngineController.obtain(context).currentSnapshot())
                return@Runnable
            }
            Log.i(TAG, "[service] 后台无任务满 5 分钟，停止引擎")
            EngineController.obtain(context).stopEngine(REASON_IDLE)
            instance?.stopForeground(STOP_FOREGROUND_REMOVE)
            cancelNotification(context)
        }

        /** 由 Activity/通道触发：确保服务在前台并让控制器幂等启动引擎。 */
        fun start(context: Context) {
            val intent = Intent(context, EngineService::class.java).setAction(ACTION_START)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        /** 通知按钮与页面「停止引擎」共用：走服务，保证 stopForeground 与进程结束顺序一致。 */
        fun requestStop(context: Context, reason: String = REASON_USER) {
            context.startService(
                Intent(context, EngineService::class.java)
                    .setAction(ACTION_STOP)
                    .putExtra(EXTRA_REASON, reason),
            )
        }

        /** Activity 前后台切换入口；回到前台时由控制器决定是否自动启动。 */
        fun setAppForeground(context: Context, foreground: Boolean) {
            val application = context.applicationContext
            main.post {
                appContext = application
                appForeground = foreground
                val controller = EngineController.obtain(application)
                applyPolicy(application, controller.currentSnapshot())
                if (foreground) controller.onAppForeground()
            }
        }

        /** 控制器每次发布状态都会调这里：维护通知与后台计时，不直接改状态。 */
        internal fun onEngineState(context: Context, snapshot: EngineSnapshot) {
            val application = context.applicationContext
            appContext = application
            main.post { handleState(application, snapshot) }
        }

        private fun handleState(context: Context, snapshot: EngineSnapshot) {
            val service = instance
            if (snapshot.phase == EnginePhase.PREPARING ||
                snapshot.phase == EnginePhase.STARTING ||
                snapshot.phase == EnginePhase.RUNNING
            ) {
                startRequested = false
            }
            val hasTurn = snapshot.hasRunningTurn &&
                (snapshot.phase == EnginePhase.RUNNING || snapshot.phase == EnginePhase.STARTING)
            when {
                hasTurn -> service?.enterForeground(
                    build(
                        context,
                        "ZCode 正在执行任务",
                        "引擎 127.0.0.1:${snapshot.port ?: "-"} · ${snapshot.runningTaskCount} 个回合运行中",
                    ),
                )
                snapshot.phase == EnginePhase.PREPARING || snapshot.phase == EnginePhase.STARTING ->
                    // 启动阶段必须保持前台服务，否则切后台会被系统直接收走。
                    service?.enterForeground(build(context, "引擎启动中", snapshot.detail))
                else -> {
                    service?.stopForeground(STOP_FOREGROUND_REMOVE)
                    cancelNotification(context)
                }
            }
            if (snapshot.phase == EnginePhase.STOPPED ||
                snapshot.phase == EnginePhase.NOT_PREPARED ||
                snapshot.phase == EnginePhase.ABNORMAL
            ) {
                idlePolicy.reset()
                main.removeCallbacks(idleStop)
                service?.stopForeground(STOP_FOREGROUND_REMOVE)
                cancelNotification(context)
                if (snapshot.phase == EnginePhase.STOPPED && startRequested) {
                    // 用户在停止收口时点了启动：保留服务，等控制器把队列里的启动跑起来。
                    return
                }
                // 后台空闲停止正好在用户回前台时完成：停止后补一次自动启动，避免停在已停止。
                if (snapshot.phase == EnginePhase.STOPPED && appForeground && snapshot.autoStartAllowed) {
                    main.post { EngineController.obtain(context).onAppForeground() }
                }
                startRequested = false
                service?.stopSelf()
            }
            applyPolicy(context, snapshot)
        }

        private fun applyPolicy(context: Context, snapshot: EngineSnapshot) {
            if (snapshot.phase != EnginePhase.RUNNING && snapshot.phase != EnginePhase.STARTING) {
                idlePolicy.reset()
                main.removeCallbacks(idleStop)
                return
            }
            val hasTurn = snapshot.hasRunningTurn &&
                (snapshot.phase == EnginePhase.RUNNING || snapshot.phase == EnginePhase.STARTING)
            val now = SystemClock.elapsedRealtime()
            val shouldStop = idlePolicy.update(appForeground, hasTurn, now)
            main.removeCallbacks(idleStop)
            if (shouldStop) {
                main.post(idleStop)
            } else {
                val remaining = idlePolicy.remainingMs(now)
                if (remaining != null) main.postDelayed(idleStop, remaining)
            }
        }

        private fun cancelNotification(context: Context) {
            val manager = context.getSystemService(NotificationManager::class.java) ?: return
            runCatching { manager.cancel(NOTIFICATION_ID) }
        }

        private fun build(context: Context, title: String, text: String): Notification {
            val open = PendingIntent.getActivity(
                context,
                0,
                Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val stop = PendingIntent.getService(
                context,
                1,
                Intent(context, EngineService::class.java)
                    .setAction(ACTION_STOP)
                    .putExtra(EXTRA_REASON, REASON_USER),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(context, CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }
            return builder
                .setSmallIcon(R.drawable.ic_stat_zmo)
                .setContentTitle(title)
                .setContentText(text)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setShowWhen(false)
                .setContentIntent(open)
                .setCategory(Notification.CATEGORY_SERVICE)
                .addAction(0, "停止引擎", stop)
                .build()
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        appContext = applicationContext
        ensureChannel()
    }

    override fun onDestroy() {
        instance = null
        main.removeCallbacks(idleStop)
        super.onDestroy()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            val reason = intent.getStringExtra(EXTRA_REASON) ?: REASON_USER
            Log.i(TAG, "[service] 收到停止引擎指令（$reason）")
            startRequested = false
            EngineController.obtain(applicationContext).stopEngine(reason)
            return START_NOT_STICKY
        }
        // 粘性重启时 intent 可能为 null：先进入前台（5s 内），再按同一幂等路径恢复引擎。
        startRequested = true
        enterForeground(build(this, "引擎启动中", "正在恢复本机引擎…"))
        EngineController.obtain(applicationContext).startEngine("service")
        return START_STICKY
    }

    /** 划掉最近任务只结束 Activity：这里刻意不停服务，引擎继续跑；无回合则按后台 5 分钟计时。 */
    override fun onTaskRemoved(rootIntent: Intent?) {
        Log.i(TAG, "[service] 任务从最近列表移除，引擎继续运行")
        setAppForeground(applicationContext, false)
        super.onTaskRemoved(rootIntent)
    }

    private fun enterForeground(notification: Notification) {
        runCatching { startForeground(NOTIFICATION_ID, notification) }
            .onFailure { Log.w(TAG, "[service] startForeground 失败: ${it.message}") }
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "本机引擎任务",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "有 Agent 回合运行时保持引擎在后台执行；可在通知里停止"
            setShowBadge(false)
            enableVibration(false)
            setSound(null, null)
        }
        manager.createNotificationChannel(channel)
    }
}
