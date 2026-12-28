import 'package:material_ui/material_ui.dart';

import 'app/app.dart';
import 'core/model/model_observation.dart';
import 'features/session/session_repository.dart';
import 'features/settings/appearance/appearance_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 先读外观快照再建首帧：深色/石墨用户不会看到纸墨浅色闪一下。
  final AppearanceController appearance = AppearanceController();
  await appearance.load();
  // 再预读最近实际模型：首页/对话/设置首帧就是 BYOK 真实模型，不闪账号默认模型。
  final SessionRepository sessions = LocalSessionRepository();
  final ModelObservation? lastModel = await sessions.lastModel();
  runApp(
    ZCodeApp(
      appearanceController: appearance,
      sessionRepository: sessions,
      initialLastModel: lastModel,
    ),
  );
}
