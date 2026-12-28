import 'package:material_ui/material_ui.dart';

import 'app/app.dart';
import 'features/settings/appearance/appearance_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 先读外观快照再建首帧：深色/石墨用户不会看到纸墨浅色闪一下。
  final AppearanceController appearance = AppearanceController();
  await appearance.load();
  runApp(ZCodeApp(appearanceController: appearance));
}
