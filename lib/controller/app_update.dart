part of '../controller.dart';

extension AppControllerUpdate on AppController {
  Future<void> autoCheckUpdate() async {
    final prefs = await preferences.sharedPreferencesCompleter.future;
    final lastCheckTime = prefs?.getInt('last_check_update_time') ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    final appSetting = _ref.read(appSettingProvider);
    final isAutoCheck = appSetting.autoCheckUpdate;

    // BETTBOX-CUSTOM: 自定义构建尊重“自动更新”开关，关闭后不再做 28 天强制检查。
    final forceCheck =
        !isCustomUpdateBuild &&
        (now - lastCheckTime) > const Duration(days: 28).inMilliseconds;

    if (appUpdater.isSupported && !globalState.isPre) {
      unawaited(appUpdater.removeVersion(globalState.packageInfo.version));
    }

    if (!isAutoCheck && !forceCheck) return;

    if (customAppUpdater.supportsNativeUpdater) {
      await customAppUpdater.checkDesktopUpdate(manual: false);
    } else {
      final res = await request.checkForUpdate();
      if (res != null) {
        unawaited(_handleNewVersion(res));
      }
    }

    await prefs?.setInt('last_check_update_time', now);
  }

  Future<void> checkForAppUpdate({required bool manual}) async {
    if (customAppUpdater.supportsNativeUpdater) {
      await customAppUpdater.checkDesktopUpdate(manual: manual);
      return;
    }

    final data = await request.checkForUpdate();
    await checkUpdateResultHandle(data: data, handleError: manual);
  }

  void _setAppUpdate(AppUpdate? update) {
    _ref.read(appUpdateStateProvider.notifier).value = update;
  }

  Future<void> _markAppUpdate(String tagName) async {
    final current = _ref.read(appUpdateStateProvider);
    if (current?.tagName == tagName) {
      final path = current?.filePath;
      if (current?.status != AppUpdateStatus.ready ||
          (path != null && File(path).existsSync())) {
        return;
      }
    }
    final downloaded = appUpdater.isSupported
        ? await appUpdater.findDownloaded(tagName)
        : null;
    final latest = _ref.read(appUpdateStateProvider);
    if (latest?.tagName == tagName &&
        latest?.status == AppUpdateStatus.downloading) {
      return;
    }
    _setAppUpdate(
      downloaded == null
          ? AppUpdate(tagName: tagName)
          : AppUpdate(
              tagName: tagName,
              status: AppUpdateStatus.ready,
              filePath: downloaded.path,
            ),
    );
  }

  Future<void> _handleNewVersion(Map<String, dynamic> data) async {
    await _markAppUpdate(data['tag_name'] as String);
    await _autoDownloadAppUpdate();
  }

  bool get _isAutoDownloadUpdate {
    final appSetting = _ref.read(appSettingProvider);
    return appSetting.autoCheckUpdate && appSetting.autoDownloadUpdate;
  }

  Future<void> _autoDownloadAppUpdate() async {
    if (!appUpdater.isSupported || !_isAutoDownloadUpdate) return;
    if (!globalState.isStart) return;
    await downloadAppUpdate(silent: true);
  }

  bool _isUpdateTag(String tagName) =>
      _ref.read(appUpdateStateProvider)?.tagName == tagName;

  void _notifyDownloading() {
    _downloadWatched = true;
    globalState.showNotifier(appLocalizations.updateDownloading);
  }

  Future<void> downloadAppUpdate({bool silent = false}) async {
    final update = _ref.read(appUpdateStateProvider);
    if (update == null || update.status != AppUpdateStatus.available) return;
    final tagName = update.tagName;
    _downloadWatched = !silent;
    _setAppUpdate(update.copyWith(status: AppUpdateStatus.downloading));
    if (!silent) {
      globalState.showNotifier(appLocalizations.updateDownloadStarted);
    }
    try {
      var percent = 0;
      final file = await appUpdater.download(tagName, (progress) {
        final next = (progress * 100).floor();
        if (next == percent || !_isUpdateTag(tagName)) return;
        percent = next;
        _setAppUpdate(
          AppUpdate(
            tagName: tagName,
            status: AppUpdateStatus.downloading,
            progress: progress,
          ),
        );
      });
      if (!_isUpdateTag(tagName)) return;
      _setAppUpdate(
        AppUpdate(
          tagName: tagName,
          status: AppUpdateStatus.ready,
          filePath: file.path,
        ),
      );
      if (_downloadWatched) {
        globalState.showNotifier(
          appLocalizations.updateDownloaded,
          onAction: () => unawaited(installAppUpdate()),
          actionLabel: appLocalizations.install,
          showCountdown: true,
        );
      }
    } catch (e) {
      if (!_isUpdateTag(tagName)) return;
      commonPrint.warn(
        'Download failed: ${e.formatErrorLog}',
        module: 'Update',
      );
      _setAppUpdate(AppUpdate(tagName: tagName));
      if (_downloadWatched) {
        globalState.showNotifier(appLocalizations.updateDownloadFailed);
      }
    }
  }

  Future<void> installAppUpdate() async {
    final update = _ref.read(appUpdateStateProvider);
    final path = update?.filePath;
    if (update == null || path == null) return;
    final file = File(path);
    if (!file.existsSync()) {
      _setAppUpdate(AppUpdate(tagName: update.tagName));
      return downloadAppUpdate();
    }
    if (globalState.isStart) {
      final res = await globalState.showMessage(
        title: appLocalizations.updateTip,
        message: TextSpan(
          text: appLocalizations.updateReadyAppTip(AppIdentity.displayName),
        ),
      );
      if (res != true) return;
      if (system.isAndroid || system.isLinux) {
        await updateStatus(false);
        _resumeAfterInstall = true;
      }
    }
    var installed = false;
    try {
      installed = await appUpdater.install(file);
    } catch (e) {
      commonPrint.warn('Install failed: ${e.formatErrorLog}', module: 'Update');
    }
    if (!installed) {
      globalState.showNotifier(appLocalizations.updateInstallFailed);
    }
    if (!installed || (system.isLinux && _exitLock == null)) {
      await resumeAfterInstall();
    }
  }

  Future<void> resumeAfterInstall() async {
    if (!_resumeAfterInstall) return;
    _resumeAfterInstall = false;
    await updateStatus(true);
  }

  Future<void> handleAppUpdate() async {
    final update = _ref.read(appUpdateStateProvider);
    if (update == null) return;
    final data = {'tag_name': update.tagName};
    // BETTBOX-CUSTOM: 自定义构建的首页更新角标走自定义更新流程（fork Release + 应用内安装），
    // 不打开上游官方 Release 页面。
    if (isCustomUpdateBuild) {
      return checkForAppUpdate(manual: true);
    }
    if (!appUpdater.isSupported) return checkUpdateResultHandle(data: data);
    switch (update.status) {
      case AppUpdateStatus.available:
        return checkUpdateResultHandle(data: data);
      case AppUpdateStatus.downloading:
        _notifyDownloading();
      case AppUpdateStatus.ready:
        return installAppUpdate();
    }
  }

  Future<void> checkUpdateResultHandle({
    Map<String, dynamic>? data,
    bool handleError = false,
  }) async {
    // BETTBOX-CUSTOM: 自定义构建一律按正式版发布（版本号可能带上游的 -pre 后缀），同样自动提示更新。
    if (globalState.isPre && !isCustomUpdateBuild && !handleError) {
      return;
    }
    if (data != null) {
      final tagName = data['tag_name'] as String;
      final tagStyle = this.context.textTheme.headlineSmall;
      await _markAppUpdate(tagName);
      if (!isCustomUpdateBuild && appUpdater.isSupported) {
        final update = _ref.read(appUpdateStateProvider);
        if (_isAutoDownloadUpdate || update?.status == AppUpdateStatus.ready) {
          final res = await globalState.showMessage(
            title: appLocalizations.discoverNewVersion,
            message: TextSpan(text: tagName, style: tagStyle),
            confirmText: appLocalizations.goDownload,
          );
          if (res == true) {
            return handleAppUpdate();
          }
          return;
        }
      }
      // BETTBOX-CUSTOM: 自定义更新弹窗（更新日志 + Android 应用内安装 + fork Release 下载链接）。
      final res = await globalState.showCommonDialog<bool>(
        child: AppUpdateDialog(
          latestVersion:
              data['version']?.toString() ??
              data['name']?.toString() ??
              tagName,
          currentVersion:
              '${globalState.packageInfo.version}+'
              '${globalState.packageInfo.buildNumber}',
          notes: data['body']?.toString() ?? '',
          releaseUrl: data['html_url']?.toString() ?? '',
          openUrl: (url) => unawaited(globalState.openUrl(url)),
          confirmText: isCustomUpdateBuild
              ? appLocalizations.downloadAndInstall
              : appLocalizations.goDownload,
        ),
      );
      if (res != true) {
        return;
      }

      if (isCustomUpdateBuild && system.isAndroid) {
        await customAppUpdater.installAndroidUpdate(data);
        return;
      }

      const String assetSuffix = String.fromEnvironment('APP_ASSET_SUFFIX');
      String downloadUrl =
          data['html_url']?.toString() ??
          'https://github.com/$updateRepository/releases/latest';

      if (assetSuffix.isNotEmpty) {
        final versionWithoutV = tagName.startsWith('v')
            ? tagName.substring(1)
            : tagName;
        var finalSuffix = assetSuffix;
        if (appPath.isPortable && system.isWindows) {
          finalSuffix = 'windows-amd64-compatible-portable.zip';
        }
        downloadUrl =
            'https://github.com/$updateRepository/releases/download/$tagName/Bettbox-$versionWithoutV-$finalSuffix';
      }

      unawaited(globalState.openUrl(downloadUrl));
    } else if (handleError) {
      unawaited(
        globalState.showMessage(
          title: appLocalizations.checkUpdate,
          message: TextSpan(text: appLocalizations.checkUpdateError),
          cancelable: false,
        ),
      );
    }
  }
}
