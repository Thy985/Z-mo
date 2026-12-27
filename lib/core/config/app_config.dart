/// 应用级静态配置：标识与固定文案。
///
/// 改应用名或包名时，需要同时改这里的常量与
/// `android/app/build.gradle.kts` 的 `namespace` / `applicationId`，详见 README。
abstract final class AppConfig {
  static const String appName = 'ZCode';

  static const String applicationId = 'com.zcode.mobile';

  /// 一句话定位，占位首页直接展示。
  static const String tagline = 'Android 优先 · 本机运行 Agent';

  /// 客户端版本，随 v4 clientHello 上行（`appVersion` 必填）。
  static const String appVersion = '0.1.0';
}
