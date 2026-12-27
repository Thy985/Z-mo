import 'package:flutter/foundation.dart';

import 'auth_channel.dart';

/// 账号卡、首页模型行与模型配置卡共用的展示口径。
///
/// 账号登录优先：有账号状态时默认模型取 `provider_config.json` 的
/// `defaultModelSelection`，BYOK 只在未登录时兜底，避免三处各说一套。
@immutable
class AccountDisplay {
  const AccountDisplay({
    required this.signedIn,
    this.label,
    this.error = '',
    this.defaultModelId,
    this.providerId,
    this.accountActive = false,
  });

  factory AccountDisplay.from(AuthStatus status, {String? fallbackModelId}) {
    final String? model = _trim(status.defaultModelId) ?? _trim(fallbackModelId);
    return AccountDisplay(
      signedIn: status.signedIn,
      label: _trim(status.accountLabel),
      error: status.accountError.trim(),
      defaultModelId: model,
      providerId: _trim(status.providerId),
      accountActive: status.accountActive,
    );
  }

  /// 已登录（可能身份读取失败）。
  final bool signedIn;

  /// 账号身份：名称优先，其次邮箱/ID。
  final String? label;

  /// 凭据存在但读取失败的原因；为空表示没有错误。
  final String error;

  /// 当前生效的默认模型（账号优先，BYOK 兜底）。
  final String? defaultModelId;

  /// 当前默认 Provider ID（如 `account:zai-start-plan`）。
  final String? providerId;

  /// 当前默认选择是否指向账号 Provider。
  final bool accountActive;

  bool get readFailed => error.isNotEmpty;

  /// 账号卡文案：已登录要带身份与默认模型；读取失败不能显示成未登录。
  String get cardMessage {
    if (signedIn) {
      if (label == null && readFailed) return '已登录，但读取账号信息失败：$error';
      final String base = label == null ? '已登录（未读到账号身份）' : '已登录：$label';
      return defaultModelId == null ? base : '$base · 默认 $defaultModelId';
    }
    if (readFailed) return '账号状态读取失败：$error';
    return '未登录（可登录 ZCode 账号，默认使用账号模型）';
  }

  /// 首页模型行：账号优先；读取失败时明确报错，不退回 BYOK 误导。
  String? get homeSummary {
    if (signedIn) {
      final String who = label ?? '已登录';
      return defaultModelId == null ? '账号：$who' : '账号：$who / $defaultModelId';
    }
    if (readFailed) return '账号状态读取失败';
    return null;
  }

  static String? _trim(String? value) {
    final String text = value?.trim() ?? '';
    return text.isEmpty ? null : text;
  }
}
