import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';
import '../../ui/components/zmo_glass.dart';

/// 附件来源底部面板：相册 / 拍照 / 文件 / 粘贴（不可用项置灰并 tooltip 说明）。
Future<void> showAttachmentSheet(
  BuildContext context, {
  required VoidCallback onFile,
  required VoidCallback onPaste,
  required bool pasteAvailable,
  VoidCallback? onGallery,
  VoidCallback? onCamera,
  String galleryDisabledReason = '当前版本暂不支持相册，请用文件选择',
  String cameraDisabledReason = '当前版本暂不支持拍照，请用文件选择',
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: ZmoTokens.of(context).scrim,
    builder: (BuildContext sheetContext) {
      final ZmoTokens tokens = ZmoTokens.of(sheetContext);
      void close() => Navigator.of(sheetContext).pop();
      Widget row({
        required String keyName,
        required IconData icon,
        required String label,
        required VoidCallback? onTap,
        required String disabledReason,
      }) {
        final bool enabled = onTap != null;
        final Widget tile = Material(
          color: Colors.transparent,
          child: InkWell(
            key: Key(keyName),
            onTap: enabled
                ? () {
                    close();
                    onTap();
                  }
                : null,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Row(
                  children: <Widget>[
                    Icon(
                      icon,
                      size: 20,
                      color: enabled ? tokens.textSecondary : tokens.textTertiary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        label,
                        style: ZmoType.label.copyWith(
                          color: enabled ? tokens.text : tokens.textTertiary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        if (enabled) return tile;
        return Tooltip(
          message: disabledReason,
          child: Opacity(opacity: 0.38, child: tile),
        );
      }

      return SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.88),
          child: ZmoGlassBox(
            key: const Key('attachment-sheet'),
            role: ZmoGlassRole.sheet,
            borderRadius: BorderRadius.vertical(top: Radius.circular(tokens.radiusLg)),
            tintColor: tokens.surface,
            solidColor: tokens.surface,
            borderColor: tokens.glassBorder,
            fallbackBorderColor: tokens.lineStrong,
            drawShadow: true,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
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
                        child: Text('添加附件', style: ZmoType.title.copyWith(color: tokens.text)),
                      ),
                      IconButton(onPressed: close, tooltip: '关闭', icon: const Icon(Icons.close)),
                    ],
                  ),
                  Divider(height: 1, color: tokens.line),
                  row(
                    keyName: 'attachment-sheet-gallery',
                    icon: Icons.photo_library_outlined,
                    label: '相册',
                    onTap: onGallery,
                    disabledReason: galleryDisabledReason,
                  ),
                  row(
                    keyName: 'attachment-sheet-camera',
                    icon: Icons.photo_camera_outlined,
                    label: '拍照',
                    onTap: onCamera,
                    disabledReason: cameraDisabledReason,
                  ),
                  row(
                    keyName: 'attachment-sheet-file',
                    icon: Icons.folder_open_outlined,
                    label: '文件',
                    onTap: onFile,
                    disabledReason: '',
                  ),
                  row(
                    keyName: 'attachment-sheet-paste',
                    icon: Icons.content_paste,
                    label: '粘贴',
                    onTap: pasteAvailable ? onPaste : null,
                    disabledReason: '剪贴板没有可粘贴的内容',
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}
