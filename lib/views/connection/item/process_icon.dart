part of '../item.dart';

final _iconCache = <String, Uint8List?>{};
final _iconLoads = <String, Future<Uint8List?>>{};
// BETTBOX-CUSTOM: 图标尺寸可配置，按实际渲染过的（逻辑尺寸, dpr）组合回收 ResizeImage 缓存。
final _iconRenderKeys = <String, Set<(int, double)>>{};
const _maxIconCacheSize = 100;
Uint8List? _defaultIconCache;
Future<Uint8List?>? _defaultIconFuture;

void _addToIconCache(String key, Uint8List? value) {
  _iconCache.remove(key);
  while (_iconCache.length >= _maxIconCacheSize) {
    final evictedKey = _iconCache.keys.first;
    final evicted = _iconCache.remove(evictedKey);
    // BETTBOX-CUSTOM: 按实际渲染过的（逻辑尺寸, dpr）组合回收，面板复用不同尺寸也能释放。
    final renderKeys = _iconRenderKeys.remove(evictedKey);
    if (evicted != null && renderKeys != null) {
      for (final (size, dpr) in renderKeys) {
        // Flutter 3.47 的 ResizeImage 没有 useLogicalSize，按物理像素解码。
        final decodeSize = (size * dpr).round();
        ResizeImage(
              MemoryImage(evicted),
              width: decodeSize,
              height: decodeSize,
              allowUpscaling: false,
            )
            .obtainKey(ImageConfiguration.empty)
            .then((cacheKey) => imageCache.evict(cacheKey, includeLive: false));
      }
    }
  }

  _iconCache[key] = value;
}

Future<Uint8List?> _getPackageIcon(String process, String processPath) {
  if (process.isEmpty && processPath.isEmpty) {
    return _getDefaultPackageIcon();
  }
  final cacheKey = '$process\n$processPath';
  if (_iconCache.containsKey(cacheKey)) {
    return Future.value(_iconCache[cacheKey]);
  }
  return _iconLoads[cacheKey] ??=
      () async {
        var icon = system.isDesktop && !system.isMacOS
            ? await processIcon.get(processPath)
            : await app.getPackageIcon(process, processPath: processPath);
        if (icon == null && system.isMacOS) {
          await Future<void>.delayed(const Duration(milliseconds: 120));
          icon = await app.getPackageIcon(
            process,
            processPath: processPath,
            forceRefresh: true,
          );
        }
        if (icon == null && !system.isMacOS) {
          return _getDefaultPackageIcon();
        }
        if (icon != null) _addToIconCache(cacheKey, icon);
        return icon;
      }().whenComplete(() {
        _iconLoads.remove(cacheKey);
      });
}

Future<Uint8List?> _getDefaultPackageIcon() {
  final cachedIcon = _defaultIconCache;
  if (cachedIcon != null) {
    return Future.value(cachedIcon);
  }
  return _defaultIconFuture ??= app.getPackageIcon('').then((icon) {
    if (icon != null) {
      _defaultIconCache = icon;
    }
    _defaultIconFuture = null;
    return icon;
  });
}

// BETTBOX-CUSTOM: 保留公开的 processPath / size 参数与 macOS 补取逻辑，供连接列表与网络面板共用。
class ConnectionProcessIcon extends StatefulWidget {
  final String process;
  final String processPath;
  final String port;
  final double size;
  final Function(String)? onClick;
  final bool dimmed;

  const ConnectionProcessIcon({
    super.key,
    required this.process,
    this.processPath = '',
    this.port = '',
    this.size = 42,
    this.onClick,
    this.dimmed = false,
  });

  @override
  State<ConnectionProcessIcon> createState() => _ConnectionProcessIconState();
}

class _ConnectionProcessIconState extends State<ConnectionProcessIcon> {
  late Future<Uint8List?> _iconFuture;

  @override
  void initState() {
    super.initState();
    _iconFuture = _getPackageIcon(widget.process, widget.processPath);
  }

  IconData get _fallbackIcon {
    if (widget.port == '53') return Icons.dns_outlined;
    if (widget.processPath.isNotEmpty) return Icons.settings_suggest_outlined;
    return Icons.terminal;
  }

  @override
  void didUpdateWidget(ConnectionProcessIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.process != widget.process ||
        oldWidget.processPath != widget.processPath) {
      _iconFuture = _getPackageIcon(widget.process, widget.processPath);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cacheKey = '${widget.process}\n${widget.processPath}';
    final iconSize = widget.size.round();
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context);
    final alphaFactor = widget.dimmed ? 0.6 : 1.0;
    return RepaintBoundary(
      child: GestureDetector(
        onTap: () {
          if (widget.process.isEmpty) return;
          widget.onClick?.call(widget.process);
        },
        child: Container(
          margin: const EdgeInsets.only(top: 4),
          width: widget.size,
          height: widget.size,
          alignment: Alignment.center,
          child: FutureBuilder<Uint8List?>(
            key: ValueKey(cacheKey),
            initialData: _iconCache[cacheKey],
            future: _iconFuture,
            builder: (context, snapshot) {
              final iconBytes = snapshot.data;
              if (iconBytes == null) {
                if (system.isDesktop) {
                  final onSurfaceVariant = context.colorScheme.onSurfaceVariant;
                  return DecoratedBox(
                    decoration: BoxDecoration(
                      color: onSurfaceVariant.withAlpha(
                        (15 * alphaFactor).round(),
                      ),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: SizedBox(
                      width: widget.size,
                      height: widget.size,
                      child: AppIcon(
                        snapshot.connectionState == ConnectionState.done
                            ? _fallbackIcon
                            : Icons.terminal,
                        size: widget.size * 22 / 38,
                        color: onSurfaceVariant.withValues(
                          alpha: 0.8 * alphaFactor,
                        ),
                      ),
                    ),
                  );
                }
                return AppIcon(Icons.apps_outlined, size: widget.size);
              }
              if (dpr != null && _iconCache.containsKey(cacheKey)) {
                (_iconRenderKeys[cacheKey] ??= {}).add((iconSize, dpr));
              }
              // Flutter 3.47 的 ResizeImage 没有 useLogicalSize，按物理像素解码。
              final decodeSize = dpr == null
                  ? iconSize
                  : (iconSize * dpr).round();
              return Image(
                image: ResizeImage(
                  MemoryImage(iconBytes),
                  width: decodeSize,
                  height: decodeSize,
                  allowUpscaling: false,
                ),
                width: widget.size,
                height: widget.size,
                opacity: widget.dimmed
                    ? const AlwaysStoppedAnimation<double>(0.6)
                    : null,
                filterQuality: FilterQuality.medium,
                gaplessPlayback: true,
              );
            },
          ),
        ),
      ),
    );
  }
}
