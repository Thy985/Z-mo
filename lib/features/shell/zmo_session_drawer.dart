import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';
import '../../ui/components/zmo_brand.dart';
import '../../ui/components/zmo_glass.dart';
import '../session/session_summary.dart';

/// 会话抽屉：任意主页面同一入口；本体实底，仅右缘 14dp 用玻璃。
///
/// A 阶段没有会话落库，[sessions] 为空时显示真空态并保留「新会话」主操作。
class ZmoSessionDrawer extends StatelessWidget {
  const ZmoSessionDrawer({
    super.key,
    required this.sessions,
    required this.onNewSession,
    required this.onSettings,
    required this.onSessionTap,
    required this.freeSpaceLabel,
  });

  final List<SessionSummary> sessions;
  final VoidCallback onNewSession;
  final VoidCallback onSettings;
  final ValueChanged<SessionSummary> onSessionTap;
  final String freeSpaceLabel;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final double width = math.min(MediaQuery.sizeOf(context).width * 0.86, 340);
    return Drawer(
      width: width,
      backgroundColor: tokens.surface,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(),
      child: Row(
        children: <Widget>[
          Expanded(
            child: SafeArea(
              right: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        const ZmoWordmark(),
                        const Spacer(),
                        IconButton(
                          onPressed: () => Scaffold.of(context).closeDrawer(),
                          tooltip: '关闭会话列表',
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    OutlinedButton.icon(
                      key: const Key('drawer-new-session'),
                      onPressed: () {
                        Scaffold.of(context).closeDrawer();
                        onNewSession();
                      },
                      icon: const Icon(Icons.add_comment_outlined, size: 18),
                      label: const Text('新会话'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(44),
                        side: BorderSide(color: tokens.lineStrong),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: sessions.isEmpty
                          ? const Center(
                              child: _DrawerEmpty(
                                key: Key('drawer-empty'),
                                title: '还没有会话',
                                message: '发送第一条消息后，会话会出现在这里。',
                              ),
                            )
                          : ListView.separated(
                              itemCount: sessions.length,
                              separatorBuilder: (_, _) => Divider(height: 1, color: tokens.line),
                              itemBuilder: (BuildContext context, int index) {
                                final SessionSummary session = sessions[index];
                                return _DrawerSessionRow(
                                  session: session,
                                  onTap: () {
                                    Scaffold.of(context).closeDrawer();
                                    onSessionTap(session);
                                  },
                                );
                              },
                            ),
                    ),
                    Divider(height: 1, color: tokens.line),
                    const SizedBox(height: 4),
                    Row(
                      children: <Widget>[
                        TextButton.icon(
                          key: const Key('drawer-settings'),
                          onPressed: () {
                            Scaffold.of(context).closeDrawer();
                            onSettings();
                          },
                          icon: const Icon(Icons.settings_outlined, size: 17),
                          label: const Text('设置'),
                        ),
                        const Spacer(),
                        Text(
                          freeSpaceLabel,
                          style: ZmoType.monoOf(11.5, color: tokens.textTertiary),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
          SizedBox(
            width: 14,
            height: double.infinity,
            child: ZmoGlassBox(
              role: ZmoGlassRole.drawerEdge,
              borderRadius: BorderRadius.zero,
              tintColor: tokens.surface,
              solidColor: tokens.surface,
              borderColor: tokens.glassBorder,
              fallbackBorderColor: tokens.lineStrong,
              child: const SizedBox.expand(),
            ),
          ),
        ],
      ),
    );
  }
}

class _DrawerEmpty extends StatelessWidget {
  const _DrawerEmpty({super.key, required this.title, required this.message});

  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: tokens.surfaceSubtle,
            borderRadius: BorderRadius.circular(tokens.radiusXs),
            border: Border.all(color: tokens.line),
          ),
          child: Icon(Icons.terminal, size: 20, color: tokens.textSecondary),
        ),
        const SizedBox(height: 10),
        Text(
          title,
          style: ZmoType.body.copyWith(
            fontSize: 14.5,
            fontWeight: FontWeight.w600,
            color: tokens.text,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          message,
          textAlign: TextAlign.center,
          style: ZmoType.caption.copyWith(color: tokens.textTertiary),
        ),
      ],
    );
  }
}

class _DrawerSessionRow extends StatelessWidget {
  const _DrawerSessionRow({required this.session, required this.onTap});

  final SessionSummary session;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    final Color dot = switch (session.state) {
      SessionRunState.running => tokens.accent,
      SessionRunState.pending => tokens.warning,
      SessionRunState.interrupted => tokens.warning,
      SessionRunState.failed => tokens.danger,
      SessionRunState.idle => tokens.textTertiary,
    };
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        splashColor: tokens.surfaceSubtle,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            child: Row(
              children: <Widget>[
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(color: dot, borderRadius: BorderRadius.circular(1)),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          if (session.unread) ...<Widget>[
                            Container(
                              key: Key('drawer-unread-${session.id}'),
                              width: 5,
                              height: 5,
                              decoration: BoxDecoration(
                                color: tokens.accent,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                          ],
                          Expanded(
                            child: Text(
                              session.title,
                              style: ZmoType.label.copyWith(
                                fontWeight: FontWeight.w600,
                                color: tokens.text,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${sessionRelativeTime(session.updatedAt)} · ${session.state.label}',
                        style: ZmoType.caption.copyWith(color: tokens.textTertiary, fontSize: 11.5),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
