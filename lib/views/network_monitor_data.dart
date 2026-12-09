import 'dart:convert';

import 'package:bett_box/clash/clash.dart';
import 'package:bett_box/enum/enum.dart';
import 'package:bett_box/models/models.dart';
import 'package:flutter/foundation.dart';

// BETTBOX-CUSTOM: 在网络面板加入流量统计页（位于活动连接与 DNS 之间）。
enum MonitorPage { requests, connections, traffic, dns, logs, subStore }

enum MonitorTrafficPeriod { today, thisMonth, lastMonth }

enum MonitorTrafficGroup { host, policy, networkInterface }

String monitorTrafficPeriodLabel(MonitorTrafficPeriod period) => switch (period) {
  MonitorTrafficPeriod.today => '今天',
  MonitorTrafficPeriod.thisMonth => '本月',
  MonitorTrafficPeriod.lastMonth => '上月',
};

String monitorTrafficGroupLabel(MonitorTrafficGroup group) => switch (group) {
  MonitorTrafficGroup.host => '主机',
  MonitorTrafficGroup.policy => '策略',
  MonitorTrafficGroup.networkInterface => '网络接口',
};

String monitorTrafficGroupDimension(MonitorTrafficGroup group) => switch (group) {
  MonitorTrafficGroup.host => 'host',
  MonitorTrafficGroup.policy => 'policy',
  MonitorTrafficGroup.networkInterface => 'interface',
};

({String start, String end, String subtitle}) monitorTrafficDateRange(
  MonitorTrafficPeriod period, [
  DateTime? now,
]) {
  final current = (now ?? DateTime.now()).toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  String dayKey(DateTime date) =>
      '${date.year}-${two(date.month)}-${two(date.day)}';
  switch (period) {
    case MonitorTrafficPeriod.today:
      final today = DateTime(current.year, current.month, current.day);
      final key = dayKey(today);
      return (start: key, end: key, subtitle: key);
    case MonitorTrafficPeriod.thisMonth:
      final start = DateTime(current.year, current.month, 1);
      final end = DateTime(current.year, current.month, current.day);
      final startKey = dayKey(start);
      final endKey = dayKey(end);
      return (
        start: startKey,
        end: endKey,
        subtitle: startKey == endKey
            ? startKey
            : '$startKey ~ ${endKey.substring(5)}',
      );
    case MonitorTrafficPeriod.lastMonth:
      final start = DateTime(current.year, current.month - 1, 1);
      final end = DateTime(current.year, current.month, 0);
      final startKey = dayKey(start);
      final endKey = dayKey(end);
      return (
        start: startKey,
        end: endKey,
        subtitle: '$startKey ~ ${endKey.substring(5)}',
      );
  }
}

String monitorTrafficInterfaceLabel(String key) => switch (key) {
  'wifi_ethernet' => 'Wi-Fi / Ethernet',
  'cellular' => '蜂窝网络',
  'vpn' => 'VPN / 隧道',
  'loopback' => '本地回环',
  'other' => '其他接口',
  _ => key.isEmpty ? '其他接口' : key,
};

String monitorFormatInt(int value) {
  final negative = value < 0;
  final raw = value.abs().toString();
  final buffer = StringBuffer();
  for (var i = 0; i < raw.length; i++) {
    if (i > 0 && (raw.length - i) % 3 == 0) buffer.write(',');
    buffer.write(raw[i]);
  }
  return negative ? '-$buffer' : buffer.toString();
}

String monitorRequestCountLabel(int count, {int totalBytes = 0}) {
  if (count <= 0 && totalBytes > 0) return '延续/历史流量';
  return '${monitorFormatInt(count)} 个请求';
}

/// BETTBOX-CUSTOM: 对齐 Surge 流量统计展示精度（GB 两位小数，MB 一位小数，KB/B 整数）。
String monitorTrafficBytes(int value) {
  if (value <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var amount = value.toDouble();
  var unit = 0;
  while (amount >= 1024 && unit < units.length - 1) {
    amount /= 1024;
    unit++;
  }
  final digits = switch (unit) {
    0 => 0,
    1 => 0,
    2 => 1,
    _ => amount >= 100 ? 1 : 2,
  };
  return '${amount.toStringAsFixed(digits)} ${units[unit]}';
}

/// BETTBOX-CUSTOM: 从策略名中提取国旗 Emoji（如 🇯🇵 / 🇭🇰 / 🇺🇸），用于策略列表头像徽章。
String? monitorExtractLeadingFlagEmoji(String text) {
  final runes = text.runes.toList();
  for (var i = 0; i + 1 < runes.length; i++) {
    final first = runes[i];
    final second = runes[i + 1];
    if (first >= 0x1F1E6 &&
        first <= 0x1F1FF &&
        second >= 0x1F1E6 &&
        second <= 0x1F1FF) {
      return String.fromCharCodes([first, second]);
    }
  }
  return null;
}

String monitorPolicyBadgeText(String name) {
  final cleaned = monitorCompactWhitespace(name);
  if (cleaned.isEmpty) return '?';
  if (cleaned.toUpperCase() == 'DIRECT') return 'D';
  if (cleaned.toUpperCase().startsWith('REJECT')) return 'R';
  final flag = monitorExtractLeadingFlagEmoji(cleaned);
  if (flag != null) return flag;
  for (final rune in cleaned.runes) {
    final char = String.fromCharCode(rune).trim();
    if (char.isEmpty) continue;
    final code = rune;
    final isAlphaNum =
        (code >= 0x30 && code <= 0x39) ||
        (code >= 0x41 && code <= 0x5A) ||
        (code >= 0x61 && code <= 0x7A) ||
        code >= 0x4E00;
    if (isAlphaNum) return char.toUpperCase();
  }
  return cleaned.substring(0, 1).toUpperCase();
}

List<TrafficStatsItem> monitorTrafficItemsForGroup(
  TrafficStatsResult result,
  MonitorTrafficGroup group, {
  String query = '',
}) {
  final items = switch (group) {
    MonitorTrafficGroup.host => result.hosts,
    MonitorTrafficGroup.policy => result.nodes,
    MonitorTrafficGroup.networkInterface => result.interfaces,
  };
  final normalized = query.trim().toLowerCase();
  if (normalized.isEmpty) return items;
  return items.where((item) {
    final display = group == MonitorTrafficGroup.networkInterface
        ? '${monitorTrafficInterfaceLabel(item.name)} ${item.name}'
        : item.name;
    return display.toLowerCase().contains(normalized);
  }).toList();
}

enum MonitorSort {
  defaultSort,
  downloadSpeed,
  uploadSpeed,
  totalTraffic,
  uploadTraffic,
  downloadTraffic,
  lastActivity,
  createdAt,
}

enum MonitorSortDirection { descending, ascending }

String monitorSortLabel(MonitorSort sort) => switch (sort) {
  MonitorSort.defaultSort => '默认',
  MonitorSort.downloadSpeed => '下载速度',
  MonitorSort.uploadSpeed => '上传速度',
  MonitorSort.totalTraffic => '累计总流量',
  MonitorSort.uploadTraffic => '累计上传流量',
  MonitorSort.downloadTraffic => '累计下载流量',
  MonitorSort.lastActivity => '最后活跃',
  MonitorSort.createdAt => '创建时间',
};

String monitorSortDirectionLabel(MonitorSortDirection direction) =>
    switch (direction) {
      MonitorSortDirection.descending => '降序',
      MonitorSortDirection.ascending => '升序',
    };

enum MonitorRuleSource { domain, ip, process, transport }

enum MonitorRuleType {
  domain,
  domainSuffix,
  domainKeyword,
  ipCidr,
  ipCidr6,
  sourceIpCidr,
  processName,
  processPath,
  processNameRegex,
  destinationPort,
  sourcePort,
  network,
}

const monitorSubStoreRulesVariable = 'BETTBOX_CUSTOM_RULES';

typedef MonitorSubStoreRule = ({String rule, String note});

Uri monitorSubStoreFileApiUri(
  String address,
  String apiKey, {
  required bool wholeFile,
}) {
  final uri = Uri.parse(address.trim());
  if (!uri.hasScheme || !{'http', 'https'}.contains(uri.scheme)) {
    throw const FormatException('Sub-Store 文件地址必须是 HTTP(S) URL');
  }
  final segments = [...uri.pathSegments];
  final apiIndex = segments.indexOf('api');
  if (apiIndex < 0 ||
      apiIndex + 2 >= segments.length ||
      !{'file', 'wholeFile'}.contains(segments[apiIndex + 1])) {
    throw const FormatException('文件地址必须包含 /api/file/文件名');
  }
  final keySegments = apiKey
      .trim()
      .split('/')
      .where((part) => part.isNotEmpty)
      .toList();
  final prefix = segments.take(apiIndex).toList();
  final hasKey =
      keySegments.isEmpty ||
      (prefix.length >= keySegments.length &&
          listEquals(
            prefix.sublist(prefix.length - keySegments.length),
            keySegments,
          ));
  if (!hasKey) segments.insertAll(apiIndex, keySegments);
  final resolvedApiIndex = segments.indexOf('api');
  segments[resolvedApiIndex + 1] = wholeFile ? 'wholeFile' : 'file';
  return uri.replace(pathSegments: segments);
}

RegExpMatch _monitorSubStoreRulesMatch(String script) {
  final match = RegExp(
    'const\\s+$monitorSubStoreRulesVariable\\s*=\\s*\\[(.*?)\\];',
    dotAll: true,
  ).firstMatch(script);
  if (match == null) {
    throw StateError('脚本缺少 $monitorSubStoreRulesVariable 变量');
  }
  return match;
}

List<MonitorSubStoreRule> monitorReadSubStoreRules(String script) {
  final body = _monitorSubStoreRulesMatch(script).group(1)!.trim();
  if (body.isEmpty) return [];
  final rules = <MonitorSubStoreRule>[];
  var note = '';
  for (final rawLine in const LineSplitter().convert(body)) {
    final line = rawLine.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('//')) {
      if (line.startsWith('// 说明：')) note = line.substring(6).trim();
      continue;
    }
    try {
      final decoded = jsonDecode(line.replaceFirst(RegExp(r',\s*$'), ''));
      if (decoded is! String) throw const FormatException();
      rules.add((rule: decoded, note: note));
      note = '';
    } catch (_) {
      throw StateError('$monitorSubStoreRulesVariable 必须每行使用一条 JSON 字符串规则');
    }
  }
  return rules;
}

String monitorReplaceSubStoreRules(
  String script,
  List<MonitorSubStoreRule> rules,
) {
  final match = _monitorSubStoreRulesMatch(script);
  final newline = script.contains('\r\n') ? '\r\n' : '\n';
  final content = rules
      .map((item) {
        final note = item.note.replaceAll(RegExp(r'\s+'), ' ').trim();
        final rule = '  ${jsonEncode(item.rule)},';
        return note.isEmpty ? rule : '  // 说明：$note$newline$rule';
      })
      .join(newline);
  final replacement =
      'const $monitorSubStoreRulesVariable = [$newline'
      '${content.isEmpty ? '' : '$content$newline'}];';
  return script.replaceRange(match.start, match.end, replacement);
}

String monitorAppendSubStoreRule(String script, String rule) {
  final rules = monitorReadSubStoreRules(script);
  if (rules.any((item) => item.rule == rule)) {
    throw StateError('该固定规则已存在');
  }
  return monitorReplaceSubStoreRules(script, [
    (rule: rule, note: ''),
    ...rules,
  ]);
}

extension MonitorRuleSourceExt on MonitorRuleSource {
  String get label => switch (this) {
    MonitorRuleSource.domain => '域名',
    MonitorRuleSource.ip => 'IP',
    MonitorRuleSource.process => '进程',
    MonitorRuleSource.transport => '端口 / 网络',
  };
}

extension MonitorRuleTypeExt on MonitorRuleType {
  String get clashName => switch (this) {
    MonitorRuleType.domain => 'DOMAIN',
    MonitorRuleType.domainSuffix => 'DOMAIN-SUFFIX',
    MonitorRuleType.domainKeyword => 'DOMAIN-KEYWORD',
    MonitorRuleType.ipCidr => 'IP-CIDR',
    MonitorRuleType.ipCidr6 => 'IP-CIDR6',
    MonitorRuleType.sourceIpCidr => 'SRC-IP-CIDR',
    MonitorRuleType.processName => 'PROCESS-NAME',
    MonitorRuleType.processPath => 'PROCESS-PATH',
    MonitorRuleType.processNameRegex => 'PROCESS-NAME-REGEX',
    MonitorRuleType.destinationPort => 'DST-PORT',
    MonitorRuleType.sourcePort => 'SRC-PORT',
    MonitorRuleType.network => 'NETWORK',
  };

  MonitorRuleSource get source => switch (this) {
    MonitorRuleType.domain ||
    MonitorRuleType.domainSuffix ||
    MonitorRuleType.domainKeyword => MonitorRuleSource.domain,
    MonitorRuleType.ipCidr ||
    MonitorRuleType.ipCidr6 ||
    MonitorRuleType.sourceIpCidr => MonitorRuleSource.ip,
    MonitorRuleType.processName ||
    MonitorRuleType.processPath ||
    MonitorRuleType.processNameRegex => MonitorRuleSource.process,
    _ => MonitorRuleSource.transport,
  };

  bool get supportsNoResolve =>
      this == MonitorRuleType.ipCidr ||
      this == MonitorRuleType.ipCidr6 ||
      this == MonitorRuleType.sourceIpCidr;
}

List<MonitorRuleType> monitorRuleTypes(MonitorRuleSource source) =>
    MonitorRuleType.values.where((type) => type.source == source).toList();

Map<String, Object?> monitorRulePolicies(List<Group> groups) {
  final groupNames = groups
      .map((group) => monitorCompactWhitespace(group.name))
      .where((name) => name.isNotEmpty);
  final proxyNames = groups.expand(
    (group) => group.all.map((proxy) => monitorCompactWhitespace(proxy.name)),
  );
  return {
    'groups': (groupNames.toSet().toList()..sort()),
    'proxies': (proxyNames.where((name) => name.isNotEmpty).toSet().toList()
      ..sort()),
  };
}

String monitorRuleDefaultValue(TrackerInfo item, MonitorRuleType type) {
  String cidr(String value, int bits) {
    value = monitorSocketHost(value);
    if (value.isEmpty || value.contains('/')) return value;
    return '$value/$bits';
  }

  final targetIp = monitorTargetIP(item);
  final directIp = monitorIsDirect(item)
      ? monitorSocketHost(monitorOutboundRemoteAddress(item))
      : '';
  return switch (type) {
    MonitorRuleType.domain ||
    MonitorRuleType.domainSuffix ||
    MonitorRuleType.domainKeyword => item.metadata.host.trim(),
    MonitorRuleType.ipCidr => cidr(
      item.metadata.dnsMode == DnsMode.fakeIp ? directIp : targetIp,
      32,
    ),
    MonitorRuleType.ipCidr6 => cidr(
      targetIp.contains(':') ? targetIp : directIp,
      128,
    ),
    MonitorRuleType.sourceIpCidr => cidr(
      item.metadata.sourceIP,
      item.metadata.sourceIP.contains(':') ? 128 : 32,
    ),
    MonitorRuleType.processName => item.metadata.process.trim(),
    MonitorRuleType.processPath => item.metadata.processPath.trim(),
    MonitorRuleType.processNameRegex => item.metadata.process.trim(),
    MonitorRuleType.destinationPort => item.metadata.destinationPort.trim(),
    MonitorRuleType.sourcePort => item.metadata.sourcePort.trim(),
    MonitorRuleType.network => item.metadata.network.trim().toLowerCase(),
  };
}

String monitorGeneratedRule(
  MonitorRuleType type,
  String value,
  String policy, {
  bool noResolve = false,
}) {
  value = value.trim();
  policy = monitorCompactWhitespace(policy);
  if (value.isEmpty || policy.isEmpty) return '';
  return [
    type.clashName,
    value,
    policy,
    if (noResolve && type.supportsNoResolve) 'no-resolve',
  ].join(',');
}

enum MonitorTrackerFacet {
  process,
  source,
  target,
  network,
  rule,
  outbound,
  status,
}

enum MonitorTrackerStatus {
  failed,
  blocked,
  connecting,
  connected,
  closed,
  unknown,
}

typedef MonitorSidebarSection = ({String title, List<String> items});

const monitorStaticSidebarSections = <MonitorPage, List<MonitorSidebarSection>>{
  MonitorPage.dns: [
    (
      title: 'Mihomo 配置',
      items: [
        '全部',
        '配置 · default-nameserver',
        '配置 · nameserver',
        '配置 · fallback',
        '配置 · proxy-server-nameserver',
        '配置 · direct-nameserver',
        '配置 · nameserver-policy',
      ],
    ),
    (title: 'Hosts', items: ['配置 · hosts', '系统 · hosts']),
    (
      title: '运行缓存',
      items: [
        '运行缓存 · fake-ip',
        '运行缓存 · redir-host',
        '运行缓存 · hosts',
        '运行缓存 · normal',
        '运行缓存 · 出站节点',
        '运行缓存 · 未知',
      ],
    ),
  ],
  MonitorPage.logs: [
    (title: 'Mihomo 日志级别', items: ['全部', 'error', 'warning', 'info', 'debug']),
  ],
};

String monitorDefaultSidebarFilter(MonitorPage page) {
  final sections = monitorStaticSidebarSections[page];
  return sections == null ? '' : sections.first.items.first;
}

class NetworkMonitorSnapshotReader {
  Future<Map<String, Object?>> read({
    required List<TrackerInfo> requests,
    required List<Log> logs,
  }) async {
    final connections = await clashCore.getConnections();
    return {
      'requests': requests.map(monitorTrackerToJson).toList(),
      'connections': (connections ?? const <TrackerInfo>[])
          .map(monitorTrackerToJson)
          .toList(),
      // BETTBOX-CUSTOM: 上游 Log 改为 `time`（ISO），面板按 `dateTime` 显示本地日期时间（含毫秒）。
      'logs': logs
          .map((log) => {...log.toJson(), 'dateTime': log.dateTime})
          .toList(),
    };
  }
}

List<TrackerInfo> monitorAttachLiveSpeeds(
  Iterable<TrackerInfo> items,
  Map<String, TrackerInfo> previous,
  Duration elapsed,
) {
  return items.map((item) {
    final old = previous[item.id];
    return item.copyWith(
      uploadSpeed: old == null
          ? 0
          : monitorBytesPerSecond(item.upload, old.upload, elapsed),
      downloadSpeed: old == null
          ? 0
          : monitorBytesPerSecond(item.download, old.download, elapsed),
    );
  }).toList();
}

Map<String, Object?> monitorTrackerToJson(TrackerInfo tracker) => {
  ...tracker.toJson(),
  'metadata': tracker.metadata.toJson(),
};

String monitorClientName(TrackerInfo item) {
  return item.metadata.process.isNotEmpty
      ? item.metadata.process
      : item.metadata.sourceIP;
}

List<TrackerInfo> monitorRestoreProcessPaths(Iterable<TrackerInfo> trackers) {
  final items = trackers.toList();
  final paths = <String, String>{};
  for (final item in items) {
    final process = item.metadata.process.trim().toLowerCase();
    final path = item.metadata.processPath.trim();
    if (process.isEmpty || path.isEmpty) continue;
    final current = paths[process] ?? '';
    if (current.isEmpty ||
        (!current.toLowerCase().contains('.app/') &&
            path.toLowerCase().contains('.app/'))) {
      paths[process] = path;
    }
  }
  return items.map((item) {
    if (item.metadata.processPath.trim().isNotEmpty) return item;
    final path = paths[item.metadata.process.trim().toLowerCase()] ?? '';
    return path.isEmpty
        ? item
        : item.copyWith(metadata: item.metadata.copyWith(processPath: path));
  }).toList();
}

TrackerInfo? monitorUpdatedSelection(
  TrackerInfo? selected,
  Iterable<TrackerInfo> requests,
  Iterable<TrackerInfo> connections,
) {
  if (selected == null) return null;
  for (final item in [...connections, ...requests]) {
    if (item.id == selected.id) return item;
  }
  return selected;
}

List<TrackerInfo> monitorMergeLiveTrackers(
  Iterable<TrackerInfo> requests,
  Iterable<TrackerInfo> connections,
) {
  final live = {for (final item in connections) item.id: item};
  final merged = <String, TrackerInfo>{};
  for (final item in requests) {
    merged[item.id] = live[item.id] ?? item;
  }
  for (final item in connections) {
    merged[item.id] = item;
  }
  return merged.values.toList();
}

DateTime? monitorKnownLastActivity(TrackerInfo item, [DateTime? known]) {
  if (known != null) return known;
  final trace = monitorConnectionTrace(item);
  if (trace.isNotEmpty && trace.last.timestamp > 0) {
    return DateTime.fromMillisecondsSinceEpoch(trace.last.timestamp);
  }
  return null;
}

DateTime? monitorUpdatedActivity(
  TrackerInfo item, {
  DateTime? previousActivity,
  ({int upload, int download})? previousTraffic,
  required DateTime now,
  bool active = false,
}) {
  final trace = monitorConnectionTrace(item);
  final traceAt = trace.isEmpty || trace.last.timestamp <= 0
      ? null
      : DateTime.fromMillisecondsSinceEpoch(trace.last.timestamp);
  final trafficAdvanced =
      previousTraffic != null &&
      (item.upload > previousTraffic.upload ||
          item.download > previousTraffic.download);
  // BETTBOX-CUSTOM: 空闲活跃连接不再每次刷新伪造为当前时间，仅在流量增长、链路事件推进或首次观测活跃时更新。
  final candidate = trafficAdvanced
      ? now
      : traceAt ?? (previousActivity == null && active ? now : null);
  if (candidate == null) return previousActivity;
  final next = candidate.isBefore(item.start) ? item.start : candidate;
  return previousActivity == null || next.isAfter(previousActivity)
      ? next
      : previousActivity;
}

List<TrackerInfo> monitorSortTrackers(
  Iterable<TrackerInfo> items,
  MonitorSort sort, {
  MonitorSortDirection direction = MonitorSortDirection.descending,
  Set<String> activeIds = const {},
  Map<String, DateTime> lastActivity = const {},
}) {
  int ordered(int a, int b) => direction == MonitorSortDirection.descending
      ? b.compareTo(a)
      : a.compareTo(b);
  int activityOrder(
    TrackerInfo a,
    TrackerInfo b, {
    MonitorSortDirection direction = MonitorSortDirection.descending,
  }) {
    final aActivity = monitorKnownLastActivity(a, lastActivity[a.id]);
    final bActivity = monitorKnownLastActivity(b, lastActivity[b.id]);
    if (aActivity == null) {
      return bActivity == null ? b.start.compareTo(a.start) : 1;
    }
    if (bActivity == null) return -1;
    final order = direction == MonitorSortDirection.descending
        ? bActivity.compareTo(aActivity)
        : aActivity.compareTo(bActivity);
    return order != 0 ? order : b.start.compareTo(a.start);
  }

  final result = items.toList();
  result.sort((a, b) {
    final order = switch (sort) {
      MonitorSort.defaultSort => () {
        final active = (activeIds.contains(b.id) ? 1 : 0).compareTo(
          activeIds.contains(a.id) ? 1 : 0,
        );
        if (active != 0) return active;
        final aSpeed = (a.uploadSpeed ?? 0) + (a.downloadSpeed ?? 0);
        final bSpeed = (b.uploadSpeed ?? 0) + (b.downloadSpeed ?? 0);
        final speed = bSpeed.compareTo(aSpeed);
        return speed != 0
            ? speed
            : (b.upload + b.download).compareTo(a.upload + a.download);
      }(),
      MonitorSort.downloadSpeed => ordered(
        a.downloadSpeed ?? 0,
        b.downloadSpeed ?? 0,
      ),
      MonitorSort.uploadSpeed => ordered(
        a.uploadSpeed ?? 0,
        b.uploadSpeed ?? 0,
      ),
      MonitorSort.totalTraffic => ordered(
        a.upload + a.download,
        b.upload + b.download,
      ),
      MonitorSort.uploadTraffic => ordered(a.upload, b.upload),
      MonitorSort.downloadTraffic => ordered(a.download, b.download),
      MonitorSort.lastActivity => activityOrder(
        a,
        b,
        direction: direction,
      ),
      MonitorSort.createdAt => ordered(
        a.start.millisecondsSinceEpoch,
        b.start.millisecondsSinceEpoch,
      ),
    };
    if (order != 0) return order;
    return activityOrder(a, b);
  });
  return result;
}

String monitorTrafficSummary(TrackerInfo item, {required bool active}) {
  final total =
      '累计 ↓ ${monitorBytes(item.download)}  ↑ ${monitorBytes(item.upload)}';
  if (!active) return total;
  final speed =
      '↓ ${monitorBytes(item.downloadSpeed ?? 0)}/s  '
      '↑ ${monitorBytes(item.uploadSpeed ?? 0)}/s';
  return '$total  ·  $speed';
}

String monitorTrackerFacetLabel(MonitorTrackerFacet facet) => switch (facet) {
  MonitorTrackerFacet.process => '进程',
  MonitorTrackerFacet.source => '来源地址',
  MonitorTrackerFacet.target => '目标地址',
  MonitorTrackerFacet.network => '网络协议',
  MonitorTrackerFacet.rule => '规则类型',
  MonitorTrackerFacet.outbound => '出站链',
  MonitorTrackerFacet.status => '状态',
};

String monitorTrackerFacetValue(
  TrackerInfo item,
  MonitorTrackerFacet facet, [
  Set<String> activeIds = const {},
  Set<String> closedIds = const {},
]) => switch (facet) {
  MonitorTrackerFacet.process =>
    item.metadata.process.trim().isEmpty
        ? '未知进程'
        : item.metadata.process.trim(),
  MonitorTrackerFacet.source =>
    item.metadata.sourceIP.trim().isEmpty
        ? '未知来源'
        : item.metadata.sourceIP.trim(),
  MonitorTrackerFacet.target => monitorTargetName(item),
  MonitorTrackerFacet.network =>
    item.metadata.network.trim().isEmpty
        ? '未知协议'
        : item.metadata.network.trim().toUpperCase(),
  MonitorTrackerFacet.rule =>
    item.rule.trim().isEmpty ? '未匹配规则' : item.rule.trim(),
  MonitorTrackerFacet.outbound =>
    monitorPolicyName(item).isEmpty ? '无出站链' : monitorPolicyName(item),
  MonitorTrackerFacet.status => switch (monitorTrackerStatus(
    item,
    activeIds,
    closedIds,
  )) {
    MonitorTrackerStatus.failed => '失败',
    MonitorTrackerStatus.blocked => '已拦截',
    MonitorTrackerStatus.connecting => '建立中',
    MonitorTrackerStatus.connected => '已连接',
    MonitorTrackerStatus.closed => '已结束',
    MonitorTrackerStatus.unknown => '未知',
  },
};

bool monitorSearchMatchesTracker(TrackerInfo item, String query) {
  final normalized = query.toLowerCase().trim();
  if (normalized.isEmpty) return true;
  return [
    item.id,
    monitorClientName(item),
    item.metadata.processPath,
    monitorRuleName(item),
    monitorPolicyName(item),
    ...monitorPolicyParts(item),
    monitorAddress(item),
    item.metadata.sniffHost,
    item.metadata.sourceIP,
    item.metadata.destinationIP,
    monitorOutboundRemoteAddress(item),
    item.metadata.network,
    item.metadata.type,
    monitorDnsMode(item),
  ].join(' ').toLowerCase().contains(normalized);
}

bool monitorDnsMatchesFilter(MonitorDnsEntry item, String filter) =>
    switch (filter) {
      '' || '全部' => true,
      '配置 DNS' => item.source == '配置' && item.category != 'hosts',
      'Hosts' => item.category == 'hosts',
      '运行缓存' => item.source == '运行缓存',
      'Fake-IP' => item.source == '运行缓存' && item.category == 'fake-ip',
      '出站节点' => item.source == '运行缓存' && item.category == '出站节点',
      _ => filter == monitorDnsFilterValue(item),
    };

String monitorTargetName(TrackerInfo item) {
  final host = item.metadata.host.trim();
  if (host.isNotEmpty) return host;
  final address = item.metadata.destinationIP.trim();
  return address.isEmpty ? '未知目标' : address;
}

String monitorRuleName(TrackerInfo item) {
  return [item.rule, item.rulePayload].where((e) => e.isNotEmpty).join(' ');
}

List<String> monitorPolicyParts(TrackerInfo item) => item.chains
    .map(monitorCompactWhitespace)
    .where((value) => value.isNotEmpty)
    .toList();

String monitorPolicyName(TrackerInfo item) {
  final policies = monitorPolicyParts(item);
  return policies.isEmpty ? '' : policies.first;
}

String monitorPolicyChain(TrackerInfo item) =>
    monitorPolicyParts(item).reversed.join(' → ');

String monitorRouteChain(TrackerInfo item) => [
  monitorCompactWhitespace(monitorRuleName(item)),
  ...monitorPolicyParts(item).reversed,
].where((value) => value.isNotEmpty).join(' → ');

String monitorCompactWhitespace(String value) => value
    .replaceAll(
      RegExp(
        r'[\s\u00A0\u1680\u2000-\u200B\u200E\u200F\u202A-\u202F\u205F\u2060-\u206F\u3000\uFEFF]+',
      ),
      ' ',
    )
    .trim();

bool monitorIsInternalTracker(TrackerInfo item) {
  final metadata = item.metadata;
  if (metadata.process.trim().isNotEmpty ||
      metadata.processPath.trim().isNotEmpty) {
    return false;
  }
  final source = metadata.sourceIP.trim();
  final port = metadata.sourcePort.trim();
  return (source.isEmpty || source == '0.0.0.0' || source == '::') &&
      (port.isEmpty || port == '0');
}

bool _isRejectPolicy(String value) {
  final upper = monitorCompactWhitespace(value).toUpperCase();
  return upper == 'REJECT' ||
      upper == 'REJECT-DROP' ||
      upper == 'REJECT-NO-DROP';
}

MonitorTrackerStatus monitorTrackerStatus(
  TrackerInfo item,
  Set<String> activeIds, [
  Set<String> closedIds = const {},
]) {
  // BETTBOX-CUSTOM: 精确匹配 REJECT/REJECT-DROP 策略，避免策略名恰好包含 reject 字样被误判为拦截。
  if (_isRejectPolicy(item.rule) || item.chains.any(_isRejectPolicy)) {
    return MonitorTrackerStatus.blocked;
  }
  final trace = monitorConnectionTrace(item);
  final established =
      monitorOutboundRemoteAddress(item).isNotEmpty ||
      item.upload > 0 ||
      item.download > 0 ||
      trace.any(
        (event) =>
            event.stage == 'connect' &&
            event.status != 'pending' &&
            event.status != 'error',
      );
  if (activeIds.contains(item.id)) {
    return established
        ? MonitorTrackerStatus.connected
        : MonitorTrackerStatus.connecting;
  }
  if (trace.isNotEmpty && trace.last.status == 'error') {
    return MonitorTrackerStatus.failed;
  }
  if (closedIds.contains(item.id)) {
    return MonitorTrackerStatus.closed;
  }
  if (trace.isNotEmpty && trace.last.status == 'pending') {
    return MonitorTrackerStatus.connecting;
  }
  if (item.id.isNotEmpty &&
      (item.metadata.host.isNotEmpty ||
          item.metadata.destinationIP.isNotEmpty)) {
    return MonitorTrackerStatus.closed;
  }
  return MonitorTrackerStatus.unknown;
}

String monitorDnsMode(TrackerInfo item) => switch (item.metadata.dnsMode) {
  DnsMode.hosts => 'hosts',
  DnsMode.fakeIp => 'fake-ip',
  DnsMode.redirHost => 'redir-host',
  DnsMode.normal => 'normal',
  null => '未知',
};

String monitorDnsAddress(TrackerInfo item) =>
    item.metadata.destinationIP.trim();

@immutable
class MonitorDnsEntry {
  final String source;
  final String category;
  final String name;
  final String value;
  final String detail;
  final String lastActivity;

  const MonitorDnsEntry({
    required this.source,
    required this.category,
    required this.name,
    required this.value,
    required this.detail,
    this.lastActivity = '',
  });

  factory MonitorDnsEntry.fromJson(Object? value) {
    final map = normalizeMonitorMap(value);
    return MonitorDnsEntry(
      source: map['source']?.toString() ?? '',
      category: map['category']?.toString() ?? '',
      name: map['name']?.toString() ?? '',
      value: map['value']?.toString() ?? '',
      detail: map['detail']?.toString() ?? '',
      lastActivity: map['lastActivity']?.toString() ?? '',
    );
  }

  Map<String, Object?> toJson() => {
    'source': source,
    'category': category,
    'name': name,
    'value': value,
    'detail': detail,
    'lastActivity': lastActivity,
  };
}

List<MonitorDnsEntry> monitorConfiguredDnsEntries(
  Map<String, dynamic> rawConfig,
  String systemHosts,
) {
  final entries = <MonitorDnsEntry>[];
  final dns = rawConfig['dns'];
  if (dns is Map) {
    const sections = <String, String>{
      'default-nameserver': '引导 DNS',
      'nameserver': '主 DNS',
      'fallback': '备用 DNS',
      'proxy-server-nameserver': '代理节点 DNS',
      'direct-nameserver': '直连 DNS',
    };
    for (final section in sections.entries) {
      for (final value in _monitorStringValues(dns[section.key])) {
        entries.add(
          MonitorDnsEntry(
            source: '配置',
            category: section.key,
            name: section.value,
            value: value,
            detail: '当前生效配置',
          ),
        );
      }
    }
    final policies = dns['nameserver-policy'];
    if (policies is Map) {
      for (final policy in policies.entries) {
        for (final value in _monitorStringValues(policy.value)) {
          entries.add(
            MonitorDnsEntry(
              source: '配置',
              category: 'nameserver-policy',
              name: policy.key.toString(),
              value: value,
              detail: '域名策略',
            ),
          );
        }
      }
    }
  }
  final hosts = rawConfig['hosts'];
  if (hosts is Map) {
    for (final host in hosts.entries) {
      for (final value in _monitorStringValues(host.value)) {
        entries.add(
          MonitorDnsEntry(
            source: '配置',
            category: 'hosts',
            name: host.key.toString(),
            value: value,
            detail: '当前生效配置',
          ),
        );
      }
    }
  }
  entries.addAll(monitorSystemHostsEntries(systemHosts));
  return entries;
}

List<MonitorDnsEntry> monitorSystemHostsEntries(String content) {
  final entries = <MonitorDnsEntry>[];
  for (final rawLine in content.split('\n')) {
    final line = rawLine.split('#').first.trim();
    if (line.isEmpty) continue;
    final parts = line.split(RegExp(r'\s+'));
    if (parts.length < 2) continue;
    for (final host in parts.skip(1)) {
      entries.add(
        MonitorDnsEntry(
          source: '系统',
          category: 'hosts',
          name: host,
          value: parts.first,
          detail: '/etc/hosts',
        ),
      );
    }
  }
  return entries;
}

String monitorDnsFilterValue(MonitorDnsEntry item) =>
    '${item.source} · ${item.category}';

List<String> _monitorStringValues(Object? value) {
  if (value == null) return const [];
  if (value is Iterable) {
    return value
        .expand(_monitorStringValues)
        .where((item) => item.isNotEmpty)
        .toList();
  }
  final text = monitorCompactWhitespace(value.toString());
  return text.isEmpty ? const [] : [text];
}

String monitorMethodName(TrackerInfo item) {
  final network = item.metadata.network.trim().toLowerCase();
  // BETTBOX-CUSTOM: 区分 TCP/UDP 443，避免把 UDP QUIC 误标成 HTTPS。
  if (item.metadata.destinationPort == '443') {
    return network == 'udp' ? 'QUIC' : 'HTTPS';
  }
  if (item.metadata.destinationPort == '80' && network != 'udp') return 'HTTP';
  return network.isEmpty ? '未知' : network.toUpperCase();
}

String monitorAddress(TrackerInfo item) {
  final host = item.metadata.host.isNotEmpty
      ? item.metadata.host
      : item.metadata.destinationIP;
  return monitorEndpoint(host, item.metadata.destinationPort);
}

String monitorEndpoint(String host, String port) {
  host = host.trim();
  port = port.trim();
  if (host.isEmpty) return '';
  if (host.contains(':') && !host.startsWith('[')) host = '[$host]';
  return port.isEmpty ? host : '$host:$port';
}

Map<String, Object?> normalizeMonitorMap(Object? value) {
  final map = value as Map;
  return map.map(
    (key, item) => MapEntry(key.toString(), normalizeMonitorValue(item)),
  );
}

Object? normalizeMonitorValue(Object? value) {
  if (value is Map) return normalizeMonitorMap(value);
  if (value is List) return value.map(normalizeMonitorValue).toList();
  return value;
}

/// BETTBOX-CUSTOM: 日志只带 `time`（ISO）时转成本地「年-月-日 时:分:秒.毫秒」。
String _monitorLogTime(Object? value) {
  final time = value == null ? null : DateTime.tryParse(value.toString());
  if (time == null) return '';
  return time.toLocal().toString().substring(0, 23);
}

class MonitorLog {
  final String level;
  final String payload;
  final String dateTime;

  const MonitorLog({
    required this.level,
    required this.payload,
    required this.dateTime,
  });

  factory MonitorLog.fromJson(Object? value) {
    final map = normalizeMonitorMap(value);
    return MonitorLog(
      level: map['LogLevel']?.toString() ?? 'info',
      payload: map['Payload']?.toString() ?? '',
      dateTime: map['dateTime']?.toString() ?? _monitorLogTime(map['time']),
    );
  }
}

@immutable
class MonitorConnectionTraceEvent {
  final int timestamp;
  final String stage;
  final String title;
  final String detail;
  final String status;

  const MonitorConnectionTraceEvent({
    required this.timestamp,
    required this.stage,
    required this.title,
    required this.detail,
    required this.status,
  });

  factory MonitorConnectionTraceEvent.fromJson(Map<String, Object?> map) =>
      MonitorConnectionTraceEvent(
        timestamp: (map['timestamp'] as num?)?.toInt() ?? 0,
        stage: map['stage']?.toString() ?? '',
        title: monitorCompactWhitespace(map['title']?.toString() ?? ''),
        detail: monitorCompactWhitespace(map['detail']?.toString() ?? ''),
        status: map['status']?.toString() ?? '',
      );
}

List<MonitorConnectionTraceEvent> monitorConnectionTrace(TrackerInfo item) =>
    item.trace.map(MonitorConnectionTraceEvent.fromJson).toList();

bool monitorTraceIsDnsCacheHit(MonitorConnectionTraceEvent event) =>
    event.title == '缓存命中' ||
    (event.stage.toLowerCase().contains('dns') &&
        event.stage.toLowerCase().contains('cache'));

String monitorTraceDisplayTitle(MonitorConnectionTraceEvent event) =>
    monitorTraceIsDnsCacheHit(event) ? 'DNS 缓存命中' : event.title;

String monitorTraceTitleForTracker(
  MonitorConnectionTraceEvent event,
  TrackerInfo item,
) {
  final title = monitorTraceDisplayTitle(event);
  if (event.stage == 'outbound') return '完整策略链';
  if (event.stage == 'connect' && event.title == '出站套接字') {
    return monitorIsDirect(item) ? '直连目标套接字' : '代理入口套接字';
  }
  if (event.stage != 'dns') return title;
  final domain = monitorTraceDnsDomain(event);
  final target = item.metadata.host.trim().toLowerCase();
  if (domain.isEmpty || target.isEmpty) return title;
  return domain.toLowerCase() == target ? '目标 $title' : '节点 $title';
}

String monitorTraceDisplayDetail(MonitorConnectionTraceEvent event) =>
    monitorTraceIsDnsCacheHit(event)
    ? '${event.detail}${event.detail.isEmpty ? '' : ' · '}本次未发起 DNS 查询'
    : event.detail;

String monitorTraceDetailForTracker(
  MonitorConnectionTraceEvent event,
  TrackerInfo item,
) => event.stage == 'outbound'
    ? monitorRouteChain(item)
    : monitorTraceDisplayDetail(event);

String monitorTargetResolutionSummary(TrackerInfo item) {
  final host = item.metadata.host.trim();
  if (host.isEmpty ||
      monitorConnectionTrace(item).any(
        (event) =>
            event.stage == 'dns' &&
            monitorTraceDnsDomain(event).toLowerCase() == host.toLowerCase(),
      )) {
    return '';
  }
  final targetIP = monitorTargetIP(item);
  final target = targetIP.isEmpty ? host : '$host → $targetIP';
  if (item.metadata.dnsMode == DnsMode.fakeIp) {
    return monitorIsDirect(item)
        ? '$target · Fake-IP 映射，直连阶段由 Mihomo 解析真实地址'
        : '$target · Fake-IP 映射，真实解析交由代理远端完成';
  }
  if (targetIP.isNotEmpty) return '$target · ${monitorDnsMode(item)}';
  return monitorIsDirect(item) ? '$host · 未取得本地解析结果' : '$host · 真实解析交由代理远端完成';
}

String monitorTraceDnsDomain(MonitorConnectionTraceEvent event) {
  if (event.stage != 'dns') return '';
  return event.detail.split(RegExp(r'\s*(?:→|·)\s*')).first.trim();
}

MonitorDnsEntry? monitorTraceDnsEntry(
  MonitorConnectionTraceEvent event,
  TrackerInfo item,
) {
  if (event.stage != 'dns' || event.status != 'success') return null;
  final separator = event.detail.indexOf('→');
  if (separator < 1) return null;
  final domain = event.detail.substring(0, separator).trim();
  final value = event.detail.substring(separator + 1).split(' · ').first.trim();
  if (domain.isEmpty || value.isEmpty) return null;
  final target = item.metadata.host.trim().toLowerCase();
  final isTarget = target.isNotEmpty && domain.toLowerCase() == target;
  return MonitorDnsEntry(
    source: '运行缓存',
    category: isTarget ? monitorDnsMode(item) : '出站节点',
    name: domain,
    value: value,
    detail:
        '${isTarget ? '目标域名' : '代理节点服务器'} · ${monitorTraceDisplayTitle(event)}',
    lastActivity: monitorTraceClock(event.timestamp),
  );
}

List<MonitorDnsEntry> monitorRuntimeDnsEntries(Iterable<TrackerInfo> items) {
  final latest = <String, ({DateTime time, MonitorDnsEntry entry})>{};
  for (final item in items) {
    final host = item.metadata.host.trim();
    final address = monitorDnsAddress(item);
    if (host.isNotEmpty && address.isNotEmpty) {
      final key = host.toLowerCase();
      if (latest[key] == null || item.start.isAfter(latest[key]!.time)) {
        latest[key] = (
          time: item.start,
          entry: MonitorDnsEntry(
            source: '运行缓存',
            category: monitorDnsMode(item),
            name: host,
            value: address,
            detail: '目标域名 · ${item.metadata.network.toUpperCase()}',
            lastActivity: monitorClock(item.start),
          ),
        );
      }
    }
    for (final event in monitorConnectionTrace(item)) {
      final entry = monitorTraceDnsEntry(event, item);
      if (entry == null) continue;
      final time = DateTime.fromMillisecondsSinceEpoch(event.timestamp);
      final key = entry.name.toLowerCase();
      if (latest[key] == null || time.isAfter(latest[key]!.time)) {
        latest[key] = (time: time, entry: entry);
      }
    }
  }
  return latest.values.map((value) => value.entry).toList();
}

String monitorTraceClock(int timestamp) {
  if (timestamp <= 0) return '';
  final value = DateTime.fromMillisecondsSinceEpoch(timestamp).toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(value.hour)}:${two(value.minute)}:${two(value.second)}.${value.millisecond.toString().padLeft(3, '0')}';
}

String monitorTargetIP(TrackerInfo item) => item.metadata.destinationIP.trim();

String monitorOutboundLocalAddress(TrackerInfo item) =>
    item.outboundLocalAddress.trim();

String monitorOutboundRemoteAddress(TrackerInfo item) {
  final socketAddress = item.outboundRemoteAddress.trim();
  return socketAddress.isNotEmpty
      ? socketAddress
      : item.metadata.remoteDestination.trim();
}

String monitorSocketHost(String address) {
  address = address.trim();
  if (address.startsWith('[')) {
    final end = address.indexOf(']');
    return end > 1 ? address.substring(1, end) : address;
  }
  final separator = address.lastIndexOf(':');
  return separator > 0 && address.indexOf(':') == separator
      ? address.substring(0, separator)
      : address;
}

bool monitorIsDirect(TrackerInfo item) =>
    monitorPolicyName(item).toUpperCase() == 'DIRECT';

bool monitorLogBelongsToTracker(MonitorLog log, TrackerInfo item) {
  final payload = log.payload.toLowerCase();
  if (item.id.isNotEmpty && payload.contains(item.id.toLowerCase())) {
    return true;
  }
  final source = monitorEndpoint(
    item.metadata.sourceIP,
    item.metadata.sourcePort,
  ).toLowerCase();
  if (source.isEmpty || !payload.contains(source)) return false;
  final targetHost = item.metadata.host.trim().isNotEmpty
      ? item.metadata.host
      : item.metadata.destinationIP;
  final targets =
      {
            targetHost,
            item.metadata.destinationIP,
            monitorSocketHost(monitorOutboundRemoteAddress(item)),
          }
          .map(
            (target) => monitorEndpoint(target, item.metadata.destinationPort),
          )
          .toSet()
        ..removeWhere((target) => target.isEmpty);
  return targets.isEmpty || targets.any((target) => payload.contains(target));
}

String monitorClock(DateTime value) {
  value = value.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(value.hour)}:${two(value.minute)}:${two(value.second)}';
}

String monitorActivityLabel(
  TrackerInfo item, {
  DateTime? lastActivity,
  DateTime? closedAt,
}) {
  if (closedAt != null) return '结束于 ${monitorClock(closedAt)}';
  final value = monitorKnownLastActivity(item, lastActivity);
  return value == null ? '最后活跃 未知' : '最后活跃 ${monitorClock(value)}';
}

String monitorDuration(DateTime start, [DateTime? end]) {
  final seconds = (end ?? DateTime.now())
      .difference(start)
      .inSeconds
      .clamp(0, 1 << 30);
  if (seconds < 60) return '${seconds}s';
  if (seconds < 3600) return '${seconds ~/ 60}m ${seconds % 60}s';
  return '${seconds ~/ 3600}h ${(seconds % 3600) ~/ 60}m';
}

String monitorDurationLabel(
  DateTime start, {
  required bool active,
  DateTime? closedAt,
}) {
  if (active) return monitorDuration(start);
  return closedAt == null ? '未知' : monitorDuration(start, closedAt);
}

String monitorBytes(int value) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var amount = value.toDouble();
  var unit = 0;
  while (amount >= 1024 && unit < units.length - 1) {
    amount /= 1024;
    unit++;
  }
  final digits = unit == 0 || amount >= 10 ? 0 : 1;
  return '${amount.toStringAsFixed(digits)} ${units[unit]}';
}

int monitorBytesPerSecond(int current, int previous, Duration elapsed) {
  if (current <= previous || elapsed.inMicroseconds <= 0) return 0;
  return ((current - previous) *
          Duration.microsecondsPerSecond /
          elapsed.inMicroseconds)
      .round();
}
