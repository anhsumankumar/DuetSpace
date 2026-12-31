import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/host_models.dart';
import '../services/native_stream_bridge.dart';
import '../services/wifi_discovery_service.dart';
import 'display_screen.dart';

class ConnectScreen extends StatefulWidget {
  final NativeStreamBridge bridge;

  const ConnectScreen({super.key, required this.bridge});

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  late final WifiDiscoveryService _discovery;
  StreamSubscription<List<DiscoveredHost>>? _sub;

  List<DiscoveredHost> _discovered = const [];
  List<DiscoveredHost> _recent = const [];
  StreamPreset _selectedPreset = StreamPreset.presets.first;
  TouchMode _defaultTouchMode = TouchMode.touchScroll;
  bool _autoLandscape = true;
  String _deviceName = 'Android Phone';

  final TextEditingController _ipController = TextEditingController();
  final TextEditingController _portController = TextEditingController(text: '47891');

  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    widget.bridge.setStreamingMode(false);

    _discovery = WifiDiscoveryService(widget.bridge);
    _sub = _discovery.hostsStream.listen((hosts) {
      if (mounted) {
        setState(() => _discovered = hosts);
      }
    });
    _initAsync();
  }

  Future<void> _initAsync() async {
    final info = await widget.bridge.getDeviceInfo();
    final recent = await _discovery.loadRecentHosts();
    if (!mounted) return;
    setState(() {
      final model = info['model'] ?? '';
      if (model.isNotEmpty) _deviceName = model;
      _recent = recent;
      if (recent.isNotEmpty && _ipController.text.isEmpty) {
        _ipController.text = recent.first.ip;
        _portController.text = recent.first.port.toString();
      }
    });
    await _discovery.start();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _discovery.dispose();
    _ipController.dispose();
    _portController.dispose();
    super.dispose();
  }

  Future<void> _connectToHost(DiscoveredHost host, {int? monitorId}) async {
    await _discovery.saveRecentHost(host);
    final updatedRecent = await _discovery.loadRecentHosts();
    if (mounted) {
      setState(() => _recent = updatedRecent);
    }

    await _discovery.stop();
    if (!mounted) return;

    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DisplayScreen(
          bridge: widget.bridge,
          host: host,
          deviceName: _deviceName,
          initialPreset: _selectedPreset,
          initialMonitorId: monitorId ?? host.selectedMonitorId,
          autoLandscape: _autoLandscape,
          initialTouchMode: _defaultTouchMode,
        ),
      ),
    );

    if (mounted) {
      await widget.bridge.setStreamingMode(false);
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await _discovery.start();
    }
  }

  void _connectManual() {
    final ip = _ipController.text.trim();
    final port = int.tryParse(_portController.text.trim()) ?? 47891;
    if (ip.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter your laptop WiFi IP address')),
      );
      return;
    }
    final manualHost = DiscoveredHost(
      hostName: ip,
      ip: ip,
      port: port,
      encoder: 'auto',
      hasExtendedDisplay: false,
      driverPresent: false,
      selectedMonitorId: 0,
      streamWidth: _selectedPreset.maxWidth,
      streamHeight: _selectedPreset.maxHeight,
      monitors: const [],
      lastSeen: DateTime.now(),
    );
    _connectToHost(manualHost);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF070B12),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: () => _discovery.sendProbe(),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 28),
            children: [
              _buildHeader(),
              const SizedBox(height: 18),
              _buildSectionTitle(
                'Laptops on Same WiFi',
                trailing: IconButton(
                  icon: const Icon(Icons.refresh_rounded, color: Color(0xFF38BDF8)),
                  tooltip: 'Rescan WiFi',
                  onPressed: () => _discovery.sendProbe(),
                ),
              ),
              const SizedBox(height: 8),
              if (_discovered.isEmpty) _buildScanningEmptyCard() else ..._discovered.map(_buildHostCard),
              const SizedBox(height: 20),
              _buildSectionTitle('Stream Quality'),
              const SizedBox(height: 8),
              _buildQualityCard(),
              const SizedBox(height: 20),
              _buildSectionTitle('Manual Connect (IP Address)'),
              const SizedBox(height: 8),
              _buildManualCard(),
              if (_recent.isNotEmpty) ...[
                const SizedBox(height: 16),
                _buildSectionTitle('Recent Laptops'),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: _recent
                      .map(
                        (h) => ActionChip(
                          backgroundColor: const Color(0xFF131B29),
                          side: const BorderSide(color: Color(0xFF24324B)),
                          avatar: const Icon(Icons.laptop_windows_rounded, size: 16, color: Color(0xFF38BDF8)),
                          label: Text(
                            '${h.hostName} (${h.ip})',
                            style: const TextStyle(color: Color(0xFFE2E8F0), fontSize: 12),
                          ),
                          onPressed: () => _connectToHost(h),
                        ),
                      )
                      .toList(),
                ),
              ],
              const SizedBox(height: 20),
              _buildQuickGuideCard(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF0F1D32), Color(0xFF121826)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFF1F3352)),
      ),
      child: Row(
        children: [
          Container(
            width: 50,
            height: 50,
            decoration: BoxDecoration(
              color: const Color(0xFF38BDF8).withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xFF38BDF8).withValues(alpha: 0.4)),
            ),
            child: const Icon(Icons.desktop_windows_rounded, color: Color(0xFF38BDF8), size: 28),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'DuetSpace',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                    letterSpacing: -0.3,
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: const BoxDecoration(
                        color: Color(0xFF34D399),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    const Expanded(
                      child: Text(
                        'Wireless Extended Display • Same WiFi',
                        style: TextStyle(color: Color(0xFF94A3B8), fontSize: 12.5),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionTitle(String title, {Widget? trailing}) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          title,
          style: const TextStyle(
            color: Color(0xFFCBD5E1),
            fontSize: 14,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.2,
          ),
        ),
        ?trailing,
      ],
    );
  }

  Widget _buildScanningEmptyCard() {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: const Color(0xFF101622),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF1E293B)),
      ),
      child: Row(
        children: [
          const SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2.3, color: Color(0xFF38BDF8)),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: const [
                Text(
                  'Searching for your laptop on WiFi...',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 14),
                ),
                SizedBox(height: 4),
                Text(
                  'Open Start_Laptop_Host.bat on your laptop on the same WiFi (or hotspot), or enter IP below.',
                  style: TextStyle(color: Color(0xFF94A3B8), fontSize: 12.5),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHostCard(DiscoveredHost host) {
    final extBadgeColor =
        host.hasExtendedDisplay ? const Color(0xFF10B981) : const Color(0xFFF59E0B);
    final extBadgeText =
        host.hasExtendedDisplay ? 'Extended Display Ready' : '1 Monitor (Mirror / Setup Extend)';

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF111826),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFF23324D)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.laptop_mac_rounded, color: Color(0xFF38BDF8), size: 26),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      host.hostName,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      '${host.ip}:${host.port}  •  ${host.encoder.toUpperCase()}',
                      style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 12),
                    ),
                  ],
                ),
              ),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF0EA5E9),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: () => _connectToHost(host),
                icon: const Icon(Icons.cast_connected_rounded, size: 18),
                label: const Text('Connect'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: extBadgeColor.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: extBadgeColor.withValues(alpha: 0.4)),
            ),
            child: Text(
              extBadgeText,
              style: TextStyle(color: extBadgeColor, fontSize: 11.5, fontWeight: FontWeight.w600),
            ),
          ),
          if (host.monitors.length > 1) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: host.monitors.map((m) {
                final selected = m.id == host.selectedMonitorId;
                return OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(
                      color: selected ? const Color(0xFF38BDF8) : const Color(0xFF2B3B58),
                    ),
                    backgroundColor: selected
                        ? const Color(0xFF38BDF8).withValues(alpha: 0.12)
                        : Colors.transparent,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: () => _connectToHost(host, monitorId: m.id),
                  child: Text(
                    m.name,
                    style: TextStyle(
                      color: selected ? const Color(0xFF38BDF8) : const Color(0xFFCBD5E1),
                      fontSize: 11.5,
                    ),
                  ),
                );
              }).toList(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildQualityCard() {
    return Material(
      color: const Color(0xFF101622),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Color(0xFF1E293B)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          children: [
            ...StreamPreset.presets.map((preset) {
              final isSelected = preset.id == _selectedPreset.id;
              return InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => setState(() => _selectedPreset = preset),
                child: Ink(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                  decoration: BoxDecoration(
                    color: isSelected ? const Color(0xFF17243A) : Colors.transparent,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        isSelected ? Icons.radio_button_checked : Icons.radio_button_off,
                        color: isSelected ? const Color(0xFF38BDF8) : const Color(0xFF64748B),
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              preset.label,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                                fontSize: 13.5,
                              ),
                            ),
                            Text(
                              preset.subtitle,
                              style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 11.5),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }),
            const Divider(color: Color(0xFF1E293B), height: 18),
            SwitchListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 6),
              dense: true,
              activeThumbColor: const Color(0xFF38BDF8),
              title: const Text(
                'Auto Landscape Fullscreen',
                style: TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w500),
              ),
              subtitle: const Text(
                'Rotate phone like a monitor when connected',
                style: TextStyle(color: Color(0xFF94A3B8), fontSize: 11.5),
              ),
              value: _autoLandscape,
              onChanged: (v) => setState(() => _autoLandscape = v),
            ),
            const Divider(color: Color(0xFF1E293B), height: 14),
            const Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child: Text(
                  'Default Touch / Mouse Control',
                  style: TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w500),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 4, 6, 4),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [TouchMode.touchScroll, TouchMode.trackpad, TouchMode.directDrag].map((mode) {
                  final selected = _defaultTouchMode == mode;
                  return ChoiceChip(
                    label: Text(mode.shortLabel),
                    selected: selected,
                    selectedColor: const Color(0xFF0EA5E9),
                    backgroundColor: const Color(0xFF172235),
                    labelStyle: TextStyle(
                      color: selected ? Colors.white : const Color(0xFFCBD5E1),
                      fontSize: 12,
                    ),
                    onSelected: (_) => setState(() => _defaultTouchMode = mode),
                  );
                }).toList(),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Text(
                _defaultTouchMode.description,
                style: const TextStyle(color: Color(0xFF94A3B8), fontSize: 11.5),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildManualCard() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF101622),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF1E293B)),
      ),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: TextField(
              controller: _ipController,
              keyboardType: TextInputType.url,
              style: const TextStyle(color: Colors.white, fontSize: 14),
              decoration: InputDecoration(
                labelText: 'Laptop IP',
                hintText: '192.168.1.42',
                labelStyle: const TextStyle(color: Color(0xFF94A3B8)),
                hintStyle: const TextStyle(color: Color(0xFF475569)),
                filled: true,
                fillColor: const Color(0xFF0A0F18),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                isDense: true,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 1,
            child: TextField(
              controller: _portController,
              keyboardType: TextInputType.number,
              style: const TextStyle(color: Colors.white, fontSize: 14),
              decoration: InputDecoration(
                labelText: 'Port',
                labelStyle: const TextStyle(color: Color(0xFF94A3B8)),
                filled: true,
                fillColor: const Color(0xFF0A0F18),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                isDense: true,
              ),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF2563EB),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: _connectManual,
            child: const Text('Go'),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickGuideCard() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF0D1420),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF1B283E)),
      ),
      child: const Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'How True Extend Display Works',
            style: TextStyle(color: Color(0xFF38BDF8), fontWeight: FontWeight.w700, fontSize: 13),
          ),
          SizedBox(height: 6),
          Text(
            '1. Run Start_Laptop_Host.bat on your Windows laptop.\n'
            '2. Click "Install Virtual Monitor (True Extend)" once on the laptop host so Windows creates Display 2.\n'
            '3. Tap your laptop above — drag any window onto Display 2 and control it with touch, scroll & keyboard!',
            style: TextStyle(color: Color(0xFF94A3B8), fontSize: 12, height: 1.45),
          ),
        ],
      ),
    );
  }
}
