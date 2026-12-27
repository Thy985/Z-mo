package com.zcode.mobile.engine

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.IBinder
import android.util.Log
import com.zcode.mobile.MainActivity
import com.zcode.mobile.R

/**
 * 前台服务：托管本机引擎的安装/启动/停止，让引擎在切后台、锁屏、划掉最近任务后继续运行。
 *
 * 分工：
 * - 本服务只做生命周期入口与通知（低打扰渠道 + 「停止引擎」按钮），真正的安装/启动状态机仍在
 *   [EngineController]（进程内单例，幂等启动）；
 * - `START_STICKY`：系统回收进程后会重建服务，`onStartCommand` 收到 null intent 时按同一路径恢复引擎；
 *   控制器与 release 安装都是幂等的，不会产生第二个 supervisor；
 * - 不在 `onTaskRemoved` 里 stopSelf：划掉最近任务只结束 Activity，引擎继续。
 */
class EngineService : Service() {
    companion object {
        private const val TAG = "ZmoEngine"
        private const val CHANNEL_ID = "zmo-engine"
        private const val NOTIFICATION_ID = 0x5A01
        private const val ACTION_START = "com.zcode.mobile.engine.START"
        private const val ACTION_STOP = "com.zcode.mobile.engine.STOP"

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
        fun requestStop(context: Context) {
            context.startService(Intent(context, EngineService::class.java).setAction(ACTION_STOP))
        }

        /** 状态机每次发布都刷新通知文案；引擎已停止/未安装时不重新发通知（由 stopForeground 负责清除）。 */
        fun updateNotification(context: Context, state: String, detail: String) {
            if (state == "not_installed" || state == "stopped") return
            val manager = context.getSystemService(NotificationManager::class.java) ?: return
            runCatching { manager.notify(NOTIFICATION_ID, build(context, labelFor(state), detail)) }
        }

        private fun labelFor(state: String): String = when (state) {
            "ready" -> "引擎已就绪"
            "installing" -> "正在安装运行时"
            "starting" -> "引擎启动中"
            "failed" -> "引擎启动失败"
            else -> "引擎运行中"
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
                Intent(context, EngineService::class.java).setAction(ACTION_STOP),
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
                .addAction(0, "停止引擎", stop)
                .build()
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        ensureChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            Log.i(TAG, "[service] 收到停止引擎指令")
            EngineController.obtain(applicationContext).stopEngine()
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        // 粘性重启时 intent 可能为 null：先进入前台（5s 内），再按同一幂等路径恢复引擎。
        startForeground(NOTIFICATION_ID, build(this, "引擎启动中", "正在恢复本机引擎…"))
        EngineController.obtain(applicationContext).startEngine()
        return START_STICKY
    }

    /** 划掉最近任务只结束 Activity：这里刻意不停服务，引擎继续跑。 */
    override fun onTaskRemoved(rootIntent: Intent?) {
        Log.i(TAG, "[service] 任务从最近列表移除，引擎继续运行")
        super.onTaskRemoved(rootIntent)
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "本机引擎",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "保持本机 Agent 引擎在后台运行；可在通知里停止"
            setShowBadge(false)
            enableVibration(false)
            setSound(null, null)
        }
        manager.createNotificationChannel(channel)
    }
}
