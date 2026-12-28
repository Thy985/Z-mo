/// 外观风格与玻璃档位：三套风格共享同一布局，只替换视觉 token。
///
/// 取值与 `docs/zmo-design-baseline.md`（v3.1）§2.9 对齐；持久化只用 [name]，
/// 避免把展示文案写进存储。
enum ZmoStyle {
  paper('纸墨', '暖纸 + 琥珀', '默认，长时间阅读', ZmoGlassMode.standard),
  graphite('石墨', '石墨 + 铜绿', '更紧、更工程', ZmoGlassMode.weak),
  sand('暖砂', '暖砂 + 陶土', '更松弛、更圆', ZmoGlassMode.standard);

  const ZmoStyle(this.label, this.tagline, this.note, this.defaultGlass);

  final String label;

  /// 风格卡第二行：色相组合。
  final String tagline;

  /// 风格卡第三行：一句定位。
  final String note;

  /// 未显式设置玻璃档时，该风格套用的默认档。
  final ZmoGlassMode defaultGlass;

  /// 旧数据或未知值一律回落纸墨，保证升级后启动不崩。
  static ZmoStyle fromWire(Object? value) => switch ('$value') {
    'graphite' => ZmoStyle.graphite,
    'sand' => ZmoStyle.sand,
    _ => ZmoStyle.paper,
  };
}

/// 局部玻璃三档：只有 composer / 引擎读数 / 抽屉右缘 / 弹层四类层使用。
enum ZmoGlassMode {
  standard('标准', 'blur 22 · 分层透明度'),
  weak('弱', 'blur 12 · 更实，低端机'),
  off('关', '无模糊，全部实底');

  const ZmoGlassMode(this.label, this.note);

  final String label;
  final String note;

  static ZmoGlassMode fromWire(Object? value) => switch ('$value') {
    'weak' => ZmoGlassMode.weak,
    'off' => ZmoGlassMode.off,
    _ => ZmoGlassMode.standard,
  };

  bool get usesBlur => this != ZmoGlassMode.off;

  /// 标准 22、弱 12、关 0；单屏 sigma 上限 24。
  double get blurSigma => switch (this) {
    ZmoGlassMode.standard => 22,
    ZmoGlassMode.weak => 12,
    ZmoGlassMode.off => 0,
  };

  /// 弱档提高底色不透明度，让文字更实。
  double get alphaBoost => switch (this) {
    ZmoGlassMode.standard => 0,
    ZmoGlassMode.weak => 0.07,
    ZmoGlassMode.off => 0,
  };
}
