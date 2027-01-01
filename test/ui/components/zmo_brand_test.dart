import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zcode_mobile/core/theme/app_theme.dart';
import 'package:zcode_mobile/core/theme/zmo_style.dart';
import 'package:zcode_mobile/core/theme/zmo_tokens.dart';
import 'package:zcode_mobile/ui/components/zmo_brand.dart';

void main() {
  test('C1 纸墨徽章图标资源齐全且尺寸正确', () {
    const Map<String, int> sizes = <String, int>{
      'mdpi': 48,
      'hdpi': 72,
      'xhdpi': 96,
      'xxhdpi': 144,
      'xxxhdpi': 192,
    };
    for (final MapEntry<String, int> entry in sizes.entries) {
      final File file = File('android/app/src/main/res/mipmap-${entry.key}/ic_launcher.png');
      expect(file.existsSync(), isTrue, reason: file.path);
      final Uint8List bytes = file.readAsBytesSync();
      expect(bytes[0], 0x89);
      expect(bytes[1], 0x50);
      expect(bytes[2], 0x4E);
      expect(bytes[3], 0x47);
      final ByteData data = ByteData.sublistView(bytes);
      final int width = data.getUint32(16);
      final int height = data.getUint32(20);
      expect(width, entry.value, reason: '${entry.key} 宽');
      expect(height, entry.value, reason: '${entry.key} 高');
    }

    const String res = 'android/app/src/main/res';
    final String adaptive = File('$res/mipmap-anydpi-v26/ic_launcher.xml').readAsStringSync();
    expect(adaptive, contains('<adaptive-icon'));
    expect(adaptive, contains('@drawable/ic_launcher_foreground'));
    expect(adaptive, contains('@color/ic_launcher_background'));
    expect(File('$res/mipmap-anydpi-v26/ic_launcher_round.xml').existsSync(), isTrue);
    final String fg = File('$res/drawable/ic_launcher_foreground.xml').readAsStringSync();
    expect(fg, contains('#191813'));
    expect(fg, contains('#B4531A'));
    expect(fg, contains('108'));
    expect(File('$res/drawable-night/ic_launcher_foreground.xml').existsSync(), isTrue);

    final String colors = File('$res/values/colors.xml').readAsStringSync();
    expect(colors, contains('#FAF8F3'));
    expect(colors, contains('#F1EEE7'));
    final String nightColors = File('$res/values-night/colors.xml').readAsStringSync();
    expect(nightColors, contains('#1C1A16'));
    final String nightLaunch = File('$res/values-night/launch_background.xml').readAsStringSync();
    expect(nightLaunch, contains('#131110'));
    final String launch = File('$res/drawable/launch_background.xml').readAsStringSync();
    expect(launch, contains('@color/launch_background'));
    final String launch21 = File('$res/drawable-v21/launch_background.xml').readAsStringSync();
    expect(launch21, contains('@color/launch_background'));
    final String notif = File('$res/drawable/ic_stat_zmo.xml').readAsStringSync();
    expect(notif, contains('pathData'));

    final String manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    expect(manifest, contains('android:icon="@mipmap/ic_launcher"'));
    expect(manifest, contains('android:roundIcon="@mipmap/ic_launcher_round"'));
    expect(manifest, contains('android:label="Z-mo"'));
    expect(manifest, isNot(contains('android:label="ZCode"')));
    expect(File('$res/mipmap-anydpi-v26/ic_launcher_round.xml').existsSync(), isTrue);
  });

  for (final Brightness brightness in <Brightness>[Brightness.light, Brightness.dark]) {
    testWidgets('ZmoBrandMark 对角带用 tokens.accent、两横用 tokens.text（$brightness）', (
      WidgetTester tester,
    ) async {
      final GlobalKey boundaryKey = GlobalKey();
      late ZmoTokens captured;
      await tester.pumpWidget(
        MaterialApp(
          theme: ZmoTheme.build(style: ZmoStyle.paper, brightness: brightness),
          home: Center(
            child: Builder(
              builder: (BuildContext context) {
                captured = ZmoTokens.of(context);
                return RepaintBoundary(key: boundaryKey, child: const ZmoBrandMark(size: 48));
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final RenderRepaintBoundary boundary =
          boundaryKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      late ByteData pixels;
      await tester.runAsync(() async {
        final ui.Image image = await boundary.toImage(pixelRatio: 1);
        pixels = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        image.dispose();
      });
      Color sample(int x, int y) {
        final int offset = (y * 48 + x) * 4;
        return Color.fromARGB(
          pixels.getUint8(offset + 3),
          pixels.getUint8(offset),
          pixels.getUint8(offset + 1),
          pixels.getUint8(offset + 2),
        );
      }

      // 上横中心 / 对角带中心。
      expect(sample(24, 7), captured.text);
      expect(sample(18, 24), captured.accent);
      if (brightness == Brightness.light) {
        expect(captured.accent, const Color(0xFFB4531A));
      } else {
        expect(captured.accent, const Color(0xFFE5A063));
      }
    });
  }
}
