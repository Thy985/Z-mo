import 'dart:io';

/// 登录前后的配置备份钩子（测试可替换）。
abstract interface class ConfigBackup {
  Future<void> backup();
  Future<void> restore();
  Future<void> keep();
}

/// 登录前备份 `provider_config.json`，失败/取消恢复，成功保留官方写入。
///
/// 备份文件固定为同目录的 `provider_config.json.zmo-backup`，可重入：
/// 每次 [backup] 都先清掉旧备份再按当前内容备份；[restore] 与 [keep] 都会删除备份。
class ProviderConfigBackup implements ConfigBackup {
  ProviderConfigBackup({required this.configFile, File? backupFile})
    : backupFile = backupFile ?? File('${configFile.parent.path}/provider_config.json.zmo-backup');

  /// 引擎读取的正式配置（`<serverRoot>/.zcode/v2/provider_config.json`）。
  final File configFile;
  final File backupFile;

  /// 备份是否记录了「登录前存在配置」；null 表示还没备份过。
  bool? _hadConfig;

  bool get hadConfig => _hadConfig ?? false;

  /// 登录前调用：把当前配置复制到备份；原本不存在则记下 false（成功后要清理残留）。
  @override
  Future<void> backup() async {
    _hadConfig = configFile.existsSync();
    if (backupFile.existsSync()) backupFile.deleteSync();
    if (_hadConfig == true) {
      configFile.copySync(backupFile.path);
    }
  }

  /// 失败/取消：有备份就写回，没有就删掉登录可能写出的新文件；随后清理备份。
  @override
  Future<void> restore() async {
    if (_hadConfig == true && backupFile.existsSync()) {
      backupFile.copySync(configFile.path);
    } else if (_hadConfig == false && configFile.existsSync()) {
      configFile.deleteSync();
    }
    if (backupFile.existsSync()) backupFile.deleteSync();
    _hadConfig = null;
  }

  /// 成功：官方写入的就是要保留的配置，只清掉备份。
  @override
  Future<void> keep() async {
    if (backupFile.existsSync()) backupFile.deleteSync();
    _hadConfig = null;
  }
}
