part of '../system.dart';

class MacOSNetworkState {
  final String serviceName;
  final String fingerprint;

  const MacOSNetworkState({
    required this.serviceName,
    required this.fingerprint,
  });
}

String? parseMacOSTunRouteConflict(String output) {
  String? valueForKey(String key) {
    return RegExp(
      '^\\s*$key:\\s*(\\S+)\\s*\$',
      multiLine: true,
    ).firstMatch(output)?.group(1);
  }

  final interface = valueForKey('interface');
  if (valueForKey('destination') != '1.0.0.0' ||
      valueForKey('mask') != '255.0.0.0' ||
      interface == null ||
      !interface.startsWith('utun')) {
    return null;
  }
  return interface;
}

class MacOS {
  static MacOS? _instance;
  static const _dnsBackupFileName = 'macos_system_dns_backup.json';
  static const _hijackDns = '223.5.5.5'; // BETTBOX-CUSTOM: macOS DNS 托管
  final Lock _dnsLock = Lock();

  MacOS._internal();

  factory MacOS() {
    _instance ??= MacOS._internal();
    return _instance!;
  }

  Future<String?> getTunRouteConflictInterface() async {
    final result = await Process.run('/sbin/route', ['-n', 'get', '1.0.0.1']);
    if (result.exitCode != 0) return null;
    return parseMacOSTunRouteConflict(result.stdout.toString());
  }

  Future<({String device, String gateway})?> _getDefaultRoute() async {
    final result = await Process.run('route', ['-n', 'get', 'default']);
    if (result.exitCode != 0) return null;

    final output = result.stdout.toString();
    String? valueForKey(String key) {
      final prefix = '$key:';
      final line = output
          .split('\n')
          .map((line) => line.trim())
          .firstWhere((line) => line.startsWith(prefix), orElse: () => '');
      if (line.isEmpty) return null;
      return line.substring(prefix.length).trim();
    }

    final device = valueForKey('interface');
    final gateway = valueForKey('gateway');
    if (device == null ||
        device.isEmpty ||
        gateway == null ||
        gateway.isEmpty) {
      return null;
    }
    return (device: device, gateway: gateway);
  }

  Future<String?> _getServiceNameForDevice(String device) async {
    final serviceResult = await Process.run('networksetup', [
      '-listnetworkserviceorder',
    ]);
    if (serviceResult.exitCode != 0) return null;

    final serviceOutput = serviceResult.stdout.toString();
    final currentService = serviceOutput
        .split('\n\n')
        .firstWhere(
          (section) => section.contains('Device: $device)'),
          orElse: () => '',
        );
    if (currentService.isEmpty) return null;

    final serviceNameLine = currentService
        .split('\n')
        .firstWhere(
          (line) => RegExp(r'^\(\d+\).*').hasMatch(line),
          orElse: () => '',
        );
    final match = RegExp(r'^\(\d+\)\s+(.+)$')
        .firstMatch(serviceNameLine.trim());
    return match?.group(1)?.trim();
  }

  Future<String?> get defaultServiceName async {
    final route = await _getDefaultRoute();
    if (route == null) return null;
    return _getServiceNameForDevice(route.device);
  }

  Future<MacOSNetworkState?> _getDefaultNetworkState() async {
    final route = await _getDefaultRoute();
    if (route == null) return null;

    final serviceName = await _getServiceNameForDevice(route.device);
    if (serviceName == null) return null;

    final addressResult = await Process.run('ipconfig', [
      'getifaddr',
      route.device,
    ]);
    final address = addressResult.exitCode == 0
        ? addressResult.stdout.toString().trim()
        : '';
    if (address.isEmpty) return null;

    final summaryResult = await Process.run('ipconfig', [
      'getsummary',
      route.device,
    ]);
    final summary = summaryResult.exitCode == 0
        ? summaryResult.stdout.toString()
        : '';

    String summaryValue(RegExp pattern) {
      return pattern.firstMatch(summary)?.group(1)?.trim() ?? '';
    }

    final connectionId = summaryValue(
      RegExp(r'^\s*ConnectionID\s*:\s*(.+)$', multiLine: true),
    );
    final dhcpServer = summaryValue(
      RegExp(r'^\s*server_identifier \(ip\):\s*(.+)$', multiLine: true),
    );
    final dhcpDns = summaryValue(
      RegExp(r'^\s*domain_name_server \(ip_mult\):\s*(.+)$', multiLine: true),
    );
    final fingerprint = [
      route.device,
      route.gateway,
      serviceName,
      address,
      connectionId,
      dhcpServer,
      dhcpDns,
    ].join('|');

    return MacOSNetworkState(
      serviceName: serviceName,
      fingerprint: fingerprint,
    );
  }

  Future<MacOSNetworkState?> get defaultNetworkState =>
      _getDefaultNetworkState();

  Future<MacOSNetworkState?> waitForStableDefaultNetwork({
    Duration initialDelay = const Duration(seconds: 1),
    Duration sampleInterval = const Duration(seconds: 1),
    int maxAttempts = 5,
    bool Function()? isCancelled,
  }) async {
    await Future.delayed(initialDelay);
    MacOSNetworkState? previous;

    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      if (isCancelled?.call() == true) return null;

      final current = await _getDefaultNetworkState();
      if (current != null &&
          previous != null &&
          current.fingerprint == previous.fingerprint) {
        return current;
      }
      previous = current;

      if (attempt < maxAttempts - 1) {
        await Future.delayed(sampleInterval);
      }
    }

    if (previous != null) {
      commonPrint.log(
        'macOS default network did not fully settle; using the latest state',
      );
    }
    return previous;
  }

  Future<List<String>?> get systemDns async {
    final deviceServiceName = await defaultServiceName;
    if (deviceServiceName == null) return null;
    return _getSystemDns(deviceServiceName);
  }

  Future<List<String>?> _getSystemDns(String serviceName) async {
    final result = await Process.run('networksetup', [
      '-getdnsservers',
      serviceName,
    ]);
    if (result.exitCode != 0) {
      commonPrint.warn(
        'Read system DNS failed: ${result.stderr.toString().trim()}',
        module: 'System',
      );
      return null;
    }
    final output = result.stdout.toString().trim();
    return output.startsWith("There aren't any DNS Servers set on")
        ? []
        : output.split('\n');
  }

  Future<void> restoreDns() {
    return _dnsLock.synchronized(_restoreDns);
  }

  // BETTBOX-CUSTOM: macOS 开启 TUN 时托管当前网络服务 DNS（上游已移除该能力，只保留残留清理）。
  Future<void> updateDns(bool restore, {String? serviceName}) {
    return _dnsLock.synchronized(() async {
      if (restore) {
        await _restoreDns();
      } else {
        await _setDns(serviceName);
      }
    });
  }

  Future<void> _setDns(String? targetServiceName) async {
    // Restore a previous managed value first so repeated enable operations never
    // overwrite the real system DNS backup with Bettbox's own hijack DNS.
    if (!await _restoreDns()) return;

    final serviceName = targetServiceName ?? await defaultServiceName;
    if (serviceName == null) return;

    final currentDns = await _getSystemDns(serviceName);
    if (currentDns == null ||
        (currentDns.length == 1 && currentDns.single == _hijackDns)) {
      return;
    }

    final backup = jsonEncode({
      'serviceName': serviceName,
      'servers': currentDns,
    });
    try {
      final backupFile = await _dnsBackupFile;
      await backupFile.parent.create(recursive: true);
      final temporaryFile = File('${backupFile.path}.tmp');
      await temporaryFile.writeAsString(backup, flush: true);
      await temporaryFile.rename(backupFile.path);
    } catch (e) {
      commonPrint.warn('Failed to persist the original macOS system DNS: $e');
      return;
    }

    final result = await Process.run('networksetup', [
      '-setdnsservers',
      serviceName,
      _hijackDns,
    ]);
    if (result.exitCode != 0) {
      commonPrint.warn(
        'Failed to set macOS system DNS: ${result.stderr.toString().trim()}',
      );
    }
  }

  Future<bool> _restoreDns() async {
    final backupFile = await _dnsBackupFile;
    if (!await backupFile.exists()) return true;

    try {
      final rawBackup = await backupFile.readAsString();
      final decodedBackup = jsonDecode(rawBackup);
      if (decodedBackup is! Map) {
        throw const FormatException('Invalid macOS system DNS backup');
      }
      final backup = Map<String, dynamic>.from(decodedBackup);
      final serviceName = backup['serviceName'] as String?;
      final servers = (backup['servers'] as List?)
          ?.whereType<String>()
          .toList();
      if (serviceName == null || serviceName.isEmpty || servers == null) {
        throw const FormatException('Invalid macOS system DNS backup');
      }

      final result = await Process.run('networksetup', [
        '-setdnsservers',
        serviceName,
        if (servers.isNotEmpty) ...servers,
        if (servers.isEmpty) 'Empty',
      ]).timeout(const Duration(seconds: 3));
      if (result.exitCode != 0) {
        commonPrint.warn(
          'Restore system DNS failed: ${result.stderr.toString().trim()}',
          module: 'System',
        );
        return false;
      }
      await backupFile.delete();
      return true;
    } catch (e) {
      commonPrint.warn('Read system DNS backup failed: $e', module: 'System');
      return false;
    }
  }

  Future<File> get _dnsBackupFile async {
    return File(join(await appPath.homeDirPath, _dnsBackupFileName));
  }
}

final macOS = system.isMacOS ? MacOS() : null;
