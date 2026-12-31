import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/host_models.dart';
import 'native_stream_bridge.dart';

class WifiDiscoveryService {
  static const int udpPort = 47890;
  static const String probeMsg = 'CHALO_DISCOVER_V1';

  final NativeStreamBridge bridge;
  final Map<String, DiscoveredHost> _hosts = {};
  final StreamController<List<DiscoveredHost>> _controller =
      StreamController<List<DiscoveredHost>>.broadcast();

  RawDatagramSocket? _socket;
  Timer? _probeTimer;
  Timer? _pruneTimer;
  bool _running = false;

  WifiDiscoveryService(this.bridge);

  Stream<List<DiscoveredHost>> get hostsStream => _controller.stream;
  List<DiscoveredHost> get currentHosts => _sortedHosts();

  Future<void> start() async {
    if (_running) return;
    _running = true;
    await bridge.setMulticastLock(true);

    try {
      _socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        udpPort,
        reuseAddress: true,
      );
    } catch (_) {
      try {
        _socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      } catch (_) {
        _socket = null;
      }
    }

    final sock = _socket;
    if (sock != null) {
      sock.broadcastEnabled = true;
      sock.listen((event) {
        if (event == RawSocketEvent.read) {
          final dg = sock.receive();
          if (dg != null) {
            _handlePacket(dg);
          }
        }
      });
    }

    await sendProbe();
    _probeTimer = Timer.periodic(const Duration(milliseconds: 1400), (_) {
      sendProbe();
    });
    _pruneTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      _pruneStale();
    });
  }

  Future<void> stop() async {
    _running = false;
    _probeTimer?.cancel();
    _probeTimer = null;
    _pruneTimer?.cancel();
    _pruneTimer = null;
    _socket?.close();
    _socket = null;
    await bridge.setMulticastLock(false);
  }

  Future<void> sendProbe() async {
    final sock = _socket;
    if (sock == null) return;
    final bytes = utf8.encode(probeMsg);
    try {
      sock.send(bytes, InternetAddress('255.255.255.255'), udpPort);
    } catch (_) {}

    // Also probe /24 broadcast on all active local IPv4 interfaces for routers blocking 255.255.255.255.
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          final parts = addr.address.split('.');
          if (parts.length == 4) {
            final bcast = '${parts[0]}.${parts[1]}.${parts[2]}.255';
            try {
              sock.send(bytes, InternetAddress(bcast), udpPort);
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
  }

  void _handlePacket(Datagram dg) {
    try {
      final text = utf8.decode(dg.data);
      if (text == probeMsg) return;
      final parsed = jsonDecode(text);
      if (parsed is! Map<String, dynamic>) return;
      if (parsed['app'] != 'ChaloDisplay') return;

      final host = DiscoveredHost.fromJson({
        ...parsed,
        if ((parsed['ip'] as String? ?? '').isEmpty) 'ip': dg.address.address,
      });
      if (host.ip.isEmpty) return;
      _hosts['${host.ip}:${host.port}'] = host;
      _controller.add(_sortedHosts());
    } catch (_) {}
  }

  void _pruneStale() {
    final cutoff = DateTime.now().subtract(const Duration(seconds: 7));
    final before = _hosts.length;
    _hosts.removeWhere((_, h) => h.lastSeen.isBefore(cutoff));
    if (_hosts.length != before) {
      _controller.add(_sortedHosts());
    }
  }

  List<DiscoveredHost> _sortedHosts() {
    final list = _hosts.values.toList();
    list.sort((a, b) => a.hostName.compareTo(b.hostName));
    return list;
  }

  Future<List<DiscoveredHost>> loadRecentHosts() async {
    try {
      final info = await bridge.getDeviceInfo();
      final dir = info['filesDir'];
      if (dir == null || dir.isEmpty) return const [];
      final file = File('$dir/recent_hosts.json');
      if (!await file.exists()) return const [];
      final raw = await file.readAsString();
      return DiscoveredHost.decodeSavedList(raw);
    } catch (_) {
      return const [];
    }
  }

  Future<void> saveRecentHost(DiscoveredHost host) async {
    try {
      final info = await bridge.getDeviceInfo();
      final dir = info['filesDir'];
      if (dir == null || dir.isEmpty) return;
      final file = File('$dir/recent_hosts.json');
      final existing = await loadRecentHosts();
      final filtered = existing
          .where((h) => !(h.ip == host.ip && h.port == host.port))
          .toList();
      filtered.insert(0, host);
      if (filtered.length > 5) {
        filtered.removeRange(5, filtered.length);
      }
      await file.writeAsString(DiscoveredHost.encodeSavedList(filtered));
    } catch (_) {}
  }

  void dispose() {
    stop();
    _controller.close();
  }
}
