import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/engine/engine_bridge.dart';
import 'package:zcode_mobile/features/settings/account_login_controller.dart';
import 'package:zcode_mobile/features/settings/auth_channel.dart';
import 'package:zcode_mobile/features/settings/provider_config_backup.dart';

class _FakeBackend implements AuthBackend {
  final String url = 'https://zcode.z.ai/oauth/authorize?flow=1';
  final StreamController<String> _stdout = StreamController<String>.broadcast();
  final StreamController<AuthStatus> _states = StreamController<AuthStatus>.broadcast();
  bool cancelCalled = false;
  bool startFails = false;
  Object? startThrows;
  Duration successDelay = const Duration(milliseconds: 5);
  bool emitSuccess = true;
  bool emitTerminal = true;
  bool browserOpens = true;
  String failureMessage = '登录失败（exit=1）';

  @override
  Stream<String> get stdout => _stdout.stream;

  @override
  Stream<AuthStatus> get states => _states.stream;

  @override
  Future<void> start() async {}

  @override
  Future<String> startAndWaitForUrl() async {
    if (startThrows != null) throw startThrows!;
    if (startFails) throw StateError('runtime-missing');
    if (!emitTerminal) return url;
    Timer(successDelay, () {
      if (emitSuccess) {
        _states.add(
          const AuthStatus(
            state: AuthState.success,
            message: '登录成功',
            accountLabel: 'dev@example.com',
          ),
        );
      } else {
        _states.add(AuthStatus(state: AuthState.failed, message: failureMessage));
      }
    });
    return url;
  }

  @override
  Future<void> cancel() async {
    cancelCalled = true;
  }

  @override
  Future<AuthStatus> status() async => const AuthStatus(state: AuthState.idle);

  @override
  Future<bool> openBrowser(String url) async => browserOpens;

  @override
  Future<String> providerConfigPath() async => '/tmp/provider_config.json';
}

class _FakeBackup implements ConfigBackup {
  int backups = 0;
  int restores = 0;
  int keeps = 0;

  @override
  Future<void> backup() async => backups++;

  @override
  Future<void> restore() async => restores++;

  @override
  Future<void> keep() async => keeps++;
}

class _FlowBackend implements AuthBackend {
  final StreamController<AuthStatus> _states = StreamController<AuthStatus>.broadcast();
  final List<String> opened = <String>[];
  int starts = 0;
  bool cancelCalled = false;

  @override
  Stream<String> get stdout => const Stream<String>.empty();

  @override
  Stream<AuthStatus> get states => _states.stream;

  @override
  Future<void> start() async {}

  @override
  Future<String> startAndWaitForUrl() async {
    starts++;
    return 'https://zcode.z.ai/oauth/authorize?flow=$starts';
  }

  @override
  Future<void> cancel() async {
    cancelCalled = true;
    _states.add(const AuthStatus(state: AuthState.canceled, message: '已取消登录'));
  }

  @override
  Future<AuthStatus> status() async => const AuthStatus(state: AuthState.idle);

  @override
  Future<bool> openBrowser(String url) async {
    opened.add(url);
    return true;
  }

  @override
  Future<String> providerConfigPath() async => '/tmp/provider_config.json';

  void succeed() {
    _states.add(
      const AuthStatus(state: AuthState.success, message: '登录成功', accountLabel: 'dev@example.com'),
    );
  }
}

Future<void> _settle() async {
  for (int i = 0; i < 20; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
}

void main() {
  test('成功：备份保留、重启引擎、默认模型可见', () async {
    final _FakeBackend backend = _FakeBackend();
    final _FakeBackup backup = _FakeBackup();
    bool restarted = false;
    final AccountLoginController controller = AccountLoginController(
      backend: backend,
      backup: backup,
      restartEngine: () async {
        restarted = true;
        return const EngineStatus(state: EngineState.ready, detail: '127.0.0.1:1');
      },
      readDefaultModelId: () async => 'Hy4.1-flash',
    );

    await controller.login();
    await _settle();

    expect(restarted, isTrue);
    expect(backup.backups, 1);
    expect(backup.keeps, 1);
    expect(backup.restores, 0);
    expect(controller.snapshot.phase, AccountPhase.success);
    expect(controller.snapshot.message, contains('Hy4.1-flash'));
    expect(controller.snapshot.message, contains('dev@example.com'));
    controller.dispose();
  });

  test('登录成功但没有默认模型时如实提示', () async {
    final AccountLoginController controller = AccountLoginController(
      backend: _FakeBackend(),
      backup: _FakeBackup(),
      restartEngine: () async => const EngineStatus(state: EngineState.ready),
      readDefaultModelId: () async => null,
    );

    await controller.login();
    await _settle();

    expect(controller.snapshot.phase, AccountPhase.success);
    expect(controller.snapshot.message, contains('未检测到默认模型'));
    expect(controller.snapshot.message, contains('自定义模型'));
    controller.dispose();
  });

  test('失败：恢复备份并展示原生摘要', () async {
    final _FakeBackend backend = _FakeBackend()..emitSuccess = false;
    final _FakeBackup backup = _FakeBackup();
    final AccountLoginController controller = AccountLoginController(
      backend: backend,
      backup: backup,
      restartEngine: () async => const EngineStatus(state: EngineState.ready),
    );

    await controller.login();
    await _settle();

    expect(backup.restores, 1);
    expect(backup.keeps, 0);
    expect(controller.snapshot.phase, AccountPhase.failed);
    expect(controller.snapshot.message, contains('exit=1'));
    controller.dispose();
  });

  test('启动失败（运行时缺失）也恢复备份', () async {
    final _FakeBackend backend = _FakeBackend()..startFails = true;
    final _FakeBackup backup = _FakeBackup();
    final AccountLoginController controller = AccountLoginController(
      backend: backend,
      backup: backup,
      restartEngine: () async => const EngineStatus(state: EngineState.ready),
    );

    await controller.login();

    expect(backup.restores, 1);
    expect(controller.snapshot.phase, AccountPhase.failed);
    expect(controller.snapshot.message, contains('runtime-missing'));
    controller.dispose();
  });

  test('取消：结束进程、恢复备份并回到未登录', () async {
    final _FakeBackend backend = _FakeBackend()..emitSuccess = false;
    backend.successDelay = const Duration(seconds: 30);
    final _FakeBackup backup = _FakeBackup();
    final AccountLoginController controller = AccountLoginController(
      backend: backend,
      backup: backup,
      restartEngine: () async => const EngineStatus(state: EngineState.ready),
    );

    unawaited(controller.login());
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(controller.snapshot.phase, AccountPhase.waitingAuth);

    await controller.cancel();

    expect(backend.cancelCalled, isTrue);
    expect(backup.restores, greaterThanOrEqualTo(1));
    expect(controller.snapshot.phase, AccountPhase.idle);
    controller.dispose();
  });

  test('启动即失败：不等待终态，直接进失败并恢复备份', () async {
    final _FakeBackend backend = _FakeBackend()..startThrows = AuthStartException('登录失败（exit=1）');
    final _FakeBackup backup = _FakeBackup();
    final AccountLoginController controller = AccountLoginController(
      backend: backend,
      backup: backup,
      restartEngine: () async => const EngineStatus(state: EngineState.ready),
    );

    await controller.login();

    expect(backup.restores, 1);
    expect(controller.snapshot.phase, AccountPhase.failed);
    expect(controller.snapshot.message, contains('exit=1'));
    controller.dispose();
  });

  test('超时无 URL：取消进程、恢复备份并提示超时', () async {
    final _FakeBackend backend = _FakeBackend()..startThrows = TimeoutException('等待授权链接超时（60s）');
    final _FakeBackup backup = _FakeBackup();
    final AccountLoginController controller = AccountLoginController(
      backend: backend,
      backup: backup,
      restartEngine: () async => const EngineStatus(state: EngineState.ready),
    );

    await controller.login();

    expect(backend.cancelCalled, isTrue);
    expect(backup.restores, 1);
    expect(controller.snapshot.phase, AccountPhase.failed);
    expect(controller.snapshot.message, contains('超时'));
    controller.dispose();
  });

  test('后台登录成功：不立即重启，记录待重启', () async {
    int restarts = 0;
    final AccountLoginController controller = AccountLoginController(
      backend: _FakeBackend(),
      backup: _FakeBackup(),
      restartEngine: () async {
        restarts++;
        return const EngineStatus(state: EngineState.ready);
      },
      readDefaultModelId: () async => 'GLM-5.4',
      isAppInForeground: () => false,
    );

    await controller.login();
    await _settle();

    expect(restarts, 0, reason: '后台不能触发 stop→start（Android 12+ 会拒绝 FGS）');
    expect(controller.snapshot.phase, AccountPhase.restartPending);
    expect(controller.snapshot.awaitsForeground, isTrue);
    expect(controller.snapshot.busy, isFalse);
    expect(controller.snapshot.accountLabel, 'dev@example.com');
    expect(controller.snapshot.message, contains('返回应用后自动重启引擎'));
    controller.dispose();
  });

  test('回到前台后自动补做重启并刷新默认模型', () async {
    int restarts = 0;
    final AccountLoginController controller = AccountLoginController(
      backend: _FakeBackend(),
      backup: _FakeBackup(),
      restartEngine: () async {
        restarts++;
        return const EngineStatus(state: EngineState.ready, detail: '127.0.0.1:1');
      },
      readDefaultModelId: () async => 'account:zai-individual-coding-plan/GLM-5.4',
      isAppInForeground: () => false,
    );

    await controller.login();
    await _settle();
    expect(restarts, 0);

    await controller.onAppResumed();
    await _settle();

    expect(restarts, 1);
    expect(controller.snapshot.phase, AccountPhase.success);
    expect(controller.snapshot.message, contains('dev@example.com'));
    expect(controller.snapshot.message, contains('GLM-5.4'));
    controller.dispose();
  });

  test('前台登录成功：立即重启', () async {
    int restarts = 0;
    final AccountLoginController controller = AccountLoginController(
      backend: _FakeBackend(),
      backup: _FakeBackup(),
      restartEngine: () async {
        restarts++;
        return const EngineStatus(state: EngineState.ready);
      },
      readDefaultModelId: () async => 'GLM-5.4',
      isAppInForeground: () => true,
    );

    await controller.login();
    await _settle();

    expect(restarts, 1);
    expect(controller.snapshot.phase, AccountPhase.success);
    controller.dispose();
  });

  test('重启失败：账号卡给出原因并可手动重试', () async {
    int restarts = 0;
    final AccountLoginController controller = AccountLoginController(
      backend: _FakeBackend(),
      backup: _FakeBackup(),
      restartEngine: () async {
        restarts++;
        if (restarts == 1) {
          return const EngineStatus(
            state: EngineState.stopped,
            detail: '应用在后台，系统拒绝启动前台服务（Android 12+），请回到应用后重试',
          );
        }
        return const EngineStatus(state: EngineState.ready);
      },
      readDefaultModelId: () async => 'GLM-5.4',
      isAppInForeground: () => true,
    );

    await controller.login();
    await _settle();

    expect(controller.snapshot.phase, AccountPhase.restartFailed);
    expect(controller.snapshot.canRetryRestart, isTrue);
    expect(controller.snapshot.message, contains('引擎重启失败'));
    expect(controller.snapshot.message, contains('系统拒绝启动前台服务'));
    expect(controller.snapshot.accountLabel, 'dev@example.com');

    await controller.retryRestart();
    await _settle();

    expect(restarts, 2);
    expect(controller.snapshot.phase, AccountPhase.success);
    expect(controller.snapshot.message, contains('GLM-5.4'));
    controller.dispose();
  });

  test('登录失败透出 CLI 原始错误（脱敏后）', () async {
    final _FakeBackend backend = _FakeBackend()
      ..emitSuccess = false
      ..failureMessage = '登录失败（exit=7）：Error: network unreachable';
    final AccountLoginController controller = AccountLoginController(
      backend: backend,
      backup: _FakeBackup(),
      restartEngine: () async => const EngineStatus(state: EngineState.ready),
    );

    await controller.login();

    expect(controller.snapshot.phase, AccountPhase.failed);
    expect(controller.snapshot.message, contains('network unreachable'));
    controller.dispose();
  });

  test('3004/timeout 映射为授权链接过期提示', () async {
    for (final String raw in <String>[
      '登录失败（exit=1）：Error: 3004',
      '登录失败（exit=1）：Error: request timeout',
      '登录失败（timeout）：Error: poll token expired',
    ]) {
      final _FakeBackend backend = _FakeBackend()
        ..emitSuccess = false
        ..failureMessage = raw;
      final AccountLoginController controller = AccountLoginController(
        backend: backend,
        backup: _FakeBackup(),
        restartEngine: () async => const EngineStatus(state: EngineState.ready),
      );

      await controller.login();

      expect(controller.snapshot.message, '授权链接已过期（5 分钟），请重新获取');
      controller.dispose();
    }
  });

  test('等待授权文案带 5 分钟时效', () async {
    final _FakeBackend backend = _FakeBackend()..successDelay = const Duration(milliseconds: 200);
    final AccountLoginController controller = AccountLoginController(
      backend: backend,
      backup: _FakeBackup(),
      restartEngine: () async => const EngineStatus(state: EngineState.ready),
    );

    final Future<void> run = controller.login();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(controller.snapshot.phase, AccountPhase.waitingAuth);
    expect(controller.snapshot.message, contains('链接 5 分钟内有效'));
    await run;
    controller.dispose();
  });

  test('等待上限为 5.5 分钟', () {
    final AccountLoginController controller = AccountLoginController(
      backend: _FakeBackend(),
      backup: _FakeBackup(),
      restartEngine: () async => const EngineStatus(state: EngineState.ready),
    );

    expect(controller.terminalTimeout, const Duration(seconds: 330));
    controller.dispose();
  });

  test('等待超时：明确提示授权链接过期并清理', () async {
    final _FakeBackend backend = _FakeBackend()..emitTerminal = false;
    final _FakeBackup backup = _FakeBackup();
    final AccountLoginController controller = AccountLoginController(
      backend: backend,
      backup: backup,
      restartEngine: () async => const EngineStatus(state: EngineState.ready),
      terminalTimeout: const Duration(milliseconds: 20),
    );

    await controller.login();

    expect(controller.snapshot.phase, AccountPhase.failed);
    expect(controller.snapshot.message, '授权链接已过期（5 分钟），请重新获取');
    expect(backend.cancelCalled, isTrue);
    expect(backup.restores, 1);
    controller.dispose();
  });

  test('浏览器没打开不影响 CLI 成功态', () async {
    final _FakeBackend backend = _FakeBackend()
      ..browserOpens = false
      ..successDelay = const Duration(milliseconds: 100);
    final AccountLoginController controller = AccountLoginController(
      backend: backend,
      backup: _FakeBackup(),
      restartEngine: () async => const EngineStatus(state: EngineState.ready),
      readDefaultModelId: () async => 'GLM-5.4',
      openBrowser: backend.openBrowser,
    );

    final Future<void> run = controller.login();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(controller.snapshot.message, contains('无法自动打开浏览器'));

    await run;
    expect(controller.snapshot.phase, AccountPhase.success);
    controller.dispose();
  });

  test('重新获取授权链接：取消旧 flow 并打开新 URL', () async {
    final _FlowBackend backend = _FlowBackend();
    final AccountLoginController controller = AccountLoginController(
      backend: backend,
      backup: _FakeBackup(),
      restartEngine: () async => const EngineStatus(state: EngineState.ready),
      readDefaultModelId: () async => 'GLM-5.4',
      openBrowser: backend.openBrowser,
    );

    final Future<void> first = controller.login();
    await _settle();
    expect(controller.snapshot.phase, AccountPhase.waitingAuth);
    expect(backend.opened, <String>['https://zcode.z.ai/oauth/authorize?flow=1']);

    final Future<void> refreshed = controller.refreshAuthorization();
    await _settle();

    expect(backend.cancelCalled, isTrue);
    expect(backend.starts, 2);
    expect(controller.snapshot.phase, AccountPhase.waitingAuth);
    expect(controller.snapshot.authorizeUrl, contains('flow=2'));
    // 不能重开旧 URL：只打开过两次，且第二次是新 flow。
    expect(backend.opened, <String>[
      'https://zcode.z.ai/oauth/authorize?flow=1',
      'https://zcode.z.ai/oauth/authorize?flow=2',
    ]);

    backend.succeed();
    await refreshed;
    await first;
    await _settle();

    expect(controller.snapshot.phase, AccountPhase.success);
    controller.dispose();
  });

  test('已登录重新登录 → 取消 → 仍保持已登录', () async {
    final _FlowBackend backend = _FlowBackend();
    final _FakeBackup backup = _FakeBackup();
    final AccountLoginController controller = AccountLoginController(
      backend: backend,
      backup: backup,
      restartEngine: () async => const EngineStatus(state: EngineState.ready),
      readDefaultModelId: () async => 'GLM-5.4',
      openBrowser: backend.openBrowser,
      initialAccountLabel: '星辰远征客',
    );

    final Future<void> run = controller.login();
    await _settle();

    expect(controller.snapshot.phase, AccountPhase.waitingAuth);
    expect(controller.snapshot.accountLabel, '星辰远征客');
    expect(controller.snapshot.canCancel, isTrue);
    expect(backend.opened, hasLength(1));

    await controller.cancel();
    await run;
    await _settle();

    expect(controller.snapshot.phase, AccountPhase.idle);
    expect(controller.snapshot.signedIn, isTrue);
    expect(controller.snapshot.accountLabel, '星辰远征客');
    expect(controller.snapshot.message, contains('仍保持已登录'));
    expect(backend.cancelCalled, isTrue);
    expect(backup.restores, 1);
    controller.dispose();
  });

  test('重新登录成功刷新身份与默认模型，后续失败仍保留新身份', () async {
    final _FakeBackend backend = _FakeBackend();
    final AccountLoginController controller = AccountLoginController(
      backend: backend,
      backup: _FakeBackup(),
      restartEngine: () async => const EngineStatus(state: EngineState.ready),
      readDefaultModelId: () async => 'GLM-5.4',
      initialAccountLabel: '旧身份',
    );

    await controller.login();
    await _settle();

    expect(controller.snapshot.phase, AccountPhase.success);
    expect(controller.snapshot.accountLabel, 'dev@example.com');
    expect(controller.snapshot.message, contains('GLM-5.4'));
    expect(controller.snapshot.signedIn, isTrue);

    backend
      ..emitSuccess = false
      ..failureMessage = '登录失败（exit=1）：Error: 401 invalid token';
    await controller.login();
    await _settle();

    expect(controller.snapshot.phase, AccountPhase.failed);
    expect(controller.snapshot.signedIn, isTrue);
    expect(controller.snapshot.accountLabel, 'dev@example.com');
    expect(controller.snapshot.message, contains('401'));
    expect(controller.snapshot.message, contains('仍保持已登录'));
    controller.dispose();
  });

  test('取消后的旧 flow 终态/超时不能覆盖已登录状态', () async {
    final _FlowBackend backend = _FlowBackend();
    final AccountLoginController controller = AccountLoginController(
      backend: backend,
      backup: _FakeBackup(),
      restartEngine: () async => const EngineStatus(state: EngineState.ready),
      openBrowser: backend.openBrowser,
      initialAccountLabel: '星辰远征客',
      terminalTimeout: const Duration(milliseconds: 200),
    );

    final Future<void> run = controller.login();
    await _settle();
    expect(controller.snapshot.phase, AccountPhase.waitingAuth);
    await controller.cancel();
    await run;

    // 旧 flow 的终态与超时晚到，也不能把已登录状态改成失败。
    backend.succeed();
    await Future<void>.delayed(const Duration(milliseconds: 250));

    expect(controller.snapshot.phase, AccountPhase.idle);
    expect(controller.snapshot.signedIn, isTrue);
    expect(controller.snapshot.accountLabel, '星辰远征客');
    controller.dispose();
  });

  test('原生 cancel 终态：显示已取消而不是登录失败', () async {
    final _FlowBackend backend = _FlowBackend();
    final AccountLoginController controller = AccountLoginController(
      backend: backend,
      backup: _FakeBackup(),
      restartEngine: () async => const EngineStatus(state: EngineState.ready),
      initialAccountLabel: '星辰远征客',
      openBrowser: backend.openBrowser,
    );

    final Future<void> run = controller.login();
    await _settle();
    expect(controller.snapshot.phase, AccountPhase.waitingAuth);

    await backend.cancel();
    await run;

    expect(controller.snapshot.phase, AccountPhase.idle);
    expect(controller.snapshot.signedIn, isTrue);
    expect(controller.snapshot.message, '已取消登录（仍保持已登录）');
    expect(controller.snapshot.message, isNot(contains('登录失败')));
    controller.dispose();
  });

  test('启动即失败：结束进程树、恢复备份并保留已登录身份', () async {
    final _FakeBackend backend = _FakeBackend()..startThrows = AuthStartException('登录进程已结束');
    final _FakeBackup backup = _FakeBackup();
    final AccountLoginController controller = AccountLoginController(
      backend: backend,
      backup: backup,
      restartEngine: () async => const EngineStatus(state: EngineState.ready),
      initialAccountLabel: '星辰远征客',
    );

    await controller.login();
    await _settle();

    expect(backend.cancelCalled, isTrue);
    expect(backup.restores, 1);
    expect(controller.snapshot.phase, AccountPhase.failed);
    expect(controller.snapshot.signedIn, isTrue);
    expect(controller.snapshot.accountLabel, '星辰远征客');
    expect(controller.snapshot.message, contains('登录进程已结束'));
    controller.dispose();
  });
}
