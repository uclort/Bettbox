import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:bett_box/clash/clash.dart';
import 'package:bett_box/enum/enum.dart';
import 'package:bett_box/helper/helper.dart';

import 'package:bett_box/plugins/app.dart';
import 'package:bett_box/plugins/service.dart' as vpn_service;
import 'package:bett_box/providers/providers.dart';
import 'package:bett_box/state.dart';
import 'package:bett_box/widgets/app_update_dialog.dart';
import 'package:bett_box/widgets/dialog.dart';
import 'package:bett_box/widgets/input.dart';
import 'package:collection/collection.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' hide windows;
import 'package:restart_app/restart_app.dart';
import 'package:synchronized/synchronized.dart';
import 'package:tray_manager/tray_manager.dart';

import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:yaml/yaml.dart';

import 'common/archive.dart'
    show
        BackupPasswordException,
        createRestoreStaging,
        decodeBackupArchive,
        restoreBackupFiles;
import 'common/common.dart';
import 'common/dav_client.dart';
import 'common/profile_recovery.dart';
import 'models/models.dart';
import 'views/config/network.dart' show showVpnRestartTip;
import 'views/profiles/add_rule_dialog.dart';
import 'views/profiles/override_profile.dart' show OverrideProfileView;
import 'views/proxies/common.dart' show cancelDelayTests;

part 'controller/runtime.dart';
part 'controller/profiles.dart';
part 'controller/bundles.dart';
part 'controller/proxies.dart';
part 'controller/app_update.dart';
part 'controller/startup.dart';
part 'controller/navigation.dart';
part 'controller/settings.dart';
part 'controller/rules.dart';
part 'controller/backup.dart';
part 'controller/recovery.dart';

@visibleForTesting
Future<bool> runDesktopTunStartup({
  required Future<Result<bool>> Function() requestAdmin,
  required Future<void> Function() restartCore,
  required Future<void> Function() setupCoreWithoutTun,
  required Future<void> Function() applyTunConfig,
  required Future<void> Function() startListener,
  required Future<bool> Function() verifyCoreReady,
  required Future<void> Function() stopListener,
}) async {
  final result = await requestAdmin();
  if (result.isError) {
    return false;
  }

  if (result.needRestart) {
    await restartCore();
  }

  // 监听启动前只加载一次无 TUN 基线；需要提权重启时放在重启后加载，
  // 无需重启时也保证当前配置完整，避免重复解析配置拖慢 Windows 首次开启。
  await setupCoreWithoutTun();
  try {
    await startListener();
    await applyTunConfig();
    if (!await verifyCoreReady()) {
      throw StateError('桌面核心在启用 TUN 后未保持运行');
    }
  } catch (error, stackTrace) {
    try {
      await stopListener();
    } catch (_) {}
    Error.throwWithStackTrace(error, stackTrace);
  }

  return true;
}

@visibleForTesting
Future<void> rebuildMacOSTun({
  required Future<void> Function() disableTun,
  required Future<void> Function() stopListener,
  required Future<void> Function() repairNetwork,
  required Future<void> Function() startListener,
  required Future<void> Function() restoreTun,
  bool Function()? shouldRestore,
}) async {
  var tunRestoreRequired = false;
  var listenerRestartRequired = false;
  bool canRestore() => shouldRestore?.call() ?? true;

  try {
    // updateConfig 失败时核心可能已经部分应用配置，因此从开始拆除起就保证回滚。
    tunRestoreRequired = true;
    await disableTun();
    // stopListener may time out after the core has already stopped it. Once the
    // stop was attempted, require a confirmed start before restoring TUN.
    listenerRestartRequired = true;
    await stopListener();
    await repairNetwork();
  } finally {
    // 一旦开始拆除 TUN，除非用户主动停止或退出，否则必须恢复完整链路。
    if (canRestore()) {
      if (listenerRestartRequired) {
        // Do not restore TUN unless the listener is confirmed active. A failed
        // listener start with TUN enabled would black-hole all captured traffic.
        await startListener();
      }
      if (tunRestoreRequired && canRestore()) {
        await restoreTun();
      }
    }
  }
}

@visibleForTesting
bool shouldUseManagedMacOSDns({
  required bool isRunning,
  required bool tunEnabled,
}) {
  return isRunning && tunEnabled;
}

@visibleForTesting
bool shouldRunDesktopCore({
  required bool systemProxy,
  required bool tunEnabled,
}) {
  return systemProxy || tunEnabled;
}


const _autoBackupFingerprintKey = 'auto_backup_fingerprint';
const List<Duration> _kGroupRetryDelays = [
  Duration.zero,
  Duration(milliseconds: 50),
  Duration(milliseconds: 150),
  Duration(milliseconds: 400),
];
const _managedScriptBackupKey = 'managedScript';
const _backupDesktopKey = 'backupDesktop';
const _configBackupName = 'config.json';
const _profilesBackupName = 'profiles.json';
const _profileBackupKeys = {
  'profiles',
  'currentProfileId',
  'scriptProps',
  'managedProps',
  'nodes',
  _managedScriptBackupKey,
};

class AppController {
  int? lastProfileModified;

  final BuildContext context;
  final WidgetRef _ref;
  WidgetRef get ref => _ref;

  Timer? _wakelockSyncTimer;
  final List<Log> _pendingLogs = [];
  Completer<void>? _exitLock;
  final Lock _coreLifecycleLock = Lock(reentrant: true);
  int _backgroundLoadVersion = 0;

  int _updateGroupsRetryCount = 0;
  bool _isUpdatingGroups = false;
  Timer? _updateGroupsRetryTimer;
  int _coreGeneration = 0;
  int _setupGeneration = 0;
  String? _loadedProfileId;
  String? _prunedOverlay;
  final Set<String> _updatingProfileIds = {};
  int _macOSNetworkRecoveryGeneration = 0;
  Future<void>? _updatingAllProviders;
  Future<void>? _updatingCurrentProfile;
  bool _trayMenuIncludesHiddenItems = false;
  final Lock _bundleLock = Lock();
  final Set<String> _pendingBundleIds = {};
  final Set<String> _refreshingBundleIds = {};
  int _localNetworkId = 0;
  Timer? _idleGcTimer;
  Timer? _expandedUpdateTimer;
  bool _isAutoBackupPending = false;
  bool _isAutoBackupRunning = false;
  bool _isAutoBackupSuppressed = false;
  bool _autoStartPending = false;
  String? _rolledBackFrom;
  DateTime _lastModeChangeTime = DateTime.fromMillisecondsSinceEpoch(0);
  Mode? _appliedMode;
  bool _downloadWatched = false;
  bool _resumeAfterInstall = false;
  Future<void>? _initCoreFuture;

  AppController(this.context, WidgetRef ref) : _ref = ref;

  bool get _closeConnectionsOnSwitch => system.isAndroid
      ? _ref.read(vpnSettingProvider).quickResponse
      : _ref.read(appSettingProvider).closeConnections;

  void scheduleIdleGc({Duration delay = const Duration(seconds: 2)}) {
    _idleGcTimer?.cancel();
    _idleGcTimer = Timer(delay, () {
      _idleGcTimer = null;
      unawaited(
        clashCore.requestGc(forceFreeOSMemory: true, purge: system.isAndroid),
      );
    });
  }

  void setupClashConfigDebounce() {
    debouncer.call(FunctionTag.setupClashConfig, () async {
      await safeRun(() async {
        await setupClashConfig();
      }, needLoading: true);
    });
  }

  void updateClashConfigDebounce() {
    debouncer.call(FunctionTag.updateClashConfig, () async {
      await updateClashConfig();
    });
  }

  void updateGroupsDebounce() {
    debouncer.call(FunctionTag.updateGroups, updateGroups);
  }

  void addCheckIpNumDebounce() {
    debouncer.call(FunctionTag.addCheckIpNum, () {
      _ref.read(checkIpNumProvider.notifier).add();
    });
  }

  void addCheckIp() {
    _ref.read(checkIpNumProvider.notifier).add();
  }

  void applyProfileDebounce({bool silence = false}) {
    debouncer.call(FunctionTag.applyProfile, (bool silence) {
      applyProfile(silence: silence);
    }, args: [silence]);
  }

  void savePreferencesDebounce() {
    debouncer.call(FunctionTag.savePreferences, () async {
      await routeIdleObserver.whenIdle();
      await savePreferences();
    });
  }

  void changeProxyDebounce(String groupName, String proxyName) {
    debouncer.call(FunctionTag.changeProxy, (
      String groupName,
      String proxyName,
    ) async {
      await changeProxy(groupName: groupName, proxyName: proxyName);
      await updateGroups();
      addCheckIp();
    }, args: [groupName, proxyName]);
  }

  void _invalidateCoreReads() {
    _coreGeneration++;
    _backgroundLoadVersion++;
    _updateGroupsRetryTimer?.cancel();
    _updateGroupsRetryTimer = null;
    _updateGroupsRetryCount = 0;
  }

  void _cancelDelayTests() {
    cancelDelayTests();
    _ref.read(delayDataSourceProvider.notifier).dropTesting();
  }

  Future<void> flushDns() async {
    await clashCore.flushFakeIP();
    await clashCore.flushDnsCache();
  }

  Future<void> restartCore() {
    if (system.isMacOS) {
      _macOSNetworkRecoveryGeneration++;
    }
    return _coreLifecycleLock.synchronized(_restartCoreWithStatus);
  }

  Future<void> _restartCoreWithStatus() async {
    _ref.read(isRestartingCoreProvider.notifier).value = true;
    try {
      await _restartCore();
    } catch (err) {
      _reportCoreRestartFailure(err);
      rethrow;
    } finally {
      _ref.read(isRestartingCoreProvider.notifier).value = false;
    }
  }

  Future<void> _restartCore({
    bool setupConfig = true,
    bool refreshData = true,
  }) async {
    commonPrint.log('Restarting core');
    _invalidateCoreReads();
    _cancelDelayTests();

    // globalState is updated by the core lifecycle itself. The runtime
    // provider is presentation state and can lag while the window is hidden.
    final wasRunning = system.isDesktop
        ? globalState.isStart
        : _ref.read(runTimeProvider.notifier).isStart;
    final keepVpnService = system.isAndroid;
    try {
      if (wasRunning) {
        await globalState.handleStop(!keepVpnService);
        _ref.read(runTimeProvider.notifier).value = null;
      }
      if (system.isAndroid) {
        await clashCore.closeConnections();
        await clashCore.flushFakeIP();
        await clashCore.flushDnsCache();
        await clashCore.requestGc(forceFreeOSMemory: true);
        if (wasRunning) {
          await Future.delayed(const Duration(milliseconds: 500));
        }
      }
      if (system.isDesktop) {
        lastProfileModified = null;
        await clashService!.reStart();
      }
      await _initCore();

      final configured = setupConfig ? await _setupCoreConfig() : false;
      if (refreshData && configured) {
        await updateGroups();
        await updateProviders();
        scheduleIdleGc();
      }

      if (wasRunning) {
        await globalState.handleStart([
          updateRunTime,
          updateTraffic,
        ], !keepVpnService);
        _scheduleCheckIpRefresh();
        _backgroundLoad();
      }
    } finally {
      if (system.isDesktop) {
        _syncDesktopRuntimePresentation();
      }
      await _syncMacOSSystemDns();
    }
  }

  Future<void> updateStatus(bool isStart) {
    _autoStartPending = false;
    if (system.isMacOS) {
      _macOSNetworkRecoveryGeneration++;
    }
    return _coreLifecycleLock.synchronized(() async {
      try {
        await _updateStatus(isStart);
      } finally {
        if (system.isDesktop) {
          _syncDesktopRuntimePresentation();
        }
        await _syncMacOSSystemDns();
      }
    });
  }

  void _syncDesktopRuntimePresentation() {
    if (!system.isDesktop) return;

    final runTime = _ref.read(runTimeProvider);
    if (globalState.isStart) {
      if (runTime == null) {
        _ref.read(runTimeProvider.notifier).value = 0;
      }
    } else if (runTime != null) {
      _ref.read(runTimeProvider.notifier).value = null;
    }
  }

  Future<void> syncMacOSSystemDns({String? serviceName}) {
    if (!system.isMacOS) return Future.value();
    return _coreLifecycleLock.synchronized(
      () => _syncMacOSSystemDns(serviceName: serviceName),
    );
  }

  Future<void> _syncMacOSSystemDns({String? serviceName}) async {
    if (!system.isMacOS || macOS == null) return;

    final shouldSet = shouldUseManagedMacOSDns(
      isRunning: globalState.isStart,
      tunEnabled: _ref.read(realTunEnableProvider),
    );
    try {
      await macOS!.updateDns(!shouldSet, serviceName: serviceName);
    } catch (e) {
      commonPrint.log('Failed to synchronize macOS system DNS: $e');
    }
  }

  Future<bool> handleMacOSNetworkChange(
    MacOSNetworkState networkState, {
    bool Function()? isCancelled,
  }) {
    if (!system.isMacOS) return Future.value(false);

    final recoveryGeneration = _macOSNetworkRecoveryGeneration;

    bool lifecycleCancelled() {
      return recoveryGeneration != _macOSNetworkRecoveryGeneration;
    }

    bool recoveryCancelled() {
      return lifecycleCancelled() || isCancelled?.call() == true;
    }

    return _coreLifecycleLock.synchronized(() async {
      if (recoveryCancelled()) return false;

      if (!globalState.isStart) {
        await _syncMacOSSystemDns(serviceName: networkState.serviceName);
        return !recoveryCancelled();
      }

      final desiredTunEnabled = _ref.read(patchClashConfigProvider).tun.enable;
      final realTunEnabled = _ref.read(realTunEnableProvider);
      final shouldRebuildTun = desiredTunEnabled || realTunEnabled;

      Future<void> repairNetwork() async {
        if (recoveryCancelled()) return;

        commonPrint.log('macOS TUN 恢复步骤 3/5：清理连接与 DNS 缓存');
        if (!await clashCore.closeConnections()) {
          throw StateError('Core failed to close connections');
        }
        if (recoveryCancelled()) return;
        if (!await clashCore.resetConnections()) {
          throw StateError('Core failed to reset DNS connections');
        }
        if (recoveryCancelled()) return;

        // TUN 临时关闭期间先恢复物理网卡 DNS，避免恢复失败后系统无网络。
        await macOS?.updateDns(true, serviceName: networkState.serviceName);
        if (recoveryCancelled()) return;

        if (!await clashCore.flushDnsCache()) {
          throw StateError('Core failed to flush DNS cache');
        }
        if (recoveryCancelled()) return;
        if (!await clashCore.flushFakeIP()) {
          throw StateError('Core failed to flush Fake-IP cache');
        }
      }

      if (!shouldRebuildTun) {
        commonPrint.log('macOS TUN 未启用，仅修复连接与 DNS');
        await repairNetwork();
        await _syncMacOSSystemDns(serviceName: networkState.serviceName);
        return !recoveryCancelled();
      }

      commonPrint.log('开始完整重建 macOS TUN');
      await rebuildMacOSTun(
        disableTun: () async {
          commonPrint.log('macOS TUN 恢复步骤 1/5：临时关闭 TUN');
          await _applyCoreTunConfig(false, persist: false);
        },
        stopListener: () async {
          commonPrint.log('macOS TUN 恢复步骤 2/5：停止核心监听');
          await clashCore.stopListener();
        },
        repairNetwork: repairNetwork,
        startListener: () async {
          commonPrint.log('macOS TUN 恢复步骤 4/5：重新启动核心监听');
          await clashCore.startListener();
        },
        restoreTun: () async {
          commonPrint.log('macOS TUN 恢复步骤 5/5：恢复 TUN 与系统 DNS');
          // 核心及特权服务仍在运行，直接恢复当前配置即可。这里不能走
          // _updateClashConfig，否则临时的 realTun=false 会被当成首次启用，
          // 触发授权检查和不必要的完整核心重启。
          final targetTunEnabled = _ref
              .read(patchClashConfigProvider)
              .tun
              .enable;
          await _applyCoreTunConfig(targetTunEnabled);
          await _syncMacOSSystemDns(serviceName: networkState.serviceName);
        },
        shouldRestore: () => !recoveryCancelled(),
      );
      _syncDesktopRuntimePresentation();
      await _syncMacOSSystemDns(serviceName: networkState.serviceName);
      commonPrint.log('macOS TUN 完整重建结束');
      return !recoveryCancelled();
    });
  }

  Future<void> _updateStatus(bool isStart) async {
    if (isStart) {
      await _fastStart();
      if (globalState.isStart) {
        final mode = _ref.read(patchClashConfigProvider).mode;
        commonPrint.log('Proxy started in ${mode.name} mode');
      }
      if (globalState.isStart && !_ref.read(runTimeProvider.notifier).isStart) {
        _ref.read(runTimeProvider.notifier).value = 0;
      }
      unawaited(_autoDownloadAppUpdate());
    } else {
      await globalState.handleStop();
      _ref.read(realTunEnableProvider.notifier).value = false;
      commonPrint.log('Proxy stopped');
      clashCore.resetTraffic();
      _ref.read(trafficsProvider.notifier).clear();
      _ref.read(totalTrafficProvider.notifier).value = Traffic();
      _ref.read(runTimeProvider.notifier).value = null;
      addCheckIpNumDebounce();
    }
  }

  Future<bool> isDesktopCoreHealthy() async {
    if (!system.isDesktop) return true;
    try {
      return await clashService!.checkCoreHealth();
    } catch (e) {
      commonPrint.log('桌面核心健康检查失败：$e');
      return false;
    }
  }

  Future<void> _fastStart() async {
    final currentProfile = _ref.read(currentProfileProvider);
    if (currentProfile == null) {
      commonPrint.warn('Start skipped, no profile selected');
      return;
    }

    final patchConfig = _ref.read(patchClashConfigProvider);
    final isDesktop = system.isDesktop;
    if (isDesktop && !await clashService!.checkCoreHealth()) {
      commonPrint.log('桌面核心不可用，启动网络前先重启核心');
      await _restartCore(setupConfig: false, refreshData: false);
    }

    if (isDesktop && patchConfig.tun.enable) {
      var baselineConfigured = false;
      try {
        final started = await runDesktopTunStartup(
          requestAdmin: () => _requestAdmin(true),
          restartCore: () =>
              _restartCore(setupConfig: false, refreshData: false),
          setupCoreWithoutTun: () async {
            final configured = await _setupCoreConfig(enableTun: false);
            if (!configured) {
              throw StateError('桌面核心无法加载无 TUN 配置');
            }
            baselineConfigured = true;
          },
          applyTunConfig: () async {
            await _applyCoreTunConfig(true);
          },
          startListener: clashCore.startListener,
          verifyCoreReady: () => clashService!.checkCoreHealth(),
          stopListener: clashCore.stopListener,
        );
        if (!started) {
          commonPrint.log('桌面 TUN 授权失败，终止快速启动');
          await _recoverDesktopTunStartup(
            baselineConfigured: baselineConfigured,
          );
          return;
        }
        await globalState.handleStartWithActiveListener([
          updateRunTime,
          updateTraffic,
        ]);
        _backgroundLoad();
      } catch (e) {
        commonPrint.log('桌面 TUN 快速启动失败：$e');
        await _recoverDesktopTunStartup(baselineConfigured: baselineConfigured);
        globalState.showNotifier(e.formatError);
        return;
      }
      _scheduleCheckIpRefresh();
      return;
    }

    final needReapply = await _needsSetupConfig();
    if (needReapply) {
      final setupResult = await _quickSetupConfig();
      if (setupResult != true) return;
    }

    await globalState.handleStart([updateRunTime, updateTraffic]);

    _scheduleCheckIpRefresh();

    _backgroundLoad();
  }

  Future<void> _recoverDesktopTunStartup({
    required bool baselineConfigured,
  }) async {
    _ref
        .read(patchClashConfigProvider.notifier)
        .updateState((state) => state.copyWith.tun(enable: false));
    _ref.read(realTunEnableProvider.notifier).value = false;
    final prefs = await preferences.sharedPreferencesCompleter.future;
    await prefs?.setBool('is_tun_running', false);

    var canStartWithoutTun = false;
    try {
      canStartWithoutTun = await _setupCoreConfig(enableTun: false);
    } catch (e) {
      commonPrint.log(
        '恢复桌面无 TUN 配置失败'
        '${baselineConfigured ? '' : '（基线尚未完成）'}：$e',
      );
    }

    final systemProxyEnabled = _ref.read(networkSettingProvider).systemProxy;
    if (systemProxyEnabled && !canStartWithoutTun) {
      _ref
          .read(networkSettingProvider.notifier)
          .updateState((state) => state.copyWith(systemProxy: false));
      try {
        await proxy?.stopProxy();
      } catch (e) {
        commonPrint.log('恢复桌面启动状态时关闭系统代理失败：$e');
      }
    }

    final keepRunning = systemProxyEnabled && canStartWithoutTun;
    if (keepRunning && !globalState.isStart) {
      await globalState.handleStart([updateRunTime, updateTraffic]);
      _scheduleCheckIpRefresh();
      _backgroundLoad();
    } else if (!keepRunning && globalState.isStart) {
      try {
        await globalState.handleStop();
      } catch (e) {
        commonPrint.log('恢复桌面启动状态时停止监听失败：$e');
      }
    }
    _syncDesktopRuntimePresentation();
    try {
      await savePreferences();
    } catch (e) {
      commonPrint.log('保存桌面启动回滚状态失败：$e');
    }
    try {
      await updateTray(false, false, true);
    } catch (e) {
      commonPrint.log('刷新桌面启动回滚托盘状态失败：$e');
    }
  }

  Future<void> _handleUnexpectedCoreExit(
    String details, {
    bool force = false,
  }) async {
    if (!system.isDesktop || globalState.isExiting) return;

    await _coreLifecycleLock.synchronized(() async {
      if (globalState.isExiting) return;
      if (!force && await clashService!.checkCoreHealth()) {
        commonPrint.log('忽略已经恢复的 BettboxCore 退出事件：$details');
        return;
      }

      final tunEnabled =
          _ref.read(patchClashConfigProvider).tun.enable ||
          _ref.read(realTunEnableProvider);
      final systemProxyEnabled = _ref.read(networkSettingProvider).systemProxy;
      if (!force &&
          !tunEnabled &&
          !systemProxyEnabled &&
          !globalState.isStart) {
        return;
      }

      commonPrint.log('检测到 BettboxCore 非预期退出，开始回滚桌面网络状态：$details');
      _invalidateCoreReads();
      _ref
          .read(patchClashConfigProvider.notifier)
          .updateState((state) => state.copyWith.tun(enable: false));
      _ref.read(realTunEnableProvider.notifier).value = false;
      _ref
          .read(networkSettingProvider.notifier)
          .updateState((state) => state.copyWith(systemProxy: false));

      globalState.startTime = null;
      globalState.stopUpdateTasks();
      _ref.read(runTimeProvider.notifier).value = null;
      _ref.read(trafficsProvider.notifier).clear();
      _ref.read(totalTrafficProvider.notifier).value = Traffic();

      final prefs = await preferences.sharedPreferencesCompleter.future;
      await prefs?.setBool('is_vpn_running', false);
      await prefs?.setBool('is_tun_running', false);

      try {
        await proxy?.stopProxy();
      } catch (e) {
        commonPrint.log('Core 异常退出后关闭系统代理失败：$e');
      }

      try {
        await savePreferences();
      } catch (e) {
        commonPrint.log('保存 Core 异常退出回滚状态失败：$e');
      }
      try {
        await updateTray(false, false, true);
      } catch (e) {
        commonPrint.log('刷新 Core 异常退出托盘状态失败：$e');
      }
      addCheckIpNumDebounce();
      globalState.showNotifier('BettboxCore 异常退出，系统代理和虚拟网卡已自动关闭');
    });
  }

  void _scheduleCheckIpRefresh() {
    Future.delayed(const Duration(seconds: 1), () {
      addCheckIpNumDebounce();
    });
  }

  void _backgroundLoad() {
    final version = ++_backgroundLoadVersion;
    final generation = _coreGeneration;

    Future.microtask(() async {
      try {
        await updateProviders();
        if (version != _backgroundLoadVersion) return;
        if (generation != _coreGeneration) return;

        List<Group> groups = [];
        for (var attempt = 0; attempt < 3; attempt++) {
          if (version != _backgroundLoadVersion) return;
          if (generation != _coreGeneration) return;
          if (attempt > 0) {
            await Future.delayed(Duration(milliseconds: 200 * attempt));
          }
          groups = await clashCore.getProxiesGroups();
          if (groups.isNotEmpty) break;
        }
        if (version != _backgroundLoadVersion) return;
        if (generation != _coreGeneration) return;

        if (groups.isNotEmpty) {
          _ref.read(groupsProvider.notifier).value = groups;
        }

        scheduleIdleGc();
      } catch (e) {
        commonPrint.warn('Background load failed: $e');
      }
    });
  }

  Future<bool> _checkIfNeedReapply() async {
    final currentLastModified = await _ref
        .read(currentProfileProvider)
        ?.profileLastModified;
    if (currentLastModified != null &&
        lastProfileModified != null &&
        currentLastModified <= lastProfileModified!) {
      return false;
    }
    return true;
  }

  Future<bool> _needsSetupConfig() async {
    if (_setupGeneration != _coreGeneration) {
      return true;
    }
    return _checkIfNeedReapply();
  }

  Future<bool> _setupCoreConfig({bool? enableTun}) async {
    final currentProfile = _ref.read(currentProfileProvider);
    if (currentProfile == null) {
      return false;
    }
    await _initCore();
    final isFileExists = await currentProfile.check();
    if (!isFileExists) {
      await currentProfile.checkAndUpdate();
    }
    final patchConfig = _ref.read(patchClashConfigProvider);
    final targetTun = enableTun ?? patchConfig.tun.enable;

    final realTunEnable = await _prepareTun(targetTun);
    if (realTunEnable == null) return false;

    final realPatchConfig = patchConfig.copyWith.tun(enable: realTunEnable);
    final params = await globalState.buildSetupParams(
      patchConfig: realPatchConfig,
    );
    await globalState.stageColdStartScript(params.scriptedConfig);
    _cancelDelayTests();
    var result = await clashCore.setupConfig(params);
    var message = result.message;
    if (message.isNotEmpty && params.scriptedConfig.isNotEmpty) {
      commonPrint.warn('Script config rejected: $message', module: 'Script');
      globalState.showNotifier(
        '${appLocalizations.profileParseErrorDesc}: $message',
      );
      final managed = currentProfile.runsManagedScript;
      final fallbackScripted =
          managed &&
              ManagedScript.syncedVersion(globalState.config.managedProps) !=
                  null
          ? await globalState.writeBundledManagedConfig(currentProfile)
          : '';
      if (!managed || fallbackScripted.isNotEmpty) {
        await globalState.stageColdStartScript(fallbackScripted);
        result = await clashCore.setupConfig(
          params.copyWith(scriptedConfig: fallbackScripted),
        );
        message = result.message;
      }
    }
    if (message.isNotEmpty) {
      commonPrint.error('Setup config failed: $message', module: 'Core');
      throw message;
    }
    _ref.read(realTunEnableProvider.notifier).value = realTunEnable;
    _appliedMode = realPatchConfig.mode;
    _applyGlobalSelection(result.global);
    _loadedProfileId = currentProfile.id;
    if (system.isDesktop) {
      final prefs = await preferences.sharedPreferencesCompleter.future;
      await prefs?.setBool('is_tun_running', realTunEnable);
    }
    lastProfileModified = await _ref.read(
      currentProfileProvider.select((state) => state?.profileLastModified),
    );
    _setupGeneration = _coreGeneration;
    await globalState.commitColdStartScript(currentProfile.id);
    _pruneOverlay();
    return true;
  }

  void _pruneOverlay() {
    final ids = [
      for (final node in _ref.read(nodesProvider))
        if (node.isOverlay) node.id,
    ];
    final key = ids.join(',');
    if (key == _prunedOverlay) return;
    unawaited(
      clashCore
          .pruneOverlay(ids)
          .then<void>((_) => _prunedOverlay = key, onError: (_) {}),
    );
  }

  void _applyGlobalSelection(String global) {
    final profile = _ref.read(currentProfileProvider);
    if (global.isEmpty ||
        profile == null ||
        profile.selectedMap['GLOBAL'] != null) {
      return;
    }
    setProfile(
      profile.copyWith(selectedMap: {...profile.selectedMap, 'GLOBAL': global}),
    );
  }

  Future<bool?> _quickSetupConfig({bool? enableTun}) async {
    return await safeRun(() async {
      return await _setupCoreConfig(enableTun: enableTun);
    }, needLoading: false);
  }

  Future<bool> updateClashConfig() {
    return _coreLifecycleLock.synchronized(() async {
      return await safeRun(_updateClashConfig, needLoading: true) ?? false;
    });
  }

  Future<bool> _blockConflictingMacOSTun(bool targetTun) async {
    if (!system.isMacOS || !targetTun || _ref.read(realTunEnableProvider)) {
      return false;
    }
    final interface = await macOS?.getTunRouteConflictInterface();
    if (interface == null) return false;

    _ref
        .read(patchClashConfigProvider.notifier)
        .updateState((state) => state.copyWith.tun(enable: false));
    globalState.showNotifier(appLocalizations.tunRouteConflict(interface));
    return true;
  }

  Future<bool?> _prepareTun(bool targetTun) async {
    if (await _blockConflictingMacOSTun(targetTun)) return false;
    final res = await _requestAdmin(targetTun);
    if (res.needRestart) {
      await _restartCore(setupConfig: false, refreshData: false);
    } else if (res.isError) {
      return null;
    }
    return res.data ?? _ref.read(realTunEnableProvider);
  }

  Future<bool> _updateClashConfig() async {
    try {
      await _initCore();
      final updateParams = _ref.read(updateParamsProvider);
      final tunResult = await _requestAdmin(updateParams.tun.enable);
      if (tunResult.isError) return false;

      final bool realTunEnable =
          tunResult.data ?? _ref.read(realTunEnableProvider);
      if (tunResult.needRestart) {
        await _restartCore();
        return true;
      }

      await _applyCoreTunConfig(realTunEnable);
      return true;
    } finally {
      await _syncMacOSSystemDns();
    }
  }

  Future<void> _applyCoreTunConfig(bool enable, {bool persist = true}) async {
    final updateParams = _ref.read(updateParamsProvider);
    final message = await clashCore.updateConfig(
      updateParams.copyWith.tun(enable: enable),
    );
    if (message.isNotEmpty) throw message;
    final previousMode = _appliedMode;
    _appliedMode = updateParams.mode;
    if (previousMode != null &&
        previousMode != updateParams.mode &&
        globalState.isStart &&
        _closeConnectionsOnSwitch) {
      await clashCore.closeConnections();
    }

    _ref.read(realTunEnableProvider.notifier).value = enable;

    if (persist && system.isDesktop) {
      final prefs = await preferences.sharedPreferencesCompleter.future;
      await prefs?.setBool('is_tun_running', enable);
    }
    scheduleIdleGc();
  }

  Future<Result<bool>> _requestAdmin(bool enableTun) async {
    final realTunEnable = _ref.read(realTunEnableProvider);
    final hasAdmin = await system.checkIsAdmin();
    if (enableTun && (!realTunEnable || !hasAdmin)) {
      final code = await system.authorizeCore();
      switch (code) {
        case AuthorizeCode.success:
          return Result.success(enableTun, needRestart: true);
        case AuthorizeCode.none:
          break;
        case AuthorizeCode.error:
          commonPrint.warn('TUN disabled, authorization failed');
          globalState.showNotifier(
            appLocalizations.tunEnableRequireAdmin,
            actionLabel: appPath.isPortable ? appLocalizations.restart : null,
            onAction: appPath.isPortable ? system.restartAsAdmin : null,
          );
          return Result<bool>.error(appLocalizations.tunEnableRequireAdmin);
      }
    }
    return Result.success(enableTun);
  }

  Future<void> setupClashConfig() {
    return _coreLifecycleLock.synchronized(() async {
      _invalidateCoreReads();
      await safeRun(() async {
        final configured = await _setupCoreConfig();
        if (configured) {
          scheduleIdleGc();
        }
      }, needLoading: false);
    });
  }

  Future<void> _applyProfile() async {
    _invalidateCoreReads();
    final configured = await _setupCoreConfig();
    if (!configured) return;
    _ref.read(delayDataSourceProvider.notifier).clear();
    _setProviders(await _loadProviders());
    await updateGroups();
    scheduleIdleGc();
  }

  Future<void> applyProfile({bool silence = false}) {
    return _coreLifecycleLock.synchronized(() async {
      if (silence) {
        try {
          await _applyProfile();
        } catch (err) {
          commonPrint.error('Apply profile failed: ${err.formatErrorLog}');
          globalState.showNotifier(err.toString());
          rethrow;
        }
      } else {
        await safeRun(() async {
          await _applyProfile();
        }, needLoading: true);
      }
    });
  }

  Future<void> handleChangeProfile({
    bool hardRestart = false,
    String? previousProfileId,
  }) {
    return _coreLifecycleLock.synchronized(() async {
      final rolledBackFrom = _rolledBackFrom;
      _rolledBackFrom = null;
      if (hardRestart) {
        _ref.read(isRestartingCoreProvider.notifier).value = true;
        try {
          await _restartCore();
          _ref.read(delayDataSourceProvider.notifier).clear();
        } catch (err) {
          _reportCoreRestartFailure(err);
          rethrow;
        } finally {
          _ref.read(isRestartingCoreProvider.notifier).value = false;
        }
      } else {
        try {
          await _applyProfile();
        } catch (err) {
          commonPrint.error('Switch profile failed: ${err.formatErrorLog}');
          globalState.showNotifier(err.toString());
          if (previousProfileId != null &&
              previousProfileId != rolledBackFrom &&
              _ref.read(profilesProvider).getProfile(previousProfileId) !=
                  null) {
            _rolledBackFrom = _ref.read(currentProfileIdProvider);
            Zone.root.run(() {
              _ref.read(currentProfileIdProvider.notifier).value =
                  previousProfileId;
            });
          }
        }
        await clashCore.closeConnections();
        await clashCore.flushFakeIP();
        await clashCore.flushDnsCache();
      }
      _ref.read(logsProvider.notifier).clearCoreLogs();
      _ref.read(requestsProvider.notifier).value = FixedList(maxLength);
      globalState.computeHeightMapCache = {};
      addCheckIpNumDebounce();
    });
  }

  void _reportCoreRestartFailure(Object error) {
    final message = error.formatError;
    commonPrint.error('Restart core failed: ${error.formatErrorLog}');
    globalState.showNotifier('${appLocalizations.restartCoreTitle}: $message');
  }

  Future<void> savePreferences() async {
    debouncer.cancel(FunctionTag.savePreferences);
    await preferences.saveConfig(globalState.config);
    await globalState.syncColdStart();
  }

  Future<void> _initCore() {
    return _initCoreFuture ??= () async {
      try {
        if (!await _waitForCoreConnection()) {
          commonPrint.debug('Core not connected, init skipped');
          return;
        }
        final isInit = await clashCore.isInit;
        if (!isInit) {
          await clashCore.init();
          await clashCore.setState(globalState.getCoreState());
        }
      } finally {
        _initCoreFuture = null;
      }
    }();
  }

  Future<bool> _waitForCoreConnection() async {
    final completer = clashService?.socketCompleter;
    if (completer == null || completer.isCompleted) return true;
    try {
      await completer.future.timeout(const Duration(seconds: 15));
      return true;
    } on TimeoutException {
      return false;
    }
  }

  Future<T?> safeRun<T>(
    FutureOr<T> Function() futureFunction, {
    String? title,
    bool needLoading = false,
    bool silence = true,
  }) async {
    try {
      if (needLoading) {
        _ref.read(loadingProvider.notifier).value = true;
      }
      final res = await futureFunction();
      return res;
    } on Object catch (e) {
      commonPrint.error(e.formatErrorLog);
      final errorMessage = e.formatError;
      if (needLoading) {
        _ref.read(loadingProvider.notifier).value = false;
      }
      if (silence) {
        globalState.showNotifier(errorMessage);
      } else {
        try {
          await globalState.showMessage(
            title: title ?? appLocalizations.tip,
            message: TextSpan(text: errorMessage),
            cancelable: false,
          );
        } catch (_) {
          globalState.showNotifier(errorMessage);
        }
      }
      return null;
    } finally {
      if (needLoading) {
        _ref.read(loadingProvider.notifier).value = false;
      }
    }
  }
}
