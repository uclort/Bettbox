import 'dart:async';
import 'package:yaml/yaml.dart';
import 'dart:convert';
import 'dart:io';

import 'package:bett_box/clash/clash.dart';
import 'package:bett_box/common/common.dart' hide ProcessIcon;
import 'package:bett_box/common/external_control.dart';
import 'package:bett_box/models/models.dart';
import 'package:bett_box/providers/providers.dart';
import 'package:bett_box/state.dart';
import 'package:bett_box/views/connection/item.dart';
import 'package:bett_box/widgets/site_icon.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import 'network_monitor_data.dart';

part 'network_monitor_detail.dart';
part 'network_monitor_mobile.dart';
part 'network_monitor_rule.dart';
part 'network_monitor_traffic.dart';

const _monitorSubStoreUrlsKey = 'network_monitor_sub_store_urls';
const _monitorSubStoreApiKeysKey = 'network_monitor_sub_store_api_keys';

Future<Map<String, Object?>> _addMonitorOverrideRule(
  WidgetRef ref,
  Map<String, Object?> arguments,
) async {
  final value = arguments['rule']?.toString().trim() ?? '';
  if (value.isEmpty) throw StateError('规则不能为空');
  // BETTBOX-CUSTOM: 上游 1.19.8 移除了覆写规则的「覆盖原始规则」模式，面板只追加规则。
  final force = arguments['force'] == true;
  final profileId = ref.read(currentProfileIdProvider);
  final profile = ref.read(profilesProvider).getProfile(profileId);
  if (profileId == null || profile == null) throw StateError('当前没有可用配置');

  var rule = profile.overrideData.rule;
  final rules = [...rule.addedRules];
  final duplicate = rules.any((item) => item.value.trim() == value);
  if (duplicate && !force) return {'duplicate': true};
  rules.insert(0, Rule.value(value));
  rule = rule.copyWith(addedRules: rules);
  ref
      .read(profilesProvider.notifier)
      .updateProfile(
        profileId,
        (item) =>
            item.copyWith(overrideData: item.overrideData.copyWith(rule: rule)),
      );
  globalState.appController.setupClashConfigDebounce();
  return {'duplicate': duplicate, 'added': true};
}

Future<Map<String, Object?>> _monitorSubStoreHistory() async {
  final prefs = await preferences.sharedPreferencesCompleter.future;
  return {
    'urls': prefs?.getStringList(_monitorSubStoreUrlsKey) ?? const <String>[],
    'keys':
        prefs?.getStringList(_monitorSubStoreApiKeysKey) ?? const <String>[],
  };
}

Future<void> _saveMonitorSubStoreHistory(String url, String apiKey) async {
  final prefs = await preferences.sharedPreferencesCompleter.future;
  if (prefs == null) return;
  List<String> updated(String key, String value) {
    final values = prefs.getStringList(key) ?? <String>[];
    values.remove(value);
    values.insert(0, value);
    return values.take(10).toList();
  }

  await prefs.setStringList(
    _monitorSubStoreUrlsKey,
    updated(_monitorSubStoreUrlsKey, url),
  );
  await prefs.setStringList(
    _monitorSubStoreApiKeysKey,
    updated(_monitorSubStoreApiKeysKey, apiKey),
  );
}

Future<String> _monitorHttpBody(HttpClientResponse response) =>
    response.transform(utf8.decoder).join();

String _monitorSubStoreError(String body, int statusCode) {
  try {
    final data = normalizeMonitorMap(jsonDecode(body));
    final error = normalizeMonitorMap(data['error'] ?? const {});
    return error['message']?.toString() ?? 'HTTP $statusCode';
  } catch (_) {
    return 'HTTP $statusCode';
  }
}

Future<String> _readMonitorSubStoreScript(String url, String apiKey) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final response = await (await client.getUrl(
      monitorSubStoreFileApiUri(url, apiKey, wholeFile: true),
    )).close();
    final body = await _monitorHttpBody(response);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError(_monitorSubStoreError(body, response.statusCode));
    }
    final payload = normalizeMonitorMap(jsonDecode(body));
    final file = normalizeMonitorMap(payload['data'] ?? const {});
    return file['content']?.toString() ??
        (throw StateError('Sub-Store 文件响应缺少 content'));
  } finally {
    client.close(force: true);
  }
}

Future<void> _writeMonitorSubStoreScript(
  String url,
  String apiKey,
  String script,
) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final request = await client.patchUrl(
      monitorSubStoreFileApiUri(url, apiKey, wholeFile: false),
    );
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode({'content': script}));
    final response = await request.close();
    final body = await _monitorHttpBody(response);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError(_monitorSubStoreError(body, response.statusCode));
    }
  } finally {
    client.close(force: true);
  }
}

Future<Map<String, Object?>> _appendMonitorSubStoreRule(
  Map<String, Object?> arguments,
) async {
  final url = arguments['url']?.toString().trim() ?? '';
  final apiKey = arguments['apiKey']?.toString().trim() ?? '';
  final rule = arguments['rule']?.toString().trim() ?? '';
  if (url.isEmpty || apiKey.isEmpty || rule.isEmpty) {
    throw StateError('文件地址、API Key 和规则不能为空');
  }
  final script = await _readMonitorSubStoreScript(url, apiKey);
  await _writeMonitorSubStoreScript(
    url,
    apiKey,
    monitorAppendSubStoreRule(script, rule),
  );
  await _saveMonitorSubStoreHistory(url, apiKey);
  return {'added': true};
}

Future<Map<String, Object?>> _readMonitorSubStoreRules(
  Map<String, Object?> arguments,
) async {
  final url = arguments['url']?.toString().trim() ?? '';
  final apiKey = arguments['apiKey']?.toString().trim() ?? '';
  if (url.isEmpty || apiKey.isEmpty) {
    throw StateError('文件地址和 API Key 不能为空');
  }
  final rules = monitorReadSubStoreRules(
    await _readMonitorSubStoreScript(url, apiKey),
  );
  await _saveMonitorSubStoreHistory(url, apiKey);
  return {
    'rules': [
      for (final item in rules) {'rule': item.rule, 'note': item.note},
    ],
  };
}

Future<Map<String, Object?>> _replaceMonitorSubStoreRules(
  Map<String, Object?> arguments,
) async {
  final url = arguments['url']?.toString().trim() ?? '';
  final apiKey = arguments['apiKey']?.toString().trim() ?? '';
  final rules = (arguments['rules'] as List? ?? const []).map((item) {
    final value = normalizeMonitorMap(item);
    return (
      rule: value['rule']?.toString().trim() ?? '',
      note: value['note']?.toString().trim() ?? '',
    );
  }).toList();
  if (url.isEmpty || apiKey.isEmpty) {
    throw StateError('文件地址和 API Key 不能为空');
  }
  if (rules.any((item) => item.rule.isEmpty)) throw StateError('规则不能为空');
  final latest = await _readMonitorSubStoreScript(url, apiKey);
  await _writeMonitorSubStoreScript(
    url,
    apiKey,
    monitorReplaceSubStoreRules(latest, rules),
  );
  await _saveMonitorSubStoreHistory(url, apiKey);
  return {'updated': true};
}

String _monitorStatusLabel(MonitorTrackerStatus status) => switch (status) {
  MonitorTrackerStatus.failed => '失败',
  MonitorTrackerStatus.blocked => '已拦截',
  MonitorTrackerStatus.connecting => '建立中',
  MonitorTrackerStatus.connected => '已连接',
  MonitorTrackerStatus.closed => '已结束',
  MonitorTrackerStatus.unknown => '未知',
};

Color _monitorStatusColor(BuildContext context, MonitorTrackerStatus status) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  return switch (status) {
    MonitorTrackerStatus.failed || MonitorTrackerStatus.blocked =>
      dark ? const Color(0xFFFF6B6B) : const Color(0xFFB42318),
    MonitorTrackerStatus.connecting =>
      dark ? const Color(0xFFFFC247) : const Color(0xFF8A5700),
    MonitorTrackerStatus.connected =>
      dark ? const Color(0xFF69D17D) : const Color(0xFF237A3B),
    MonitorTrackerStatus.closed =>
      dark ? const Color(0xFF9E9E9E) : const Color(0xFF6B7280),
    MonitorTrackerStatus.unknown => Theme.of(context).colorScheme.outline,
  };
}

TextSpan _monitorCompactTextSpan(String value, {TextStyle? style}) {
  return TextSpan(text: monitorCompactWhitespace(value), style: style);
}

Widget _compactMonitorText(
  String value, {
  int? maxLines,
  TextOverflow? overflow,
}) => Text.rich(
  _monitorCompactTextSpan(value),
  maxLines: maxLines,
  overflow: overflow,
);

Future<void> openNetworkMonitorWindow() => networkMonitorProcess.open();

Future<List<Map<String, Object?>>> _readMonitorDnsSnapshot(
  WidgetRef ref,
) async {
  final runtimeConfig = await globalState.getRuntimeConfigContent(
    patchConfig: ref.read(patchClashConfigProvider),
  );
  var systemHosts = '';
  if (system.isMacOS || system.isLinux) {
    final file = File('/etc/hosts');
    if (await file.exists()) systemHosts = await file.readAsString();
  }
  return monitorConfiguredDnsEntries(
    Map<String, dynamic>.from(loadYaml(runtimeConfig) as Map),
    systemHosts,
  ).map((item) => item.toJson()).toList();
}

Future<void> runNetworkMonitorProcess() async {
  await windowManager.ensureInitialized();
  await windowManager.setTitleBarStyle(TitleBarStyle.normal);
  if (system.isWindows) {
    await windowManager.setIcon(
      '${appPath.appDirPath}/data/flutter_assets/assets/images/network_monitor_icon.ico',
    );
  } else if (system.isLinux) {
    await windowManager.setIcon(
      '${appPath.appDirPath}/data/flutter_assets/assets/images/network_monitor_icon.png',
    );
  }
  const options = WindowOptions(
    size: Size(1280, 760),
    minimumSize: Size(900, 560),
    center: true,
    title: 'Bettbox 网络面板',
    titleBarStyle: TitleBarStyle.normal,
  );
  unawaited(
    windowManager.waitUntilReadyToShow(options, () async {
      await windowManager.setPreventClose(true);
      await windowManager.show();
      await windowManager.focus();
    }),
  );
  stdin.transform(utf8.decoder).transform(const LineSplitter()).listen((
    command,
  ) {
    if (command == 'show') {
      unawaited(() async {
        await windowManager.show();
        await windowManager.focus();
      }());
    } else if (command == 'exit') {
      exit(0);
    }
  }, onDone: () => exit(0));
  runApp(const ProviderScope(child: NetworkMonitorApp()));
}

class NetworkMonitorHost extends ConsumerStatefulWidget {
  final Widget child;

  const NetworkMonitorHost({super.key, required this.child});

  @override
  ConsumerState<NetworkMonitorHost> createState() => _NetworkMonitorHostState();
}

class _NetworkMonitorHostState extends ConsumerState<NetworkMonitorHost> {
  final _snapshotReader = NetworkMonitorSnapshotReader();
  ProviderSubscription<List<TrackerInfo>>? _requestsSubscription;
  ProviderSubscription<Log?>? _logsSubscription;
  bool _historyLoaded = false;

  @override
  void initState() {
    super.initState();
    clashCore.startTrackRequests(this);
    clashCore.startLog(this);
    ExternalControl.setNetworkMonitorHandler(_handleMethodCall);
    _requestsSubscription = ref.listenManual(
      requestsProvider.select((state) => state.list),
      (_, _) => unawaited(_notifyDataChanged()),
    );
    _logsSubscription = ref.listenManual(
      logsProvider.select(
        (state) => state.list.isEmpty ? null : state.list.last,
      ),
      (_, _) => unawaited(_notifyDataChanged()),
    );
  }

  Future<void> _notifyDataChanged() async {
    await ExternalControl.notifyNetworkMonitorChanged();
  }

  @override
  void dispose() {
    _requestsSubscription?.close();
    _logsSubscription?.close();
    clashCore.stopTrackRequests(this);
    clashCore.stopLog(this);
    ExternalControl.setNetworkMonitorHandler(null);
    super.dispose();
  }

  Future<Map<String, Object?>> _snapshot() async {
    if (!_historyLoaded) {
      final requests = await clashCore.getRequests();
      final logs = await clashCore.getLogs();
      if (!mounted) return {};
      ref.read(requestsProvider.notifier).addRequests(requests);
      ref.read(logsProvider.notifier).mergeHistory(logs);
      _historyLoaded = true;
    }
    return _snapshotReader.read(
      requests: ref.read(requestsProvider).list,
      logs: ref.read(logsProvider).list,
    );
  }

  Future<Object?> _handleMethodCall(String method, Object? arguments) async {
    switch (method) {
      case 'snapshot':
        return _snapshot();
      case 'connectionsSnapshot':
        final connections = await clashCore.getConnections();
        return connections?.map(monitorTrackerToJson).toList();
      case 'dnsSnapshot':
        return _readMonitorDnsSnapshot(ref);
      case 'countryCode':
        return (await clashCore.getCountryCode(
              arguments as String,
            ))?.countryCode ??
            '';
      case 'rulePolicies':
        return monitorRulePolicies(ref.read(groupsProvider));
      case 'addOverrideRule':
        return _addMonitorOverrideRule(ref, normalizeMonitorMap(arguments));
      case 'subStoreRuleHistory':
        return _monitorSubStoreHistory();
      case 'appendSubStoreRule':
        return _appendMonitorSubStoreRule(normalizeMonitorMap(arguments));
      case 'readSubStoreRules':
        return _readMonitorSubStoreRules(normalizeMonitorMap(arguments));
      case 'replaceSubStoreRules':
        return _replaceMonitorSubStoreRules(normalizeMonitorMap(arguments));
      case 'flushDnsCache':
        return await clashCore.flushDnsCache() && await clashCore.flushFakeIP();
      // BETTBOX-CUSTOM: 为桌面独立网络面板暴露流量统计查询、清空与配置接口。
      case 'trafficStats':
        final query = normalizeMonitorMap(arguments ?? const {});
        final result = await clashCore.getTrafficStats(
          start: query['start']?.toString() ?? '',
          end: query['end']?.toString() ?? '',
          top: (query['top'] as num?)?.toInt() ?? 100,
          host: query['host']?.toString() ?? '',
          dimension: query['dimension']?.toString() ?? '',
          target: query['target']?.toString() ?? '',
        );
        return result.toJson();
      case 'clearTrafficStats':
        await clashCore.clearTrafficStats();
        return true;
      case 'trafficStatsConfig':
        return ref.read(trafficStatsSettingProvider).toJson();
      case 'updateTrafficStatsConfig':
        final next = TrafficStatsProps.fromJson(
          normalizeMonitorMap(arguments ?? const {}),
        );
        ref
            .read(trafficStatsSettingProvider.notifier)
            .updateState((_) => next);
        return ref.read(trafficStatsSettingProvider).toJson();
      case 'clearRequests':
        clashCore.clearRequests();
        ref.read(requestsProvider.notifier).clearRequests();
        return true;
      case 'clearLogs':
        clashCore.clearLogs();
        ref.read(logsProvider.notifier).clearLogs();
        return true;
      case 'closeConnection':
        clashCore.closeConnection(arguments as String);
        return true;
      case 'closeConnections':
        return clashCore.closeConnections();
      default:
        throw UnsupportedError('未知网络面板方法：$method');
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class NetworkMonitorApp extends StatefulWidget {
  const NetworkMonitorApp({super.key});

  @override
  State<NetworkMonitorApp> createState() => _NetworkMonitorAppState();
}

class _NetworkMonitorAppState extends State<NetworkMonitorApp>
    with WindowListener {
  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    super.dispose();
  }

  @override
  void onWindowClose() => exit(0);

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF0A84FF);
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Bettbox 网络面板',
      themeMode: ThemeMode.system,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: seed),
        fontFamily: 'HarmonyOS_Sans',
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(
          seedColor: seed,
          brightness: Brightness.dark,
        ),
        fontFamily: 'HarmonyOS_Sans',
      ),
      home: const NetworkMonitorView(),
    );
  }
}

class NetworkMonitorView extends ConsumerStatefulWidget {
  final bool embedded;
  final bool mobile;
  final MonitorPage initialPage;

  const NetworkMonitorView({
    super.key,
    this.embedded = false,
    this.mobile = false,
    this.initialPage = MonitorPage.requests,
  });

  @override
  ConsumerState<NetworkMonitorView> createState() => _NetworkMonitorViewState();
}

class _NetworkMonitorViewState extends ConsumerState<NetworkMonitorView> {
  static const _detailHeightPreferenceKey = 'networkMonitor.detailHeight';
  final _snapshotReader = NetworkMonitorSnapshotReader();
  Timer? _fallbackTimer;
  Timer? _connectionsTimer;
  Timer? _eventRefreshTimer;
  StreamSubscription<void>? _networkMonitorSubscription;
  ProviderSubscription<List<TrackerInfo>>? _requestsSubscription;
  ProviderSubscription<Log?>? _logsSubscription;
  List<TrackerInfo> _requests = const [], _connections = const [];
  List<MonitorLog> _logs = const [];
  List<MonitorDnsEntry> _dnsSources = const [];
  MonitorPage _page = MonitorPage.requests;
  MonitorTrackerFacet _trackerFacet = MonitorTrackerFacet.process;
  MonitorSort _sort = MonitorSort.defaultSort;
  MonitorSortDirection _sortDirection = MonitorSortDirection.descending;
  // BETTBOX-CUSTOM: 流量统计页状态与受控搜索框、移动端详情实时通知器。
  MonitorTrafficPeriod _trafficPeriod = MonitorTrafficPeriod.today;
  MonitorTrafficGroup _trafficGroup = MonitorTrafficGroup.host;
  TrafficStatsResult? _trafficStats;
  TrafficStatsProps _trafficConfig = defaultTrafficStatsProps;
  bool _trafficLoading = false;
  String? _trafficError;
  int _trafficSerial = 0;
  TrackerInfo? _selected;
  String? _trackerFilter;
  String _sidebarFilter = '';
  String _query = '';
  final _queryController = TextEditingController();
  final _detailSyncNotifier = ValueNotifier<int>(0);
  int _detailTab = 0;
  double _detailHeight = 260;
  DateTime? _dnsCacheClearedAt;
  bool _loading = false;
  bool _connectionsLoading = false;
  bool _dnsLoading = false;
  bool _refreshPending = false;
  String? _error;
  final _detailScrollController = ScrollController();
  final Map<String, Future<String>> _countryCodes = {};
  final Map<String, DateTime> _lastActivityAt = {};
  final Map<String, DateTime> _closedAt = {};
  final Map<String, ({int upload, int download})> _lastTraffic = {};
  Map<String, TrackerInfo> _previousRawConnections = const {};
  DateTime? _connectionsSnapshotAt;
  int _connectionsSeq = 0;
  int _appliedConnectionsSeq = 0;

  @override
  void initState() {
    super.initState();
    _page = widget.initialPage;
    _sidebarFilter = monitorDefaultSidebarFilter(_page);
    unawaited(_restorePreferences());
    if (widget.embedded) {
      clashCore.startTrackRequests(this);
      clashCore.startLog(this);
      unawaited(
        _loadHistory().catchError((Object error) {
          commonPrint.warn('网络面板历史读取失败：$error');
        }),
      );
      _requestsSubscription = ref.listenManual(
        requestsProvider.select((state) => state.list),
        (_, _) => _handleDataChanged(),
      );
      _logsSubscription = ref.listenManual(
        logsProvider.select(
          (state) => state.list.isEmpty ? null : state.list.last,
        ),
        (_, _) => _handleDataChanged(),
      );
    } else {
      _networkMonitorSubscription = ExternalControl.networkMonitorChanges
          .listen((_) => _handleDataChanged());
    }
    unawaited(_refresh());
    if (_page == MonitorPage.dns) unawaited(_refreshDnsSources());
    if (_page == MonitorPage.traffic) unawaited(_refreshTrafficStats());
    _fallbackTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_page == MonitorPage.traffic) {
        if (_trafficPeriod == MonitorTrafficPeriod.today) {
          unawaited(_refreshTrafficStats(silent: true));
        }
        return;
      }
      if (_page == MonitorPage.subStore) return;
      unawaited(_refresh());
    });
    _connectionsTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (_page == MonitorPage.requests ||
          _page == MonitorPage.connections) {
        unawaited(_refreshConnections());
      }
    });
  }

  void _handleDataChanged() {
    if (_page == MonitorPage.traffic || _page == MonitorPage.subStore) return;
    if (_eventRefreshTimer?.isActive == true) return;
    _eventRefreshTimer = Timer(
      const Duration(milliseconds: 250),
      () => unawaited(_refresh()),
    );
  }

  void _setQueryText(String value) {
    _query = value;
    if (_queryController.text != value) {
      _queryController.value = TextEditingValue(
        text: value,
        selection: TextSelection.collapsed(offset: value.length),
      );
    }
  }

  Future<void> _loadHistory() async {
    final requests = await clashCore.getRequests();
    final logs = await clashCore.getLogs();
    if (!mounted) return;
    ref.read(requestsProvider.notifier).addRequests(requests);
    ref.read(logsProvider.notifier).mergeHistory(logs);
    await _refresh();
  }

  void _update(VoidCallback change) => setState(change);

  Future<void> _restorePreferences() async {
    final prefs = await preferences.sharedPreferencesCompleter.future;
    if (!mounted || prefs == null) return;
    final detailHeight = prefs.getDouble(_detailHeightPreferenceKey);
    if (detailHeight != null) setState(() => _detailHeight = detailHeight);
  }

  void _saveDetailHeight() {
    unawaited(() async {
      final prefs = await preferences.sharedPreferencesCompleter.future;
      await prefs?.setDouble(_detailHeightPreferenceKey, _detailHeight);
    }());
  }

  @override
  void dispose() {
    if (widget.embedded) {
      clashCore.stopTrackRequests(this);
      clashCore.stopLog(this);
    }
    _networkMonitorSubscription?.cancel();
    _requestsSubscription?.close();
    _logsSubscription?.close();
    _fallbackTimer?.cancel();
    _connectionsTimer?.cancel();
    _eventRefreshTimer?.cancel();
    _queryController.dispose();
    _detailSyncNotifier.dispose();
    _detailScrollController.dispose();
    super.dispose();
  }

  // BETTBOX-CUSTOM: 视图层统一维护唯一连接快照与时间戳基准，避免 snapshot 与 connectionsSnapshot 两套速度互相覆写跳变。
  List<TrackerInfo> _attachUnifiedLiveSpeeds(
    List<TrackerInfo> rawConnections,
    DateTime now,
  ) {
    final elapsed = _connectionsSnapshotAt == null
        ? Duration.zero
        : now.difference(_connectionsSnapshotAt!);
    final withSpeed = monitorAttachLiveSpeeds(
      rawConnections,
      _previousRawConnections,
      elapsed,
    );
    _previousRawConnections = {
      for (final item in rawConnections) item.id: item,
    };
    _connectionsSnapshotAt = now;
    return withSpeed;
  }

  Future<void> _refresh() async {
    if (_loading) {
      _refreshPending = true;
      return;
    }
    _loading = true;
    final connSeq = ++_connectionsSeq;
    try {
      final raw = widget.embedded
          ? await _snapshotReader.read(
              requests: ref.read(requestsProvider).list,
              logs: ref.read(logsProvider).list,
            )
          : await ExternalControl.request('snapshot');
      if (!mounted || raw == null) return;
      final map = normalizeMonitorMap(raw);
      var requests = (map['requests'] as List? ?? const [])
          .map((item) => TrackerInfo.fromJson(normalizeMonitorMap(item)))
          .toList();
      var connections = (map['connections'] as List? ?? const [])
          .map((item) => TrackerInfo.fromJson(normalizeMonitorMap(item)))
          .toList();
      final trackers = monitorRestoreProcessPaths([
        ...requests,
        ...connections,
      ]);
      requests = trackers.take(requests.length).toList();
      connections = trackers.skip(requests.length).toList();
      final logs = (map['logs'] as List? ?? const [])
          .map(MonitorLog.fromJson)
          .toList();
      final acceptConnections = connSeq >= _appliedConnectionsSeq;
      final effectiveConnections = acceptConnections
          ? _attachUnifiedLiveSpeeds(connections, DateTime.now())
          : _connections;
      final previousActiveIds = _connections.map((item) => item.id).toSet();
      final liveIds = {
        for (final item in [...requests, ...effectiveConnections]) item.id,
      };
      _lastActivityAt.removeWhere((id, _) => !liveIds.contains(id));
      _closedAt.removeWhere((id, _) => !liveIds.contains(id));
      _lastTraffic.removeWhere((id, _) => !liveIds.contains(id));
      final now = DateTime.now();
      if (acceptConnections) _appliedConnectionsSeq = connSeq;
      setState(() {
        _trackActivity(requests);
        if (acceptConnections) {
          _trackActivity(effectiveConnections, active: true);
          _trackClosed(previousActiveIds, effectiveConnections, now);
          _connections = effectiveConnections;
        }
        _requests = requests;
        _logs = logs;
        _selected = monitorUpdatedSelection(
          _selected,
          requests,
          effectiveConnections,
        );
        _error = null;
      });
      _detailSyncNotifier.value++;
    } catch (error) {
      if (mounted) setState(() => _error = '读取数据失败：$error');
    } finally {
      _loading = false;
      if (_refreshPending && mounted) {
        _refreshPending = false;
        unawaited(_refresh());
      }
    }
  }

  Future<void> _refreshConnections() async {
    if (_connectionsLoading) return;
    _connectionsLoading = true;
    final connSeq = ++_connectionsSeq;
    try {
      final raw = widget.embedded
          ? await clashCore.getConnections()
          : await ExternalControl.request('connectionsSnapshot');
      if (!mounted || raw == null || connSeq < _appliedConnectionsSeq) return;
      final connections = widget.embedded
          ? raw as List<TrackerInfo>
          : (raw as List)
                .map((item) => TrackerInfo.fromJson(normalizeMonitorMap(item)))
                .toList();
      final trackers = monitorRestoreProcessPaths([
        ..._requests,
        ...connections,
      ]);
      final resolvedConnections = trackers.skip(_requests.length).toList();
      final previousActiveIds = _connections.map((item) => item.id).toSet();
      final now = DateTime.now();
      final withSpeed = _attachUnifiedLiveSpeeds(resolvedConnections, now);
      _appliedConnectionsSeq = connSeq;
      setState(() {
        _trackActivity(withSpeed, active: true);
        _trackClosed(previousActiveIds, withSpeed, now);
        _connections = withSpeed;
        _selected = monitorUpdatedSelection(
          _selected,
          _requests,
          withSpeed,
        );
      });
      _detailSyncNotifier.value++;
    } catch (error) {
      if (mounted) setState(() => _error = '读取活动连接失败：$error');
    } finally {
      _connectionsLoading = false;
    }
  }

  void _trackClosed(
    Set<String> previous,
    Iterable<TrackerInfo> current,
    DateTime now,
  ) {
    final active = current.map((item) => item.id).toSet();
    for (final id in previous.difference(active)) {
      _closedAt.putIfAbsent(id, () => now);
    }
    _closedAt.removeWhere((id, _) => active.contains(id));
  }

  void _trackActivity(Iterable<TrackerInfo> items, {bool active = false}) {
    final now = DateTime.now();
    for (final item in items) {
      final nextActivity = monitorUpdatedActivity(
        item,
        previousActivity: _lastActivityAt[item.id],
        previousTraffic: _lastTraffic[item.id],
        now: now,
        active: active,
      );
      if (nextActivity != null) _lastActivityAt[item.id] = nextActivity;
      _lastTraffic[item.id] = (
        upload: item.upload,
        download: item.download,
      );
    }
  }

  Future<bool> _invoke(String method, [Object? arguments]) async {
    try {
      if (widget.embedded) {
        switch (method) {
          case 'clearRequests':
            clashCore.clearRequests();
            ref.read(requestsProvider.notifier).clearRequests();
          case 'clearLogs':
            clashCore.clearLogs();
            ref.read(logsProvider.notifier).clearLogs();
          case 'closeConnection':
            clashCore.closeConnection(arguments as String);
          case 'closeConnections':
            await clashCore.closeConnections();
          case 'flushDnsCache':
            if (!await clashCore.flushDnsCache() ||
                !await clashCore.flushFakeIP()) {
              throw StateError('清除 DNS 缓存失败');
            }
        }
      } else {
        await ExternalControl.request(method, arguments);
      }
      await _refresh();
      return true;
    } catch (error) {
      if (mounted) setState(() => _error = '操作失败：$error');
      return false;
    }
  }

  Future<String> _lookupCountryCode(String ip) {
    return _countryCodes.putIfAbsent(ip, () async {
      try {
        if (widget.embedded) {
          return (await clashCore.getCountryCode(ip))?.countryCode ?? '';
        }
        return (await ExternalControl.request('countryCode', ip))?.toString() ??
            '';
      } catch (_) {
        return '';
      }
    });
  }

  Future<void> _refreshDnsSources() async {
    if (_dnsLoading) return;
    _dnsLoading = true;
    try {
      final raw = widget.embedded
          ? await _readMonitorDnsSnapshot(ref)
          : await ExternalControl.request('dnsSnapshot');
      if (!mounted || raw == null) return;
      final list = raw as List;
      setState(() {
        _dnsSources = list.map(MonitorDnsEntry.fromJson).toList();
        _error = null;
      });
    } catch (error) {
      if (mounted) setState(() => _error = '读取 DNS 配置失败：$error');
    } finally {
      _dnsLoading = false;
    }
  }

  Future<void> _reload() async {
    if (_page == MonitorPage.traffic) {
      await _refreshTrafficStats();
      return;
    }
    await _refresh();
    if (_page == MonitorPage.dns) await _refreshDnsSources();
  }

  Set<String> get _closedIds => _closedAt.keys.toSet();

  // BETTBOX-CUSTOM: 请求页统一返回合并实时连接后的列表，确保侧边栏、筛选与主列表一致。
  List<TrackerInfo> get _pageTrackers => switch (_page) {
    MonitorPage.connections => _connections,
    MonitorPage.requests => monitorMergeLiveTrackers(_requests, _connections),
    _ => _requests,
  };

  List<TrackerInfo> get _allTrackers {
    final values = <String, TrackerInfo>{};
    for (final item in [..._requests, ..._connections]) {
      values[item.id] = item;
    }
    return values.values
        .where((item) => !monitorIsInternalTracker(item))
        .toList();
  }

  List<TrackerInfo> get _visibleTrackers {
    final activeIds = _connections.map((item) => item.id).toSet();
    final closedIds = _closedIds;
    final filtered = _pageTrackers.where((item) {
      if (monitorIsInternalTracker(item)) return false;
      final sideValue = monitorTrackerFacetValue(
        item,
        _trackerFacet,
        activeIds,
        closedIds,
      );
      if (_trackerFilter != null && sideValue != _trackerFilter) return false;
      return monitorSearchMatchesTracker(item, _query);
    }).toList();
    return monitorSortTrackers(
      filtered,
      _sort,
      direction: _sortDirection,
      activeIds: activeIds,
      lastActivity: _lastActivityAt,
    );
  }

  void _toggleSortDirection() {
    setState(
      () => _sortDirection =
          _sortDirection == MonitorSortDirection.descending
          ? MonitorSortDirection.ascending
          : MonitorSortDirection.descending,
    );
  }

  Map<String, ({TrackerInfo sample, int count})> get _sidebarTrackers {
    final values = <String, ({TrackerInfo sample, int count})>{};
    final activeIds = _connections.map((item) => item.id).toSet();
    final closedIds = _closedIds;
    for (final item in _pageTrackers) {
      if (monitorIsInternalTracker(item)) continue;
      final value = monitorTrackerFacetValue(
        item,
        _trackerFacet,
        activeIds,
        closedIds,
      );
      if (value.isEmpty) continue;
      final existing = values[value];
      final currentPath = existing?.sample.metadata.processPath ?? '';
      final nextPath = item.metadata.processPath;
      final sample =
          existing == null ||
              (currentPath.isEmpty && nextPath.isNotEmpty) ||
              (!currentPath.toLowerCase().contains('.app/') &&
                  nextPath.toLowerCase().contains('.app/'))
          ? item
          : existing.sample;
      values[value] = (sample: sample, count: (existing?.count ?? 0) + 1);
    }
    return Map.fromEntries(
      values.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
    );
  }

  List<MonitorDnsEntry> get _runtimeDnsEntries {
    return monitorRuntimeDnsEntries(
      _allTrackers.where(
        (item) =>
            _dnsCacheClearedAt == null ||
            item.start.isAfter(_dnsCacheClearedAt!),
      ),
    );
  }

  List<MonitorDnsEntry> get _dnsEntries => [
    ..._dnsSources,
    ..._runtimeDnsEntries,
  ];

  @override
  Widget build(BuildContext context) {
    if (widget.mobile) {
      return Column(
        children: [
          _buildTopBar(context),
          const Divider(height: 1),
          Expanded(child: _buildMobileMonitor(context)),
        ],
      );
    }
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final hideChrome =
                _page == MonitorPage.subStore || _page == MonitorPage.traffic;
            final needInlineSearch =
                constraints.maxWidth < 760 && _page != MonitorPage.subStore;
            final content = Column(
              children: [
                if (_error != null && _page != MonitorPage.traffic)
                  _buildError(context),
                if (needInlineSearch) _buildMobileSearch(context),
                Expanded(child: _buildMobilePage(context)),
                if (!hideChrome) _buildActionBar(context),
                if (_selected != null && !hideChrome) _buildDetail(context),
              ],
            );
            return Column(
              children: [
                _buildTopBar(context),
                const Divider(height: 1),
                Expanded(
                  child: constraints.maxWidth < 720 || hideChrome
                      ? content
                      : Row(
                          children: [
                            _buildSidebar(context),
                            const VerticalDivider(width: 1),
                            Expanded(child: content),
                          ],
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildTopBar(BuildContext context) {
    const labels = {
      MonitorPage.requests: '最近请求',
      MonitorPage.connections: '活动连接',
      MonitorPage.traffic: '流量统计',
      MonitorPage.dns: 'DNS',
      MonitorPage.logs: '日志',
      MonitorPage.subStore: 'Sub-Store',
    };
    return LayoutBuilder(
      builder: (context, constraints) {
        final searchWidth = constraints.maxWidth >= 980
            ? 220.0
            : constraints.maxWidth >= 760
            ? 168.0
            : 0.0;
        return SizedBox(
          height: 56,
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      const SizedBox(width: 16),
                      for (final page in MonitorPage.values)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: TextButton(
                            style: TextButton.styleFrom(
                              backgroundColor: _page == page
                                  ? Theme.of(
                                      context,
                                    ).colorScheme.secondaryContainer
                                  : null,
                              foregroundColor: _page == page
                                  ? Theme.of(
                                      context,
                                    ).colorScheme.onSecondaryContainer
                                  : Theme.of(context).colorScheme.onSurface,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                              ),
                            ),
                            onPressed: () {
                              setState(() {
                                _page = page;
                                _selected = null;
                                _trackerFilter = null;
                                _setQueryText('');
                                _sidebarFilter = monitorDefaultSidebarFilter(
                                  page,
                                );
                              });
                              if (page == MonitorPage.dns) {
                                unawaited(_refreshDnsSources());
                              } else if (page == MonitorPage.traffic) {
                                unawaited(_refreshTrafficStats());
                              } else if (page != MonitorPage.subStore) {
                                unawaited(_refresh());
                              }
                            },
                            child: Text(labels[page]!),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (!widget.mobile &&
                  searchWidth > 0 &&
                  _page != MonitorPage.subStore)
                Align(
                  alignment: Alignment.center,
                  child: SizedBox(
                    width: searchWidth,
                    height: 36,
                    child: TextField(
                      controller: _queryController,
                      maxLines: 1,
                      textAlignVertical: TextAlignVertical.center,
                      onChanged: (value) => setState(() => _query = value),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: _page == MonitorPage.traffic
                            ? '筛选${monitorTrafficGroupLabel(_trafficGroup)}'
                            : '搜索',
                        prefixIcon: const Icon(Icons.search, size: 19),
                        prefixIconConstraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 32,
                        ),
                        suffixIcon: _query.isEmpty
                            ? null
                            : IconButton(
                                tooltip: '清空搜索',
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                  minWidth: 28,
                                  minHeight: 28,
                                ),
                                onPressed: () =>
                                    setState(() => _setQueryText('')),
                                icon: const Icon(Icons.close, size: 16),
                              ),
                        contentPadding: const EdgeInsets.symmetric(vertical: 8),
                        filled: true,
                        fillColor: Theme.of(
                          context,
                        ).colorScheme.surfaceContainerLow,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(18),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                ),
              if (_page == MonitorPage.requests ||
                  _page == MonitorPage.connections)
                PopupMenuButton<MonitorSort>(
                  tooltip: _sort == MonitorSort.defaultSort
                      ? '默认排序：活动连接优先，再按总速度、累计总流量、最后活跃降序'
                      : '排序：${monitorSortLabel(_sort)}',
                  initialValue: _sort,
                  onSelected: (value) => setState(() {
                    _sort = value;
                    if (value == MonitorSort.defaultSort) {
                      _sortDirection = MonitorSortDirection.descending;
                    }
                  }),
                  itemBuilder: (context) => [
                    for (final sort in MonitorSort.values)
                      PopupMenuItem(
                        value: sort,
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            _sort == sort
                                ? Icons.radio_button_checked
                                : Icons.radio_button_unchecked,
                            size: 20,
                          ),
                          title: Text(
                            sort == MonitorSort.defaultSort
                                ? '${monitorSortLabel(sort)}（活动连接优先）'
                                : monitorSortLabel(sort),
                          ),
                        ),
                      ),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.sort, size: 20),
                        const SizedBox(width: 4),
                        Text(monitorSortLabel(_sort)),
                        const Icon(Icons.arrow_drop_down),
                      ],
                    ),
                  ),
                ),
              if (_page == MonitorPage.requests ||
                  _page == MonitorPage.connections)
                Tooltip(
                  message: _sort == MonitorSort.defaultSort
                      ? '默认排序固定为降序（数值大或时间新在前）'
                      : '当前为${monitorSortDirectionLabel(_sortDirection)}，点击切换',
                  child: TextButton.icon(
                    onPressed: _sort == MonitorSort.defaultSort
                        ? null
                        : _toggleSortDirection,
                    icon: Icon(
                      _sortDirection == MonitorSortDirection.descending
                          ? Icons.arrow_downward
                          : Icons.arrow_upward,
                      size: 18,
                    ),
                    label: Text(
                      monitorSortDirectionLabel(_sortDirection),
                    ),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                ),
              const SizedBox(width: 16),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSidebar(BuildContext context) {
    if (_page != MonitorPage.requests && _page != MonitorPage.connections) {
      return _buildStaticSidebar(context);
    }
    final facetLabel = monitorTrackerFacetLabel(_trackerFacet);
    return Container(
      width: 220,
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Mihomo 字段', style: Theme.of(context).textTheme.labelMedium),
          DropdownButton<MonitorTrackerFacet>(
            value: _trackerFacet,
            isExpanded: true,
            items: [
              for (final facet in MonitorTrackerFacet.values)
                DropdownMenuItem(
                  value: facet,
                  child: Text(monitorTrackerFacetLabel(facet)),
                ),
            ],
            onChanged: (value) {
              if (value == null) return;
              setState(() {
                _trackerFacet = value;
                _trackerFilter = null;
              });
            },
          ),
          const SizedBox(height: 8),
          Text(facetLabel, style: Theme.of(context).textTheme.labelMedium),
          const SizedBox(height: 6),
          _sidebarButton(
            context,
            label: '全部$facetLabel',
            selected: _trackerFilter == null,
            leading: _trackerFacetIcon(),
            onTap: () => setState(() => _trackerFilter = null),
          ),
          const SizedBox(height: 10),
          Expanded(child: _buildTrackerSidebarList(context)),
        ],
      ),
    );
  }

  Widget _buildTrackerSidebarList(BuildContext context) {
    final entries = _sidebarTrackers.entries.toList();
    return ListView.builder(
      itemCount: entries.length,
      itemExtent: 42,
      itemBuilder: (context, index) {
        final entry = entries[index];
        final data = entry.value;
        return _sidebarButton(
          context,
          label: entry.key,
          count: data.count,
          selected: _trackerFilter == entry.key,
          leading: _trackerFacetIcon(data.sample),
          onTap: () => setState(() => _trackerFilter = entry.key),
        );
      },
    );
  }

  Widget _trackerFacetIcon([TrackerInfo? item]) {
    // BETTBOX-CUSTOM: 全桌面平台复用 ConnectionProcessIcon，不再仅限 macOS。
    if (_trackerFacet == MonitorTrackerFacet.process && item != null) {
      return ConnectionProcessIcon(
        key: ValueKey('${item.metadata.process}\n${item.metadata.processPath}'),
        process: item.metadata.process,
        processPath: item.metadata.processPath,
        size: 20,
      );
    }
    final icon = switch (_trackerFacet) {
      MonitorTrackerFacet.process => Icons.apps_outlined,
      MonitorTrackerFacet.source => Icons.lan_outlined,
      MonitorTrackerFacet.target => Icons.language_outlined,
      MonitorTrackerFacet.network => Icons.swap_horiz_outlined,
      MonitorTrackerFacet.rule => Icons.rule_outlined,
      MonitorTrackerFacet.outbound => Icons.alt_route_outlined,
      MonitorTrackerFacet.status => Icons.circle_outlined,
    };
    return Icon(icon, size: 18);
  }

  Widget _buildStaticSidebar(BuildContext context) {
    final sections = monitorStaticSidebarSections[_page] ?? const [];
    return Container(
      width: 220,
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      padding: const EdgeInsets.all(12),
      child: ListView(
        children: [
          for (
            var sectionIndex = 0;
            sectionIndex < sections.length;
            sectionIndex++
          ) ...[
            if (sectionIndex > 0) const SizedBox(height: 12),
            if (sections[sectionIndex].title.isNotEmpty) ...[
              Text(
                sections[sectionIndex].title,
                style: Theme.of(context).textTheme.labelMedium,
              ),
              const SizedBox(height: 6),
            ],
            for (final item in sections[sectionIndex].items)
              _sidebarButton(
                context,
                label: item,
                selected: _sidebarFilter == item,
                onTap: () => setState(() => _sidebarFilter = item),
              ),
          ],
        ],
      ),
    );
  }

  Widget _sidebarButton(
    BuildContext context, {
    required String label,
    required bool selected,
    required VoidCallback onTap,
    Widget? leading,
    int? count,
  }) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: selected
              ? BorderSide(color: colors.primary)
              : BorderSide.none,
        ),
        child: ListTile(
          dense: true,
          minTileHeight: 38,
          contentPadding: const EdgeInsets.symmetric(horizontal: 8),
          leading: leading,
          title: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: selected ? colors.primary : colors.onSurface,
            ),
          ),
          trailing: count == null
              ? null
              : Text(
                  '$count',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: selected ? colors.primary : colors.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
          onTap: onTap,
        ),
      ),
    );
  }

  Widget _buildError(BuildContext context) {
    return MaterialBanner(
      content: Text(_error!),
      actions: [TextButton(onPressed: _reload, child: const Text('重试'))],
    );
  }

  void _selectTracker(TrackerInfo item) => setState(() {
    _selected = item;
    _detailTab = 0;
  });

  Color _logColor(String level) => switch (level) {
    'error' => Colors.red,
    'warning' => Colors.orange,
    'debug' => Colors.blueGrey,
    _ => Colors.blue,
  };

  bool _matchesQuery(Iterable<Object?> values) {
    final query = _query.toLowerCase().trim();
    return query.isEmpty || values.join(' ').toLowerCase().contains(query);
  }
}
