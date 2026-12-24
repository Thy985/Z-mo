import 'package:flutter/services.dart';

/// 一条自检日志，`level` 决定配色。
class SelfCheckLog {
  const SelfCheckLog(this.level, this.text);

  final String level;
  final String text;
}

/// 门禁状态：G1/G2 各一条。
enum GateStatus { idle, running, pass, fail }

class GateState {
  const GateState({this.status = GateStatus.idle, this.detail = ''});

  final GateStatus status;
  final String detail;
}

/// 与原生 `ZmoSelfCheck` 的通道封装，自检逻辑全部在 Android 侧执行。
class SelfCheckChannel {
  SelfCheckChannel({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('zmo/selfcheck');

  final MethodChannel _channel;

  /// 触发自检；已在运行时原生侧返回 false，无原生实现时返回 null。
  Future<bool?> run() => _channel.invokeMethod<bool>('run');

  void listen({
    required void Function(SelfCheckLog log) onLog,
    required void Function(String id, GateState state) onPhase,
    required void Function(bool passed) onDone,
  }) {
    _channel.setMethodCallHandler((MethodCall call) async {
      final Object? arguments = call.arguments;
      switch (call.method) {
        case 'log':
          final Map<Object?, Object?> map = arguments! as Map<Object?, Object?>;
          onLog(SelfCheckLog('${map['level']}', '${map['text']}'));
        case 'phase':
          final Map<Object?, Object?> map = arguments! as Map<Object?, Object?>;
          final String status = '${map['status']}';
          onPhase(
            '${map['id']}',
            GateState(
              status: switch (status) {
                'running' => GateStatus.running,
                'pass' => GateStatus.pass,
                'fail' => GateStatus.fail,
                _ => GateStatus.idle,
              },
              detail: '${map['detail']}',
            ),
          );
        case 'done':
          final Map<Object?, Object?> map = arguments! as Map<Object?, Object?>;
          onDone(map['passed'] == true);
      }
    });
  }

  void dispose() {
    _channel.setMethodCallHandler(null);
  }
}
