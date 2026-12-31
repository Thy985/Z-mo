import '../../core/model/effective_model.dart';
import 'auth_channel.dart';
import 'byok_channel.dart';

/// `AuthStatus` → 账号事实：settings 层唯一的适配点。
///
/// 冷启动账号通道可能比首帧晚就绪：缓存最近一次「已登录/有错误」的事实，
/// 避免一次空读让回退提示闪没（提示消失的旧根因）。
class AuthAccountFactsSource implements AccountFactsSource {
  AuthAccountFactsSource({AuthBackend? backend}) : _backend = backend ?? AuthChannel();

  final AuthBackend _backend;
  AuthStatus? _lastKnown;

  @override
  Stream<AccountFacts> get changes => _backend.states.map(_facts);

  @override
  Future<AccountFacts> read() async {
    final AuthStatus status;
    try {
      status = await _backend.status();
    } on Object {
      final AuthStatus? last = _lastKnown;
      if (last == null) rethrow;
      return _facts(last);
    }
    if (status.signedIn || status.accountError.trim().isNotEmpty) {
      _lastKnown = status;
      return _facts(status);
    }
    final AuthStatus? last = _lastKnown;
    return _facts(last ?? status);
  }

  /// 触发一次权益重查（原生后台网络查询，结果经 states 事件回流）。
  Future<void> refreshPlan() async {
    final AuthBackend backend = _backend;
    if (backend is! PlanRefreshBackend) return;
    try {
      await (backend as PlanRefreshBackend).refreshPlan();
    } on Object {
      // 原生不可用时忽略：下一次 refresh 仍会读取 status 事实。
    }
  }

  static AccountFacts _facts(AuthStatus status) => AccountFacts(
    signedIn: status.signedIn,
    label: status.accountLabel,
    readError: status.accountError,
    defaultModelId: status.defaultModelId,
    providerId: status.providerId,
    accountActive: status.accountActive,
    planStatus: status.planStatus,
    planReason: status.planReason,
  );
}

/// `ByokStatus` → registry 事实；读不到时抛错，由 store 保留上一次事实。
class ByokRegistryFactsSource implements RegistryFactsSource {
  ByokRegistryFactsSource({ByokChannel? channel}) : _channel = channel ?? ByokChannel();

  final ByokChannel _channel;

  @override
  Future<RegistryFacts> read() async {
    final ByokStatus status = await _channel.status();
    return RegistryFacts(
      configured: status.configured,
      providerId: status.providerId,
      modelIds: status.modelIds,
      defaultModelId: status.defaultModelId,
    );
  }
}
