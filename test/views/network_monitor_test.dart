import 'dart:convert';

import 'package:bett_box/common/fixed.dart';
import 'package:bett_box/common/navigation.dart';
import 'package:bett_box/enum/enum.dart';
import 'package:bett_box/models/models.dart';
import 'package:bett_box/views/connection/item.dart';
import 'package:bett_box/views/network_monitor.dart';
import 'package:bett_box/views/network_monitor_data.dart';
import 'package:bett_box/views/tools.dart';
import 'package:bett_box/l10n/l10n.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

TrackerInfo _tracker({
  required String id,
  required String process,
  required int upload,
  int download = 0,
  int? uploadSpeed,
  int? downloadSpeed,
  DateTime? start,
  Metadata? metadata,
  List<String> chains = const ['代理'],
  String rule = 'MATCH',
  String rulePayload = '',
  String outboundLocalAddress = '',
  String outboundRemoteAddress = '',
  List<Map<String, Object?>> trace = const [],
}) {
  return TrackerInfo(
    id: id,
    upload: upload,
    download: download,
    uploadSpeed: uploadSpeed,
    downloadSpeed: downloadSpeed,
    start: start ?? DateTime.utc(2026, 8, 10),
    metadata: metadata ?? Metadata(process: process),
    chains: chains,
    rule: rule,
    rulePayload: rulePayload,
    outboundLocalAddress: outboundLocalAddress,
    outboundRemoteAddress: outboundRemoteAddress,
    trace: trace,
  );
}

void main() {
  setUpAll(() async {
    await AppLocalizations.load(const Locale('zh', 'CN'));
  });

  // 上游启用了 leak_tracker：进程图标解码后会留在全局 imageCache，测试结束时清掉。
  tearDown(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  test('面板日志显示本地日期时间（上游 Log 只序列化 time）', () {
    final time = DateTime(2026, 11, 7, 13, 4, 27, 123);
    final log = Log(payload: '[TCP] test', time: time);
    final expected = '2026-11-07 13:04:27.123';
    expect(MonitorLog.fromJson(log.toJson()).dateTime, expected);
    expect(
      MonitorLog.fromJson({...log.toJson(), 'dateTime': log.dateTime}).dateTime,
      expected,
    );
    expect(MonitorLog.fromJson(const {'Payload': 'x'}).dateTime, '');
  });

  testWidgets('HarmonyOS Sans 使用正常宽度的空格字形', (tester) async {
    final loader = FontLoader('HarmonyOS_Sans_Test')
      ..addFont(rootBundle.load('assets/fonts/HarmonyOS_Sans_SC_Regular.ttf'));
    // 字体加载会异步触发系统字体变更回调：在真实异步环境里加载并等消息到达，再跑一帧让它完成。
    await tester.runAsync(() async {
      await loader.load();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();

    double width(String value) {
      final painter = TextPainter(
        text: TextSpan(
          text: value,
          style: const TextStyle(
            fontFamily: 'HarmonyOS_Sans_Test',
            fontSize: 20,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final result = painter.width;
      painter.dispose();
      return result;
    }

    final spaceWidth = width('A B') - width('AB');
    expect(spaceWidth, greaterThan(1));
    expect(spaceWidth, lessThan(10));
  });

  testWidgets('相同进程图标的并发请求只调用一次原生接口', (tester) async {
    const channel = MethodChannel('app');
    const processPath =
        '/Applications/Bettbox-Icon-Dedup-Test.app/Contents/MacOS/Test';
    final icon = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M/wHwAEAQH/CFoLAAAAAElFTkSuQmCC',
    );
    var processIconCalls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'getPackageIcon' &&
              (call.arguments as Map)['processPath'] == processPath) {
            processIconCalls++;
            await Future<void>.delayed(const Duration(milliseconds: 10));
            return icon;
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    await tester.pumpWidget(
      const MaterialApp(
        home: Row(
          children: [
            ConnectionProcessIcon(process: 'Test', processPath: processPath),
            ConnectionProcessIcon(process: 'Test', processPath: processPath),
          ],
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 20));

    expect(processIconCalls, 1);
  });

  testWidgets('首屏进程图标稍后可用时无需滚动即可替换占位图', (tester) async {
    const channel = MethodChannel('app');
    const processPath =
        '/Applications/Bettbox-Icon-Retry-Test.app/Contents/MacOS/Test';
    final icon = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M/wHwAEAQH/CFoLAAAAAElFTkSuQmCC',
    );
    var calls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method != 'getPackageIcon' ||
              (call.arguments as Map)['processPath'] != processPath) {
            return null;
          }
          calls++;
          return calls == 1 ? null : icon;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    await tester.pumpWidget(
      const MaterialApp(
        home: ConnectionProcessIcon(process: 'Test', processPath: processPath),
      ),
    );
    await tester.pump();
    expect(find.byIcon(Icons.terminal), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 130));
    await tester.pumpAndSettle();

    expect(calls, 2);
    expect(find.byIcon(Icons.terminal), findsNothing);
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('macOS 无进程路径时仍交给原生层按进程名查找图标', (tester) async {
    const channel = MethodChannel('app');
    const process = 'Bettbox-Running-App-Icon-Test';
    var calls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'getPackageIcon' &&
              (call.arguments as Map)['packageName'] == process &&
              (call.arguments as Map)['processPath'] == '') {
            calls++;
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    await tester.pumpWidget(
      const MaterialApp(home: ConnectionProcessIcon(process: process)),
    );
    await tester.pump(const Duration(milliseconds: 130));

    expect(calls, 2);
  });

  testWidgets('复用进程图标组件时立即清除上一行图标', (tester) async {
    const channel = MethodChannel('app');
    const oldPath = '/Applications/Bettbox-Old-Icon.app/Contents/MacOS/Test';
    const newPath = '/Applications/Bettbox-No-Icon.app/Contents/MacOS/Test';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );

    var path = oldPath;
    late StateSetter update;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return ConnectionProcessIcon(process: 'Test', processPath: path);
          },
        ),
      ),
    );
    expect(find.byKey(const ValueKey('Test\n$oldPath')), findsOneWidget);

    update(() => path = newPath);
    await tester.pump();
    expect(find.byKey(const ValueKey('Test\n$oldPath')), findsNothing);
    expect(find.byKey(const ValueKey('Test\n$newPath')), findsOneWidget);
    expect(find.byIcon(Icons.terminal), findsOneWidget);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 130));
    await tester.pump();
  });

  test('网络面板菜单名称覆盖全部支持语言', () async {
    const locales = [
      Locale('en'),
      Locale('fa'),
      Locale('ja'),
      Locale('ko'),
      Locale('ru'),
      Locale('zh', 'CN'),
      Locale('zh', 'TC'),
    ];
    for (final locale in locales) {
      await AppLocalizations.load(locale);
      expect(AppLocalizations.current.networkMonitorTab, isNotEmpty);
      expect(AppLocalizations.current.networkPanel, isNotEmpty);
      expect(AppLocalizations.current.networkPanelDesc, isNotEmpty);
    }
    await AppLocalizations.load(const Locale('zh', 'CN'));
  });

  test('保留上游连接和日志入口，并额外提供网络面板', () {
    final items = navigation.getItems(hasProxies: true);
    final labels = items.map((item) => item.label).toSet();

    expect(labels, contains(PageLabel.networkMonitor));
    expect(labels, contains(PageLabel.networkMonitorView));
    final desktopMonitor = items.singleWhere(
      (item) => item.label == PageLabel.networkMonitor,
    );
    final embeddedMonitor = items.singleWhere(
      (item) => item.label == PageLabel.networkMonitorView,
    );
    expect(desktopMonitor.modes, [NavigationItemMode.desktop]);
    expect(embeddedMonitor.modes, [NavigationItemMode.more]);
    expect(navigationItemLocalizedTitle(desktopMonitor), '面板');
    expect(navigationItemLocalizedTitle(embeddedMonitor), '网络面板');
    expect(AppLocalizations.current.onlinePanel, '在线面板');
    expect(embeddedMonitor.description, 'networkPanelDesc');
    expect(AppLocalizations.current.networkPanelDesc, '查看网络请求、连接和流量信息');
    expect(
      navigationItemLocalizedTitle(embeddedMonitor),
      isNot(PageLabel.networkMonitorView.name),
    );
    for (final label in [PageLabel.connections, PageLabel.logs]) {
      expect(labels, contains(label));
      final original = items.singleWhere((item) => item.label == label);
      expect(original.modes, [
        NavigationItemMode.desktop,
        NavigationItemMode.more,
      ]);
    }
    expect(
      PageLabel.networkMonitor.localizedName,
      isNot(PageLabel.networkMonitorView.localizedName),
    );
    expect(MonitorPage.values, [
      MonitorPage.requests,
      MonitorPage.connections,
      MonitorPage.traffic,
      MonitorPage.dns,
      MonitorPage.logs,
      MonitorPage.subStore,
    ]);
  });

  test('连接流量按实际刷新间隔换算为每秒速率', () {
    expect(
      monitorBytesPerSecond(2048, 1024, const Duration(milliseconds: 250)),
      4096,
    );
    expect(monitorBytesPerSecond(1024, 2048, Duration.zero), 0);
  });

  test('连接状态按建立、连接、关闭、拦截、失败和未知映射', () {
    final connecting = _tracker(id: 'connecting', process: 'A', upload: 0);
    final connected = _tracker(
      id: 'connected',
      process: 'B',
      upload: 0,
      outboundRemoteAddress: '1.1.1.1:443',
    );
    final rejected = _tracker(
      id: 'rejected',
      process: 'C',
      upload: 0,
      chains: const ['REJECT'],
    );
    final failed = _tracker(
      id: 'failed',
      process: 'D',
      upload: 0,
      metadata: const Metadata(process: 'D', host: 'failed.example'),
      trace: const [
        {
          'stage': 'connect',
          'title': '建立出站',
          'detail': 'connection refused',
          'status': 'error',
        },
      ],
    );
    final closed = _tracker(
      id: 'closed',
      process: 'E',
      upload: 0,
      metadata: const Metadata(process: 'E', host: 'example.com'),
    );
    final unknown = _tracker(id: 'unknown', process: 'F', upload: 0);

    expect(
      monitorTrackerStatus(connecting, {'connecting'}),
      MonitorTrackerStatus.connecting,
    );
    expect(
      monitorTrackerStatus(connected, {'connected'}),
      MonitorTrackerStatus.connected,
    );
    expect(
      monitorTrackerStatus(rejected, const {}),
      MonitorTrackerStatus.blocked,
    );
    expect(monitorTrackerStatus(failed, const {}), MonitorTrackerStatus.failed);
    expect(monitorTrackerStatus(closed, const {}), MonitorTrackerStatus.closed);
    expect(
      monitorTrackerStatus(unknown, const {}),
      MonitorTrackerStatus.unknown,
    );
  });

  test('请求与活动连接按 ID 合并实时速度', () {
    final request = _tracker(id: 'same', process: 'A', upload: 1);
    final live = _tracker(
      id: 'same',
      process: 'A',
      upload: 2,
      downloadSpeed: 4096,
    );

    final merged = monitorMergeLiveTrackers([request], [live]);

    expect(merged.single.upload, 2);
    expect(merged.single.downloadSpeed, 4096);
  });

  test('连续活动连接快照按累计流量差计算实时速度', () {
    final previous = _tracker(
      id: 'live',
      process: 'A',
      upload: 1024,
      download: 2048,
    );
    final current = _tracker(
      id: 'live',
      process: 'A',
      upload: 2048,
      download: 6144,
    );

    final result = monitorAttachLiveSpeeds(
      [current],
      {previous.id: previous},
      const Duration(seconds: 1),
    ).single;

    expect(result.uploadSpeed, 1024);
    expect(result.downloadSpeed, 4096);
  });

  test('连接列表支持速度、累计流量、时间排序及升降序', () {
    final older = _tracker(
      id: 'older',
      process: 'A',
      upload: 100,
      download: 5000,
      downloadSpeed: 10,
      start: DateTime.utc(2026, 8, 10, 8, 50),
    );
    final newer = _tracker(
      id: 'newer',
      process: 'B',
      upload: 10000,
      download: 1,
      downloadSpeed: 20,
      start: DateTime.utc(2026, 8, 10, 9, 50),
    );
    final active = _tracker(
      id: 'active',
      process: 'C',
      upload: 0,
      uploadSpeed: 4096,
      start: DateTime.utc(2026, 8, 10, 7),
    );
    final activity = {
      older.id: DateTime(2026, 8, 10, 21, 58),
      newer.id: DateTime(2026, 8, 10, 21, 59),
      active.id: DateTime(2026, 8, 10, 22),
    };

    List<String> sorted(
      MonitorSort sort, {
      MonitorSortDirection direction = MonitorSortDirection.descending,
    }) => monitorSortTrackers(
      [older, newer, active],
      sort,
      direction: direction,
      activeIds: const {'active'},
      lastActivity: activity,
    ).map((item) => item.id).toList();

    expect(sorted(MonitorSort.defaultSort).first, 'active');
    expect(sorted(MonitorSort.downloadSpeed), ['newer', 'older', 'active']);
    expect(sorted(MonitorSort.uploadSpeed), ['active', 'newer', 'older']);
    expect(sorted(MonitorSort.totalTraffic), ['newer', 'older', 'active']);
    expect(sorted(MonitorSort.uploadTraffic), ['newer', 'older', 'active']);
    expect(sorted(MonitorSort.downloadTraffic), ['older', 'newer', 'active']);
    expect(sorted(MonitorSort.lastActivity), ['active', 'newer', 'older']);
    expect(sorted(MonitorSort.createdAt), ['newer', 'older', 'active']);
    expect(
      sorted(
        MonitorSort.totalTraffic,
        direction: MonitorSortDirection.ascending,
      ),
      ['active', 'older', 'newer'],
    );
    expect(
      sorted(
        MonitorSort.lastActivity,
        direction: MonitorSortDirection.ascending,
      ),
      ['older', 'newer', 'active'],
    );
    expect(
      sorted(MonitorSort.createdAt, direction: MonitorSortDirection.ascending),
      ['active', 'older', 'newer'],
    );
  });

  test('活动连接列表同时显示累计流量和实时速度', () {
    final item = _tracker(
      id: 'speed',
      process: 'A',
      upload: 1024,
      download: 2048,
      uploadSpeed: 512,
      downloadSpeed: 1536,
    );

    expect(
      monitorTrafficSummary(item, active: true),
      '累计 ↓ 2.0 KB  ↑ 1.0 KB  ·  ↓ 1.5 KB/s  ↑ 512 B/s',
    );
    expect(monitorTrafficSummary(item, active: false), '累计 ↓ 2.0 KB  ↑ 1.0 KB');
  });

  test('最后活跃时间优先使用面板记录和链路事件', () {
    final item = _tracker(
      id: 'activity',
      process: 'A',
      upload: 0,
      start: DateTime.utc(2026, 8, 10, 8, 50),
      trace: const [
        {
          'timestamp': 1786400000000,
          'stage': 'connect',
          'title': '建立出站',
          'detail': '正在连接',
          'status': 'pending',
        },
      ],
    );
    final known = DateTime(2026, 8, 10, 21, 58);

    expect(monitorKnownLastActivity(item, known), known);
    expect(
      monitorKnownLastActivity(item),
      DateTime.fromMillisecondsSinceEpoch(1786400000000),
    );
    expect(monitorActivityLabel(item, lastActivity: known), '最后活跃 21:58:00');
    expect(
      monitorActivityLabel(_tracker(id: 'unknown', process: 'A', upload: 0)),
      '最后活跃 未知',
    );
    expect(
      monitorActivityLabel(
        item,
        lastActivity: known,
        closedAt: DateTime(2026, 8, 10, 22),
      ),
      '结束于 22:00:00',
    );
    expect(monitorDurationLabel(item.start, active: false), '未知');
  });

  test('历史请求不会把创建时间回填为最后活跃', () {
    final now = DateTime(2026, 8, 10, 22);
    final item = _tracker(
      id: 'historical',
      process: 'A',
      upload: 0,
      start: DateTime.utc(2026, 8, 10, 8, 50),
    );

    expect(monitorUpdatedActivity(item, now: now), isNull);
    expect(monitorUpdatedActivity(item, now: now, active: true), now);
    expect(
      monitorUpdatedActivity(
        _tracker(
          id: 'live',
          process: 'A',
          upload: 2048,
          start: DateTime.utc(2026, 8, 10, 8),
        ),
        previousTraffic: (upload: 1024, download: 0),
        now: now,
      ),
      now,
    );
  });

  test('最后活跃排序把未知记录放在已知记录之后', () {
    final known = _tracker(
      id: 'known',
      process: 'A',
      upload: 0,
      start: DateTime.utc(2026, 8, 10, 8),
    );
    final unknown = _tracker(
      id: 'unknown',
      process: 'B',
      upload: 0,
      start: DateTime.utc(2026, 8, 10, 21),
    );

    final sorted = monitorSortTrackers(
      [unknown, known],
      MonitorSort.lastActivity,
      lastActivity: {known.id: DateTime.utc(2026, 8, 10, 20)},
    );

    expect(sorted.map((item) => item.id).toList(), ['known', 'unknown']);
  });

  test('历史请求中的 pending 链路显示为建立中', () {
    final item = _tracker(
      id: 'pending',
      process: 'A',
      upload: 0,
      trace: const [
        {
          'timestamp': 1786400000000,
          'stage': 'connect',
          'title': '建立出站',
          'detail': '正在连接',
          'status': 'pending',
        },
      ],
    );

    expect(
      monitorTrackerStatus(item, const {}),
      MonitorTrackerStatus.connecting,
    );
  });

  test('规则生成支持固定类型、手动策略和 no-resolve', () {
    expect(
      monitorGeneratedRule(
        MonitorRuleType.domainSuffix,
        'chatgpt.com',
        '自定义策略',
      ),
      'DOMAIN-SUFFIX,chatgpt.com,自定义策略',
    );
    expect(
      monitorGeneratedRule(
        MonitorRuleType.ipCidr,
        '1.1.1.1/32',
        'DIRECT',
        noResolve: true,
      ),
      'IP-CIDR,1.1.1.1/32,DIRECT,no-resolve',
    );
    expect(monitorGeneratedRule(MonitorRuleType.domain, '', 'DIRECT'), isEmpty);
    expect(
      monitorGeneratedRule(
        MonitorRuleType.domain,
        'example.com',
        'OWO-🇺🇸\u3000 US\u00a0 DMIT   CORONA',
      ),
      'DOMAIN,example.com,OWO-🇺🇸 US DMIT CORONA',
    );
  });

  test('规则策略选项合并策略组和节点并去重', () {
    final options = monitorRulePolicies(const [
      Group(
        name: '自动\u3000选择',
        type: GroupType.Selector,
        all: [
          Proxy(name: '节点\u00a0 A', type: 'ss'),
          Proxy(name: '节点   A', type: 'ss'),
        ],
      ),
    ]);

    expect(options['groups'], ['自动 选择']);
    expect(options['proxies'], ['节点 A']);
  });

  test('Sub-Store 文件 API 地址补齐 key 并切换 wholeFile 接口', () {
    expect(
      monitorSubStoreFileApiUri(
        'https://sub.example.com/api/file/fx.js',
        'secret-path',
        wholeFile: true,
      ).toString(),
      'https://sub.example.com/secret-path/api/wholeFile/fx.js',
    );
    expect(
      monitorSubStoreFileApiUri(
        'https://sub.example.com/secret-path/api/file/fx.js',
        'secret-path',
        wholeFile: false,
      ).toString(),
      'https://sub.example.com/secret-path/api/file/fx.js',
    );
  });

  test('Sub-Store 固定规则只向专用变量顶部添加一次', () {
    const script = '''
const BETTBOX_CUSTOM_RULES = [
  "DOMAIN,old.example,DIRECT",
];
''';
    final updated = monitorAppendSubStoreRule(
      script,
      'DOMAIN,new.example,Global',
    );

    expect(
      updated.indexOf('DOMAIN,new.example,Global'),
      lessThan(updated.indexOf('DOMAIN,old.example,DIRECT')),
    );
    expect(
      () => monitorAppendSubStoreRule(updated, 'DOMAIN,new.example,Global'),
      throwsStateError,
    );
  });

  test('Sub-Store 自定义规则可读取、修改、删除和排序', () {
    const script = '''
const before = true;
const BETTBOX_CUSTOM_RULES = [
  // 说明：保留的首条规则
  "DOMAIN,first.example,DIRECT",
  "DOMAIN,second.example,Global",
];
const after = true;
''';

    expect(monitorReadSubStoreRules(script), [
      (rule: 'DOMAIN,first.example,DIRECT', note: '保留的首条规则'),
      (rule: 'DOMAIN,second.example,Global', note: ''),
    ]);
    final updated = monitorReplaceSubStoreRules(script, [
      (rule: 'DOMAIN,second.example,DIRECT', note: '修改后\n的说明'),
    ]);

    expect(monitorReadSubStoreRules(updated), [
      (rule: 'DOMAIN,second.example,DIRECT', note: '修改后 的说明'),
    ]);
    expect(updated, contains('// 说明：修改后 的说明'));
    expect(updated, contains('const before = true;'));
    expect(updated, contains('const after = true;'));
    expect(updated, isNot(contains('first.example')));
  });

  test('DNS 缓存命中明确说明本次没有发起查询', () {
    const event = MonitorConnectionTraceEvent(
      timestamp: 1,
      stage: 'dns_cache',
      title: '缓存命中',
      detail: 'example.com → 1.1.1.1',
      status: 'success',
    );

    expect(monitorTraceDisplayTitle(event), 'DNS 缓存命中');
    expect(
      monitorTraceDisplayDetail(event),
      'example.com → 1.1.1.1 · 本次未发起 DNS 查询',
    );
  });

  test('代理节点 DNS 在链路和 DNS 缓存中与请求目标明确区分', () {
    final selected = _tracker(
      id: 'github',
      process: 'gh',
      upload: 0,
      metadata: const Metadata(
        process: 'gh',
        host: 'github.com',
        destinationPort: '443',
      ),
      trace: const [
        {
          'timestamp': 1786352400123,
          'stage': 'dns',
          'title': '缓存命中',
          'detail': 'node.example.com → [1.1.1.1] A',
          'status': 'success',
        },
      ],
    );
    final event = monitorConnectionTrace(selected).single;

    expect(monitorTraceTitleForTracker(event, selected), '节点 DNS 缓存命中');
    final dns = monitorRuntimeDnsEntries([selected]).single;
    expect(dns.name, 'node.example.com');
    expect(dns.category, '出站节点');
    expect(dns.detail, '代理节点服务器 · DNS 缓存命中');
  });

  test('代理请求从命中规则开始展示完整策略链', () {
    final selected = _tracker(
      id: 'openai',
      process: 'CodexBar',
      upload: 0,
      metadata: const Metadata(
        process: 'CodexBar',
        host: 'status.openai.com',
        destinationIP: '198.18.0.1',
        destinationPort: '443',
        dnsMode: DnsMode.fakeIp,
      ),
      chains: const ['FC-🇺🇸 美国高级 IEPL 专线 1', 'Global'],
      rule: 'RuleSet',
      rulePayload: 'ai',
      trace: const [
        {
          'timestamp': 1786352400123,
          'stage': 'outbound',
          'title': '策略链',
          'detail': 'FC-🇺🇸 美国高级 IEPL 专线 1 → Global',
          'status': 'success',
        },
      ],
    );
    final event = monitorConnectionTrace(selected).single;

    expect(
      monitorTargetResolutionSummary(selected),
      'status.openai.com → 198.18.0.1 · Fake-IP 映射，真实解析交由代理远端完成',
    );
    expect(
      monitorTraceDetailForTracker(event, selected),
      'RuleSet ai → Global → FC-🇺🇸 美国高级 IEPL 专线 1',
    );
    expect(monitorTraceTitleForTracker(event, selected), '完整策略链');
  });

  test('时间按本机时区显示，列表只显示最终策略并保留完整链路', () {
    final utc = DateTime.utc(2026, 8, 10, 5, 42, 54);
    final local = utc.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');

    expect(
      monitorClock(utc),
      '${two(local.hour)}:${two(local.minute)}:${two(local.second)}',
    );
    expect(
      monitorPolicyName(
        _tracker(
          id: 'policy',
          process: 'A',
          upload: 0,
          chains: const [
            'OWO-🇺🇸\u3000 US\u00a0 DMIT   CORONA',
            'Fallback',
            'Global',
          ],
        ),
      ),
      'OWO-🇺🇸 US DMIT CORONA',
    );
    expect(
      monitorPolicyChain(
        _tracker(
          id: 'policy-chain',
          process: 'A',
          upload: 0,
          chains: const ['节点', 'Fallback', 'Global'],
        ),
      ),
      'Global → Fallback → 节点',
    );
  });

  test('详情日志只按当前请求的源端口和目标关联', () {
    final selected = _tracker(
      id: 'selected',
      process: 'codex',
      upload: 0,
      metadata: const Metadata(
        process: 'codex',
        sourceIP: '198.18.0.1',
        sourcePort: '63246',
        host: 'chatgpt.com',
        destinationPort: '443',
        remoteDestination: '69.63.197.145',
      ),
      outboundRemoteAddress: '69.63.197.145:443',
    );
    const current = MonitorLog(
      level: 'info',
      dateTime: '2026-08-10 16:39:12',
      payload:
          '[TCP] 198.18.0.1:63246(codex) --> chatgpt.com:443 match RuleSet(ai)',
    );
    const other = MonitorLog(
      level: 'info',
      dateTime: '2026-08-10 16:39:12',
      payload:
          '[TCP] 198.18.0.1:63247(codex) --> chatgpt.com:443 match RuleSet(ai)',
    );

    expect(monitorOutboundRemoteAddress(selected), '69.63.197.145:443');
    expect(monitorLogBelongsToTracker(current, selected), isTrue);
    expect(monitorLogBelongsToTracker(other, selected), isFalse);
  });

  test('连接地址与结构化链路按 Mihomo 字段映射', () {
    final selected = _tracker(
      id: 'selected',
      process: 'codex',
      upload: 0,
      metadata: const Metadata(process: 'codex', destinationIP: '198.18.0.1'),
      chains: const ['代理节点', '自动选择'],
      outboundLocalAddress: '192.168.0.2:52000',
      outboundRemoteAddress: '69.63.197.145:443',
      trace: const [
        {
          'timestamp': 1786352400123,
          'stage': 'dns',
          'title': '查询  A',
          'detail': 'example.com  ·  1.1.1.1',
          'status': 'pending',
        },
      ],
    );

    expect(monitorTargetIP(selected), '198.18.0.1');
    expect(monitorOutboundLocalAddress(selected), '192.168.0.2:52000');
    expect(monitorOutboundRemoteAddress(selected), '69.63.197.145:443');
    expect(monitorSocketHost('[2001:db8::1]:443'), '2001:db8::1');
    expect(monitorConnectionTrace(selected).single.title, '查询 A');
    expect(
      monitorConnectionTrace(selected).single.detail,
      'example.com · 1.1.1.1',
    );
  });

  test('DNS 模式与有效解析地址按 Mihomo 元数据映射', () {
    TrackerInfo dns(DnsMode mode, String address) => _tracker(
      id: mode.name,
      process: 'A',
      upload: 0,
      metadata: Metadata(
        process: 'A',
        host: 'example.com',
        destinationIP: address,
        dnsMode: mode,
      ),
    );

    expect(monitorDnsMode(dns(DnsMode.hosts, '127.0.0.1')), 'hosts');
    expect(monitorDnsMode(dns(DnsMode.normal, '1.1.1.1')), 'normal');
    expect(monitorDnsMode(dns(DnsMode.fakeIp, '198.18.0.1')), 'fake-ip');
    expect(monitorDnsAddress(dns(DnsMode.normal, '')), isEmpty);
  });

  test('DNS 数据按生效配置、配置 Hosts 和系统 Hosts 分类', () {
    final entries = monitorConfiguredDnsEntries({
      'dns': {
        'nameserver': ['https://dns.example/dns-query'],
        'fallback': ['1.1.1.1'],
        'nameserver-policy': {
          '+.example.com': ['system://'],
        },
      },
      'hosts': {
        'profile.example': ['10.0.0.2'],
      },
    }, '127.0.0.1 localhost local.test # 注释');

    expect(
      entries.map((item) => item.source).toSet(),
      containsAll(['配置', '系统']),
    );
    expect(
      entries.any(
        (item) =>
            item.source == '配置' &&
            item.category == 'nameserver' &&
            item.name == '主 DNS' &&
            item.value == 'https://dns.example/dns-query',
      ),
      isTrue,
    );
    expect(
      entries.any(
        (item) => item.name == 'local.test' && item.value == '127.0.0.1',
      ),
      isTrue,
    );
  });

  test('仅隐藏没有进程和来源的 Mihomo 内部连接', () {
    final internal = _tracker(
      id: 'internal',
      process: '',
      upload: 0,
      metadata: const Metadata(
        destinationIP: '223.5.5.5',
        destinationPort: '443',
        sourcePort: '0',
      ),
    );
    final rejected = _tracker(
      id: 'rejected',
      process: 'syspolicyd',
      upload: 0,
      chains: const ['REJECT'],
    );

    expect(monitorIsInternalTracker(internal), isTrue);
    expect(monitorIsInternalTracker(rejected), isFalse);
  });

  test('不同页面使用可实际筛选的侧栏分类', () {
    final dnsItems = monitorStaticSidebarSections[MonitorPage.dns]!.expand(
      (section) => section.items,
    );
    expect(
      dnsItems,
      containsAll([
        '全部',
        '配置 · nameserver',
        '配置 · hosts',
        '系统 · hosts',
        '运行缓存 · fake-ip',
      ]),
    );
    expect(monitorStaticSidebarSections[MonitorPage.logs]!.first.items, [
      '全部',
      'error',
      'warning',
      'info',
      'debug',
    ]);
    expect(MonitorPage.values.last, MonitorPage.subStore);
    expect(monitorDefaultSidebarFilter(MonitorPage.subStore), isEmpty);
  });

  test('请求和连接分类直接使用 Mihomo TrackerInfo 字段', () {
    final item = _tracker(
      id: 'facet',
      process: 'Bettbox',
      upload: 0,
      metadata: const Metadata(
        process: 'Bettbox',
        sourceIP: '127.0.0.1',
        host: 'example.com',
        network: 'tcp',
      ),
      chains: const ['Proxy', 'GLOBAL'],
      rule: 'DOMAIN-SUFFIX',
    );

    expect(
      monitorTrackerFacetValue(item, MonitorTrackerFacet.process),
      'Bettbox',
    );
    expect(
      monitorTrackerFacetValue(item, MonitorTrackerFacet.source),
      '127.0.0.1',
    );
    expect(
      monitorTrackerFacetValue(item, MonitorTrackerFacet.target),
      'example.com',
    );
    expect(monitorTrackerFacetValue(item, MonitorTrackerFacet.network), 'TCP');
    expect(
      monitorTrackerFacetValue(item, MonitorTrackerFacet.rule),
      'DOMAIN-SUFFIX',
    );
    expect(
      monitorTrackerFacetValue(item, MonitorTrackerFacet.outbound),
      'Proxy',
    );
    expect(
      monitorTrackerFacetValue(item, MonitorTrackerFacet.status, {'facet'}),
      '建立中',
    );
  });

  test('DNS 移动分类能区分配置、Hosts 和运行缓存', () {
    const configured = MonitorDnsEntry(
      source: '配置',
      category: 'nameserver',
      name: '主 DNS',
      value: '1.1.1.1',
      detail: '',
    );
    const hosts = MonitorDnsEntry(
      source: '系统',
      category: 'hosts',
      name: 'localhost',
      value: '127.0.0.1',
      detail: '',
    );
    const runtime = MonitorDnsEntry(
      source: '运行缓存',
      category: 'fake-ip',
      name: 'example.com',
      value: '198.18.0.1',
      detail: '',
    );

    expect(monitorDnsMatchesFilter(configured, '配置 DNS'), isTrue);
    expect(monitorDnsMatchesFilter(hosts, 'Hosts'), isTrue);
    expect(monitorDnsMatchesFilter(runtime, '运行缓存'), isTrue);
    expect(monitorDnsMatchesFilter(runtime, 'Fake-IP'), isTrue);
    expect(monitorDnsMatchesFilter(configured, 'Fake-IP'), isFalse);
  });

  test('连接状态回传按 ID 更新同一条请求且复用已知 App 路径', () {
    const appPath = '/Applications/ChatGPT.app/Contents/Resources/codex';
    final completed = _tracker(id: 'completed', process: 'codex', upload: 1);
    final active = _tracker(
      id: 'active',
      process: 'codex',
      upload: 2,
      metadata: const Metadata(process: 'codex', processPath: appPath),
    );
    final updated = active.copyWith(upload: 3);
    final requests = FixedList<TrackerInfo>(10)
      ..add(completed)
      ..add(active)
      ..addOrReplace(updated, (item) => item.id == updated.id);

    final restored = monitorRestoreProcessPaths(requests.list);

    expect(requests.length, 2);
    expect(requests.list.singleWhere((item) => item.id == 'active').upload, 3);
    expect(
      restored
          .singleWhere((item) => item.id == 'completed')
          .metadata
          .processPath,
      appPath,
    );
  });

  // BETTBOX-CUSTOM: 流量统计时间段、格式化、徽章提取与维度筛选回归。
  test('流量统计时间段精准计算今天、本月与上月（含跨年与闰年）', () {
    final jan = DateTime(2026, 1, 15, 10, 30);
    expect(monitorTrafficDateRange(MonitorTrafficPeriod.today, jan), (
      start: '2026-01-15',
      end: '2026-01-15',
      subtitle: '2026-01-15',
    ));
    expect(monitorTrafficDateRange(MonitorTrafficPeriod.thisMonth, jan), (
      start: '2026-01-01',
      end: '2026-01-15',
      subtitle: '2026-01-01 ~ 01-15',
    ));
    expect(monitorTrafficDateRange(MonitorTrafficPeriod.lastMonth, jan), (
      start: '2025-12-01',
      end: '2025-12-31',
      subtitle: '2025-12-01 ~ 12-31',
    ));

    final marLeap = DateTime(2024, 3, 1);
    expect(monitorTrafficDateRange(MonitorTrafficPeriod.thisMonth, marLeap), (
      start: '2024-03-01',
      end: '2024-03-01',
      subtitle: '2024-03-01',
    ));
    expect(monitorTrafficDateRange(MonitorTrafficPeriod.lastMonth, marLeap), (
      start: '2024-02-01',
      end: '2024-02-29',
      subtitle: '2024-02-01 ~ 02-29',
    ));
  });

  test('流量统计数值格式化、请求计数与策略徽章提取准确', () {
    expect(monitorTrafficBytes(0), '0 B');
    expect(monitorTrafficBytes(530 * 1024), '530 KB');
    expect(monitorTrafficBytes((1.9 * 1024 * 1024).round()), '1.9 MB');
    expect(
      monitorTrafficBytes((2.0 * 1024 * 1024 * 1024).round()),
      '2.00 GB',
    );
    expect(monitorRequestCountLabel(11404), '11,404 个请求');
    expect(monitorRequestCountLabel(0), '0 个请求');

    expect(
      monitorExtractLeadingFlagEmoji('🇯🇵 iKuuu-日本 Y03 | IEPL'),
      '🇯🇵',
    );
    expect(monitorPolicyBadgeText('DIRECT'), 'D');
    expect(monitorPolicyBadgeText('🇯🇵 iKuuu-日本 Y03 | IEPL'), '🇯🇵');
    expect(monitorPolicyBadgeText('香港节点 01'), '香');

    expect(monitorTrafficInterfaceLabel('wifi_ethernet'), 'Wi-Fi / Ethernet');
    expect(monitorTrafficInterfaceLabel('cellular'), '蜂窝网络');
    expect(monitorTrafficInterfaceLabel('vpn'), 'VPN / 隧道');
    expect(monitorTrafficInterfaceLabel('loopback'), '本地回环');
    expect(monitorTrafficInterfaceLabel('other'), '其他接口');

    expect(defaultTrafficStatsProps.enable, isTrue);
    expect(defaultTrafficStatsProps.retentionDays, 62);
    expect(trafficStatsRetentionOptions, containsAll([30, 62, 90]));
  });

  test('流量统计按主机、策略与网络接口维度搜索过滤', () {
    const result = TrafficStatsResult(
      hosts: [
        TrafficStatsItem(name: 'apple.com', down: 1000, up: 10, hits: 18),
        TrafficStatsItem(name: 'wenjian.de', down: 500, up: 5, hits: 9),
      ],
      nodes: [
        TrafficStatsItem(name: 'DIRECT', down: 900, up: 9, hits: 20),
        TrafficStatsItem(name: '🇯🇵 日本 01', down: 600, up: 6, hits: 7),
      ],
      interfaces: [
        TrafficStatsItem(name: 'wifi_ethernet', down: 1200, up: 12, hits: 22),
        TrafficStatsItem(name: 'cellular', down: 300, up: 3, hits: 5),
      ],
    );

    expect(
      monitorTrafficItemsForGroup(
        result,
        MonitorTrafficGroup.host,
        query: 'APPLE',
      ).map((e) => e.name),
      ['apple.com'],
    );
    expect(
      monitorTrafficItemsForGroup(
        result,
        MonitorTrafficGroup.policy,
        query: '日本',
      ).map((e) => e.name),
      ['🇯🇵 日本 01'],
    );
    expect(
      monitorTrafficItemsForGroup(
        result,
        MonitorTrafficGroup.networkInterface,
        query: '蜂窝',
      ).map((e) => e.name),
      ['cellular'],
    );
  });

  // BETTBOX-CUSTOM: 网络面板深度审查发现的缺陷回归验证。
  test('空闲活跃连接不伪造推进最后活跃时间', () {
    final first = DateTime(2026, 12, 8, 14, 0, 0);
    final later = DateTime(2026, 12, 8, 14, 5, 0);
    final item = _tracker(
      id: 'idle',
      process: 'curl',
      upload: 100,
      download: 200,
      start: first,
    );

    final initial = monitorUpdatedActivity(item, now: first, active: true);
    expect(initial, first);
    // 流量未增长、无新 trace 时，活跃连接保持上次活跃时间不变
    expect(
      monitorUpdatedActivity(
        item,
        previousActivity: initial,
        previousTraffic: (upload: 100, download: 200),
        now: later,
        active: true,
      ),
      first,
    );
    // 流量真正增长时推进为最新时间
    expect(
      monitorUpdatedActivity(
        item.copyWith(download: 512),
        previousActivity: initial,
        previousTraffic: (upload: 100, download: 200),
        now: later,
        active: true,
      ),
      later,
    );
  });

  test('协议方法区分 QUIC/HTTPS/HTTP，状态精确匹配 REJECT 且已关闭不再卡建立中', () {
    final quic = _tracker(
      id: 'quic',
      process: 'Chrome',
      upload: 0,
      metadata: const Metadata(
        process: 'Chrome',
        network: 'udp',
        destinationPort: '443',
      ),
    );
    final https = _tracker(
      id: 'https',
      process: 'Chrome',
      upload: 0,
      metadata: const Metadata(
        process: 'Chrome',
        network: 'tcp',
        destinationPort: '443',
      ),
    );
    final udp80 = _tracker(
      id: 'udp80',
      process: 'App',
      upload: 0,
      metadata: const Metadata(
        process: 'App',
        network: 'udp',
        destinationPort: '80',
      ),
    );
    expect(monitorMethodName(quic), 'QUIC');
    expect(monitorMethodName(https), 'HTTPS');
    expect(monitorMethodName(udp80), 'UDP');

    final customNode = _tracker(
      id: 'custom',
      process: 'App',
      upload: 10,
      chains: const ['AntiRejectProxy'],
      metadata: const Metadata(process: 'App', host: 'example.com'),
    );
    expect(
      monitorTrackerStatus(customNode, const {'custom'}),
      MonitorTrackerStatus.connected,
    );

    final closedPending = _tracker(
      id: 'closed-pending',
      process: 'App',
      upload: 0,
      metadata: const Metadata(process: 'App', host: 'example.com'),
      trace: const [
        {
          'timestamp': 1786400000000,
          'stage': 'connect',
          'title': '建立出站',
          'detail': '正在连接',
          'status': 'pending',
        },
      ],
    );
    expect(
      monitorTrackerStatus(closedPending, const {}, const {'closed-pending'}),
      MonitorTrackerStatus.closed,
    );
  });

  test('运行 DNS 观测保留最新记录、支持出站节点筛选，搜索覆盖完整策略链', () {
    final older = _tracker(
      id: 'older',
      process: 'App',
      upload: 0,
      start: DateTime.utc(2026, 12, 8, 10, 0),
      metadata: const Metadata(
        process: 'App',
        host: 'example.com',
        destinationIP: '1.1.1.1',
      ),
    );
    final newer = _tracker(
      id: 'newer',
      process: 'App',
      upload: 0,
      start: DateTime.utc(2026, 12, 8, 12, 0),
      chains: const ['🇯🇵 日本 01', 'AI-Group'],
      outboundRemoteAddress: '203.0.113.5:443',
      metadata: const Metadata(
        process: 'App',
        processPath: '/Applications/Demo.app/Contents/MacOS/Demo',
        host: 'example.com',
        sniffHost: 'cdn.example.com',
        destinationIP: '2.2.2.2',
        dnsMode: DnsMode.fakeIp,
      ),
    );
    // 即使新记录在前、旧记录在后，最终也必须保留最新记录的解析结果
    final dns = monitorRuntimeDnsEntries([newer, older]).single;
    expect(dns.value, '2.2.2.2');

    const nodeDns = MonitorDnsEntry(
      source: '运行缓存',
      category: '出站节点',
      name: 'node.example.com',
      value: '9.9.9.9',
      detail: '代理节点服务器',
    );
    expect(monitorDnsMatchesFilter(nodeDns, '出站节点'), isTrue);
    expect(
      monitorStaticSidebarSections[MonitorPage.dns]!
          .expand((s) => s.items)
          .contains('运行缓存 · 出站节点'),
      isTrue,
    );

    expect(monitorSearchMatchesTracker(newer, 'AI-Group'), isTrue);
    expect(monitorSearchMatchesTracker(newer, 'Demo.app'), isTrue);
    expect(monitorSearchMatchesTracker(newer, '203.0.113.5'), isTrue);
    expect(monitorSearchMatchesTracker(newer, 'cdn.example.com'), isTrue);
  });

  testWidgets('网络面板流量统计页在桌面宽屏与超窄屏下可切换维度、下钻且零溢出', (tester) async {
    final queries = <({String start, String end, String dimension, String target})>[];
    debugMonitorTrafficStatsLoader = ({
      required String start,
      required String end,
      int top = 100,
      String host = '',
      String dimension = '',
      String target = '',
    }) async {
      queries.add((start: start, end: end, dimension: dimension, target: target));
      if (dimension == 'host' && target == 'apple.com') {
        return const TrafficStatsResult(
          up: 41 * 1024,
          down: 951 * 1024 * 1024,
          hits: 18,
          hosts: [
            TrafficStatsItem(
              name: 'apple.com',
              up: 41 * 1024,
              down: 951 * 1024 * 1024,
              hits: 18,
              subs: [
                TrafficStatsItem(
                  name: 'iosapps.itunes.apple.com',
                  up: 41 * 1024,
                  down: 951 * 1024 * 1024,
                  hits: 18,
                ),
              ],
            ),
          ],
        );
      }
      return TrafficStatsResult(
        up: 120 * 1024 * 1024,
        down: 5 * 1024 * 1024 * 1024,
        proxyUp: 18 * 1024 * 1024,
        proxyDown: 1024 * 1024 * 1024,
        hits: 12037,
        since: '2026-11-01',
        series: [
          for (var i = 0; i < 24; i++)
            TrafficStatsPoint(
              label: '$i',
              up: i * 1024 * 1024,
              down: i * 10 * 1024 * 1024,
              hits: i * 10,
            ),
        ],
        hosts: const [
          TrafficStatsItem(
            name: 'apple.com',
            up: 41 * 1024,
            down: 951 * 1024 * 1024,
            hits: 18,
          ),
          TrafficStatsItem(
            name: 'wenjian.de',
            up: 530 * 1024,
            down: 678 * 1024 * 1024,
            hits: 96,
          ),
        ],
        nodes: const [
          TrafficStatsItem(
            name: 'DIRECT',
            up: 102 * 1024 * 1024,
            down: 4 * 1024 * 1024 * 1024,
            hits: 11404,
          ),
          TrafficStatsItem(
            name: '🇯🇵 iKuuu-日本 Y03 | IEPL',
            up: 4 * 1024 * 1024,
            down: 407 * 1024 * 1024,
            hits: 575,
          ),
        ],
        interfaces: const [
          TrafficStatsItem(
            name: 'wifi_ethernet',
            up: 100 * 1024 * 1024,
            down: 4500 * 1024 * 1024,
            hits: 11000,
          ),
          TrafficStatsItem(
            name: 'cellular',
            up: 20 * 1024 * 1024,
            down: 442 * 1024 * 1024,
            hits: 1037,
          ),
        ],
      );
    };
    addTearDown(() => debugMonitorTrafficStatsLoader = null);

    // 1. 桌面宽屏渲染与维度切换 + 下钻详情
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: NetworkMonitorView(
              embedded: true,
              mobile: false,
              initialPage: MonitorPage.traffic,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('流量统计'), findsWidgets);
    expect(find.text('apple.com'), findsOneWidget);
    expect(find.text('18 个请求'), findsOneWidget);

    // 切到策略分组
    await tester.tap(find.text('策略'));
    await tester.pumpAndSettle();
    expect(find.text('DIRECT'), findsOneWidget);
    expect(find.text('11,404 个请求'), findsOneWidget);
    expect(find.text('🇯🇵 iKuuu-日本 Y03 | IEPL'), findsOneWidget);

    // 切到网络接口分组
    await tester.tap(find.text('网络接口'));
    await tester.pumpAndSettle();
    expect(find.text('Wi-Fi / Ethernet'), findsOneWidget);
    expect(find.text('蜂窝网络'), findsOneWidget);

    // 切换时间段：本月 / 上月 / 今天
    await tester.tap(find.text('本月'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('上月'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('今天'));
    await tester.pumpAndSettle();

    // 切回主机并点击下钻
    await tester.tap(find.text('主机'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('apple.com'));
    await tester.pumpAndSettle();
    expect(find.text('子域名明细（1）'), findsOneWidget);
    expect(find.text('iosapps.itunes.apple.com'), findsOneWidget);

    // 关闭弹窗，测试 320px 超窄移动端渲染零溢出
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    tester.view.physicalSize = const Size(320, 680);
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: NetworkMonitorView(
              embedded: true,
              mobile: true,
              initialPage: MonitorPage.traffic,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('apple.com'), findsOneWidget);
    expect(
      queries.any((q) => q.dimension == 'host' && q.target == 'apple.com'),
      isTrue,
    );
    expect(queries.length, greaterThanOrEqualTo(4));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 15));
  });
}
