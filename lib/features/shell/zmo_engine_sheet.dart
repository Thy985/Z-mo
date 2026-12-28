import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';
import '../../engine/engine_bridge.dart';
import '../../engine/engine_status_view.dart';
import '../../ui/components/zmo_glass.dart';

/// 引擎详情弹层：唯一允许使用玻璃的第四类层。
///
/// 只展示真实状态与连接信息；启动/停止都在这里，停止必须二次确认。
Future<void> showZmoEngineSheet(
  BuildContext context, {
  required EngineBridge engine,
  required EngineStatus initialStatus,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: ZmoTokens.of(context).scrim,
    builder: (BuildContext context) => ZmoEngineSheet(engine: engine, initialStatus: initialStatus),
  );
}

class ZmoEngineSheet extends StatefulWidget {
  const ZmoEngineSheet({super.key, required this.engine, required this.initialStatus});

  final EngineBridge engine;
  final EngineStatus initialStatus;

  @override
  State<ZmoEngineSheet> createState() => _ZmoEngineSheetState();
}

class _ZmoEngineSheetState extends State<ZmoEngineSheet> {
  late EngineStatus _status = widget.initialStatus;
  StreamSubscription<EngineStatus>? _subscription;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _subscription = widget.engine.statusStream.listen((EngineStatus status) {
      if (mounted) setState(() => _status = status);
    });
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final EngineStatus status = await widget.engine.refresh();
    if (mounted) setState(() => _status = status);
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  Future<void> _start() async {
    setState(() => _busy = true);
    try {
      await widget.engine.start();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _stop() async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('停止引擎？'),
        content: const Text('当前回合会中断，已产出的内容保留。停止后可随时重新启动。'),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('停止')),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _busy = true);
    try {
      await widget.engine.stop();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final ZmoEnginePhase phase = _status.phase;
    final Color phaseColor = switch (phase) {
      ZmoEnginePhase.idle => tokens.textSecondary,
      ZmoEnginePhase.busy => tokens.accent,
      ZmoEnginePhase.bad => tokens.danger,
    };
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.88),
        child: ZmoGlassBox(
          role: ZmoGlassRole.sheet,
          borderRadius: BorderRadius.vertical(top: Radius.circular(tokens.radiusLg)),
          tintColor: tokens.surface,
          solidColor: tokens.surface,
          borderColor: tokens.glassBorder,
          fallbackBorderColor: tokens.lineStrong,
          drawShadow: true,
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Center(
                  child: Container(
                    width: 28,
                    height: 2,
                    margin: const EdgeInsets.only(bottom: 10),
                    color: tokens.lineStrong,
                  ),
                ),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text('引擎详情', style: ZmoType.h2.copyWith(color: tokens.text)),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      tooltip: '关闭',
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: <Widget>[
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: phaseColor,
                        borderRadius: BorderRadius.circular(1),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(_status.phaseLabel, style: ZmoType.title.copyWith(color: phaseColor)),
                    const Spacer(),
                    Text(
                      _status.stageLabel,
                      style: ZmoType.monoOf(11.5, color: tokens.textTertiary),
                    ),
                  ],
                ),
                if (_status.detail.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 8),
                  Text(
                    _status.detail,
                    style: ZmoType.body.copyWith(color: tokens.textSecondary, fontSize: 13),
                  ),
                ],
                if (_status.reasonCode != null) ...<Widget>[
                  const SizedBox(height: 6),
                  Text(
                    '原因码：${_status.reasonCode}',
                    style: ZmoType.monoOf(11.5, color: tokens.danger),
                  ),
                ],
                if (_status.turnInterrupted) ...<Widget>[
                  const SizedBox(height: 8),
                  _Note(
                    color: tokens.danger,
                    icon: Icons.error_outline,
                    text: '上次回合已中断（引擎重启或停止），客户端不会自动重放。',
                  ),
                ],
                if (_status.runningTaskCount > 0) ...<Widget>[
                  const SizedBox(height: 8),
                  _Note(
                    color: tokens.accent,
                    icon: Icons.play_circle_outline,
                    text: '有 ${_status.runningTaskCount} 个回合正在执行，停止或重启会中断它；已产出的内容保留。',
                  ),
                ],
                if (_status.port != null ||
                    _status.releaseId != null ||
                    _status.state == EngineState.ready ||
                    _status.state == EngineState.stopped) ...<Widget>[
                  const SizedBox(height: 12),
                  Divider(height: 1, color: tokens.line),
                  const SizedBox(height: 8),
                  // 只有 ready 的端口才是当前监听端口；其余状态保留上次端口，
                  // 没有就显示「—」，不把历史值伪装成运行中。
                  if (_status.port != null ||
                      _status.state == EngineState.ready ||
                      _status.state == EngineState.stopped)
                    _InfoRow(
                      label: _status.state == EngineState.ready ? '端口' : '上次端口',
                      value: '${_status.port ?? '—'}',
                    ),
                  if (_status.releaseId != null)
                    _InfoRow(label: '运行时版本', value: _status.releaseId!),
                ],
                if (_status.restartCount > 0 || _status.lastExitReason != null) ...<Widget>[
                  const SizedBox(height: 8),
                  Divider(height: 1, color: tokens.line),
                  const SizedBox(height: 8),
                  if (_status.restartCount > 0)
                    _InfoRow(label: '自动重启', value: '${_status.restartCount} 次'),
                  if (_status.lastExitReason != null)
                    _InfoRow(label: '上次退出', value: _status.lastExitReason!),
                ],
                const SizedBox(height: 16),
                Row(
                  children: <Widget>[
                    if (_status.canStartEngine)
                      Expanded(
                        child: FilledButton(
                          onPressed: _busy ? null : _start,
                          child: Text(_status.state == EngineState.failed ? '重新启动' : '启动引擎'),
                        ),
                      ),
                    if (_status.state == EngineState.ready || _status.state == EngineState.starting)
                      Expanded(
                        child: OutlinedButton(
                          onPressed: _busy ? null : _stop,
                          child: Text(_busy ? '处理中…' : '停止引擎'),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: <Widget>[
          Text(label, style: ZmoType.caption.copyWith(color: tokens.textSecondary)),
          const Spacer(),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.right,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: ZmoType.monoOf(11.5, color: tokens.textTertiary),
            ),
          ),
        ],
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({required this.color, required this.icon, required this.text});

  final Color color;
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 7, 8, 7),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        border: Border(left: BorderSide(color: color, width: 2)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 6),
          Expanded(
            child: Text(text, style: ZmoType.caption.copyWith(color: tokens.textSecondary)),
          ),
        ],
      ),
    );
  }
}
