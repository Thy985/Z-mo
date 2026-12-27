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
    if (emitSuccess) {
      Timer(successDelay, () {
        _states.add(
          const AuthStatus(
            state: AuthState.success,
            message: '登录成功',
            accountLabel: 'dev@example.com',
          ),
        );
      });
    } else {
      Timer(successDelay, () {
        _states.add(const AuthStatus(state: AuthState.failed, message: '登录失败（exit=1）'));
      });
    }
    return url;
  }

  @override
  Future<void> cancel() async {
    cancelCalled = true;
  }

  @override
  Future<AuthStatus> status() async => const AuthStatus(state: AuthState.idle);

  @override
  Future<bool> openBrowser(String url) async => true;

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
    expect(controller.snapshot.message, contains('BYOK'));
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
}
