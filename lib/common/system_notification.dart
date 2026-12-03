import 'dart:io';

import 'package:bett_box/l10n/l10n.dart';
import 'package:bett_box/plugins/app.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:tray_manager/tray_manager.dart';

import 'print.dart';
import 'system.dart';

// BETTBOX-CUSTOM: 系统通知（「更新全部提供者」的结果等，类似 Surge 的外部资源更新通知）。
// macOS / Windows 走托盘插件（通知中心 / 托盘通知），macOS 未授权时用 osascript 兜底；
// Android 走 AppPlugin 的「提醒」渠道；Linux 用 notify-send。发送失败只记日志。

typedef SystemNotificationSender = Future<void> Function({
  required String title,
  required String body,
  bool isError,
});

/// 测试用：替换实际发送。
@visibleForTesting
SystemNotificationSender? debugSystemNotificationSender;

Future<void> showSystemNotification({
  required String title,
  required String body,
  bool isError = false,
}) async {
  final sender = debugSystemNotificationSender;
  if (sender != null) {
    await sender(title: title, body: body, isError: isError);
    return;
  }
  try {
    if (system.isAndroid) {
      await app.showSystemNotification(title: title, body: body);
      return;
    }
    if (system.isMacOS || system.isWindows) {
      final shown = await trayManager.showNotification(
        title: title,
        body: body,
        isError: isError,
      );
      if (!shown && system.isMacOS) {
        await Process.run('osascript', [
          '-e',
          'on run argv',
          '-e',
          'display notification (item 2 of argv) with title (item 1 of argv)',
          '-e',
          'end run',
          title,
          body,
        ]);
      }
      return;
    }
    if (system.isLinux) {
      await Process.run('notify-send', [
        '--app-name=Bettbox',
        if (isError) '--urgency=critical',
        title,
        body,
      ]);
    }
  } catch (e) {
    commonPrint.log('系统通知发送失败：$e');
  }
}

typedef ProvidersUpdateNotification = ({
  String title,
  String body,
  bool isError,
});

/// 按更新结果生成通知：全部成功 / 部分失败 / 全部失败，失败时列出前几个提供者名。
ProvidersUpdateNotification providersUpdateNotification({
  required int total,
  required List<String> failed,
}) {
  final l10n = AppLocalizations.current;
  if (failed.isEmpty) {
    return (
      title: l10n.providersUpdatedTitle,
      body: l10n.providersUpdatedBody(total),
      isError: false,
    );
  }
  const maxNames = 3;
  final locale = Intl.getCurrentLocale();
  final separator = locale.startsWith('zh') || locale.startsWith('ja')
      ? '、'
      : ', ';
  final names = [
    ...failed.take(maxNames),
    if (failed.length > maxNames) '…',
  ].join(separator);
  final succeeded = total - failed.length;
  if (succeeded <= 0) {
    return (
      title: l10n.providersUpdateFailedTitle,
      body: l10n.providersUpdateFailedBody(failed.length, names),
      isError: true,
    );
  }
  return (
    title: l10n.providersUpdatePartialTitle,
    body: l10n.providersUpdatePartialBody(succeeded, failed.length, names),
    isError: true,
  );
}
