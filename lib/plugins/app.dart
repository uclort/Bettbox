import 'dart:async';

import 'package:bett_box/common/app_localizations.dart';
import 'package:bett_box/common/system.dart';
import 'package:bett_box/models/models.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

class App {
  static App? _instance;
  late MethodChannel methodChannel;
  Function()? onExit;
  FutureOr<void> Function()? onSystemWake;
  Function()? onAppUpdateNotificationOpened;
  void Function()? onInstallFailed;
  void Function(String action)? onHomeWidgetAction;
  void Function(bool active)? onHomeWidgetsChanged;

  App._internal() {
    methodChannel = const MethodChannel('app');
    methodChannel.setMethodCallHandler(handleMethodCall);
  }

  Future<dynamic> handleMethodCall(MethodCall call) async {
    switch (call.method) {
      case 'exit':
        await onExit?.call();
      case 'systemDidWake':
        await onSystemWake?.call();
      case 'installFailed':
        onInstallFailed?.call();
      case 'appUpdateNotificationOpened':
        await onAppUpdateNotificationOpened?.call();
      case 'homeWidgetAction':
        onHomeWidgetAction?.call(call.arguments as String);
      case 'homeWidgetsChanged':
        onHomeWidgetsChanged?.call(call.arguments as bool);
      case 'getText':
        try {
          return Intl.message(call.arguments as String);
        } catch (_) {
          return '';
        }
      default:
        throw MissingPluginException();
    }
  }

  factory App() {
    _instance ??= App._internal();
    return _instance!;
  }

  Future<void> performMacOSMenuAction(String action) async {
    await methodChannel.invokeMethod<void>('performMenuAction', {
      'action': action,
    });
  }

  Future<bool?> moveTaskToBack() async {
    return await methodChannel.invokeMethod<bool>('moveTaskToBack');
  }

  Future<bool?> exitApp() async {
    return await methodChannel.invokeMethod<bool>('exitApp');
  }

  Future<void> notifyLowMemory() async {
    await methodChannel.invokeMethod<bool>('notifyLowMemory');
  }

  Future<List<Package>> getPackages({bool forceRefresh = false}) async {
    final packagesRaw =
        await methodChannel.invokeListMethod<Map<dynamic, dynamic>>(
          'getPackages',
          {'forceRefresh': forceRefresh},
        ) ??
        const [];
    return packagesRaw
        .map((e) => Package.fromJson(Map<String, Object?>.from(e)))
        .toList();
  }

  Future<bool> hasPackageListPermission() async {
    final result = await methodChannel.invokeMethod<bool>(
      'hasPackageListPermission',
    );
    return result ?? true;
  }

  Future<bool> hasCameraPermission() async {
    final result = await methodChannel.invokeMethod<bool>(
      'hasCameraPermission',
    );
    return result ?? true;
  }

  Future<void> requestPackageListPermission() async {
    await methodChannel.invokeMethod<void>('requestPackageListPermission');
  }

  Future<bool> requestLocalNetworkPermission() async {
    final result = await methodChannel.invokeMethod<bool>(
      'requestLocalNetworkPermission',
    );
    return result ?? true;
  }

  Future<void> openAppSettings() async {
    await methodChannel.invokeMethod<void>('openAppSettings');
  }

  Future<bool> openAppDetails(String packageName) async {
    return await methodChannel.invokeMethod<bool>(
          'openAppDetails',
          packageName,
        ) ??
        false;
  }

  Future<bool> openFcmDiagnostics() async {
    if (!system.isAndroid) return false;
    return await methodChannel.invokeMethod<bool>('openFcmDiagnostics') ??
        false;
  }

  Future<List<String>> getChinaPackageNames() async {
    final packageNamesRaw =
        await methodChannel.invokeListMethod<String>('getChinaPackageNames') ??
        const [];
    return packageNamesRaw.map((e) => e.toString()).toList();
  }

  Future<Uint8List?> getPackageIcon(
    String packageName, {
    String processPath = '',
    bool forceRefresh = false,
  }) async {
    return await methodChannel.invokeMethod<Uint8List>('getPackageIcon', {
      'packageName': packageName,
      'processPath': processPath,
      'forceRefresh': forceRefresh,
    });
  }

  Future<String?> getPackageIconPath(
    String packageName, {
    bool forceRefresh = false,
  }) async {
    return await methodChannel.invokeMethod<String>('getPackageIconPath', {
      'packageName': packageName,
      'forceRefresh': forceRefresh,
    });
  }

  Future<bool?> tip(String? message) async {
    if (message == null || message.isEmpty) return false;
    return await methodChannel.invokeMethod<bool>('tip', {'message': message});
  }

  // BETTBOX-CUSTOM: 发一条系统通知，未授予通知权限时返回 false。
  Future<bool> showSystemNotification({
    required String title,
    required String body,
  }) async {
    final shown = await methodChannel.invokeMethod<bool>(
      'showSystemNotification',
      {'title': title, 'body': body},
    );
    return shown ?? false;
  }

  Future<bool?> initShortcuts() async {
    return await methodChannel.invokeMethod<bool>('initShortcuts', {
      'toggle': appLocalizations.toggle,
      'start': appLocalizations.start,
      'stop': appLocalizations.stop,
    });
  }

  Future<bool?> updateExcludeFromRecents(bool value) async {
    return await methodChannel.invokeMethod<bool>('updateExcludeFromRecents', {
      'value': value,
    });
  }

  Future<int> getSelfLastUpdateTime() async {
    final result = await methodChannel.invokeMethod<int>(
      'getSelfLastUpdateTime',
    );
    return result ?? 0;
  }

  bool? ignoringBatteryOptimizations;

  Future<bool> isIgnoringBatteryOptimizations() async {
    final result = await methodChannel.invokeMethod<bool>(
      'isIgnoringBatteryOptimizations',
    );
    return ignoringBatteryOptimizations = result ?? false;
  }

  Future<void> requestIgnoreBatteryOptimizations() async {
    await methodChannel.invokeMethod<void>('requestIgnoreBatteryOptimizations');
  }

  Future<void> updateHomeWidget(String data) async {
    await methodChannel.invokeMethod('updateHomeWidget', data);
  }

  Future<bool> hasHomeWidgets() async {
    return await methodChannel.invokeMethod<bool>('hasHomeWidgets') ?? false;
  }

  Future<String?> consumeHomeWidgetAction() async {
    return await methodChannel.invokeMethod<String>('consumeHomeWidgetAction');
  }

  Future<bool> installApk(String path) async {
    return await methodChannel.invokeMethod<bool>('installApk', path) ?? false;
  }

  Future<bool> isAndroidTV() async {
    final result = await methodChannel.invokeMethod<bool>('isAndroidTV');
    return result ?? false;
  }

  Future<void> requestNotificationPermission() async {
    await methodChannel.invokeMethod<void>('requestNotificationPermission');
  }

  // BETTBOX-CUSTOM: 关于 → 应用权限页读取与申请 Android 权限。
  Future<List<Map<String, Object?>>> getAppPermissionStates() async {
    final result = await methodChannel.invokeListMethod<Object?>(
      'getAppPermissionStates',
    );
    return [
      for (final item in result ?? const <Object?>[])
        if (item is Map) item.cast<String, Object?>(),
    ];
  }

  Future<bool> requestAppPermission(String id) async {
    final result = await methodChannel.invokeMethod<bool>(
      'requestAppPermission',
      {'id': id},
    );
    return result ?? false;
  }

  Future<bool> startAppUpdateDownload({
    required String url,
    required String fileName,
    required String releaseTag,
    String? checksum,
  }) async {
    return await methodChannel.invokeMethod<bool>('startAppUpdateDownload', {
          'url': url,
          'fileName': fileName,
          'releaseTag': releaseTag,
          'checksum': checksum,
        }) ??
        false;
  }

  Future<Map<String, dynamic>> getAppUpdateState() async {
    final state = await methodChannel.invokeMapMethod<String, dynamic>(
      'getAppUpdateState',
    );
    return state ?? const <String, dynamic>{};
  }

  Future<bool> retryAppUpdateDownload() async {
    return await methodChannel.invokeMethod<bool>('retryAppUpdateDownload') ??
        false;
  }

  Future<bool> installDownloadedAppUpdate(String releaseTag) async {
    return await methodChannel.invokeMethod<bool>(
          'installDownloadedAppUpdate',
          {'releaseTag': releaseTag},
        ) ??
        false;
  }

  Future<void> showAppUpdateNotification() async {
    await methodChannel.invokeMethod<void>('showAppUpdateNotification');
  }

  Future<bool> consumeAppUpdateOpenRequest() async {
    return await methodChannel.invokeMethod<bool>(
          'consumeAppUpdateOpenRequest',
        ) ??
        false;
  }

  Future<String?> getAndroidId() async {
    return await methodChannel.invokeMethod<String>('getAndroidId');
  }
}

final app = App();
