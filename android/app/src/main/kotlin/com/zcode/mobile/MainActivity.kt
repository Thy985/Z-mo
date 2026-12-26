package com.zcode.mobile

import com.zcode.mobile.engine.EngineController
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var engine: EngineController? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        val selfCheckChannel = MethodChannel(messenger, SelfCheck.CHANNEL)
        val selfCheck = SelfCheck(applicationContext, selfCheckChannel)
        selfCheckChannel.setMethodCallHandler(selfCheck::handle)

        // 引擎控制器跨 Activity 重建复用，避免重复拉起 proot supervisor。
        val engine = EngineController.obtain(applicationContext)
        engine.bind(MethodChannel(messenger, EngineController.CHANNEL))
        this.engine = engine
    }

    override fun onDestroy() {
        // 只有真正退出（不是旋转等配置变化）才结束引擎进程。
        if (isFinishing) engine?.stop()
        super.onDestroy()
    }
}
