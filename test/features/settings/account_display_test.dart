import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/features/settings/account_display.dart';
import 'package:zcode_mobile/features/settings/auth_channel.dart';

void main() {
  test('已登录：账号卡与首页显示同一身份与默认模型', () {
    const AuthStatus status = AuthStatus(
      state: AuthState.idle,
      signedIn: true,
      accountLabel: '星辰远征客',
      defaultModelId: 'GLM-5.4',
      providerId: 'account:zai-start-plan',
      accountActive: true,
    );

    final AccountDisplay display = AccountDisplay.from(status);

    expect(display.cardMessage, '已登录：星辰远征客 · 默认 GLM-5.4');
    expect(display.homeSummary, '账号：星辰远征客 / GLM-5.4');
    expect(display.accountActive, isTrue);
  });

  test('账号默认与 BYOK 默认冲突：账号优先', () {
    const AuthStatus status = AuthStatus(
      state: AuthState.idle,
      signedIn: true,
      accountLabel: '星辰远征客',
      defaultModelId: 'GLM-5.4',
    );

    final AccountDisplay display = AccountDisplay.from(status, fallbackModelId: 'Hy4.1-flash');

    expect(display.defaultModelId, 'GLM-5.4');
    expect(display.homeSummary, '账号：星辰远征客 / GLM-5.4');
    expect(display.cardMessage, contains('GLM-5.4'));
    expect(display.cardMessage, isNot(contains('Hy4.1-flash')));
  });

  test('原生没有默认模型时退回 BYOK 摘要', () {
    const AuthStatus status = AuthStatus(
      state: AuthState.idle,
      signedIn: true,
      accountLabel: '星辰远征客',
    );

    final AccountDisplay display = AccountDisplay.from(status, fallbackModelId: 'GLM-5.4');

    expect(display.defaultModelId, 'GLM-5.4');
    expect(display.homeSummary, '账号：星辰远征客 / GLM-5.4');
  });

  test('未登录（无凭据）显示未登录，不渲染错误', () {
    const AuthStatus status = AuthStatus(state: AuthState.idle);

    final AccountDisplay display = AccountDisplay.from(status);

    expect(display.signedIn, isFalse);
    expect(display.readFailed, isFalse);
    expect(display.cardMessage, '未登录（可登录 ZCode 账号，默认使用账号模型）');
    expect(display.homeSummary, isNull);
  });

  test('凭据读取失败：与未登录区分，且首页明确报错', () {
    const AuthStatus status = AuthStatus(
      state: AuthState.idle,
      accountError: '凭据解析失败：IllegalArgumentException',
    );

    final AccountDisplay display = AccountDisplay.from(status);

    expect(display.signedIn, isFalse);
    expect(display.readFailed, isTrue);
    expect(display.cardMessage, '账号状态读取失败：凭据解析失败：IllegalArgumentException');
    expect(display.homeSummary, '账号状态读取失败');
  });

  test('已登录但身份读不出来：保留已登录，不显示未登录', () {
    const AuthStatus status = AuthStatus(
      state: AuthState.success,
      signedIn: true,
      accountError: '凭据解析失败：IllegalArgumentException',
    );

    final AccountDisplay display = AccountDisplay.from(status);

    expect(display.cardMessage, '已登录，但读取账号信息失败：凭据解析失败：IllegalArgumentException');
    expect(display.homeSummary, '账号：已登录');
  });
}
