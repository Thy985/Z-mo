# ZCode Mobile

ZCode 手机端客户端，Flutter 工程，**当前只做 Android**（iOS 暂不实现）。

## 项目定位

- ZCode 是 AI 编程工作台；本仓库承载其手机端，目标是让开发者在手机上直接继续桌面端的 Agent 工作流。
- **Android 优先**：只生成并维护 `android/` 宿主工程，iOS 待后续用 `flutter create --platforms=ios .` 补齐。
- **P0 聚焦「本机运行 Agent」**：Agent 运行时跑在手机本地进程，而不是云端。因此 `lib/engine/` 先预留引擎桥接边界（进程拉起、端口发现、会话与事件流），UI 不直接依赖平台通道。

## 当前状态

骨架阶段，只有一个占位首页，**不含任何产品功能**（会话、模型接入、引擎启动、设置等均未实现）。

已验证：

| 命令 | 结果 |
|---|---|
| `flutter analyze` | 通过，0 issue |
| `flutter test` | 通过，3 个测试 |
| `dart format --output=none --set-exit-if-changed lib test` | 通过 |
| `flutter build apk --debug` | 通过，产物 `build/app/outputs/flutter-apk/app-debug.apk`（包名 `com.zcode.mobile`，minSdk 24 / targetSdk 36） |

未验证：真机/模拟器运行。构建机无 KVM，未安装 emulator 与 AVD。

## 环境要求

- Flutter **3.50.4**（stable，Dart 3.14.4）。Material 组件自 Flutter 3.47 起由官方 `material_ui` 包提供，低于该版本无法解析依赖。
- JDK 17（构建实测 Temurin 17.0.21.1）。
- Android SDK：cmdline-tools、platform-tools、`platforms;android-36`、`build-tools;36.1.0`（AGP 还会按需取 `build-tools;36.0.0`），并已接受 licenses。
- 跑真机还需连接设备；模拟器需 KVM 支持。


安装 Flutter（官方 stable 包）：

```bash
git clone https://github.com/flutter/flutter.git -b stable <flutter-sdk-dir>
export PATH="<flutter-sdk-dir>/bin:$PATH"
flutter --version   # 确认 3.50.4
```

国内网络可加官方镜像环境变量：`PUB_HOSTED_URL=https://pub.flutter-io.cn`、`FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn`。

## 本地运行

```bash
flutter pub get                 # 拉依赖
flutter analyze                 # 静态分析
flutter test                    # 单元 + Widget 测试
dart format lib test            # 格式化（CI 校验用 --output=none --set-exit-if-changed）

flutter devices                 # 需要 Android SDK + 已连接的设备/模拟器
flutter run -d <device-id>      # 调试运行
flutter build apk --debug       # 产物：build/app/outputs/flutter-apk/
```

## 目录说明

```
android/                  Android 宿主工程（Kotlin）：MainActivity、Manifest、Gradle 配置
lib/
  main.dart               入口，只做 runApp
  app/                    应用壳：MaterialApp、主题装配、首页挂载与依赖注入点
  core/                   跨功能基础设施
    config/               应用标识与固定文案（应用名、包名、定位语）
    theme/                设计令牌与 ThemeData
  features/               业务功能，按 feature 分目录平铺
    home/                 占位首页（展示定位与引擎状态）
  engine/                 本机 Agent 引擎桥接预留：EngineBridge 契约 + 占位实现
test/                     单元与 Widget 测试，目录结构与 lib/ 对齐
analysis_options.yaml     静态分析规则（flutter_lints + 严格类型）+ 格式化规则（行宽 100）
pubspec.yaml              依赖与版本
```

分层约定：`features/` 依赖 `core/` 与 `engine/` 的抽象，`engine/` 不反向依赖 UI；具体引擎实现后续以注入方式接入 `app/`。

## 应用名与包名

当前默认值（可按需调整）：应用名 **ZCode**，包名 **com.zcode.mobile**。

改名需同步四处：

1. [app_config.dart](lib/core/config/app_config.dart) 中的 `appName`、`applicationId`；
2. [build.gradle.kts](android/app/build.gradle.kts) 中的 `namespace` 与 `applicationId`；
3. [AndroidManifest.xml](android/app/src/main/AndroidManifest.xml) 中的 `android:label`；
4. Kotlin 包目录 `android/app/src/main/kotlin/<包路径>/MainActivity.kt` 的 `package` 声明（包名变化时同步移动目录）。

## 参考

- 官方 ZCode 源码（Apache-2.0）：产品形态与交互参考，不复制其代码。
- DSH Go：Flutter 移动端分层与「本机 Agent 运行时」方案的参考实现（AGPL-3.0，仅作思路参考）。

## 许可

见 [LICENSE](LICENSE)。
