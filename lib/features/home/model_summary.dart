import '../settings/account_display.dart';
import '../settings/auth_channel.dart';
import '../settings/byok_channel.dart';

/// 首页 composer 与设置页共用的模型摘要口径：账号优先，未登录才退回 BYOK。
Future<String> loadModelSummaryText({ByokChannel? byokChannel, AuthBackend? authBackend}) async {
  try {
    final AuthStatus status = await (authBackend ?? AuthChannel()).status();
    final AccountDisplay account = AccountDisplay.from(status);
    if (account.signedIn || account.readFailed) {
      return account.homeSummary ?? (account.readFailed ? '账号状态读取失败' : '未配置模型');
    }
  } on Object {
    // 账号通道不存在（桌面/测试）时继续看 BYOK。
  }
  try {
    final ByokStatus saved = await (byokChannel ?? ByokChannel()).status();
    if (saved.configured) {
      final String provider = saved.providerName ?? saved.providerId ?? '自定义供应商';
      final String model =
          saved.defaultModelId ?? (saved.modelIds.isNotEmpty ? saved.modelIds.first : '—');
      return '$provider / $model';
    }
  } on Object {
    // 读不到就当未配置，不伪造模型名。
  }
  return '未配置模型';
}
