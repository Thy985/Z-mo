import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zcode_mobile/features/settings/provider_config_backup.dart';

void main() {
  late Directory temp;
  late File config;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('zmo-backup-');
    config = File('${temp.path}/provider_config.json');
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('失败：恢复登录前的内容', () async {
    config.writeAsStringSync('{"before":true}');
    final ProviderConfigBackup backup = ProviderConfigBackup(configFile: config);

    await backup.backup();
    config.writeAsStringSync('{"official":true}');
    await backup.restore();

    expect(config.readAsStringSync(), '{"before":true}');
    expect(backup.backupFile.existsSync(), isFalse);
  });

  test('失败：登录前没有配置时删掉新写出的文件', () async {
    final ProviderConfigBackup backup = ProviderConfigBackup(configFile: config);
    await backup.backup();
    config.writeAsStringSync('{"official":true}');
    await backup.restore();

    expect(config.existsSync(), isFalse);
    expect(backup.backupFile.existsSync(), isFalse);
  });

  test('成功：保留官方写入，只清备份', () async {
    config.writeAsStringSync('{"before":true}');
    final ProviderConfigBackup backup = ProviderConfigBackup(configFile: config);
    await backup.backup();
    config.writeAsStringSync('{"official":true}');
    await backup.keep();

    expect(config.readAsStringSync(), '{"official":true}');
    expect(backup.backupFile.existsSync(), isFalse);
  });

  test('可重入：连续两次备份以最后一次为准', () async {
    config.writeAsStringSync('{"round":1}');
    final ProviderConfigBackup backup = ProviderConfigBackup(configFile: config);
    await backup.backup();
    config.writeAsStringSync('{"round":2}');
    await backup.backup();
    config.writeAsStringSync('{"round":3}');
    await backup.restore();

    expect(config.readAsStringSync(), '{"round":2}');
  });
}
