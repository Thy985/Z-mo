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
                // host:port · 版本属于技术细节：只收进「技术详情」，顶部不再平铺。
                if (_status.detail.isNotEmpty && !_isTechnicalDetail(_status.detail)) ...<Widget>[
                  const SizedBox(height: 8),
                  Text(
                    _status.detail,
                    style: ZmoType.body.copyWith(color: tokens.textSecondary, fontSize: 13),
                  ),
                ],
                if (_status.turnInterrupted) ...<Widget>[
                  const SizedBox(height: 8),
                  _Note(
                    color: tokens.danger,
                    icon: Icons.error_outline,
                    text: '刚才的回合被中断了，已生成的内容保留，可点「重新发送」继续',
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
                if (_status.reasonCode != null ||
                    _status.port != null ||
                    _status.releaseId != null ||
                    _status.restartCount > 0 ||
                    _status.lastExitReason != null ||
                    _status.state == EngineState.ready ||
                    _status.state == EngineState.stopped) ...<Widget>[
                  const SizedBox(height: 12),
                  Divider(height: 1, color: tokens.line),
                  const SizedBox(height: 4),
                  _TechDetails(status: _status, tokens: tokens),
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

/// 127.0.0.1:PORT · vX.Y.Z 这类连接读数只在「技术详情」里展示。
bool _isTechnicalDetail(String detail) {
  return RegExp(r'^\d{1,3}(?:\.\d{1,3}){3}:\d+').hasMatch(detail.trim()) ||
      RegExp(r'\bv\d+\.\d+\.\d+\b').hasMatch(detail);
}

class _TechDetails extends StatefulWidget {
  const _TechDetails({required this.status, required this.tokens});

  final EngineStatus status;
  final ZmoTokens tokens;

  @override
  State<_TechDetails> createState() => _TechDetailsState();
}

class _TechDetailsState extends State<_TechDetails> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final EngineStatus status = widget.status;
    final ZmoTokens tokens = widget.tokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        InkWell(
          key: const Key('engine-tech-details'),
          borderRadius: BorderRadius.circular(tokens.radiusXs),
          onTap: () => setState(() => _open = !_open),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Row(
              children: <Widget>[
                Text('技术详情', style: ZmoType.caption.copyWith(color: tokens.textSecondary)),
                const Spacer(),
                Icon(
                  _open ? Icons.expand_less : Icons.expand_more,
                  size: 16,
                  color: tokens.textTertiary,
                ),
              ],
            ),
          ),
        ),
        if (_open) ...<Widget>[
          if (status.reasonCode != null) _InfoRow(label: '原因码', value: status.reasonCode!),
          if (status.port != null ||
              status.state == EngineState.ready ||
              status.state == EngineState.stopped)
            _InfoRow(
              label: status.state == EngineState.ready ? '端口' : '上次端口',
              value: '${status.port ?? '—'}',
            ),
          if (status.releaseId != null) _InfoRow(label: '运行时版本', value: status.releaseId!),
          if (status.restartCount > 0) _InfoRow(label: '自动重启', value: '${status.restartCount} 次'),
          if (status.lastExitReason != null) _InfoRow(label: '上次退出', value: status.lastExitReason!),
        ],
      ],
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
