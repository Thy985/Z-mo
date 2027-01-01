import 'package:material_ui/material_ui.dart';

import '../../core/theme/zmo_tokens.dart';
import '../../core/theme/zmo_type.dart';

/// 几何实心 Z：两条横杠 + 对角带，单色、方端；不使用渐变与字母叠加。
class ZmoBrandMark extends StatelessWidget {
  const ZmoBrandMark({super.key, this.size = 24, this.color, this.semanticLabel = 'Z-mo'});

  final double size;
  final Color? color;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return Semantics(
      label: semanticLabel,
      image: true,
      child: CustomPaint(
        size: Size.square(size),
        painter: _ZMarkPainter(barColor: color ?? tokens.text, diagColor: tokens.accent),
      ),
    );
  }
}

class _ZMarkPainter extends CustomPainter {
  const _ZMarkPainter({required this.barColor, required this.diagColor});

  /// 两横保持正文墨色；对角带用 accent（浅色 #B4531A / 深色 #E5A063）。
  final Color barColor;
  final Color diagColor;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint barPaint = Paint()
      ..color = barColor
      ..isAntiAlias = false;
    final Paint diagPaint = Paint()
      ..color = diagColor
      ..isAntiAlias = false;
    final double w = size.width;
    final double h = size.height;
    final double bar = h * 0.17;
    canvas.drawRect(Rect.fromLTWH(0, h * 0.06, w, bar), barPaint);
    canvas.drawRect(Rect.fromLTWH(0, h - h * 0.06 - bar, w, bar), barPaint);
    final Path diagonal = Path()
      ..moveTo(w * 0.62, h * 0.23)
      ..lineTo(w * 0.86, h * 0.23)
      ..lineTo(w * 0.38, h * 0.77)
      ..lineTo(w * 0.14, h * 0.77)
      ..close();
    canvas.drawPath(diagonal, diagPaint);
  }

  @override
  bool shouldRepaint(_ZMarkPainter oldDelegate) =>
      oldDelegate.barColor != barColor || oldDelegate.diagColor != diagColor;
}

/// 品牌字标：`Z-mo`，连字符用信号色；1.3 字号下也不隐藏文字。
class ZmoWordmark extends StatelessWidget {
  const ZmoWordmark({super.key, this.markSize = 24});

  final double markSize;

  @override
  Widget build(BuildContext context) {
    final ZmoTokens tokens = ZmoTokens.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        ZmoBrandMark(size: markSize),
        const SizedBox(width: 7),
        Text.rich(
          TextSpan(
            children: <InlineSpan>[
              const TextSpan(text: 'Z'),
              TextSpan(
                text: '-',
                style: TextStyle(color: tokens.accent),
              ),
              const TextSpan(text: 'mo'),
            ],
          ),
          maxLines: 1,
          softWrap: false,
          style: ZmoType.title.copyWith(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.48,
            color: tokens.text,
          ),
        ),
      ],
    );
  }
}
