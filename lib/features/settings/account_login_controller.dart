import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../engine/engine_bridge.dart';
import 'auth_channel.dart';
import 'provider_config_backup.dart';

/// 账号卡片的阶段。
enum AccountPhase { idle, starting, waitingAuth, restarting, success, failed }

/// 账号卡片的可观察快照。
@immutable
class AccountSnapshot {
  const AccountSnapshot({
    this.phase = AccountPhase.idle,
    this.message = '',
    this.authorizeUrl,
    this.accountLabel,
  });

  final AccountPhase phase;
  final String message;
  final String? authorizeUrl;
  final String? accountLabel;

  bool get busy =>
      phase == AccountPhase.starting ||
      phase == AccountPhase.waitingAuth ||
      phase == AccountPhase.restarting;
}

/// 登录状态机：备份配置 → 起 CLI → 拿 authorize_url → 等原生终态 →（成功）重启引擎 /（失败）恢复备份。
///
/// 与平台无关的部分都在这里，测试用假 [AuthBackend] 覆盖成功、失败、取消三条路径。
class AccountLoginController extends ChangeNotifier {
  AccountLoginController({
    required this.backend,
    required this.backup,
    required this.restartEngine,
    this.readDefaultModelId,
    this.openBrowser,
    this.terminalTimeout = const Duration(minutes: 11),
  });

  final AuthBackend backend;
  final ConfigBackup backup;

  /// 登录成功后 stop→start 并等 ready。
  final Future<EngineStatus> Function() restartEngine;

  /// 重启后读默认模型（来自 provider_config 摘要）；null 表示没有可用模型。
  final Future<String?> Function()? readDefaultModelId;
  final Future<bool> Function(String url)? openBrowser;
  final Duration terminalTimeout;

  AccountSnapshot _snapshot = const AccountSnapshot();
  AccountSnapshot get snapshot => _snapshot;

  StreamSubscription<AuthStatus>? _subscription;
  Completer<AuthStatus>? _terminal;

  void attach() {
    _subscription ??= backend.states.listen(_onState);
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _subscription = null;
    super.dispose();
  }

  void _emit(AccountSnapshot next) {
    _snapshot = next;
    notifyListeners();
  }

  /// 登录：失败只改状态，不抛异常给 UI。
  Future<void> login() async {
    if (_snapshot.busy) return;
    attach();
    _emit(const AccountSnapshot(phase: AccountPhase.starting, message: '正在启动登录…'));
    _terminal = Completer<AuthStatus>();
    try {
      await backup.backup();
      final String url = await backend.startAndWaitForUrl();
      _emit(
        AccountSnapshot(
          phase: AccountPhase.waitingAuth,
          message: '已在浏览器打开，完成后自动返回',
          authorizeUrl: url,
        ),
      );
      final Future<bool>? opener = openBrowser?.call(url);
      if (opener != null) {
        final bool opened = await opener;
        if (!opened) {
          _emit(
            AccountSnapshot(
              phase: AccountPhase.waitingAuth,
              message: '无法自动打开浏览器，请手动访问授权链接',
              authorizeUrl: url,
            ),
          );
        }
      }
      final AuthStatus terminal = await _terminal!.future.timeout(terminalTimeout);
      await _settle(terminal);
    } on TimeoutException {
      await backend.cancel();
      await backup.restore();
      _emit(const AccountSnapshot(phase: AccountPhase.failed, message: '等待授权超时，请重试'));
    } on AuthStartException catch (error) {
      // 进程在拿到 URL 前就退出：不再等终态事件，直接判失败。
      await backup.restore();
      _emit(AccountSnapshot(phase: AccountPhase.failed, message: '登录失败：${error.message}'));
    } on Object catch (error) {
      await backup.restore();
      _emit(AccountSnapshot(phase: AccountPhase.failed, message: '登录失败：${_describe(error)}'));
    }
  }

  /// 取消：结束登录进程、恢复登录前的配置，回到未登录。
  Future<void> cancel() async {
    if (!_snapshot.busy) return;
    await backend.cancel();
    await backup.restore();
    _emit(const AccountSnapshot(phase: AccountPhase.idle));
  }

  void _onState(AuthStatus status) {
    if (status.state == AuthState.success || status.state == AuthState.failed) {
      final Completer<AuthStatus>? terminal = _terminal;
      if (terminal != null && !terminal.isCompleted) terminal.complete(status);
    } else if (status.state == AuthState.running && _snapshot.phase == AccountPhase.starting) {
      _emit(const AccountSnapshot(phase: AccountPhase.waitingAuth, message: '等待浏览器授权…'));
    }
  }

  Future<void> _settle(AuthStatus terminal) async {
    if (terminal.state != AuthState.success) {
      await backup.restore();
      _emit(
        AccountSnapshot(
          phase: AccountPhase.failed,
          message: terminal.message.isEmpty ? '登录失败' : terminal.message,
        ),
      );
      return;
    }
    await backup.keep();
    _emit(
      AccountSnapshot(
        phase: AccountPhase.restarting,
        message: '登录成功，正在重启引擎…',
        accountLabel: terminal.accountLabel,
      ),
    );
    try {
      final EngineStatus engine = await restartEngine();
      if (engine.state != EngineState.ready) {
        _emit(
          AccountSnapshot(
            phase: AccountPhase.failed,
            message: '登录成功，但引擎重启失败：${engine.detail.isEmpty ? '未知错误' : engine.detail}',
            accountLabel: terminal.accountLabel,
          ),
        );
        return;
      }
      final String? model = await readDefaultModelId?.call();
      final String account = terminal.accountLabel ?? '已登录';
      _emit(
        AccountSnapshot(
          phase: AccountPhase.success,
          message: model == null
              ? '已登录（$account），但未检测到默认模型：可能没有 Coding Plan，可用 BYOK 配置模型'
              : '已登录（$account），默认模型 $model，引擎已就绪',
          accountLabel: terminal.accountLabel,
        ),
      );
    } on Object catch (error) {
      _emit(
        AccountSnapshot(
          phase: AccountPhase.failed,
          message: '登录成功，但重启引擎失败：${_describe(error)}',
          accountLabel: terminal.accountLabel,
        ),
      );
    }
  }

  String _describe(Object error) {
    final String text = '$error';
    // PlatformException.toString 会带 details，但都来自原生固定文案，不含 token。
    return text.length > 200 ? '${text.substring(0, 200)}…' : text;
  }
}
