import 'dart:convert';

class RemoteMonitor {
  final int id;
  final String name;
  final int width;
  final int height;
  final bool primary;
  final bool isVirtual;

  const RemoteMonitor({
    required this.id,
    required this.name,
    required this.width,
    required this.height,
    required this.primary,
    required this.isVirtual,
  });

  factory RemoteMonitor.fromJson(Map<String, dynamic> json) {
    return RemoteMonitor(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: json['name'] as String? ?? 'Display',
      width: (json['width'] as num?)?.toInt() ?? 1920,
      height: (json['height'] as num?)?.toInt() ?? 1080,
      primary: json['primary'] as bool? ?? false,
      isVirtual: json['isVirtual'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'width': width,
        'height': height,
        'primary': primary,
        'isVirtual': isVirtual,
      };
}

class DiscoveredHost {
  final String hostName;
  final String ip;
  final int port;
  final String encoder;
  final bool hasExtendedDisplay;
  final bool driverPresent;
  final int selectedMonitorId;
  final int streamWidth;
  final int streamHeight;
  final List<RemoteMonitor> monitors;
  final DateTime lastSeen;

  const DiscoveredHost({
    required this.hostName,
    required this.ip,
    required this.port,
    required this.encoder,
    required this.hasExtendedDisplay,
    required this.driverPresent,
    required this.selectedMonitorId,
    required this.streamWidth,
    required this.streamHeight,
    required this.monitors,
    required this.lastSeen,
  });

  factory DiscoveredHost.fromJson(Map<String, dynamic> json) {
    final rawMonitors = json['monitors'] as List<dynamic>? ?? const [];
    return DiscoveredHost(
      hostName: json['hostName'] as String? ?? 'Windows Laptop',
      ip: json['ip'] as String? ?? '',
      port: (json['port'] as num?)?.toInt() ?? 47891,
      encoder: json['encoder'] as String? ?? 'h264',
      hasExtendedDisplay: json['hasExtendedDisplay'] as bool? ?? false,
      driverPresent: json['driverPresent'] as bool? ?? false,
      selectedMonitorId: (json['selectedMonitorId'] as num?)?.toInt() ?? 0,
      streamWidth: (json['streamWidth'] as num?)?.toInt() ?? 1920,
      streamHeight: (json['streamHeight'] as num?)?.toInt() ?? 1080,
      monitors: rawMonitors
          .whereType<Map<String, dynamic>>()
          .map(RemoteMonitor.fromJson)
          .toList(),
      lastSeen: DateTime.now(),
    );
  }

  Map<String, dynamic> toSavedJson() => {
        'hostName': hostName,
        'ip': ip,
        'port': port,
        'encoder': encoder,
        'hasExtendedDisplay': hasExtendedDisplay,
        'driverPresent': driverPresent,
        'selectedMonitorId': selectedMonitorId,
        'streamWidth': streamWidth,
        'streamHeight': streamHeight,
        'monitors': monitors.map((m) => m.toJson()).toList(),
      };

  static String encodeSavedList(List<DiscoveredHost> hosts) {
    return jsonEncode(hosts.map((h) => h.toSavedJson()).toList());
  }

  static List<DiscoveredHost> decodeSavedList(String raw) {
    final list = jsonDecode(raw) as List<dynamic>;
    return list
        .whereType<Map<String, dynamic>>()
        .map(DiscoveredHost.fromJson)
        .toList();
  }
}

class StreamPreset {
  final String id;
  final String label;
  final String subtitle;
  final int fps;
  final int bitrateBps;
  final int maxWidth;
  final int maxHeight;

  const StreamPreset({
    required this.id,
    required this.label,
    required this.subtitle,
    required this.fps,
    required this.bitrateBps,
    required this.maxWidth,
    required this.maxHeight,
  });

  static const List<StreamPreset> presets = [
    StreamPreset(
      id: 'smooth',
      label: 'Smooth 60 FPS',
      subtitle: '1080p • 8 Mbps • Best balance',
      fps: 60,
      bitrateBps: 8000000,
      maxWidth: 1920,
      maxHeight: 1080,
    ),
    StreamPreset(
      id: 'crisp',
      label: 'Ultra Crisp Text',
      subtitle: '1080p • 14 Mbps • Coding & Docs',
      fps: 60,
      bitrateBps: 14000000,
      maxWidth: 1920,
      maxHeight: 1080,
    ),
    StreamPreset(
      id: 'extreme',
      label: '5GHz Ultra 60 FPS',
      subtitle: 'Up to 2400p • 20 Mbps • Minimal compression',
      fps: 60,
      bitrateBps: 20000000,
      maxWidth: 2400,
      maxHeight: 1200,
    ),
    StreamPreset(
      id: 'battery',
      label: 'Battery Saver',
      subtitle: '720p • 30 FPS • 4 Mbps',
      fps: 30,
      bitrateBps: 4000000,
      maxWidth: 1280,
      maxHeight: 720,
    ),
  ];
}

enum TouchMode {
  touchScroll,
  directDrag,
  trackpad,
  viewOnly,
}

extension TouchModeInfo on TouchMode {
  String get shortLabel => switch (this) {
        TouchMode.touchScroll => 'Scroll',
        TouchMode.directDrag => 'Touch',
        TouchMode.trackpad => 'Mouse',
        TouchMode.viewOnly => 'Zoom',
      };

  String get description => switch (this) {
        TouchMode.touchScroll =>
          'Tap=Click • 2xTap=Open • Swipe=Scroll • Hold=Right-Click',
        TouchMode.directDrag =>
          'Tap=Click • Drag=Move Window • 2-Finger=Scroll • Hold=Right-Click',
        TouchMode.trackpad =>
          'Slide=Move Cursor • Tap=Click • 2-Finger=Scroll • 2xTap+Hold=Drag',
        TouchMode.viewOnly => 'Pinch up to 4x to zoom & inspect text',
      };
}

enum VideoFitMode {
  contain,
  cover,
  stretch,
}
