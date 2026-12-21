part of '../controller.dart';

extension AppControllerSettings on AppController {
  void updateOrAddHotKeyAction(HotKeyAction hotKeyAction) {
    final hotKeyActions = _ref.read(hotKeyActionsProvider);
    final index = hotKeyActions.indexWhere(
      (item) => item.action == hotKeyAction.action,
    );

    final newList = List.of(hotKeyActions);
    if (index == -1) {
      newList.add(hotKeyAction);
    } else {
      newList[index] = hotKeyAction;
    }

    _ref.read(hotKeyActionsProvider.notifier).value = newList;
  }

  void updateBrightness() {
    _ref.read(systemBrightnessProvider.notifier).value =
        WidgetsBinding.instance.platformDispatcher.platformBrightness;
  }

  Future<void> updateTun([bool? enabled]) async {
    final current = _ref.read(patchClashConfigProvider).tun.enable;
    final target = enabled ?? !current;
    if (target == current) return;
    if (await _blockConflictingMacOSTun(target)) return;

    _ref
        .read(patchClashConfigProvider.notifier)
        .updateState((state) => state.copyWith.tun(enable: target));
    if (!system.isDesktop) return;

    final shouldRun = shouldRunDesktopCore(
      systemProxy: _ref.read(networkSettingProvider).systemProxy,
      tunEnabled: target,
    );
    // `isStart` can remain stale after the Core process or IPC has died.
    // Requiring a live Core here routes the request through _fastStart, which
    // owns the recovery/restart path instead of writing to a dead socket.
    final isRunning = globalState.isStart && await isDesktopCoreHealthy();
    try {
      if (shouldRun != isRunning) {
        await updateStatus(shouldRun);
      } else if (isRunning) {
        final updated = await updateClashConfig();
        if (!updated) {
          if (target) {
            await _recoverDesktopTunStartup(baselineConfigured: true);
          } else {
            _ref
                .read(patchClashConfigProvider.notifier)
                .updateState((state) => state.copyWith.tun(enable: current));
          }
        }
      }
    } finally {
      await updateTray(false, false, true);
    }
  }

  void updateAllowLan(bool value) {
    _ref
        .read(patchClashConfigProvider.notifier)
        .updateState((state) => state.copyWith(allowLan: value));
    if (value) unawaited(_ensureLanAccess());
  }

  Future<void> _ensureLanAccess() async {
    if (system.isAndroid) {
      if (await app.requestLocalNetworkPermission()) return;
      final confirmed = await globalState.showMessage(
        message: TextSpan(text: appLocalizations.localNetworkPermissionTip),
        confirmText: appLocalizations.openSettings,
      );
      if (confirmed == true) await app.openAppSettings();
      return;
    }
    final helperWindows = windows;
    if (helperWindows == null || !helperWindows.usesHelper) return;
    if (await helperWindows.hasCoreFirewallRule()) return;
    final confirmed = await globalState.showMessage(
      message: TextSpan(text: appLocalizations.lanFirewallTip),
      confirmText: appLocalizations.add,
    );
    if (confirmed == true) helperWindows.addCoreFirewallRule();
  }

  Future<void> updateSystemProxy([bool? enabled]) async {
    final current = _ref.read(networkSettingProvider).systemProxy;
    final target = enabled ?? !current;
    if (target == current) return;
    _ref
        .read(networkSettingProvider.notifier)
        .updateState((state) => state.copyWith(systemProxy: target));
    if (!system.isDesktop) return;

    final shouldRun = shouldRunDesktopCore(
      systemProxy: target,
      tunEnabled: _ref.read(patchClashConfigProvider).tun.enable,
    );
    final isRunning = globalState.isStart && await isDesktopCoreHealthy();
    try {
      if (shouldRun != isRunning) await updateStatus(shouldRun);
    } finally {
      await updateTray(false, false, true);
    }
  }

  Future<List<Package>> getPackages({bool forceRefresh = false}) async {
    final cached = _ref.read(packagesProvider);
    if (!forceRefresh && cached.isNotEmpty) return cached;

    final packages = await app.getPackages(forceRefresh: forceRefresh);
    _ref.read(packagesProvider.notifier).value = packages;
    return packages;
  }

  void updateStart() {
    updateStatus(!_ref.read(runTimeProvider.notifier).isStart);
  }

  void updateAutoLaunch() {
    _ref
        .read(appSettingProvider.notifier)
        .updateState((state) => state.copyWith(autoLaunch: !state.autoLaunch));
  }

  Future<void> updateVisible() async {
    final visible = await window?.isVisible;
    if (visible != null && !visible) {
      unawaited(window?.show());
    } else {
      unawaited(window?.hide());
    }
  }

  Future<void> updateTray([
    bool focus = false,
    bool silent = false,
    bool force = false,
  ]) async {
    var trayState = _ref.read(trayStateProvider);
    // BETTBOX-CUSTOM: Option 临时显示隐藏组的菜单打开期间，刷新（如测速动画）
    // 必须沿用含隐藏组的列表；否则菜单项数量不一致，macOS 原位更新会整体跳过。
    final keepHiddenGroups =
        _trayMenuIncludesHiddenItems && trayManager.isMenuOpen;
    await tray.update(
      trayState: trayState,
      focus: focus,
      silent: silent,
      force: force,
      groupsOverride: keepHiddenGroups
          ? _trayGroupsWithHidden(trayState)
          : null,
    );
  }

  List<Group> _trayGroupsWithHidden(TrayState trayState) => getVisibleGroups(
    mode: trayState.mode,
    groups: _ref.read(groupsProvider),
    showHiddenItems: true,
  );

  /// BETTBOX-CUSTOM: 含隐藏组的临时菜单完全关闭后恢复普通菜单。Windows 会缓存
  /// 原生菜单供下次直接弹出，不恢复会让普通点击也显示隐藏组；macOS 子菜单关闭也会
  /// 触发此回调，因此只在整棵菜单关闭后处理。
  Future<void> handleTrayMenuClosed() async {
    if (trayManager.isMenuOpen) return;
    if (_trayMenuIncludesHiddenItems) {
      _trayMenuIncludesHiddenItems = false;
      if (system.isWindows) {
        await updateTray(false, false, true);
        return;
      }
    }
    // 上游：菜单打开期间结构变化未能原位更新，关闭后补一次重建。
    if (trayManager.isMenuOutdated) {
      await updateTray();
    }
  }

  Future<void> showTrayMenu({bool includeHiddenItems = false}) async {
    final trayState = _ref.read(trayStateProvider);
    _trayMenuIncludesHiddenItems = includeHiddenItems;
    final groups = includeHiddenItems
        ? _trayGroupsWithHidden(trayState)
        : trayState.groups;
    await tray.showContextMenu(trayState: trayState, groups: groups);
  }
}
