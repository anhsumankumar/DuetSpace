import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/host_models.dart';
import '../services/native_stream_bridge.dart';

class DisplayScreen extends StatefulWidget {
  final NativeStreamBridge bridge;
  final DiscoveredHost host;
  final String deviceName;
  final StreamPreset initialPreset;
  final int initialMonitorId;
  final bool autoLandscape;

  const DisplayScreen({
    super.key,
    required this.bridge,
    required this.host,
    required this.deviceName,
    required this.initialPreset,
    required this.initialMonitorId,
    required this.autoLandscape,
  });

  @override
  State<DisplayScreen> createState() => _DisplayScreenState();
}

class _DisplayScreenState extends State<DisplayScreen> {
  StreamSubscription<Map<String, dynamic>>? _eventSub;
  Timer? _pingTimer;
  Timer? _longPressTimer;

  int _textureId = -1;
  bool _connected = false;
  String _statusText = 'Connecting...';
  String _encoder = '';
  int _streamW = 1920;
  int _streamH = 1080;
  double _fps = 0;
  int _kbps = 0;
  int _rttMs = 0;

  List<RemoteMonitor> _monitors = const [];
  int _selectedMonitorId = 0;
  bool _hasExtendedDisplay = false;
  late StreamPreset _preset;

  TouchMode _touchMode = TouchMode.directTouch;
  VideoFitMode _fitMode = VideoFitMode.contain;
  bool _isLandscape = true;
  bool _hudCollapsed = false;
  bool _showKeyboard = false;

  // Multi-touch pointer tracking
  final Map<int, Offset> _pointers = {};
  Offset? _singleStartPos;
  Offset? _lastTrackpadPos;
  Offset? _lastTwoFingerCenter;
  bool _dragging = false;
  bool _longPressFired = false;
  bool _twoFingerMoved = false;
  int? _primaryPointerId;

  // Keyboard text diffing
  final TextEditingController _kbController = TextEditingController();
  final FocusNode _kbFocus = FocusNode();
  String _lastKbText = '';

  @override
  void initState() {
    super.initState();
    _preset = widget.initialPreset;
    _selectedMonitorId = widget.initialMonitorId;
    _monitors = widget.host.monitors;
    _hasExtendedDisplay = widget.host.hasExtendedDisplay;
    _streamW = widget.host.streamWidth;
    _streamH = widget.host.streamHeight;
    _isLandscape = widget.autoLandscape;

    _applyOrientation();
    widget.bridge.setStreamingMode(true);
    _startConnection();
  }

  Future<void> _applyOrientation() async {
    if (_isLandscape) {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } else {
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
      ]);
    }
  }

  Future<void> _startConnection() async {
    final texId = await widget.bridge.prepareTexture();
    if (!mounted) return;
    setState(() => _textureId = texId);

    _eventSub = widget.bridge.events.listen(_handleNativeEvent);

    await widget.bridge.connect(
      host: widget.host.ip,
      port: widget.host.port,
      deviceName: widget.deviceName,
      monitorId: widget.initialMonitorId,
      fps: _preset.fps,
      bitrate: _preset.bitrateBps,
      maxWidth: _preset.maxWidth,
      maxHeight: _preset.maxHeight,
    );

    _pingTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (_connected) {
        widget.bridge.sendPing(DateTime.now().millisecondsSinceEpoch);
      }
    });
  }

  void _handleNativeEvent(Map<String, dynamic> event) {
    if (!mounted) return;
    final kind = event['event'] as String? ?? '';
    switch (kind) {
      case 'connected':
        setState(() {
          _connected = true;
          _statusText = 'Waiting for video stream...';
        });
        break;
      case 'disconnected':
        final reason = event['reason'] as String? ?? 'Disconnected';
        setState(() {
          _connected = false;
          _statusText = reason;
        });
        break;
      case 'error':
        final msg = event['message'] as String? ?? 'Stream error';
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
        break;
      case 'stats':
        setState(() {
          _fps = (event['fps'] as num?)?.toDouble() ?? _fps;
          _kbps = (event['kbps'] as num?)?.toInt() ?? _kbps;
          _streamW = (event['width'] as num?)?.toInt() ?? _streamW;
          _streamH = (event['height'] as num?)?.toInt() ?? _streamH;
        });
        break;
      case 'format':
        setState(() {
          _streamW = (event['width'] as num?)?.toInt() ?? _streamW;
          _streamH = (event['height'] as num?)?.toInt() ?? _streamH;
        });
        break;
      case 'json':
        final raw = event['payload'] as String? ?? '';
        _handleServerJson(raw);
        break;
    }
  }

  void _handleServerJson(String raw) {
    try {
      final map = jsonDecode(raw);
      if (map is! Map<String, dynamic>) return;
      final mtype = map['type'] as String? ?? '';
      if (mtype == 'hello_ack') {
        final rawMons = map['monitors'] as List<dynamic>? ?? const [];
        setState(() {
          _connected = true;
          _encoder = map['encoder'] as String? ?? _encoder;
          _streamW = (map['streamWidth'] as num?)?.toInt() ?? _streamW;
          _streamH = (map['streamHeight'] as num?)?.toInt() ?? _streamH;
          _selectedMonitorId = (map['selectedMonitorId'] as num?)?.toInt() ?? _selectedMonitorId;
          _hasExtendedDisplay = map['hasExtendedDisplay'] as bool? ?? false;
          _monitors = rawMons
              .whereType<Map<String, dynamic>>()
              .map(RemoteMonitor.fromJson)
              .toList();
        });
      } else if (mtype == 'pong') {
        final sentTs = (map['ts'] as num?)?.toInt() ?? 0;
        if (sentTs > 0) {
          final rtt = DateTime.now().millisecondsSinceEpoch - sentTs;
          setState(() => _rttMs = rtt.clamp(0, 9999));
        }
      } else if (mtype == 'notice') {
        final msg = map['message'] as String? ?? '';
        if (msg.isNotEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
        }
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    _longPressTimer?.cancel();
    _pingTimer?.cancel();
    _eventSub?.cancel();
    widget.bridge.disconnect();
    widget.bridge.setStreamingMode(false);
    _kbController.dispose();
    _kbFocus.dispose();
    super.dispose();
  }

  Rect _computeVideoRect(Size viewSize) {
    if (_fitMode == VideoFitMode.stretch || _streamW <= 0 || _streamH <= 0) {
      return Offset.zero & viewSize;
    }
    final videoAspect = _streamW / _streamH;
    final viewAspect = viewSize.width / math.max(1.0, viewSize.height);
    double drawW;
    double drawH;

    if (_fitMode == VideoFitMode.contain) {
      if (viewAspect > videoAspect) {
        drawH = viewSize.height;
        drawW = drawH * videoAspect;
      } else {
        drawW = viewSize.width;
        drawH = drawW / videoAspect;
      }
    } else {
      // cover
      if (viewAspect > videoAspect) {
        drawW = viewSize.width;
        drawH = drawW / videoAspect;
      } else {
        drawH = viewSize.height;
        drawW = drawH * videoAspect;
      }
    }
    final dx = (viewSize.width - drawW) / 2.0;
    final dy = (viewSize.height - drawH) / 2.0;
    return Rect.fromLTWH(dx, dy, drawW, drawH);
  }

  Offset _toNormalized(Offset localPos, Rect videoRect) {
    final nx = ((localPos.dx - videoRect.left) / math.max(1.0, videoRect.width)).clamp(0.0, 1.0);
    final ny = ((localPos.dy - videoRect.top) / math.max(1.0, videoRect.height)).clamp(0.0, 1.0);
    return Offset(nx, ny);
  }

  void _onPointerDown(PointerDownEvent e, Rect videoRect) {
    if (_touchMode == TouchMode.viewOnly) return;
    _pointers[e.pointer] = e.localPosition;

    if (_pointers.length == 1) {
      _primaryPointerId = e.pointer;
      _singleStartPos = e.localPosition;
      _lastTrackpadPos = e.localPosition;
      _dragging = false;
      _longPressFired = false;
      _twoFingerMoved = false;

      if (_touchMode == TouchMode.directTouch) {
        _longPressTimer?.cancel();
        _longPressTimer = Timer(const Duration(milliseconds: 450), () {
          if (_pointers.length == 1 && !_dragging && _singleStartPos != null) {
            _longPressFired = true;
            final norm = _toNormalized(_singleStartPos!, videoRect);
            widget.bridge.sendMouseAbs(norm.dx, norm.dy, 'right_click');
            HapticFeedback.mediumImpact();
          }
        });
      }
    } else if (_pointers.length == 2) {
      _longPressTimer?.cancel();
      _twoFingerMoved = false;
      final vals = _pointers.values.toList();
      _lastTwoFingerCenter = (vals[0] + vals[1]) / 2.0;
    }
  }

  void _onPointerMove(PointerMoveEvent e, Rect videoRect) {
    if (_touchMode == TouchMode.viewOnly) return;
    if (!_pointers.containsKey(e.pointer)) return;
    _pointers[e.pointer] = e.localPosition;

    if (_pointers.length == 2) {
      final vals = _pointers.values.toList();
      final center = (vals[0] + vals[1]) / 2.0;
      if (_lastTwoFingerCenter != null) {
        final delta = center - _lastTwoFingerCenter!;
        if (delta.distance > 2.0) {
          _twoFingerMoved = true;
          final norm = _toNormalized(center, videoRect);
          widget.bridge.sendScroll(
            dy: (delta.dy * 3.5).round(),
            dx: (-delta.dx * 3.5).round(),
            nx: norm.dx,
            ny: norm.dy,
          );
          _lastTwoFingerCenter = center;
        }
      }
      return;
    }

    if (_pointers.length == 1 && e.pointer == _primaryPointerId) {
      if (_touchMode == TouchMode.directTouch) {
        if (_longPressFired) return;
        final start = _singleStartPos;
        if (!_dragging && start != null && (e.localPosition - start).distance > 10.0) {
          _longPressTimer?.cancel();
          _dragging = true;
          final startNorm = _toNormalized(start, videoRect);
          widget.bridge.sendMouseAbs(startNorm.dx, startNorm.dy, 'down');
        }
        if (_dragging) {
          final norm = _toNormalized(e.localPosition, videoRect);
          widget.bridge.sendMouseAbs(norm.dx, norm.dy, 'move');
        }
      } else if (_touchMode == TouchMode.trackpad) {
        final prev = _lastTrackpadPos ?? e.localPosition;
        final delta = e.localPosition - prev;
        _lastTrackpadPos = e.localPosition;
        if (delta.distance > 0.5) {
          _dragging = true;
          widget.bridge.sendMouseRel(delta.dx * 1.65, delta.dy * 1.65, 'move');
        }
      }
    }
  }

  void _onPointerUpOrCancel(PointerEvent e, Rect videoRect, {bool cancelled = false}) {
    if (_touchMode == TouchMode.viewOnly) return;
    _longPressTimer?.cancel();

    final wasTwoFinger = _pointers.length == 2;
    _pointers.remove(e.pointer);

    if (wasTwoFinger && !_twoFingerMoved && !cancelled) {
      final norm = _toNormalized(e.localPosition, videoRect);
      if (_touchMode == TouchMode.directTouch) {
        widget.bridge.sendMouseAbs(norm.dx, norm.dy, 'right_click');
      } else {
        widget.bridge.sendMouseRel(0, 0, 'right_click');
      }
      HapticFeedback.lightImpact();
      return;
    }

    if (e.pointer == _primaryPointerId && _pointers.isEmpty && !cancelled) {
      if (_touchMode == TouchMode.directTouch) {
        if (_longPressFired) {
          _longPressFired = false;
        } else if (_dragging) {
          final norm = _toNormalized(e.localPosition, videoRect);
          widget.bridge.sendMouseAbs(norm.dx, norm.dy, 'up');
        } else if (_singleStartPos != null) {
          final norm = _toNormalized(_singleStartPos!, videoRect);
          widget.bridge.sendMouseAbs(norm.dx, norm.dy, 'click');
        }
      } else if (_touchMode == TouchMode.trackpad) {
        if (!_dragging) {
          widget.bridge.sendMouseRel(0, 0, 'click');
        }
      }
      _dragging = false;
      _singleStartPos = null;
      _primaryPointerId = null;
    }
  }

  void _handleTextChanged(String nextText) {
    // Diff previous vs next text so IME / swipe typing works naturally
    int common = 0;
    final minLen = math.min(_lastKbText.length, nextText.length);
    while (common < minLen && _lastKbText.codeUnitAt(common) == nextText.codeUnitAt(common)) {
      common++;
    }
    final deleted = _lastKbText.length - common;
    for (int i = 0; i < deleted; i++) {
      widget.bridge.sendVKey(0x08); // VK_BACK
    }
    if (nextText.length > common) {
      widget.bridge.sendText(nextText.substring(common));
    }
    _lastKbText = nextText;
  }

  void _openSettingsSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF0F1624),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Display & Stream Settings',
                  style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 12),
                if (_monitors.isNotEmpty) ...[
                  const Text('Laptop Monitor', style: TextStyle(color: Color(0xFF94A3B8), fontSize: 12.5)),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: _monitors.map((m) {
                      final active = m.id == _selectedMonitorId;
                      return ChoiceChip(
                        label: Text(m.name),
                        selected: active,
                        selectedColor: const Color(0xFF0EA5E9),
                        backgroundColor: const Color(0xFF172235),
                        labelStyle: TextStyle(
                          color: active ? Colors.white : const Color(0xFFCBD5E1),
                          fontSize: 12,
                        ),
                        onSelected: (_) {
                          setState(() => _selectedMonitorId = m.id);
                          widget.bridge.sendConfig(monitorId: m.id);
                          Navigator.pop(ctx);
                        },
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 14),
                ],
                if (!_hasExtendedDisplay) ...[
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(backgroundColor: const Color(0xFF2563EB)),
                      onPressed: () {
                        widget.bridge.requestExtendWindows();
                        Navigator.pop(ctx);
                      },
                      icon: const Icon(Icons.add_to_queue_rounded),
                      label: const Text('Try Switching Laptop to Extend Mode (Win+P)'),
                    ),
                  ),
                  const SizedBox(height: 14),
                ],
                const Text('Fit Mode', style: TextStyle(color: Color(0xFF94A3B8), fontSize: 12.5)),
                const SizedBox(height: 8),
                SegmentedButton<VideoFitMode>(
                  segments: const [
                    ButtonSegment(value: VideoFitMode.contain, label: Text('Fit')),
                    ButtonSegment(value: VideoFitMode.cover, label: Text('Fill')),
                    ButtonSegment(value: VideoFitMode.stretch, label: Text('Stretch')),
                  ],
                  selected: {_fitMode},
                  onSelectionChanged: (v) {
                    setState(() => _fitMode = v.first);
                    Navigator.pop(ctx);
                  },
                ),
                const SizedBox(height: 14),
                const Text('Quality Preset', style: TextStyle(color: Color(0xFF94A3B8), fontSize: 12.5)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: StreamPreset.presets.map((p) {
                    final active = p.id == _preset.id;
                    return ChoiceChip(
                      label: Text(p.label),
                      selected: active,
                      selectedColor: const Color(0xFF0EA5E9),
                      backgroundColor: const Color(0xFF172235),
                      labelStyle: TextStyle(color: active ? Colors.white : const Color(0xFFCBD5E1)),
                      onSelected: (_) {
                        setState(() => _preset = p);
                        widget.bridge.sendConfig(
                          fps: p.fps,
                          bitrate: p.bitrateBps,
                          maxWidth: p.maxWidth,
                          maxHeight: p.maxHeight,
                        );
                        Navigator.pop(ctx);
                      },
                    );
                  }).toList(),
                ),
                const SizedBox(height: 14),
                const Text('Virtual Monitor Resolution (if supported)', style: TextStyle(color: Color(0xFF94A3B8), fontSize: 12.5)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final res in const [
                      [1920, 1080],
                      [1600, 900],
                      [1280, 720],
                    ])
                      OutlinedButton(
                        onPressed: () {
                          widget.bridge.requestMonitorResolution(res[0], res[1]);
                          Navigator.pop(ctx);
                        },
                        child: Text('${res[0]}x${res[1]}'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Positioned.fill(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final viewSize = constraints.biggest;
                final videoRect = _computeVideoRect(viewSize);

                Widget videoLayer = Container(
                  color: Colors.black,
                  child: _textureId < 0
                      ? const Center(child: CircularProgressIndicator())
                      : Stack(
                          children: [
                            Positioned.fromRect(
                              rect: videoRect,
                              child: Texture(
                                textureId: _textureId,
                                filterQuality: FilterQuality.medium,
                              ),
                            ),
                          ],
                        ),
                );

                if (_touchMode == TouchMode.viewOnly) {
                  videoLayer = InteractiveViewer(
                    minScale: 1.0,
                    maxScale: 4.0,
                    child: videoLayer,
                  );
                } else {
                  videoLayer = Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: (e) => _onPointerDown(e, videoRect),
                    onPointerMove: (e) => _onPointerMove(e, videoRect),
                    onPointerUp: (e) => _onPointerUpOrCancel(e, videoRect),
                    onPointerCancel: (e) => _onPointerUpOrCancel(e, videoRect, cancelled: true),
                    child: videoLayer,
                  );
                }

                return videoLayer;
              },
            ),
          ),

          if (!_connected || (_fps == 0 && _kbps == 0))
            IgnorePointer(
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFF263652)),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2.2, color: Color(0xFF38BDF8)),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        _statusText,
                        style: const TextStyle(color: Colors.white, fontSize: 13.5),
                      ),
                    ],
                  ),
                ),
              ),
            ),

          // Floating HUD
          Positioned(
            top: 10,
            left: 12,
            right: 12,
            child: SafeArea(
              bottom: false,
              child: Align(
                alignment: _hudCollapsed ? Alignment.topRight : Alignment.topCenter,
                child: _hudCollapsed ? _buildCollapsedPill() : _buildFullHud(),
              ),
            ),
          ),

          // Virtual Keyboard & Shortcuts Bar
          if (_showKeyboard)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _buildKeyboardBar(),
            ),
        ],
      ),
    );
  }

  Widget _buildCollapsedPill() {
    return GestureDetector(
      onTap: () => setState(() => _hudCollapsed = false),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xFF0B111C).withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: const Color(0xFF2A3B58)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                color: _connected ? const Color(0xFF34D399) : const Color(0xFFF59E0B),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              '${_fps.toStringAsFixed(0)} fps • ${_rttMs}ms',
              style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w600),
            ),
            const SizedBox(width: 6),
            const Icon(Icons.unfold_more_rounded, color: Color(0xFF94A3B8), size: 16),
          ],
        ),
      ),
    );
  }

  Widget _buildFullHud() {
    final mbps = (_kbps / 1000.0).toStringAsFixed(1);
    final modeIcon = switch (_touchMode) {
      TouchMode.directTouch => Icons.touch_app_rounded,
      TouchMode.trackpad => Icons.mouse_rounded,
      TouchMode.viewOnly => Icons.zoom_in_rounded,
    };
    final modeLabel = switch (_touchMode) {
      TouchMode.directTouch => 'Touch',
      TouchMode.trackpad => 'Trackpad',
      TouchMode.viewOnly => 'Zoom',
    };

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: const Color(0xFF0B111C).withValues(alpha: 0.85),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: const Color(0xFF263854)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: _connected ? const Color(0xFF34D399) : const Color(0xFFF59E0B),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              'D${_selectedMonitorId + 1} • ${_fps.toStringAsFixed(0)}fps • ${_rttMs}ms • ${mbps}M',
              style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
            ),
            const SizedBox(width: 10),
            _hudChipButton(
              icon: modeIcon,
              label: modeLabel,
              active: true,
              onTap: () {
                setState(() {
                  _touchMode = switch (_touchMode) {
                    TouchMode.directTouch => TouchMode.trackpad,
                    TouchMode.trackpad => TouchMode.viewOnly,
                    TouchMode.viewOnly => TouchMode.directTouch,
                  };
                });
              },
            ),
            const SizedBox(width: 6),
            _hudChipButton(
              icon: Icons.keyboard_rounded,
              label: 'Keys',
              active: _showKeyboard,
              onTap: () {
                setState(() => _showKeyboard = !_showKeyboard);
                if (_showKeyboard) {
                  Future.delayed(const Duration(milliseconds: 80), () => _kbFocus.requestFocus());
                }
              },
            ),
            const SizedBox(width: 6),
            _hudIconButton(
              icon: Icons.screen_rotation_rounded,
              tooltip: 'Rotate',
              onTap: () {
                setState(() => _isLandscape = !_isLandscape);
                _applyOrientation();
              },
            ),
            _hudIconButton(
              icon: Icons.tune_rounded,
              tooltip: 'Display Settings',
              onTap: _openSettingsSheet,
            ),
            _hudIconButton(
              icon: Icons.visibility_off_rounded,
              tooltip: 'Hide Bar',
              onTap: () => setState(() => _hudCollapsed = true),
            ),
            _hudIconButton(
              icon: Icons.close_rounded,
              tooltip: 'Disconnect',
              color: const Color(0xFFF87171),
              onTap: () => Navigator.of(context).pop(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _hudChipButton({
    required IconData icon,
    required String label,
    required bool active,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: active ? const Color(0xFF0EA5E9).withValues(alpha: 0.2) : const Color(0xFF172235),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: active ? const Color(0xFF38BDF8).withValues(alpha: 0.6) : Colors.transparent,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: active ? const Color(0xFF38BDF8) : Colors.white),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                color: active ? const Color(0xFF38BDF8) : Colors.white,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _hudIconButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    Color color = const Color(0xFFE2E8F0),
  }) {
    return IconButton(
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
      padding: EdgeInsets.zero,
      tooltip: tooltip,
      icon: Icon(icon, size: 18, color: color),
      onPressed: onTap,
    );
  }

  Widget _buildKeyboardBar() {
    return Container(
      padding: EdgeInsets.only(
        left: 12,
        right: 12,
        top: 8,
        bottom: math.max(8, MediaQuery.of(context).viewInsets.bottom + 8),
      ),
      decoration: BoxDecoration(
        color: const Color(0xFF0F1624).withValues(alpha: 0.95),
        border: const Border(top: BorderSide(color: Color(0xFF263854))),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _shortcutBtn('Esc', () => widget.bridge.sendVKey(0x1B)),
                _shortcutBtn('Tab', () => widget.bridge.sendVKey(0x09)),
                _shortcutBtn('Win', () => widget.bridge.sendVKey(0x5B)),
                _shortcutBtn('Alt+Tab', () => widget.bridge.sendCombo([0x12, 0x09])),
                _shortcutBtn('Ctrl+C', () => widget.bridge.sendCombo([0x11, 0x43])),
                _shortcutBtn('Ctrl+V', () => widget.bridge.sendCombo([0x11, 0x56])),
                _shortcutBtn('Ctrl+Z', () => widget.bridge.sendCombo([0x11, 0x5A])),
                _shortcutBtn('←', () => widget.bridge.sendVKey(0x25)),
                _shortcutBtn('↑', () => widget.bridge.sendVKey(0x26)),
                _shortcutBtn('↓', () => widget.bridge.sendVKey(0x28)),
                _shortcutBtn('→', () => widget.bridge.sendVKey(0x27)),
                _shortcutBtn('⌫', () => widget.bridge.sendVKey(0x08)),
                _shortcutBtn('⏎', () => widget.bridge.sendVKey(0x0D)),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _kbController,
                  focusNode: _kbFocus,
                  onChanged: _handleTextChanged,
                  onSubmitted: (_) {
                    widget.bridge.sendVKey(0x0D);
                    _kbController.clear();
                    _lastKbText = '';
                    _kbFocus.requestFocus();
                  },
                  style: const TextStyle(color: Colors.white, fontSize: 13.5),
                  decoration: InputDecoration(
                    hintText: 'Type here to send text to Windows...',
                    hintStyle: const TextStyle(color: Color(0xFF64748B)),
                    filled: true,
                    fillColor: const Color(0xFF090D16),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                icon: const Icon(Icons.keyboard_hide_rounded, color: Color(0xFF94A3B8)),
                onPressed: () {
                  FocusScope.of(context).unfocus();
                  setState(() => _showKeyboard = false);
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _shortcutBtn(String label, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: OutlinedButton(
        style: OutlinedButton.styleFrom(
          side: const BorderSide(color: Color(0xFF283A57)),
          backgroundColor: const Color(0xFF162033),
          foregroundColor: Colors.white,
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
        onPressed: onTap,
        child: Text(label, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
      ),
    );
  }
}
