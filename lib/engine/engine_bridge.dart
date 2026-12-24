/// 本机 Agent 引擎的桥接边界。
///
/// P0 只预留契约，不绑定具体实现：后续由 Android 侧拉起本地运行时、
/// 发现通信端口、建立会话与事件流时，在这里扩展而不是让 UI 直接碰平台通道。
abstract interface class EngineBridge {
  /// 引擎当前是否可用于发起会话。
  Future<bool> isAvailable();
}

/// 占位实现：引擎尚未接入，恒定返回不可用。
final class PlaceholderEngineBridge implements EngineBridge {
  const PlaceholderEngineBridge();

  @override
  Future<bool> isAvailable() async => false;
}
