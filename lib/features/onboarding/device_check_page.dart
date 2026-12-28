import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';

import 'device_check.dart';
import 'device_check_channel.dart';

/// 设备检查页：逐项展示 Android 版本 / CPU 架构 / 可用存储 / 内存。
///
/// 硬性项（API、架构、存储 < 350 MB）未过时不能继续；内存偏低只警告。
/// [reviewOnly] 为 true 时只提供「重新检查」，用于已引导完成后的回看入口。
class DeviceCheckPage extends StatefulWidget {
  const DeviceCheckPage({super.key, this.channel, this.reviewOnly = false, this.onPassed});

  /// 测试注入点；缺省使用真实通道。
  final DeviceCheckChannel? channel;
  final bool reviewOnly;

  /// 全部通过后由外层完成「写标记 + 进入首页」，页面本身不持久化。
  final Future<void> Function()? onPassed;

  @override
  State<DeviceCheckPage> createState() => _DeviceCheckPageState();
}

class _DeviceCheckPageState extends State<DeviceCheckPage> {
  late final DeviceCheckChannel _channel = widget.channel ?? DeviceCheckChannel();
  List<CheckItem> _items = DeviceCheckReport.pending;
  bool _running = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    setState(() {
      _running = true;
      _error = null;
      _items = DeviceCheckReport.pending;
    });
    try {
      final DeviceFacts? facts = await _channel.facts();
      if (!mounted) return;
      if (facts == null) {
        setState(() {
          _running = false;
          _error = '当前平台没有设备检查通道（仅 Android）';
          _items = _failedItems('无法读取设备信息');
        });
        return;
      }
      setState(() {
        _items = DeviceCheckReport.evaluate(facts).items;
        _running = false;
      });
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() {
        _running = false;
        _error = error.message ?? error.code;
        _items = _failedItems('读取失败：${error.message ?? error.code}');
      });
    }
  }

  List<CheckItem> _failedItems(String reason) => DeviceCheckReport.pending
      .map(
        (CheckItem item) =>
            CheckItem(id: item.id, title: item.title, state: CheckState.fail, detail: reason),
      )
      .toList(growable: false);

  bool get _canContinue =>
      !_running && _error == null && _items.every((CheckItem i) => !i.blocking);

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('设备检查')),
      body: SafeArea(
        child: Column(
          children: <Widget>[
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                children: <Widget>[
                  Text(
                    widget.reviewOnly ? '随时可以重新检查当前设备是否满足运行条件。' : '先确认这台设备能跑本机引擎，再安装运行时。',
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 16),
                  for (final CheckItem item in _items) ...<Widget>[
                    _CheckTile(item: item),
                    const SizedBox(height: 8),
                  ],
                  if (_error != null) ...<Widget>[
                    const SizedBox(height: 8),
                    Text(
                      _error!,
                      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                    ),
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  OutlinedButton.icon(
                    onPressed: _running ? null : _run,
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('重新检查'),
                  ),
                  if (!widget.reviewOnly) ...<Widget>[
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: _canContinue ? widget.onPassed : null,
                      child: const Text('继续'),
                    ),
                    if (!_canContinue && !_running) ...<Widget>[
                      const SizedBox(height: 8),
                      Text(
                        '硬性检查未通过时无法继续，请处理后重新检查。',
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CheckTile extends StatelessWidget {
  const _CheckTile({required this.item});

  final CheckItem item;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _icon(context),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(item.title, style: theme.textTheme.titleSmall),
                  const SizedBox(height: 4),
                  Text(item.detail, style: theme.textTheme.bodySmall),
                  if (item.hint.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 6),
                    Text(
                      item.hint,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: item.state == CheckState.fail
                            ? theme.colorScheme.error
                            : theme.hintColor,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _icon(BuildContext context) {
    switch (item.state) {
      case CheckState.checking:
        return const SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        );
      case CheckState.pass:
        return Icon(Icons.check_circle_outline, size: 20, color: ZmoTokens.of(context).success);
      case CheckState.warn:
        return Icon(Icons.warning_amber_outlined, size: 20, color: ZmoTokens.of(context).warning);
      case CheckState.fail:
        return Icon(Icons.error_outline, size: 20, color: Theme.of(context).colorScheme.error);
    }
  }
}
