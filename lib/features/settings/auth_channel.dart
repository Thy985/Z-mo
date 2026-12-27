import 'dart:async';

import 'package:flutter/services.dart';

import 'auth_output.dart';

/// 账号登录的原生状态。
enum AuthState { idle, running, success, failed }

class AuthStatus {
  const AuthStatus({
    required this.state,
    this.message = '',
    this.exitCode,
    this.elapsedMs = 0,
    this.accountLabel,
  });

  final AuthState state;
  final String message;
  final int? exitCode;
  final int elapsedMs;

  /// 从 credentials.json 的 user_info 读到的邮箱/名称；读不到为 null。
  final String? accountLabel;

  static const AuthStatus idle = AuthStatus(state: AuthState.idle);

  static AuthState _parseState(Object? value) => switch (value) {
    'running' => AuthState.running,
    'success' => AuthState.success,
    'failed' => AuthState.failed,
    _ => AuthState.idle,
  };

  factory AuthStatus.fromMap(Map<Object?, Object?> map) => AuthStatus(
    state: _parseState(map['state']),
    message: map['message']?.toString() ?? '',
    exitCode: map['exitCode'] is int ? map['exitCode']! as int : null,
    elapsedMs: map['elapsedMs'] is int ? map['elapsedMs']! as int : 0,
    accountLabel: (map['accountLabel']?.toString().isNotEmpty ?? false)
        ? map['accountLabel']!.toString()
        : null,
  );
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

/// `zmo/auth` 通道实现：原生在 proot 里跑官方 CLI 的 `login zai --no-browser`。
class AuthChannel implements AuthBackend {
  AuthChannel({MethodChannel? channel, this.urlTimeout = const Duration(seconds: 45)})
    : _channel = channel ?? const MethodChannel('zmo/auth') {
    _channel.setMethodCallHandler(_onCall);
  }

  final MethodChannel _channel;

  /// 等 authorize_url 的上限：超过就当作失败（CLI 没打印 URL）。
  final Duration urlTimeout;

  final StreamController<String> _stdout = StreamController<String>.broadcast();
  final StreamController<AuthStatus> _states = StreamController<AuthStatus>.broadcast();
  final StringBuffer _output = StringBuffer();
  Completer<String> _url = Completer<String>();

  @override
  Stream<String> get stdout => _stdout.stream;

  @override
  Stream<AuthStatus> get states => _states.stream;

  /// 启动登录并等 authorize_url；超时抛 [TimeoutException]。
  @override
  Future<String> startAndWaitForUrl() async {
    if (_url.isCompleted) _url = Completer<String>();
    _output.clear();
    await start();
    return _url.future.timeout(urlTimeout, onTimeout: () => throw TimeoutException('等待授权链接超时'));
  }

  @override
  Future<void> start() => _channel.invokeMethod<void>('start');

  @override
  Future<void> cancel() => _channel.invokeMethod<void>('cancel');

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
    final String event = args['event']?.toString() ?? '';
    if (event == 'line') {
      final String line = redactSecrets(args['line']?.toString() ?? '');
      if (line.trim().isEmpty) return;
      _output.writeln(line);
      _stdout.add(line);
      if (!_url.isCompleted) {
        final String? url = extractAuthorizeUrl(_output.toString());
        if (url != null) _url.complete(url);
      }
      return;
    }
    if (event == 'state') {
      final AuthStatus status = AuthStatus.fromMap(Map<Object?, Object?>.from(args));
      _states.add(status);
    }
  }
}
