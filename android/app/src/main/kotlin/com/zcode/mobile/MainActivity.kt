package com.zcode.mobile

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import com.zcode.mobile.engine.EngineController
import com.zcode.mobile.engine.EngineService
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Flutter 壳层：只负责绑定通道、通知权限与前后台事件。
 *
 * 引擎生命周期由 `EngineService`（前台服务）托管：Activity 销毁（包括划掉最近任务）不再结束引擎，
 * 控制器是进程内单例，重新打开应用时会通过 `status` 重播当前状态。
 */
class MainActivity : FlutterActivity() {
    private var attachmentStore: AttachmentStore? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        requestNotificationPermission()
    }

    /** 系统文件选择器的结果回给 `zmo/attachment`；其余请求继续交给 Flutter 插件链。 */
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        attachmentStore?.onActivityResult(requestCode, resultCode, data)
        super.onActivityResult(requestCode, resultCode, data)
    }

    /** M2 启动时机：应用回到前台且运行时就绪时自动启动（用户手动停止的除外）。 */
    override fun onResume() {
        super.onResume()
        EngineService.setAppForeground(applicationContext, true)
    }

    /** 切后台/锁屏：有运行中回合保持前台服务；没有则开始 5 分钟空闲计时。 */
    override fun onPause() {
        EngineService.setAppForeground(applicationContext, false)
        super.onPause()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        val selfCheckChannel = MethodChannel(messenger, SelfCheck.CHANNEL)
        val selfCheck = SelfCheck(applicationContext, selfCheckChannel)
        selfCheckChannel.setMethodCallHandler(selfCheck::handle)

        // 首启引导与设备检查：只回设备事实与完成标记，判定在 Dart 侧。
        val deviceChannel = MethodChannel(messenger, DeviceCheck.CHANNEL)
        val deviceCheck = DeviceCheck(applicationContext)
        deviceChannel.setMethodCallHandler(deviceCheck::handle)

        // 外观偏好：风格/明暗/玻璃/字号/减少动态存 SharedPreferences，启动首帧前读取。
        val appearanceChannel = MethodChannel(messenger, AppearanceStore.CHANNEL)
        val appearance = AppearanceStore(applicationContext)
        appearanceChannel.setMethodCallHandler(appearance::handle)

        // 会话快照：本地 JSON 存 SharedPreferences，B1 对话/首页/抽屉共用。
        val sessionChannel = MethodChannel(messenger, SessionStore.CHANNEL)
        val sessionStore = SessionStore(applicationContext)
        sessionChannel.setMethodCallHandler(sessionStore::handle)

        // 应用内模型配置：Key 走 Keystore 加密，配置文件写到 serverRoot 下。
        val byokChannel = MethodChannel(messenger, ByokStore.CHANNEL)
        val byok = ByokStore(applicationContext)
        byokChannel.setMethodCallHandler(byok::handle)

        // ZCode 账号登录：在 proot 里跑官方 CLI 的 device flow，stdout 经事件通道回传。
        val authChannel = MethodChannel(messenger, AuthLogin.CHANNEL)
        val auth = AuthLogin(applicationContext, authChannel)
        authChannel.setMethodCallHandler(auth::handle)

        // 附件：系统选择器 + 应用私有副本；引擎上传由 Dart 侧按 v4 附件事务完成。
        val attachmentChannel = MethodChannel(messenger, AttachmentStore.CHANNEL)
        val attachment = AttachmentStore(this, attachmentChannel)
        attachmentChannel.setMethodCallHandler(attachment)
        attachmentStore = attachment

        // 引擎控制器跨 Activity 重建复用；start/stop 都经由前台服务，避免重复拉起 proot supervisor。
        EngineController.obtain(applicationContext)
            .bind(MethodChannel(messenger, EngineController.CHANNEL))
    }

    /** Android 13+ 前台服务通知必须走运行时权限；拒绝也不影响引擎运行，只是通知不可见。 */
    private fun requestNotificationPermission() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) {
            return
        }
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST_NOTIFICATIONS)
    }

    private companion object {
        const val REQUEST_NOTIFICATIONS = 0x5A02
    }
}
