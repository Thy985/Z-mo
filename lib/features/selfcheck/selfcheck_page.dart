import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';

import 'selfcheck_channel.dart';

/// 设备兼容性检查页：只负责触发原生自检并展示结果，门禁逻辑在 Android 侧。
class SelfCheckPage extends StatefulWidget {
  const SelfCheckPage({super.key, this.channel});

  /// 测试注入点；缺省使用真实通道。
  final SelfCheckChannel? channel;

  @override
  State<SelfCheckPage> createState() => _SelfCheckPageState();
}

class _SelfCheckPageState extends State<SelfCheckPage> {
  static const List<String> _gateIds = <String>['G1', 'G2'];

  late final SelfCheckChannel _channel = widget.channel ?? SelfCheckChannel();
  final ScrollController _scroll = ScrollController();
  final List<SelfCheckLog> _logs = <SelfCheckLog>[];
  final Map<String, GateState> _gates = <String, GateState>{
    for (final String id in _gateIds) id: const GateState(),
  };
  bool _running = false;
  bool? _passed;
  String? _channelError;

  @override
  void initState() {
    super.initState();
    _channel.listen(onLog: _appendLog, onPhase: _updateGate, onDone: _finish);
  }

  @override
  void dispose() {
    _channel.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _appendLog(SelfCheckLog log) {
    setState(() => _logs.add(log));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  void _updateGate(String id, GateState state) {
    setState(() => _gates[id] = state);
  }

  void _finish(bool passed) {
    setState(() {
      _running = false;
      _passed = passed;
    });
  }

  Future<void> _run() async {
    setState(() {
      _running = true;
      _passed = null;
      _channelError = null;
      for (final String id in _gateIds) {
        _gates[id] = const GateState();
      }
    });
    try {
      final bool? started = await _channel.run();
      if (started == null) {
        setState(() {
          _running = false;
          _channelError = '当前平台没有 Android 自检通道（测试/桌面环境）';
        });
      } else if (!started) {
        setState(() => _running = false);
        _appendLog(const SelfCheckLog('fail', '自检已在运行中'));
      }
    } on MissingPluginException {
      setState(() {
        _running = false;
        _channelError = '当前平台没有 Android 自检通道（测试/桌面环境）';
      });
    } on PlatformException catch (e) {
      setState(() {
        _running = false;
        _channelError = '原生通道调用失败: ${e.message ?? e.code}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('设备兼容性检查')),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Row(
                children: <Widget>[
                  for (final String id in _gateIds)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: _GateCard(id: id, state: _gates[id]!),
                      ),
                    ),
                  if (_passed != null)
                    Chip(
                      avatar: Icon(
                        _passed! ? Icons.check_circle : Icons.error,
                        color: _passed! ? ZmoTokens.of(context).success : theme.colorScheme.error,
                        size: 18,
                      ),
                      label: Text(_passed! ? '全部通过' : '有失败项'),
                    ),
                ],
              ),
            ),
            if (_channelError != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Text(
                  _channelError!,
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                ),
              ),
            Expanded(
              child: Container(
                margin: const EdgeInsets.all(16),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: _logs.isEmpty
                    ? Center(child: Text('尚未运行。点击下方按钮开始检查。', style: theme.textTheme.bodySmall))
                    : ListView.builder(
                        controller: _scroll,
                        itemCount: _logs.length,
                        itemBuilder: (BuildContext context, int index) {
                          final SelfCheckLog log = _logs[index];
                          return Text(
                            _humanizeLog(log.text),
                            style: TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 11,
                              height: 1.4,
                              color: switch (log.level) {
                                'ok' => ZmoTokens.of(context).success,
                                'fail' => theme.colorScheme.error,
                                _ => theme.colorScheme.onSurface,
                              },
                            ),
                          );
                        },
                      ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: FilledButton.icon(
                onPressed: _running ? null : _run,
                icon: _running
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.play_arrow),
                label: Text(_running ? '检查中…' : '开始检查'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 原生日志人话化：M0/G1/G2 内部门禁代号换成用户可读名，技术细节折叠在详情里看。
String _humanizeLog(String raw) {
  return raw
      .replaceAll('====== M0 自检开始 =====', '开始兼容性检查')
      .replaceAll(RegExp(r'\[G1\]'), '[文件权限]')
      .replaceAll(RegExp(r'\[G2\]'), '[运行环境]');
}

class _GateCard extends StatelessWidget {
  const _GateCard({required this.id, required this.state});

  final String id;
  final GateState state;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final (Color color, String label) = switch (state.status) {
      GateStatus.idle => (theme.colorScheme.outline, '未运行'),
      GateStatus.running => (theme.colorScheme.primary, '运行中'),
      GateStatus.pass => (ZmoTokens.of(context).success, '通过'),
      GateStatus.fail => (theme.colorScheme.error, '失败'),
    };
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Text(id == 'G1' ? '文件权限' : '运行环境', style: theme.textTheme.titleSmall),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(label, style: theme.textTheme.labelSmall?.copyWith(color: color)),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              state.detail.isEmpty ? (id == 'G1' ? '检查应用私有目录可执行权限' : '检查内置运行环境') : state.detail,
              style: theme.textTheme.bodySmall,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
}
