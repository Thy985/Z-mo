import '../settings/auth_channel.dart';
import '../settings/byok_channel.dart';
import '../settings/effective_model.dart';

/// 首页模型行与设置页共用的模型摘要文案。
///
/// 具体裁决见 [loadEffectiveModel]；这里只保留需要纯文案的旧调用点。
Future<String> loadModelSummaryText({
  ByokChannel? byokChannel,
  AuthBackend? authBackend,
}) async {
  final EffectiveModel model = await loadEffectiveModel(
    byokChannel: byokChannel,
    authBackend: authBackend,
  );
  return model.summary;
}
