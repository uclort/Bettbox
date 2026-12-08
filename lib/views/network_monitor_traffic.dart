part of 'network_monitor.dart';

@visibleForTesting
Future<TrafficStatsResult> Function({
  required String start,
  required String end,
  int top,
  String host,
  String dimension,
  String target,
})?
debugMonitorTrafficStatsLoader;

// BETTBOX-CUSTOM: 网络面板「流量统计」页（对标 Surge 流量排行：今天/本月/上月 × 主机/策略/网络接口 + 趋势与下钻详情）。
extension _NetworkMonitorTraffic on _NetworkMonitorViewState {
  Future<void> _refreshTrafficStats({bool silent = false}) async {
    final serial = ++_trafficSerial;
    final range = monitorTrafficDateRange(_trafficPeriod);
    if (!silent && mounted && _trafficStats == null) {
      _update(() => _trafficLoading = true);
    }
    try {
      final results = await Future.wait<Object?>([
        _invokeTrafficStatsQuery(
          start: range.start,
          end: range.end,
          top: 100,
        ),
        _readTrafficStatsConfig(),
      ]);
      if (!mounted || serial != _trafficSerial) return;
      final stats = results[0] as TrafficStatsResult;
      final config = results[1] as TrafficStatsProps;
      _update(() {
        _trafficStats = stats;
        _trafficConfig = config;
        _trafficLoading = false;
        _trafficError = null;
      });
    } catch (error) {
      if (!mounted || serial != _trafficSerial) return;
      _update(() {
        _trafficLoading = false;
        _trafficError = '读取流量统计失败：$error';
      });
    }
  }

  Future<TrafficStatsResult> _invokeTrafficStatsQuery({
    required String start,
    required String end,
    int top = 100,
    String host = '',
    String dimension = '',
    String target = '',
  }) async {
    if (debugMonitorTrafficStatsLoader != null) {
      return debugMonitorTrafficStatsLoader!(
        start: start,
        end: end,
        top: top,
        host: host,
        dimension: dimension,
        target: target,
      );
    }
    if (widget.embedded) {
      return clashCore.getTrafficStats(
        start: start,
        end: end,
        top: top,
        host: host,
        dimension: dimension,
        target: target,
      );
    }
    final raw = await ExternalControl.request('trafficStats', {
      'start': start,
      'end': end,
      'top': top,
      if (host.isNotEmpty) 'host': host,
      if (dimension.isNotEmpty) 'dimension': dimension,
      if (target.isNotEmpty) 'target': target,
    });
    return TrafficStatsResult.fromJson(
      normalizeMonitorMap(raw ?? const <String, Object?>{}),
    );
  }

  Future<TrafficStatsProps> _readTrafficStatsConfig() async {
    if (widget.embedded) {
      return ref.read(trafficStatsSettingProvider);
    }
    final raw = await ExternalControl.request('trafficStatsConfig');
    return TrafficStatsProps.fromJson(
      normalizeMonitorMap(raw ?? const <String, Object?>{}),
    );
  }

  Future<void> _updateTrafficStatsConfig(TrafficStatsProps next) async {
    try {
      TrafficStatsProps updated;
      if (widget.embedded) {
        ref.read(trafficStatsSettingProvider.notifier).updateState((_) => next);
        updated = ref.read(trafficStatsSettingProvider);
      } else {
        final raw = await ExternalControl.request(
          'updateTrafficStatsConfig',
          next.toJson(),
        );
        updated = TrafficStatsProps.fromJson(
          normalizeMonitorMap(raw ?? next.toJson()),
        );
      }
      if (!mounted) return;
      _update(() => _trafficConfig = updated);
      await _refreshTrafficStats(silent: true);
    } catch (error) {
      if (mounted) _update(() => _trafficError = '保存流量统计设置失败：$error');
    }
  }

  Future<void> _confirmClearTrafficStats(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清空流量统计'),
        content: const Text('将删除本地保存的全部历史流量统计记录（包括今天、本月与上月），操作不可撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      if (widget.embedded) {
        await clashCore.clearTrafficStats();
      } else {
        await ExternalControl.request('clearTrafficStats');
      }
      if (!mounted) return;
      await _refreshTrafficStats();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已清空全部流量统计记录')),
        );
      }
    } catch (error) {
      if (mounted) _update(() => _trafficError = '清空流量统计失败：$error');
    }
  }

  Future<void> _openTrafficSettingsDialog(BuildContext context) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => _MonitorTrafficSettingsDialog(
        initial: _trafficConfig,
        onSave: (next) async {
          await _updateTrafficStatsConfig(next);
        },
        onClear: () async {
          Navigator.pop(dialogContext);
          await _confirmClearTrafficStats(context);
        },
      ),
    );
  }

  void _selectTrafficPeriod(MonitorTrafficPeriod period) {
    if (_trafficPeriod == period) return;
    _update(() {
      _trafficPeriod = period;
      _trafficLoading = true;
    });
    unawaited(_refreshTrafficStats());
  }

  void _selectTrafficGroup(MonitorTrafficGroup group) {
    if (_trafficGroup == group) return;
    _update(() => _trafficGroup = group);
  }

  void _jumpToRequestsFromTraffic(
    MonitorTrafficGroup group,
    String targetName, {
    String? hostQuery,
  }) {
    _update(() {
      _page = MonitorPage.requests;
      _selected = null;
      _sidebarFilter = '';
      switch (group) {
        case MonitorTrafficGroup.host:
          _trackerFacet = MonitorTrackerFacet.target;
          _trackerFilter = null;
          _setQueryText(hostQuery ?? targetName);
        case MonitorTrafficGroup.policy:
          _trackerFacet = MonitorTrackerFacet.outbound;
          _trackerFilter = targetName;
          _setQueryText(hostQuery ?? '');
        case MonitorTrafficGroup.networkInterface:
          _trackerFilter = null;
          _setQueryText(hostQuery ?? '');
      }
    });
    unawaited(_refresh());
  }

  Future<void> _openTrafficItemDetail(
    BuildContext context,
    TrafficStatsItem item,
  ) async {
    final range = monitorTrafficDateRange(_trafficPeriod);
    final result = _trafficStats ?? const TrafficStatsResult();
    final totalBytes = result.total;
    final group = _trafficGroup;
    final period = _trafficPeriod;
    final detailFuture = _invokeTrafficStatsQuery(
      start: range.start,
      end: range.end,
      top: 50,
      dimension: monitorTrafficGroupDimension(group),
      target: item.name,
    );

    final widgetBody = _MonitorTrafficDetailContent(
      item: item,
      group: group,
      period: period,
      rangeSubtitle: range.subtitle,
      overallTotalBytes: totalBytes,
      siteIconEnabled: _trafficConfig.siteIcon,
      detailFuture: detailFuture,
      onJumpToRequests: group == MonitorTrafficGroup.networkInterface
          ? null
          : (hostQuery) {
              Navigator.of(context).pop();
              _jumpToRequestsFromTraffic(
                group,
                item.name,
                hostQuery: hostQuery,
              );
            },
    );

    if (widget.mobile) {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (_) => FractionallySizedBox(
          heightFactor: 0.86,
          child: widgetBody,
        ),
      );
      return;
    }

    await showDialog<void>(
      context: context,
      builder: (_) => Dialog(
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640, maxHeight: 680),
          child: widgetBody,
        ),
      ),
    );
  }

  Widget _buildTrafficPage(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final range = monitorTrafficDateRange(_trafficPeriod);
    final result = _trafficStats;
    final items = result == null
        ? const <TrafficStatsItem>[]
        : monitorTrafficItemsForGroup(result, _trafficGroup, query: _query);
    final surfaceBg = isDark
        ? colors.surfaceContainerLow
        : colors.surfaceContainerLowest;
    final pageBg = isDark
        ? colors.surface
        : colors.surfaceContainerLow.withValues(alpha: 0.55);
    final borderColor = colors.outlineVariant.withValues(
      alpha: isDark ? 0.35 : 0.45,
    );

    return ColoredBox(
      color: pageBg,
      child: RefreshIndicator(
        onRefresh: () => _refreshTrafficStats(),
        child: ListView(
          padding: EdgeInsets.fromLTRB(
            widget.mobile ? 14 : 24,
            widget.mobile ? 12 : 20,
            widget.mobile ? 14 : 24,
            28,
          ),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 820),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_trafficError != null) ...[
                      _buildTrafficBanner(
                        context,
                        icon: Icons.error_outline_rounded,
                        color: colors.error,
                        message: _trafficError!,
                        actionLabel: '重试',
                        onAction: () => _refreshTrafficStats(),
                      ),
                      const SizedBox(height: 12),
                    ],
                    _buildTrafficHeaderCard(
                      context,
                      rangeSubtitle: range.subtitle,
                      surfaceBg: surfaceBg,
                      borderColor: borderColor,
                    ),
                    if (!_trafficConfig.enable) ...[
                      const SizedBox(height: 12),
                      _buildTrafficBanner(
                        context,
                        icon: Icons.insights_rounded,
                        color: const Color(0xFFFF8800),
                        message: '流量统计当前已关闭，开启后将自动记录今天、本月与上月的各维度流量。',
                        actionLabel: '立即开启',
                        onAction: () => _updateTrafficStatsConfig(
                          _trafficConfig.copyWith(
                            enable: true,
                            detail: true,
                            retentionDays: _trafficConfig.retentionDays < 62
                                ? 62
                                : _trafficConfig.retentionDays,
                          ),
                        ),
                      ),
                    ] else if (!_trafficConfig.detail) ...[
                      const SizedBox(height: 12),
                      _buildTrafficBanner(
                        context,
                        icon: Icons.tune_rounded,
                        color: colors.primary,
                        message: '当前未开启分类明细，仅统计总流量；开启明细后将记录主机、策略与网络接口排行。',
                        actionLabel: '开启明细',
                        onAction: () => _updateTrafficStatsConfig(
                          _trafficConfig.copyWith(detail: true),
                        ),
                      ),
                    ] else if (_trafficPeriod ==
                            MonitorTrafficPeriod.lastMonth &&
                        _trafficConfig.retentionDays < 62) ...[
                      const SizedBox(height: 12),
                      _buildTrafficBanner(
                        context,
                        icon: Icons.history_toggle_off_rounded,
                        color: colors.tertiary,
                        message:
                            '当前数据保留期为 ${_trafficConfig.retentionDays} 天，上月较早日期的数据可能已被自动清理。',
                        actionLabel: '保留 90 天',
                        onAction: () => _updateTrafficStatsConfig(
                          _trafficConfig.copyWith(retentionDays: 90),
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    if (_trafficLoading && result == null)
                      Container(
                        height: 220,
                        decoration: BoxDecoration(
                          color: surfaceBg,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: borderColor),
                        ),
                        child: const Center(
                          child: CircularProgressIndicator(strokeWidth: 2.5),
                        ),
                      )
                    else if (result != null) ...[
                      _buildTrafficSummaryCard(
                        context,
                        result: result,
                        isSingleDay: range.start == range.end,
                        surfaceBg: surfaceBg,
                        borderColor: borderColor,
                      ),
                      const SizedBox(height: 14),
                      _buildTrafficRankingCard(
                        context,
                        result: result,
                        items: items,
                        surfaceBg: surfaceBg,
                        borderColor: borderColor,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTrafficHeaderCard(
    BuildContext context, {
    required String rangeSubtitle,
    required Color surfaceBg,
    required Color borderColor,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        color: surfaceBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: borderColor),
        boxShadow: isDark
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.03),
                  blurRadius: 16,
                  offset: const Offset(0, 4),
                ),
              ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 12, 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [Color(0xFFFFA931), Color(0xFFFF7A00)],
                    ),
                    borderRadius: BorderRadius.circular(13),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFFFF8800).withValues(alpha: 0.28),
                        blurRadius: 10,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: const Icon(
                    Icons.bar_chart_rounded,
                    color: Colors.white,
                    size: 28,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '流量统计',
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.2,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '今日、本月与上月经过 Bettbox 的流量，可按主机名、策略或网络接口分组查看。',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: '更多选项',
                  icon: Icon(
                    Icons.more_horiz_rounded,
                    color: colors.onSurfaceVariant,
                  ),
                  onSelected: (value) {
                    if (value == 'refresh') {
                      unawaited(_refreshTrafficStats());
                    } else if (value == 'settings') {
                      unawaited(_openTrafficSettingsDialog(context));
                    } else if (value == 'clear') {
                      unawaited(_confirmClearTrafficStats(context));
                    }
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(
                      value: 'refresh',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.refresh_rounded, size: 20),
                        title: Text('立即刷新'),
                      ),
                    ),
                    const PopupMenuItem(
                      value: 'settings',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.tune_rounded, size: 20),
                        title: Text('统计设置'),
                      ),
                    ),
                    const PopupMenuDivider(),
                    PopupMenuItem(
                      value: 'clear',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          Icons.delete_outline_rounded,
                          size: 20,
                          color: colors.error,
                        ),
                        title: Text(
                          '清空统计数据',
                          style: TextStyle(color: colors.error),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Divider(height: 1, indent: 20, endIndent: 20, color: borderColor),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final compact = constraints.maxWidth < 340;
                final control = _MonitorPillSegmented<MonitorTrafficPeriod>(
                  values: MonitorTrafficPeriod.values,
                  selected: _trafficPeriod,
                  labelOf: monitorTrafficPeriodLabel,
                  compact: compact,
                  onSelected: _selectTrafficPeriod,
                );
                final label = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '时间段',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      rangeSubtitle,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onSurfaceVariant,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                );
                if (compact) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      label,
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerRight,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: control,
                        ),
                      ),
                    ],
                  );
                }
                return Row(
                  children: [
                    Expanded(child: label),
                    const SizedBox(width: 12),
                    Flexible(
                      flex: 0,
                      child: FittedBox(fit: BoxFit.scaleDown, child: control),
                    ),
                  ],
                );
              },
            ),
          ),
          Divider(height: 1, indent: 20, endIndent: 20, color: borderColor),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final compact = constraints.maxWidth < 340;
                final control = _MonitorPillSegmented<MonitorTrafficGroup>(
                  values: MonitorTrafficGroup.values,
                  selected: _trafficGroup,
                  labelOf: monitorTrafficGroupLabel,
                  compact: compact,
                  onSelected: _selectTrafficGroup,
                );
                final label = Text(
                  '分组',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                );
                if (compact) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      label,
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerRight,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: control,
                        ),
                      ),
                    ],
                  );
                }
                return Row(
                  children: [
                    label,
                    const SizedBox(width: 12),
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: control,
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTrafficSummaryCard(
    BuildContext context, {
    required TrafficStatsResult result,
    required bool isSingleDay,
    required Color surfaceBg,
    required Color borderColor,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final total = result.total;
    final proxyTotal = result.proxyTotal.clamp(0, total);
    final directTotal = (total - proxyTotal).clamp(0, total);
    final proxyRatio = total > 0 ? proxyTotal / total : 0.0;
    final directRatio = total > 0 ? directTotal / total : 0.0;
    const downloadColor = Color(0xFF0A84FF);
    const uploadColor = Color(0xFFFF9500);
    final proxyColor = colors.primary;
    final directColor = isDark
        ? const Color(0xFF4CD964)
        : const Color(0xFF28A745);

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
      decoration: BoxDecoration(
        color: surfaceBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: borderColor),
        boxShadow: isDark
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.025),
                  blurRadius: 14,
                  offset: const Offset(0, 3),
                ),
              ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.end,
            spacing: 16,
            runSpacing: 10,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '总流量',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: colors.surfaceContainerHighest.withValues(
                            alpha: 0.75,
                          ),
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text(
                          monitorRequestCountLabel(
                            result.hits,
                            totalBytes: result.total,
                          ),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    monitorTrafficBytes(total),
                    style: theme.textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.5,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: 16,
                runSpacing: 6,
                children: [
                  _buildMetricPill(
                    context,
                    prefix: '↓',
                    label: '下载',
                    value: monitorTrafficBytes(result.down),
                    color: downloadColor,
                  ),
                  _buildMetricPill(
                    context,
                    prefix: '↑',
                    label: '上传',
                    value: monitorTrafficBytes(result.up),
                    color: uploadColor,
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 14),
          ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: SizedBox(
              height: 6,
              child: total == 0
                  ? ColoredBox(
                      color: colors.surfaceContainerHighest.withValues(
                        alpha: 0.7,
                      ),
                    )
                  : Row(
                      children: [
                        if (proxyTotal > 0)
                          Expanded(
                            flex: (proxyRatio * 1000).round().clamp(1, 1000),
                            child: ColoredBox(color: proxyColor),
                          ),
                        if (directTotal > 0)
                          Expanded(
                            flex: (directRatio * 1000).round().clamp(1, 1000),
                            child: ColoredBox(color: directColor),
                          ),
                      ],
                    ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 16,
            runSpacing: 4,
            children: [
              _buildLegendDot(
                context,
                color: proxyColor,
                label:
                    '代理 ${monitorTrafficBytes(proxyTotal)}'
                    '${total > 0 ? ' (${(proxyRatio * 100).toStringAsFixed(1)}%)' : ''}',
              ),
              _buildLegendDot(
                context,
                color: directColor,
                label:
                    '直连 ${monitorTrafficBytes(directTotal)}'
                    '${total > 0 ? ' (${(directRatio * 100).toStringAsFixed(1)}%)' : ''}',
              ),
              if (result.since.isNotEmpty)
                Text(
                  '记录始于 ${result.since}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
            ],
          ),
          if (result.series.isNotEmpty) ...[
            const SizedBox(height: 14),
            Divider(height: 1, color: borderColor),
            const SizedBox(height: 10),
            _MonitorTrafficBarChart(
              series: result.series,
              hourly: isSingleDay,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMetricPill(
    BuildContext context, {
    required String prefix,
    required String label,
    required String value,
    required Color color,
  }) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(
          '$prefix $label',
          style: theme.textTheme.labelSmall?.copyWith(
            color: color,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w600,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }

  Widget _buildLegendDot(
    BuildContext context, {
    required Color color,
    required String label,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }

  Widget _buildTrafficRankingCard(
    BuildContext context, {
    required TrafficStatsResult result,
    required List<TrafficStatsItem> items,
    required Color surfaceBg,
    required Color borderColor,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final maxItemTotal = items.isEmpty
        ? 1
        : items.first.total.clamp(1, 1 << 60);
    final totalBytes = result.total;
    final rankedSum = items.fold<int>(0, (sum, item) => sum + item.total);
    final hasUnrankedRemainder =
        _query.trim().isEmpty &&
        _trafficGroup != MonitorTrafficGroup.networkInterface &&
        totalBytes > rankedSum &&
        items.length >= 50;

    return Container(
      decoration: BoxDecoration(
        color: surfaceBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: borderColor),
        boxShadow: isDark
            ? null
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.025),
                  blurRadius: 14,
                  offset: const Offset(0, 3),
                ),
              ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 10),
            child: Row(
              children: [
                Text(
                  '按${monitorTrafficGroupLabel(_trafficGroup)}排行',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: colors.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${items.length} 项',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.outline,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const Spacer(),
                if (_trafficLoading)
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
          ),
          Divider(height: 1, color: borderColor),
          if (items.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 42, horizontal: 20),
              child: Column(
                children: [
                  Icon(
                    Icons.bar_chart_rounded,
                    size: 40,
                    color: colors.outline.withValues(alpha: 0.45),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    _query.trim().isNotEmpty
                        ? '没有匹配「${_query.trim()}」的流量记录'
                        : '该时间段暂无${monitorTrafficGroupLabel(_trafficGroup)}流量记录',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  if (_query.trim().isEmpty && _trafficConfig.enable) ...[
                    const SizedBox(height: 4),
                    Text(
                      '网络流量经过 Bettbox 后会自动统计并按天保存在本机',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.outline,
                      ),
                    ),
                  ],
                ],
              ),
            )
          else
            Column(
              children: [
                for (var index = 0; index < items.length; index++) ...[
                  if (index > 0)
                    Divider(
                      height: 1,
                      indent: 68,
                      endIndent: 20,
                      color: borderColor.withValues(alpha: 0.7),
                    ),
                  _MonitorTrafficRankRow(
                    key: ValueKey('${_trafficGroup.name}:${items[index].name}'),
                    item: items[index],
                    group: _trafficGroup,
                    ratio: items[index].total / maxItemTotal,
                    siteIconEnabled: _trafficConfig.siteIcon,
                    onTap: () => _openTrafficItemDetail(context, items[index]),
                  ),
                ],
                if (hasUnrankedRemainder) ...[
                  Divider(height: 1, color: borderColor.withValues(alpha: 0.7)),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 12,
                    ),
                    child: Row(
                      children: [
                        Text(
                          '其余低流量条目合计',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          monitorTrafficBytes(totalBytes - rankedSum),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildTrafficBanner(
    BuildContext context, {
    required IconData icon,
    required Color color,
    required String message,
    required String actionLabel,
    required VoidCallback onAction,
  }) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.28)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 20, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurface,
              ),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton.tonal(
            style: FilledButton.styleFrom(
              visualDensity: VisualDensity.compact,
              backgroundColor: color.withValues(alpha: 0.16),
              foregroundColor: color,
            ),
            onPressed: onAction,
            child: Text(actionLabel),
          ),
        ],
      ),
    );
  }
}

class _MonitorPillSegmented<T> extends StatelessWidget {
  final List<T> values;
  final T selected;
  final String Function(T) labelOf;
  final ValueChanged<T> onSelected;
  final bool compact;

  const _MonitorPillSegmented({
    required this.values,
    required this.selected,
    required this.labelOf,
    required this.onSelected,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final trackColor = isDark
        ? colors.surfaceContainerHighest.withValues(alpha: 0.85)
        : colors.onSurface.withValues(alpha: 0.065);
    final thumbColor = isDark ? colors.surfaceContainerLow : Colors.white;

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: trackColor,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final item in values)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => onSelected(item),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 11 : 14,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: item == selected ? thumbColor : Colors.transparent,
                  borderRadius: BorderRadius.circular(999),
                  boxShadow: item == selected && !isDark
                      ? [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.08),
                            blurRadius: 6,
                            offset: const Offset(0, 1),
                          ),
                        ]
                      : null,
                ),
                child: Text(
                  labelOf(item),
                  style: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: item == selected
                        ? FontWeight.w600
                        : FontWeight.w500,
                    color: item == selected
                        ? colors.onSurface
                        : colors.onSurfaceVariant,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _MonitorTrafficRankRow extends StatelessWidget {
  final TrafficStatsItem item;
  final MonitorTrafficGroup group;
  final double ratio;
  final bool siteIconEnabled;
  final VoidCallback onTap;

  const _MonitorTrafficRankRow({
    super.key,
    required this.item,
    required this.group,
    required this.ratio,
    required this.siteIconEnabled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final displayTitle = group == MonitorTrafficGroup.networkInterface
        ? monitorTrafficInterfaceLabel(item.name)
        : monitorCompactWhitespace(item.name);
    final barColor = switch (group) {
      MonitorTrafficGroup.host => colors.primary,
      MonitorTrafficGroup.policy => const Color(0xFFFF8800),
      MonitorTrafficGroup.networkInterface => const Color(0xFF34C759),
    };

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 13, 12, 13),
        child: Row(
          children: [
            _MonitorTrafficAvatar(
              group: group,
              name: item.name,
              siteIconEnabled: siteIconEnabled,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Expanded(
                        child: Text(
                          displayTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                            fontSize: 15,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        monitorTrafficBytes(item.total),
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  LayoutBuilder(
                    builder: (context, rowConstraints) {
                      final requestWidget = Text(
                        monitorRequestCountLabel(
                          item.hits,
                          totalBytes: item.total,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      );
                      final detailWidget = Text(
                        '↓ ${monitorTrafficBytes(item.down)}  ↑ ${monitorTrafficBytes(item.up)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      );
                      if (rowConstraints.maxWidth < 220) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            requestWidget,
                            const SizedBox(height: 2),
                            detailWidget,
                          ],
                        );
                      }
                      return Row(
                        children: [
                          Expanded(child: requestWidget),
                          const SizedBox(width: 8),
                          Flexible(flex: 0, child: detailWidget),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: SizedBox(
                      height: 3,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          ColoredBox(
                            color: colors.onSurface.withValues(alpha: 0.055),
                          ),
                          FractionallySizedBox(
                            alignment: Alignment.centerLeft,
                            widthFactor: ratio.clamp(0.0, 1.0),
                            child: ColoredBox(
                              color: barColor.withValues(alpha: 0.65),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Icon(
              Icons.chevron_right_rounded,
              size: 20,
              color: colors.outline.withValues(alpha: 0.7),
            ),
          ],
        ),
      ),
    );
  }
}

class _MonitorTrafficAvatar extends StatefulWidget {
  final MonitorTrafficGroup group;
  final String name;
  final bool siteIconEnabled;
  final double size;

  const _MonitorTrafficAvatar({
    required this.group,
    required this.name,
    required this.siteIconEnabled,
    this.size = 38,
  });

  @override
  State<_MonitorTrafficAvatar> createState() => _MonitorTrafficAvatarState();
}

class _MonitorTrafficAvatarState extends State<_MonitorTrafficAvatar> {
  static const _pastelPalettes = [
    (bg: Color(0xFFFDE7EC), fg: Color(0xFFD93860)),
    (bg: Color(0xFFFFEFE0), fg: Color(0xFFD97214)),
    (bg: Color(0xFFE7F0FF), fg: Color(0xFF2563EB)),
    (bg: Color(0xFFE9E7FF), fg: Color(0xFF5B4BDB)),
    (bg: Color(0xFFE4F7EE), fg: Color(0xFF15803D)),
    (bg: Color(0xFFE4F4FA), fg: Color(0xFF0E7490)),
    (bg: Color(0xFFF6E8FB), fg: Color(0xFF9333EA)),
  ];

  File? _siteFile;
  String _resolvedDomain = '';

  @override
  void initState() {
    super.initState();
    _loadSiteIcon();
  }

  @override
  void didUpdateWidget(_MonitorTrafficAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.group != widget.group ||
        oldWidget.name != widget.name ||
        oldWidget.siteIconEnabled != widget.siteIconEnabled) {
      _loadSiteIcon();
    }
  }

  void _loadSiteIcon() {
    if (widget.group != MonitorTrafficGroup.host || !widget.siteIconEnabled) {
      _siteFile = null;
      _resolvedDomain = '';
      return;
    }
    final domain = siteIconDomainOf(widget.name);
    _resolvedDomain = domain;
    if (domain.isEmpty || InternetAddress.tryParse(domain) != null) {
      _siteFile = null;
      return;
    }
    _siteFile = siteIconCache.peek(domain);
    if (_siteFile != null || siteIconCache.contains(domain)) return;
    siteIconCache.get(domain).then((file) {
      if (!mounted || widget.name != _nameKey || file == null) return;
      setState(() => _siteFile = file);
    });
  }

  String get _nameKey => widget.name;

  ({Color bg, Color fg}) _paletteFor(String seed, bool isDark) {
    var hash = 0;
    for (final unit in seed.codeUnits) {
      hash = (hash * 31 + unit) & 0x7fffffff;
    }
    final palette = _pastelPalettes[hash % _pastelPalettes.length];
    if (!isDark) return palette;
    return (
      bg: palette.fg.withValues(alpha: 0.22),
      fg: Color.lerp(palette.fg, Colors.white, 0.45)!,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final size = widget.size;
    final radius = BorderRadius.circular(size * 0.26);

    if (widget.group == MonitorTrafficGroup.networkInterface) {
      final (icon, accent) = switch (widget.name) {
        'wifi_ethernet' => (Icons.wifi_rounded, const Color(0xFF0A84FF)),
        'cellular' => (Icons.cell_tower_rounded, const Color(0xFF34C759)),
        'vpn' => (Icons.vpn_lock_rounded, const Color(0xFF7C4DFF)),
        'loopback' => (Icons.loop_rounded, const Color(0xFF64748B)),
        _ => (Icons.settings_ethernet_rounded, const Color(0xFF0EA5E9)),
      };
      return Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: accent.withValues(alpha: isDark ? 0.22 : 0.12),
          borderRadius: radius,
          border: Border.all(
            color: accent.withValues(alpha: isDark ? 0.35 : 0.18),
          ),
        ),
        child: Icon(icon, size: size * 0.54, color: accent),
      );
    }

    if (widget.group == MonitorTrafficGroup.policy) {
      final upper = monitorCompactWhitespace(widget.name).toUpperCase();
      final flag = monitorExtractLeadingFlagEmoji(widget.name);
      final palette = upper == 'DIRECT'
          ? (
              bg: isDark
                  ? const Color(0xFF5B4BDB).withValues(alpha: 0.26)
                  : const Color(0xFFECEBFF),
              fg: isDark ? const Color(0xFFB4A9FF) : const Color(0xFF5B4BDB),
            )
          : upper.startsWith('REJECT')
          ? (
              bg: isDark
                  ? const Color(0xFFEF4444).withValues(alpha: 0.24)
                  : const Color(0xFFFEE2E2),
              fg: isDark ? const Color(0xFFFCA5A5) : const Color(0xFFDC2626),
            )
          : _paletteFor(widget.name, isDark);
      return Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: palette.bg,
          borderRadius: radius,
          border: Border.all(
            color: palette.fg.withValues(alpha: isDark ? 0.28 : 0.18),
          ),
        ),
        child: Text(
          flag ?? monitorPolicyBadgeText(widget.name),
          style: TextStyle(
            fontSize: flag != null ? size * 0.54 : size * 0.44,
            fontWeight: FontWeight.w700,
            color: palette.fg,
            height: 1.05,
          ),
        ),
      );
    }

    // 主机维度：优先展示站点图标，否则展示柔和彩色首字母 / IP 地球图标
    final isIp = InternetAddress.tryParse(widget.name) != null;
    final palette = _paletteFor(widget.name, isDark);
    final letter = widget.name.trim().isEmpty
        ? '?'
        : widget.name.trim().substring(0, 1).toUpperCase();
    final placeholder = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: palette.bg,
        borderRadius: radius,
        border: Border.all(
          color: palette.fg.withValues(alpha: isDark ? 0.26 : 0.18),
        ),
      ),
      child: isIp
          ? Icon(Icons.public_rounded, size: size * 0.52, color: palette.fg)
          : Text(
              letter,
              style: TextStyle(
                fontSize: size * 0.44,
                fontWeight: FontWeight.w700,
                color: palette.fg,
                height: 1,
              ),
            ),
    );
    final file = widget.siteIconEnabled ? _siteFile : null;
    if (file == null) return placeholder;
    return ClipRRect(
      borderRadius: radius,
      child: Image(
        image: siteIconCache.imageOf(
          _resolvedDomain,
          file,
          size.toInt(),
          devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
        ),
        width: size,
        height: size,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.medium,
        gaplessPlayback: true,
        frameBuilder: (_, child, frame, syncLoaded) =>
            syncLoaded || frame != null ? child : placeholder,
        errorBuilder: (_, _, _) => placeholder,
      ),
    );
  }
}

class _MonitorTrafficBarChart extends StatefulWidget {
  final List<TrafficStatsPoint> series;
  final bool hourly;

  const _MonitorTrafficBarChart({
    required this.series,
    required this.hourly,
  });

  @override
  State<_MonitorTrafficBarChart> createState() =>
      _MonitorTrafficBarChartState();
}

class _MonitorTrafficBarChartState extends State<_MonitorTrafficBarChart> {
  int? _selected;

  @override
  void didUpdateWidget(_MonitorTrafficBarChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.series.length != widget.series.length ||
        oldWidget.hourly != widget.hourly) {
      _selected = null;
    }
  }

  String _axisLabel(TrafficStatsPoint point) {
    if (widget.hourly) return point.label;
    return int.tryParse(point.label.split('-').last)?.toString() ?? point.label;
  }

  String _title(TrafficStatsPoint point) {
    if (widget.hourly) {
      final h = (int.tryParse(point.label) ?? 0).toString().padLeft(2, '0');
      return '$h:00 ~ $h:59';
    }
    return point.label;
  }

  bool _showLabel(int index) {
    final length = widget.series.length;
    if (length <= 7) return true;
    if (widget.hourly) return index % 6 == 0 || index == length - 1;
    return index == 0 || (index + 1) % 5 == 0 || index == length - 1;
  }

  void _pick(Offset position, double width) {
    final length = widget.series.length;
    if (length == 0 || width <= 0) return;
    final index = (position.dx / width * length).floor().clamp(0, length - 1);
    setState(() => _selected = index);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final series = widget.series;
    final selected = _selected;
    final point = selected != null && selected < series.length
        ? series[selected]
        : null;
    final muted = theme.textTheme.labelSmall?.copyWith(
      color: colors.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 18,
          child: Row(
            children: [
              Text(
                widget.hourly ? '今日分时趋势' : '每日流量趋势',
                style: muted?.copyWith(fontWeight: FontWeight.w600),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  point == null
                      ? '点击柱状图查看具体时段明细'
                      : '${_title(point)}  ·  ↓ ${monitorTrafficBytes(point.down)}  ↑ ${monitorTrafficBytes(point.up)}'
                            '${point.hits > 0 ? '  ·  ${monitorRequestCountLabel(point.hits)}' : ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.end,
                  style: muted,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        LayoutBuilder(
          builder: (_, constraints) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (details) =>
                _pick(details.localPosition, constraints.maxWidth),
            onHorizontalDragUpdate: (details) =>
                _pick(details.localPosition, constraints.maxWidth),
            child: SizedBox(
              height: 108,
              width: constraints.maxWidth,
              child: CustomPaint(
                painter: _MonitorTrafficBarPainter(
                  series: series,
                  selected: selected,
                  downColor: const Color(0xFF0A84FF),
                  upColor: const Color(0xFFFF9500),
                  trackColor: colors.onSurface.withValues(alpha: 0.05),
                  labelStyle: muted ?? const TextStyle(fontSize: 11),
                  labels: [
                    for (var i = 0; i < series.length; i++)
                      _showLabel(i) ? _axisLabel(series[i]) : '',
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _MonitorTrafficBarPainter extends CustomPainter {
  final List<TrafficStatsPoint> series;
  final int? selected;
  final Color downColor;
  final Color upColor;
  final Color trackColor;
  final TextStyle labelStyle;
  final List<String> labels;

  const _MonitorTrafficBarPainter({
    required this.series,
    required this.selected,
    required this.downColor,
    required this.upColor,
    required this.trackColor,
    required this.labelStyle,
    required this.labels,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (series.isEmpty) return;
    const labelHeight = 18.0;
    final chartHeight = size.height - labelHeight;
    final slot = size.width / series.length;
    final barWidth = (slot * 0.56).clamp(3.0, 16.0).toDouble();
    var peak = 0;
    for (final point in series) {
      final sum = point.up + point.down;
      if (sum > peak) peak = sum;
    }
    final radius = Radius.circular((barWidth / 2).clamp(1.5, 4.0));

    for (var i = 0; i < series.length; i++) {
      final point = series[i];
      final left = slot * i + (slot - barWidth) / 2;
      final dim = selected != null && selected != i;
      canvas.drawRRect(
        RRect.fromLTRBR(left, 0, left + barWidth, chartHeight, radius),
        Paint()..color = trackColor,
      );
      final total = point.up + point.down;
      if (peak > 0 && total > 0) {
        final height = (chartHeight * total / peak)
            .clamp(2.5, chartHeight)
            .toDouble();
        final downHeight = height * point.down / total;
        final top = chartHeight - height;
        final rect = RRect.fromLTRBR(
          left,
          top,
          left + barWidth,
          chartHeight,
          radius,
        );
        canvas.save();
        canvas.clipRRect(rect);
        canvas.drawRect(
          Rect.fromLTRB(left, top, left + barWidth, chartHeight - downHeight),
          Paint()..color = upColor.withValues(alpha: dim ? 0.32 : 0.92),
        );
        canvas.drawRect(
          Rect.fromLTRB(
            left,
            chartHeight - downHeight,
            left + barWidth,
            chartHeight,
          ),
          Paint()..color = downColor.withValues(alpha: dim ? 0.32 : 0.92),
        );
        canvas.restore();
      }
      final label = i < labels.length ? labels[i] : '';
      if (label.isEmpty) continue;
      final painter = TextPainter(
        text: TextSpan(text: label, style: labelStyle),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();
      final x = (slot * i + slot / 2 - painter.width / 2)
          .clamp(0.0, (size.width - painter.width).clamp(0.0, size.width))
          .toDouble();
      painter.paint(canvas, Offset(x, chartHeight + 4));
      painter.dispose();
    }
  }

  @override
  bool shouldRepaint(_MonitorTrafficBarPainter oldDelegate) =>
      oldDelegate.series != series ||
      oldDelegate.selected != selected ||
      oldDelegate.downColor != downColor ||
      oldDelegate.upColor != upColor ||
      oldDelegate.trackColor != trackColor;
}

class _MonitorTrafficDetailContent extends StatelessWidget {
  final TrafficStatsItem item;
  final MonitorTrafficGroup group;
  final MonitorTrafficPeriod period;
  final String rangeSubtitle;
  final int overallTotalBytes;
  final bool siteIconEnabled;
  final Future<TrafficStatsResult> detailFuture;
  final void Function(String? hostQuery)? onJumpToRequests;

  const _MonitorTrafficDetailContent({
    required this.item,
    required this.group,
    required this.period,
    required this.rangeSubtitle,
    required this.overallTotalBytes,
    required this.siteIconEnabled,
    required this.detailFuture,
    this.onJumpToRequests,
  });

  String get _displayName => group == MonitorTrafficGroup.networkInterface
      ? monitorTrafficInterfaceLabel(item.name)
      : monitorCompactWhitespace(item.name);

  String get _subSectionTitle => switch (group) {
    MonitorTrafficGroup.host => '子域名明细',
    MonitorTrafficGroup.policy => '关联主机明细',
    MonitorTrafficGroup.networkInterface => '底层网卡明细',
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final share = overallTotalBytes > 0
        ? (item.total / overallTotalBytes * 100)
        : 0.0;

    return FutureBuilder<TrafficStatsResult>(
      future: detailFuture,
      builder: (context, snapshot) {
        final detail = snapshot.data;
        final resolvedItem = switch (group) {
          MonitorTrafficGroup.host => detail?.hosts.firstOrNull ?? item,
          MonitorTrafficGroup.policy => detail?.nodes.firstOrNull ?? item,
          MonitorTrafficGroup.networkInterface =>
            detail?.interfaces.firstOrNull ?? item,
        };
        final subs = resolvedItem.subs;
        final series = detail?.series ?? const <TrafficStatsPoint>[];

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
              child: Row(
                children: [
                  _MonitorTrafficAvatar(
                    group: group,
                    name: item.name,
                    siteIconEnabled: siteIconEnabled,
                    size: 42,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _displayName,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${monitorTrafficPeriodLabel(period)}（$rangeSubtitle）· ${monitorTrafficGroupLabel(group)}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '复制统计摘要',
                    onPressed: () async {
                      final text = [
                        '${monitorTrafficGroupLabel(group)}：$_displayName',
                        '时间段：${monitorTrafficPeriodLabel(period)}（$rangeSubtitle）',
                        '总流量：${monitorTrafficBytes(resolvedItem.total)}（占比 ${share.toStringAsFixed(1)}%）',
                        '下载：${monitorTrafficBytes(resolvedItem.down)}',
                        '上传：${monitorTrafficBytes(resolvedItem.up)}',
                        '请求数：${monitorRequestCountLabel(resolvedItem.hits)}',
                      ].join('\n');
                      await Clipboard.setData(ClipboardData(text: text));
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('已复制流量统计摘要')),
                        );
                      }
                    },
                    icon: const Icon(Icons.copy_outlined, size: 20),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded, size: 20),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _detailStatTile(
                          context,
                          label: '总流量',
                          value: monitorTrafficBytes(resolvedItem.total),
                          sub: '占比 ${share.toStringAsFixed(1)}%',
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _detailStatTile(
                          context,
                          label: '请求数',
                          value:
                              resolvedItem.hits <= 0 && resolvedItem.total > 0
                              ? '—'
                              : monitorFormatInt(resolvedItem.hits),
                          sub: resolvedItem.hits <= 0 && resolvedItem.total > 0
                              ? '延续或历史流量'
                              : '次连接',
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: _detailStatTile(
                          context,
                          label: '↓ 下载',
                          value: monitorTrafficBytes(resolvedItem.down),
                          accent: const Color(0xFF0A84FF),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _detailStatTile(
                          context,
                          label: '↑ 上传',
                          value: monitorTrafficBytes(resolvedItem.up),
                          accent: const Color(0xFFFF9500),
                        ),
                      ),
                    ],
                  ),
                  if (series.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: _MonitorTrafficBarChart(
                        series: series,
                        hourly: false,
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Text(
                    '$_subSectionTitle（${subs.length}）',
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: colors.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (snapshot.connectionState == ConnectionState.waiting &&
                      subs.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 24),
                      child: Center(
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  else if (subs.isEmpty)
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Text(
                        group == MonitorTrafficGroup.host
                            ? '当前时间段该主机没有拆分记录到独立子域名'
                            : '当前时间段暂无更细分的子项记录',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    )
                  else
                    Container(
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        children: [
                          for (var i = 0; i < subs.length; i++) ...[
                            if (i > 0)
                              Divider(
                                height: 1,
                                indent: 14,
                                endIndent: 14,
                                color: colors.outlineVariant.withValues(
                                  alpha: 0.45,
                                ),
                              ),
                            InkWell(
                              onTap:
                                  onJumpToRequests == null ||
                                      group ==
                                          MonitorTrafficGroup.networkInterface
                                  ? null
                                  : () => onJumpToRequests!(subs[i].name),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 10,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            subs[i].name,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: theme.textTheme.bodyMedium
                                                ?.copyWith(
                                                  fontWeight: FontWeight.w500,
                                                ),
                                          ),
                                          if (subs[i].hits > 0) ...[
                                            const SizedBox(height: 2),
                                            Text(
                                              monitorRequestCountLabel(
                                                subs[i].hits,
                                                totalBytes: subs[i].total,
                                              ),
                                              style: theme.textTheme.labelSmall
                                                  ?.copyWith(
                                                    color:
                                                        colors.onSurfaceVariant,
                                                    fontFeatures: const [
                                                      FontFeature.tabularFigures(),
                                                    ],
                                                  ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.end,
                                      children: [
                                        Text(
                                          monitorTrafficBytes(subs[i].total),
                                          style: theme.textTheme.bodyMedium
                                              ?.copyWith(
                                                fontWeight: FontWeight.w600,
                                                fontFeatures: const [
                                                  FontFeature.tabularFigures(),
                                                ],
                                              ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          '↓ ${monitorTrafficBytes(subs[i].down)}  ↑ ${monitorTrafficBytes(subs[i].up)}',
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                                color: colors.onSurfaceVariant,
                                                fontFeatures: const [
                                                  FontFeature.tabularFigures(),
                                                ],
                                              ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                ],
              ),
            ),
            if (onJumpToRequests != null) ...[
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: () => onJumpToRequests!(null),
                      icon: const Icon(Icons.filter_list_rounded, size: 18),
                      label: const Text('在最近请求中筛选'),
                    ),
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _detailStatTile(
    BuildContext context, {
    required String label,
    required String value,
    String? sub,
    Color? accent,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: accent ?? colors.onSurfaceVariant,
              fontWeight: accent != null ? FontWeight.w600 : null,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          if (sub != null) ...[
            const SizedBox(height: 2),
            Text(
              sub,
              style: theme.textTheme.labelSmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _MonitorTrafficSettingsDialog extends StatefulWidget {
  final TrafficStatsProps initial;
  final Future<void> Function(TrafficStatsProps next) onSave;
  final Future<void> Function() onClear;

  const _MonitorTrafficSettingsDialog({
    required this.initial,
    required this.onSave,
    required this.onClear,
  });

  @override
  State<_MonitorTrafficSettingsDialog> createState() =>
      _MonitorTrafficSettingsDialogState();
}

class _MonitorTrafficSettingsDialogState
    extends State<_MonitorTrafficSettingsDialog> {
  late TrafficStatsProps _props;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _props = widget.initial;
  }

  Future<void> _apply(TrafficStatsProps next) async {
    setState(() {
      _props = next;
      _saving = true;
    });
    try {
      await widget.onSave(next);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AlertDialog(
      title: const Text('流量统计设置'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('启用流量统计'),
                subtitle: const Text('按天在本机统计经过 Bettbox 的流量与请求数'),
                value: _props.enable,
                onChanged: _saving
                    ? null
                    : (value) => _apply(_props.copyWith(enable: value)),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('记录分类明细'),
                subtitle: const Text('统计主机、策略、网络接口与子项排行'),
                value: _props.detail,
                onChanged: _saving || !_props.enable
                    ? null
                    : (value) => _apply(_props.copyWith(detail: value)),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('显示网站图标'),
                subtitle: const Text('在主机排行中展示网站图标，关闭则显示首字母徽章'),
                value: _props.siteIcon,
                onChanged: _saving
                    ? null
                    : (value) => _apply(_props.copyWith(siteIcon: value)),
              ),
              const SizedBox(height: 12),
              Text(
                '历史保留天数',
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const SizedBox(height: 6),
              Text(
                '选择 62 天或 90 天可完整查看上月整月统计',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final days in trafficStatsRetentionOptions)
                    ChoiceChip(
                      label: Text('$days 天'),
                      selected: _props.retentionDays == days,
                      onSelected: _saving
                          ? null
                          : (_) => _apply(_props.copyWith(retentionDays: days)),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              const Divider(height: 1),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: colors.error,
                  side: BorderSide(color: colors.error.withValues(alpha: 0.45)),
                ),
                onPressed: _saving ? null : widget.onClear,
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                label: const Text('清空全部流量统计数据'),
              ),
            ],
          ),
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('完成'),
        ),
      ],
    );
  }
}
