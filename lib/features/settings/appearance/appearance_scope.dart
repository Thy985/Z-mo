import 'package:material_ui/material_ui.dart';

import 'appearance_controller.dart';

/// 把外观状态源挂到树上：组件通过它取玻璃档位，设置页通过它改偏好。
///
/// 用 [InheritedNotifier] 是为了让 `BackdropFilter` 这类组件只在外观真的变化时重建，
/// 不把整个应用塞进一次 `setState`。
class ZmoAppearanceScope extends InheritedNotifier<AppearanceController> {
  const ZmoAppearanceScope({
    super.key,
    required AppearanceController controller,
    required super.child,
  }) : super(notifier: controller);

  static AppearanceController of(BuildContext context) {
    final ZmoAppearanceScope? scope = context
        .dependOnInheritedWidgetOfExactType<ZmoAppearanceScope>();
    assert(scope != null, '缺少 ZmoAppearanceScope：请从 ZCodeApp 或测试外壳包一层');
    return scope!.notifier!;
  }

  static AppearanceController? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<ZmoAppearanceScope>()?.notifier;
  }
}
