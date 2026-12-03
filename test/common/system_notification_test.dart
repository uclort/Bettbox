import 'package:bett_box/common/system_notification.dart';
import 'package:bett_box/l10n/l10n.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

// BETTBOX-CUSTOM: 「更新全部提供者」结果通知的文案。
void main() {
  setUpAll(() async {
    await AppLocalizations.load(const Locale('zh', 'CN'));
  });

  test('全部成功', () {
    final n = providersUpdateNotification(total: 4, failed: const []);
    expect(n.title, '提供者更新完成');
    expect(n.body, '已更新 4 个提供者');
    expect(n.isError, isFalse);
  });

  test('部分失败列出失败的提供者', () {
    final n = providersUpdateNotification(total: 5, failed: const ['A', 'B']);
    expect(n.title, '部分提供者更新失败');
    expect(n.body, '成功 3 个，失败 2 个：A、B');
    expect(n.isError, isTrue);
  });

  test('全部失败，超过三个时省略', () {
    final n = providersUpdateNotification(
      total: 4,
      failed: const ['A', 'B', 'C', 'D'],
    );
    expect(n.title, '提供者更新失败');
    expect(n.body, '4 个失败：A、B、C、…');
    expect(n.isError, isTrue);
  });

  test('测试替身接管发送', () async {
    final sent = <String>[];
    debugSystemNotificationSender =
        ({required title, required body, isError = false}) async {
          sent.add('$title|$body|$isError');
        };
    addTearDown(() => debugSystemNotificationSender = null);
    await showSystemNotification(title: 't', body: 'b', isError: true);
    expect(sent, ['t|b|true']);
  });
}
