import 'dart:async';

import 'package:flutter/services.dart';

import '../../core/model/effective_model.dart';
import 'auth_output.dart';

/// 账号登录的原生状态。
enum AuthState { idle, running, success, failed, canceled }

class AuthStatus {
  const AuthStatus({
    required this.state,
    this.message = '',
    this.exitCode,
    this.elapsedMs = 0,
    this.accountLabel,
    this.signedIn = false,
    this.accountError = '',
    this.defaultModelId,
    this.providerId,
    this.accountActive = false,
    this.planStatus = AccountPlanStatus.unknown,
    this.planReason = '',
    this.flowId,
  });

  final AuthState state;
  final String message;
  final int? exitCode;
  final int elapsedMs;

  /// 原生登录流程代次；旧流程的事件不能作用于新流程。
  final int? flowId;

  /// 从 credentials.json 的 user_info 读到的名称/邮箱；读不到为 null。
  final String? accountLabel;

  /// 已落盘凭据是否构成登录态（有 oauth token / user_info）。
  final bool signedIn;

  /// 凭据存在但读不出来时的原因；与「未登录」区分，不能误判。
  final String accountError;

  /// `provider_config.json` 的 `defaultModelSelection.modelId`。
  final String? defaultModelId;

  /// `provider_config.json` 的 `defaultModelSelection.providerId`。
  final String? providerId;

  /// 当前默认选择是否指向账号 Provider（`account:*` / `zhipu-account`）。
  final bool accountActive;

  /// 离线读到的账号权益事实（active/no_plan/unknown/auth_failed）。
  final AccountPlanStatus planStatus;

  /// 原生判定原因（诊断用，不直接展示）。
  final String planReason;

  static const AuthStatus idle = AuthStatus(state: AuthState.idle);

  static AuthState _parseState(Object? value) => switch (value) {
    'running' => AuthState.running,
    'success' => AuthState.success,
    'failed' => AuthState.failed,
    'canceled' || 'cancelled' => AuthState.canceled,
    _ => AuthState.idle,
  };

  static String? _text(Object? value) {
    final String text = value?.toString().trim() ?? '';
    return text.isEmpty ? null : text;
  }

  factory AuthStatus.fromMap(Map<Object?, Object?> map) {
    final String? label = _text(map['accountLabel']);
    return AuthStatus(
      state: _parseState(map['state']),
      message: map['message']?.toString() ?? '',
      exitCode: map['exitCode'] is int ? map['exitCode']! as int : null,
      elapsedMs: map['elapsedMs'] is int ? map['elapsedMs']! as int : 0,
      accountLabel: label,
      // 旧原生只回 accountLabel：按有身份推断已登录，避免升级瞬间误判未登录。
      signedIn: map['signedIn'] == true || (map['signedIn'] == null && label != null),
      accountError: map['accountError']?.toString() ?? '',
      defaultModelId: _text(map['defaultModelId']),
      providerId: _text(map['providerId']),
      accountActive: map['accountActive'] == true,
      planStatus: AccountPlanStatus.parse(map['planStatus']),
      planReason: map['planReason']?.toString() ?? '',
      flowId: map['flowId'] is int ? map['flowId']! as int : null,
    );
  }
}

/// 页面依赖的登录后端边界（测试可替换）。
abstract interface class AuthBackend {
  /// 原生回传的 stdout 行（已脱敏）。
  Stream<String> get stdout;

  /// 原生状态事件（running / success / failed）。
  Stream<AuthStatus> get states;

  /// 起进程；失败时抛出带原因的错误（runtime-missing 等）。
  Future<void> start();

  /// 起进程并等 authorize_url（CLI 打印后完成）；超时抛 [TimeoutException]。
  Future<String> startAndWaitForUrl();

  Future<void> cancel();

  Future<AuthStatus> status();

  Future<bool> openBrowser(String url);

  /// 引擎读取的 `provider_config.json` 绝对路径（用于备份/恢复）。
  Future<String> providerConfigPath();
}

/// 可触发权益重查的后端（原生 refreshPlan：后台网络查询，结果经 states 事件回流）。
abstract interface class PlanRefreshBackend {
  Future<void> refreshPlan();
}

/// 登录进程在拿到授权链接前就结束（失败）时抛出，[message] 已脱敏。
class AuthStartException implements Exception {
  AuthStartException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 登录在拿到授权链接前被取消（与失败区分，不显示「登录失败」）。
class AuthCanceledException implements Exception {
  const AuthCanceledException();

  @override
  String toString() => '已取消登录';
}

/// `zmo/auth` 通道实现：原生在 proot 里跑官方 CLI 的 `login zai --no-browser`。
class AuthChannel implements AuthBackend, PlanRefreshBackend {
  AuthChannel({MethodChannel? channel, this.urlTimeout = const Duration(seconds: 60)})
    : _channel = channel ?? const MethodChannel('zmo/auth') {
    _channel.setMethodCallHandler(_onCall);
  }

  final MethodChannel _channel;

  /// 等 authorize_url 的上限：超时就判定失败（CLI 没打印 URL）。
  final Duration urlTimeout;

  final StreamController<String> _stdout = StreamController<String>.broadcast();
  final StreamController<AuthStatus> _states = StreamController<AuthStatus>.broadcast();

  /// 原文缓冲：只用于提取 authorize_url，不对外展示。
  final StringBuffer _raw = StringBuffer();
  Completer<String> _url = Completer<String>();

  /// 原生当前登录流程代次；-1 表示 start 已发出、尚未拿到新代次。
  int? _activeFlowId;

  /// start 返回前先到达的事件：拿到代次后按代次过滤再分发。
  final List<({String event, Map<Object?, Object?> args, int? flowId})> _pending =
      <({String event, Map<Object?, Object?> args, int? flowId})>[];

  @override
  Stream<String> get stdout => _stdout.stream;

  @override
  Stream<AuthStatus> get states => _states.stream;

  /// 启动登录并等 authorize_url；进程提前结束抛 [AuthStartException]，取消抛
  /// [AuthCanceledException]，超时抛 [TimeoutException]。
  @override
  Future<String> startAndWaitForUrl() async {
    if (_url.isCompleted) _url = Completer<String>();
    _raw.clear();
    final Completer<String> url = _url;
    final Completer<AuthStatus> ended = Completer<AuthStatus>();
    final StreamSubscription<AuthStatus> watch = _states.stream.listen((AuthStatus status) {
      if (ended.isCompleted || url.isCompleted) return;
      if (status.state == AuthState.failed ||
          status.state == AuthState.success ||
          status.state == AuthState.canceled) {
        ended.complete(status);
      }
    });
    try {
      await start();
      return await Future.any<Object?>(<Future<Object?>>[
            url.future,
            ended.future.then<Object?>((AuthStatus status) {
              if (status.state == AuthState.canceled) throw const AuthCanceledException();
              throw AuthStartException(status.message.isEmpty ? '登录进程已结束' : status.message);
            }),
          ])
          .then((Object? value) => value! as String)
          .timeout(
            urlTimeout,
            onTimeout: () => throw TimeoutException('等待授权链接超时（${urlTimeout.inSeconds}s）'),
          );
    } finally {
      await watch.cancel();
    }
  }

  @override
  Future<void> start() async {
    // 先让位：旧流程晚到的行/状态不能进入本次流程。
    _activeFlowId = -1;
    try {
      final Object? result = await _channel.invokeMethod<Object?>('start');
      _activeFlowId = result is int ? result : null;
      _flushPending();
    } on Object {
      _activeFlowId = null;
      _pending.clear();
      rethrow;
    }
  }

  @override
  Future<void> cancel() => _channel.invokeMethod<void>('cancel');

  @override
  Future<void> refreshPlan() async {
    await _channel.invokeMethod<Object?>('refreshPlan');
  }

  @override
  Future<AuthStatus> status() async {
    final Map<Object?, Object?>? map = await _channel.invokeMapMethod<Object?, Object?>('status');
    return AuthStatus.fromMap(map ?? const <Object?, Object?>{});
  }

  @override
  Future<bool> openBrowser(String url) async {
    final bool? opened = await _channel.invokeMethod<bool>('openBrowser', <String, Object?>{
      'url': url,
    });
    return opened ?? false;
  }

  @override
  Future<String> providerConfigPath() async {
    final Map<Object?, Object?>? map = await _channel.invokeMapMethod<Object?, Object?>('paths');
    return map?['providerConfig']?.toString() ?? '';
  }

  Future<void> _onCall(MethodCall call) async {
    if (call.method != 'authEvent') return;
    final Object? args = call.arguments;
    if (args is! Map) return;
    final Map<Object?, Object?> payload = Map<Object?, Object?>.from(args);
    final String event = payload['event']?.toString() ?? '';
    final int? flowId = payload['flowId'] is int ? payload['flowId']! as int : null;
    _dispatch(event, payload, flowId);
  }

  void _dispatch(String event, Map<Object?, Object?> payload, int? flowId) {
    if (flowId != null && _activeFlowId == -1) {
      _pending.add((event: event, args: payload, flowId: flowId));
      return;
    }
    if (!_matchesFlow(flowId)) return;
    if (event == 'line') {
      final String raw = payload['line']?.toString() ?? '';
      if (raw.trim().isEmpty) return;
      // URL 提取必须用原文：先脱敏会把 32 位 state 换成 <token>，URL 会停在 state=。
      _raw.writeln(raw);
      if (!_url.isCompleted) {
        final String? url = extractAuthorizeUrl(_raw.toString());
        if (url != null) _url.complete(url);
      }
      // 脱敏副本只用于日志/UI 展示，不参与 URL 提取。
      final String display = redactSecrets(raw);
      _stdout.add(display);
      return;
    }
    if (event == 'state') {
      final AuthStatus status = AuthStatus.fromMap(payload);
      _states.add(status);
    }
  }

  /// 旧原生不带 flowId（兼容）；新原生必须与当前代次一致。
  ///
  /// 例外：无登录流程（[_activeFlowId] 为 null）时的 state 快照事件（原生 emitState，
  /// 冷启动 flowId=0）携带 planStatus/signedIn，是 EffectiveModelStore 唯一的权益变化信号，
  /// 必须透传；只有活跃登录流程才按代次过滤，防止旧流程终态污染新流程。
  bool _matchesFlow(int? flowId) {
    final int? active = _activeFlowId;
    if (flowId == null || flowId == 0) return active == null || active <= 0;
    return active != null && active > 0 && active == flowId;
  }

  void _flushPending() {
    final List<({String event, Map<Object?, Object?> args, int? flowId})> events =
        List<({String event, Map<Object?, Object?> args, int? flowId})>.of(_pending);
    _pending.clear();
    for (final ({String event, Map<Object?, Object?> args, int? flowId}) entry in events) {
      _dispatch(entry.event, entry.args, entry.flowId);
    }
  }
}
