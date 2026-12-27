/// 设备检查的纯判定逻辑：原生只提供事实，阈值与文案都在这里，便于单测覆盖。
library;

/// 单项检查状态：检查中 / 通过 / 警告（不阻断）/ 失败（阻断）。
enum CheckState { checking, pass, warn, fail }

/// 检查项标识，顺序即展示顺序。
enum CheckId { apiLevel, abi, storage, memory }

/// 原生 `zmo/device` 通道返回的原始设备事实。
class DeviceFacts {
  const DeviceFacts({
    required this.sdkInt,
    required this.abis,
    required this.availableBytes,
    required this.totalMemBytes,
  });

  /// `Build.VERSION.SDK_INT`。
  final int sdkInt;

  /// `Build.SUPPORTED_ABIS`。
  final List<String> abis;

  /// 应用私有目录所在分区的可用字节数。
  final int availableBytes;

  /// 设备物理内存总量（字节）。
  final int totalMemBytes;

  factory DeviceFacts.fromMap(Map<Object?, Object?> map) {
    final Object? abis = map['abis'];
    return DeviceFacts(
      sdkInt: (map['sdkInt'] as num?)?.toInt() ?? 0,
      abis: abis is List
          ? abis.map((Object? abi) => '$abi').toList(growable: false)
          : const <String>[],
      availableBytes: (map['availableBytes'] as num?)?.toInt() ?? 0,
      totalMemBytes: (map['totalMemBytes'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 一条检查结果。
class CheckItem {
  const CheckItem({
    required this.id,
    required this.title,
    required this.state,
    required this.detail,
    this.hint = '',
  });

  final CheckId id;
  final String title;
  final CheckState state;

  /// 一行事实描述（通过时也展示，让用户知道检测到什么）。
  final String detail;

  /// 失败/警告时的建议操作。
  final String hint;

  /// 硬性项未过时不允许继续。
  bool get blocking => state == CheckState.fail;
}

/// 首次安装所需空间约 350 MB；低于它直接失败，低于建议值 500 MB 只警告并提示清理。
const int kRequiredFreeBytes = 350 * 1024 * 1024;
const int kRecommendedFreeBytes = 500 * 1024 * 1024;

/// 引擎运行时（Node + PRoot + 工具）建议的 Android 版本。
const int kMinSdkInt = 29;

/// 低于该内存只警告：能跑，但复杂会话可能明显变慢。
const int kLowMemoryBytes = 2 * 1024 * 1024 * 1024;

/// 设备检查报告：四项结果 + 是否可继续。
class DeviceCheckReport {
  const DeviceCheckReport(this.items);

  final List<CheckItem> items;

  /// 没有失败项即可继续；警告不阻断。
  bool get canContinue => items.every((CheckItem item) => !item.blocking);

  /// 检查中的占位项，用于「检查中」三态的第一态。
  static const List<CheckItem> pending = <CheckItem>[
    CheckItem(
      id: CheckId.apiLevel,
      title: 'Android 版本',
      state: CheckState.checking,
      detail: '检查中…',
    ),
    CheckItem(id: CheckId.abi, title: 'CPU 架构', state: CheckState.checking, detail: '检查中…'),
    CheckItem(id: CheckId.storage, title: '可用存储', state: CheckState.checking, detail: '检查中…'),
    CheckItem(id: CheckId.memory, title: '内存', state: CheckState.checking, detail: '检查中…'),
  ];

  factory DeviceCheckReport.evaluate(DeviceFacts facts) {
    final bool arm64 = facts.abis.contains('arm64-v8a');
    final bool apiOk = facts.sdkInt >= kMinSdkInt;
    final bool storageOk = facts.availableBytes >= kRecommendedFreeBytes;
    final bool storageUsable = facts.availableBytes >= kRequiredFreeBytes;
    final bool memoryOk = facts.totalMemBytes >= kLowMemoryBytes;
    return DeviceCheckReport(<CheckItem>[
      CheckItem(
        id: CheckId.apiLevel,
        title: 'Android 版本',
        state: apiOk ? CheckState.pass : CheckState.fail,
        detail: apiOk
            ? 'Android ${_androidName(facts.sdkInt)}（API ${facts.sdkInt}）'
            : '当前 API ${facts.sdkInt}',
        hint: apiOk ? '' : '需要 Android 10（API $kMinSdkInt）及以上，请先在系统更新里升级。',
      ),
      CheckItem(
        id: CheckId.abi,
        title: 'CPU 架构',
        state: arm64 ? CheckState.pass : CheckState.fail,
        detail: arm64 ? 'arm64-v8a' : (facts.abis.isEmpty ? '未知' : facts.abis.join(' / ')),
        hint: arm64 ? '' : '当前设备没有 arm64-v8a，引擎无法运行；仅支持 64 位 ARM 手机。',
      ),
      CheckItem(
        id: CheckId.storage,
        title: '可用存储',
        state: storageOk ? CheckState.pass : (storageUsable ? CheckState.warn : CheckState.fail),
        detail: '${formatBytes(facts.availableBytes)} 可用（首次安装约需 350 MB，建议 ≥ 500 MB）',
        hint: storageOk
            ? ''
            : (storageUsable
                  ? '空间偏紧：建议清理到 500 MB 以上，否则安装或解压可能失败。'
                  : '空间不足 350 MB：请在系统设置里清理存储后重新检查。'),
      ),
      CheckItem(
        id: CheckId.memory,
        title: '内存',
        state: memoryOk ? CheckState.pass : CheckState.warn,
        detail: '${formatBytes(facts.totalMemBytes)} 总量',
        hint: memoryOk ? '' : '内存偏低，复杂会话可能变慢，不影响继续。',
      ),
    ]);
  }

  static String _androidName(int sdk) => switch (sdk) {
    >= 36 => '16',
    >= 35 => '15',
    >= 34 => '14',
    >= 33 => '13',
    >= 32 => '12L',
    >= 31 => '12',
    >= 30 => '11',
    >= 29 => '10',
    >= 28 => '9',
    _ => '$sdk',
  };
}

/// 字节数按 GB/MB 展示，保留一位小数，便于用户核对。
String formatBytes(int bytes) {
  const int mb = 1024 * 1024;
  const int gb = 1024 * mb;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(1)} GB';
  return '${(bytes / mb).round()} MB';
}
