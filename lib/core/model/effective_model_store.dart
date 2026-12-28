import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../engine/engine_bridge.dart';
import 'effective_model.dart';
import 'model_observation.dart';

/// 全局模型观测来源（由 `SessionRepository` 实现）。
///
/// core 只依赖这个端口，不知道会话仓库的实现细节。
abstract interface class ModelObservationSource {
  Future<ModelObservation?> lastModel();

  /// 真实回合观测变化；首页/对话/设置共用同一个订阅。
  Stream<ModelObservation?> get observations;
}

/// app 级生效模型状态：首页、对话、设置、模型页唯一的数据源。
///
/// 只订阅账号事实、engine 状态与持久化观测，并且只有一个 [refresh] 入口；
/// 页面不再各自读取账号/BYOK/最近会话做二次裁决。
class EffectiveModelStore extends ChangeNotifier {
  EffectiveModelStore({
    required this.observations,
    this.account,
    this.registry,
    this.engine,
    ModelObservation? seed,
  }) : _value = seedEffectiveModel(seed);

  final ModelObservationSource observations;
  final AccountFactsSource? account;
  final RegistryFactsSource? registry;
  final EngineBridge? engine;

  EffectiveModel _value;
  AccountFacts? _accountFacts;
  RegistryFacts? _registryFacts;
  StreamSubscription<EngineStatus>? _engineSub;
  StreamSubscription<ModelObservation?>? _observationSub;
  Future<void>? _inflight;
  bool _queued = false;
  bool _started = false;
  bool _disposed = false;

  EffectiveModel get value => _value;

  /// 开始订阅：engine 状态变化与真实回合观测都只触发同一个 [refresh]。
  void start() {
    if (_started) return;
    _started = true;
    _engineSub = engine?.statusStream.listen((EngineStatus status) {
      if (status.state == EngineState.ready) unawaited(refresh());
    });
    _observationSub = observations.observations.listen((_) => unawaited(refresh()));
    unawaited(refresh());
  }

  /// 唯一刷新入口：读取账号事实、registry 事实与持久化观测后重新裁决。
  Future<void> refresh() {
    if (_disposed) return Future<void>.value();
    final Future<void>? inflight = _inflight;
    if (inflight != null) {
      _queued = true;
      return inflight;
    }
    final Future<void> run = _refresh();
    _inflight = run;
    return run.whenComplete(() {
      _inflight = null;
      if (_queued && !_disposed) {
        _queued = false;
        unawaited(refresh());
      }
    });
  }

  Future<void> _refresh() async {
    final AccountFacts? nextAccount = await _readAccount();
    final RegistryFacts? nextRegistry = await _readRegistry();
    ModelObservation? observation;
    try {
      observation = await observations.lastModel();
    } on Object {
      observation = null;
    }
    if (_disposed) return;
    _accountFacts = nextAccount ?? _accountFacts;
    _registryFacts = nextRegistry ?? _registryFacts;
    final EffectiveModel next = resolveEffectiveModel(
      account: _accountFacts,
      registry: _registryFacts,
      observation: observation,
    );
    if (_sameAs(next, _value)) return;
    _value = next;
    notifyListeners();
  }

  Future<AccountFacts?> _readAccount() async {
    final AccountFactsSource? source = account;
    if (source == null) return _accountFacts;
    try {
      return await source.read();
    } on Object {
      return _accountFacts;
    }
  }

  Future<RegistryFacts?> _readRegistry() async {
    final RegistryFactsSource? source = registry;
    if (source == null) return _registryFacts;
    try {
      return await source.read();
    } on Object {
      return _registryFacts;
    }
  }

  static bool _sameAs(EffectiveModel a, EffectiveModel b) =>
      a.providerId == b.providerId &&
      a.modelId == b.modelId &&
      a.source == b.source &&
      a.freshness == b.freshness &&
      a.accountLabel == b.accountLabel &&
      a.accountDefaultModelId == b.accountDefaultModelId &&
      a.accountSignedIn == b.accountSignedIn &&
      a.byokConfigured == b.byokConfigured &&
      a.fallback == b.fallback &&
      a.note == b.note;

  @override
  void dispose() {
    _disposed = true;
    unawaited(_engineSub?.cancel());
    unawaited(_observationSub?.cancel());
    super.dispose();
  }
}
