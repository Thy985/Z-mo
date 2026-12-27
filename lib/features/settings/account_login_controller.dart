import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../engine/engine_bridge.dart';
import 'auth_channel.dart';
import 'provider_config_backup.dart';

/// 账号卡片的阶段。
enum AccountPhase {
  idle,
  starting,
  waitingAuth,
  restarting,

  /// 登录已成功，但应用不在前台：先保留旧引擎，等回到前台再重启。
  restartPending,
  success,

  /// 登录已成功但引擎重启失败（含 Android 12+ 后台 FGS 被拒）：可手动重试。
  restartFailed,
  failed,
}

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

  /// 登录成功但等回到前台才重启引擎。
  bool get awaitsForeground => phase == AccountPhase.restartPending;

  /// 重启失败，账号卡需要展示「重启引擎」按钮。
  bool get canRetryRestart => phase == AccountPhase.restartFailed;

  /// 已拿到账号身份（成功 / 待重启 / 重启失败 / 失败但仍保留原登录）。
  bool get signedIn =>
      accountLabel != null ||
      phase == AccountPhase.success ||
      phase == AccountPhase.restartPending ||
      phase == AccountPhase.restartFailed;

  /// 等待授权期间可取消；重启引擎阶段不在其列，避免误恢复旧配置。
  bool get canCancel => phase == AccountPhase.starting || phase == AccountPhase.waitingAuth;
}

/// 登录状态机：备份配置 → 起 CLI → 拿 authorize_url → 等原生终态 →（成功）重启引擎 /（失败）恢复备份。
///
/// 重启引擎受 Android 12+ 后台限制：应用不在前台时只记「待重启」并保留旧引擎，
/// 等页面收到 resumed 再调用 [onAppResumed] 补做重启。
/// 与平台无关的部分都在这里，测试用假 [AuthBackend] 覆盖成功、失败、取消三条路径。
class AccountLoginController extends ChangeNotifier {
  AccountLoginController({
    required this.backend,
    required this.backup,
    required this.restartEngine,
    this.readDefaultModelId,
    this.openBrowser,
    this.isAppInForeground,
    this.terminalTimeout = const Duration(seconds: 330),
    String? initialAccountLabel,
  }) : _baselineLabel = initialAccountLabel;

  final AuthBackend backend;
  final ConfigBackup backup;

  /// 登录成功后 stop→start 并等 ready。
  final Future<EngineStatus> Function() restartEngine;

  /// 重启后读默认模型（来自 provider_config 摘要）；null 表示没有可用模型。
  final Future<String?> Function()? readDefaultModelId;
  final Future<bool> Function(String url)? openBrowser;

  /// 当前是否在前台；null 按前台处理（测试/桌面默认立即重启）。
  final bool Function()? isAppInForeground;
  final Duration terminalTimeout;

  AccountSnapshot _snapshot = const AccountSnapshot();
  AccountSnapshot get snapshot => _snapshot;

  StreamSubscription<AuthStatus>? _subscription;
  Completer<AuthStatus>? _terminal;

  /// 进入页面时已登录的身份：重新登录失败/取消后要回到这个身份，不能误显示未登录。
  String? _baselineLabel;

  /// 登录流程代次：重新获取授权链接会让旧流程的终态/超时不再落到 UI。
  int _attempt = 0;
  bool _restartInFlight = false;

  bool get _foreground => isAppInForeground?.call() ?? true;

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
    final int attempt = ++_attempt;
    _emit(
      AccountSnapshot(
        phase: AccountPhase.starting,
        message: '正在启动登录…',
        accountLabel: _baselineLabel,
      ),
    );
    final Completer<AuthStatus> terminal = Completer<AuthStatus>();
    _terminal = terminal;
    try {
      await backup.backup();
      final String url = await backend.startAndWaitForUrl();
      if (attempt != _attempt) return;
      _emit(
        AccountSnapshot(
          phase: AccountPhase.waitingAuth,
          message: '已在浏览器打开，链接 5 分钟内有效，完成后自动返回',
          authorizeUrl: url,
          accountLabel: _baselineLabel,
        ),
      );
      final Future<bool>? opener = openBrowser?.call(url);
      if (opener != null) {
        final bool opened = await opener;
        if (!opened && attempt == _attempt) {
          _emit(
            AccountSnapshot(
              phase: AccountPhase.waitingAuth,
              message: '无法自动打开浏览器，链接 5 分钟内有效，请手动访问授权链接',
              authorizeUrl: url,
              accountLabel: _baselineLabel,
            ),
          );
        }
      }
      AuthStatus terminalStatus;
      try {
        terminalStatus = await terminal.future.timeout(terminalTimeout);
      } on TimeoutException {
        if (attempt != _attempt) return;
        await backend.cancel();
        await backup.restore();
        _emit(_failed('授权链接已过期（5 分钟），请重新获取'));
        return;
      }
      if (attempt != _attempt) return;
      await _settle(terminalStatus);
    } on TimeoutException {
      if (attempt != _attempt) return;
      await backend.cancel();
      await backup.restore();
      _emit(_failed('等待授权链接超时，请重试'));
    } on AuthCanceledException {
      if (attempt != _attempt) return;
      // 取消统一走 idle 已登录态，不显示「登录失败」。
      await backend.cancel();
      await backup.restore();
      _emit(_canceledSnapshot());
    } on AuthStartException catch (error) {
      if (attempt != _attempt) return;
      // 进程在拿到 URL 前就退出：结束可能残留的进程树，再恢复配置。
      await backend.cancel();
      await backup.restore();
      _emit(_failed('登录失败：${_failureText(error.message)}'));
    } on Object catch (error) {
      if (attempt != _attempt) return;
      await backend.cancel();
      await backup.restore();
      _emit(_failed('登录失败：${_describe(error)}'));
    }
  }

  /// 取消：结束登录进程、恢复登录前的配置；原本已登录时回到已登录态。
  Future<void> cancel() async {
    if (!_snapshot.canCancel) return;
    _attempt++;
    final Completer<AuthStatus>? old = _terminal;
    _terminal = null;
    old?.complete(const AuthStatus(state: AuthState.canceled, message: '已取消登录'));
    await backend.cancel();
    await backup.restore();
    _emit(_canceledSnapshot());
  }

  /// 重新获取授权链接：作废旧 flow（取消当前进程）后重新跑完整登录。
  ///
  /// 官方授权链接 5 分钟过期（error 3004/timeout），不能重开旧 URL：必须让 CLI
  /// 重新生成 poll token/state/authorize_url，再打开新链接。
  Future<void> refreshAuthorization() async {
    if (_snapshot.phase != AccountPhase.waitingAuth) return;
    _attempt++;
    final Completer<AuthStatus>? old = _terminal;
    _terminal = null;
    // 先退订，取消旧进程产生的终态事件不能落到新流程。
    await _subscription?.cancel();
    _subscription = null;
    old?.complete(const AuthStatus(state: AuthState.failed, message: '重新获取授权链接'));
    await backend.cancel();
    _emit(AccountSnapshot(phase: AccountPhase.idle, accountLabel: _baselineLabel));
    await login();
  }

  /// 应用回到前台：若有「待重启」的登录结果，补做重启并刷新模型/账号状态。
  Future<void> onAppResumed() async {
    if (_snapshot.phase != AccountPhase.restartPending || _restartInFlight) return;
    await _restartEngine(_snapshot.accountLabel);
  }

  /// 手动重试：重启失败后由账号卡上的「重启引擎」按钮触发。
  Future<void> retryRestart() async {
    if (_snapshot.phase != AccountPhase.restartFailed || _restartInFlight) return;
    await _restartEngine(_snapshot.accountLabel);
  }

  void _onState(AuthStatus status) {
    if (status.state == AuthState.success ||
        status.state == AuthState.failed ||
        status.state == AuthState.canceled) {
      final Completer<AuthStatus>? terminal = _terminal;
      if (terminal != null && !terminal.isCompleted) terminal.complete(status);
    } else if (status.state == AuthState.running && _snapshot.phase == AccountPhase.starting) {
      _emit(
        AccountSnapshot(
          phase: AccountPhase.waitingAuth,
          message: '等待浏览器授权…（链接 5 分钟内有效）',
          accountLabel: _baselineLabel,
        ),
      );
    }
  }

  /// 失败快照：原本已登录时保留身份，避免误显示未登录。
  AccountSnapshot _failed(String message) => AccountSnapshot(
    phase: AccountPhase.failed,
    message: _baselineLabel == null ? message : '$message（仍保持已登录）',
    accountLabel: _baselineLabel,
  );

  /// 取消快照：与失败区分，原本已登录时保留身份。
  AccountSnapshot _canceledSnapshot() => AccountSnapshot(
    phase: AccountPhase.idle,
    message: _baselineLabel == null ? '已取消登录' : '已取消登录（仍保持已登录）',
    accountLabel: _baselineLabel,
  );

  Future<void> _settle(AuthStatus terminal) async {
    if (terminal.state == AuthState.canceled) {
      await backup.restore();
      _emit(_canceledSnapshot());
      return;
    }
    if (terminal.state != AuthState.success) {
      await backup.restore();
      _emit(_failed(terminal.message.isEmpty ? '登录失败' : _failureText(terminal.message)));
      return;
    }
    await backup.keep();
    final String? accountLabel = terminal.accountLabel ?? _baselineLabel;
    if (accountLabel != null) _baselineLabel = accountLabel;
    final String account = accountLabel ?? '已登录';
    if (!_foreground) {
      // 后台重启会被 Android 12+ 拒绝：保留旧引擎，等 resumed 再补做。
      _emit(
        AccountSnapshot(
          phase: AccountPhase.restartPending,
          message: '登录成功（$account），返回应用后自动重启引擎',
          accountLabel: accountLabel,
        ),
      );
      return;
    }
    await _restartEngine(accountLabel);
  }

  /// 重启引擎并把结果落到账号卡；失败可手动重试，不把界面卡在「重启中」。
  Future<void> _restartEngine(String? accountLabel) async {
    if (_restartInFlight) return;
    _restartInFlight = true;
    _emit(
      AccountSnapshot(
        phase: AccountPhase.restarting,
        message: '登录成功，正在重启引擎…',
        accountLabel: accountLabel,
      ),
    );
    try {
      final EngineStatus engine = await restartEngine();
      if (engine.state != EngineState.ready) {
        _emit(
          AccountSnapshot(
            phase: AccountPhase.restartFailed,
            message: '登录成功，但引擎重启失败：${engine.detail.isEmpty ? '未知错误' : engine.detail}',
            accountLabel: accountLabel,
          ),
        );
        return;
      }
      final String? current = await _refreshAccountLabel(accountLabel);
      if (current != null) _baselineLabel = current;
      final String? model = await _readDefaultModel();
      final String account = current ?? '已登录';
      _emit(
        AccountSnapshot(
          phase: AccountPhase.success,
          message: model == null
              ? '已登录：$account，但未检测到默认模型：可能没有 Coding Plan，可用 BYOK 配置模型'
              : '已登录：$account · 默认 $model，引擎已就绪',
          accountLabel: current ?? accountLabel,
        ),
      );
    } on Object catch (error) {
      _emit(
        AccountSnapshot(
          phase: AccountPhase.restartFailed,
          message: '登录成功，但引擎重启失败：${_describe(error)}',
          accountLabel: accountLabel,
        ),
      );
    } finally {
      _restartInFlight = false;
    }
  }

  /// 重启后重新读一次账号名；读不到就沿用登录终态里的值。
  Future<String?> _refreshAccountLabel(String? fallback) async {
    try {
      final AuthStatus status = await backend.status();
      return status.accountLabel ?? fallback;
    } on Object {
      return fallback;
    }
  }

  Future<String?> _readDefaultModel() async {
    try {
      return await readDefaultModelId?.call();
    } on Object {
      return null;
    }
  }

  /// CLI 的 3004 / timeout 表示官方 5 分钟授权 flow 已过期：给明确、可操作的文案。
  String _failureText(String raw) {
    final String text = raw.trim();
    final String lower = text.toLowerCase();
    final bool expired =
        lower.contains('3004') ||
        lower.contains('timeout') ||
        lower.contains('timed out') ||
        lower.contains('expired') ||
        text.contains('超时') ||
        text.contains('过期');
    return expired ? '授权链接已过期（5 分钟），请重新获取' : text;
  }

  String _describe(Object error) {
    final String text = '$error';
    // PlatformException.toString 会带 details，但都来自原生固定文案，不含 token。
    return text.length > 200 ? '${text.substring(0, 200)}…' : text;
  }
}
