import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/host_models.dart';
import '../services/native_stream_bridge.dart';

class _TapRipple {
  final int id;
  final Offset position;
  final Color color;

  const _TapRipple({
    required this.id,
    required this.position,
    required this.color,
  });
}

class DisplayScreen extends StatefulWidget {
  final NativeStreamBridge bridge;
  final DiscoveredHost host;
  final String deviceName;
  final StreamPreset initialPreset;
  final int initialMonitorId;
  final bool autoLandscape;
  final TouchMode initialTouchMode;

  const DisplayScreen({
    super.key,
    required this.bridge,
    required this.host,
    required this.deviceName,
    required this.initialPreset,
    required this.initialMonitorId,
    required this.autoLandscape,
    this.initialTouchMode = TouchMode.touchScroll,
  });

  @override
  State<DisplayScreen> createState() => _DisplayScreenState();
}

class _DisplayScreenState extends State<DisplayScreen> {
  static const double _tapSlop = 10.0;
  static const Duration _longPressDuration = Duration(milliseconds: 420);
  static const Duration _doubleTapWindow = Duration(milliseconds: 300);

  StreamSubscription<Map<String, dynamic>>? _eventSub;
  Timer? _pingTimer;
  Timer? _longPressTimer;
  Timer? _modeHintTimer;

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

  late TouchMode _touchMode;
  VideoFitMode _fitMode = VideoFitMode.contain;
  bool _isLandscape = true;
  bool _hudCollapsed = false;
  bool _showKeyboard = false;
  bool _showMouseDock = false;
  bool _showEdgeScrollStrip = true;
  bool _naturalScroll = true;
  double _trackpadSpeed = 1.65;
  double _scrollSpeed = 1.0;
  bool _dragLocked = false;
  String? _modeHintBanner;

  // Multi-touch pointer state
  final Map<int, Offset> _pointers = {};
  Offset? _singleStartPos;
  Offset? _lastMovePos;
  Offset? _lastTwoFingerCenter;
  bool _movedBeyondSlop = false;
  bool _leftButtonHeld = false;
  bool _longPressFired = false;
  bool _twoFingerMoved = false;
  int? _primaryPointerId;

  // Double-tap / tap-drag tracking
  DateTime? _lastTapTime;
  Offset? _lastTapPos;
  Offset? _lastTapNorm;
  bool _isSecondTapSequence = false;

  // Fractional delta accumulators so slow movements and swipes never drop
  double _relAccumX = 0.0;
  double _relAccumY = 0.0;
  double _scrollAccumX = 0.0;
  double _scrollAccumY = 0.0;
  double? _lastEdgeStripY;

  // Visual tap feedback ripples
  final List<_TapRipple> _ripples = [];
  int _rippleSeq = 0;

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
    _touchMode = widget.initialTouchMode;
    _showMouseDock = (_touchMode == TouchMode.trackpad);

    _applyOrientation();
    widget.bridge.setStreamingMode(true);
    _startConnection();
    _showModeHint(_touchMode);
  }

  void _showModeHint(TouchMode mode) {
    _modeHintTimer?.cancel();
    setState(() {
      _modeHintBanner = '${mode.shortLabel} Mode: ${mode.description}';
    });
    _modeHintTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) {
        setState(() => _modeHintBanner = null);
      }
    });
  }

  void _spawnRipple(Offset pos, Color color) {
    final id = ++_rippleSeq;
    setState(() {
      _ripples.add(_TapRipple(id: id, position: pos, color: color));
    });
    Future.delayed(const Duration(milliseconds: 340), () {
      if (mounted) {
        setState(() {
          _ripples.removeWhere((r) => r.id == id);
        });
      }
    });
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
    if (_dragLocked || _leftButtonHeld) {
      widget.bridge.sendMouseRel(0, 0, 'left_up');
    }
    _longPressTimer?.cancel();
    _modeHintTimer?.cancel();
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

  void _flushScroll(double deltaDx, double deltaDy, {Rect? videoRect, Offset? pos}) {
    final dir = _naturalScroll ? 1.0 : -1.0;
    _scrollAccumY += deltaDy * 4.8 * _scrollSpeed * dir;
    _scrollAccumX += deltaDx * 4.8 * _scrollSpeed * (-dir);

    final sendY = _scrollAccumY.truncate();
    final sendX = _scrollAccumX.truncate();
    if (sendY.abs() >= 12 || sendX.abs() >= 12) {
      _scrollAccumY -= sendY;
      _scrollAccumX -= sendX;
      if (videoRect != null && pos != null) {
        final norm = _toNormalized(pos, videoRect);
        widget.bridge.sendScroll(dy: sendY, dx: sendX, nx: norm.dx, ny: norm.dy);
      } else {
        widget.bridge.sendScroll(dy: sendY, dx: sendX);
      }
    }
  }

  void _flushRelativeMouse(double deltaDx, double deltaDy) {
    // Gentle pointer acceleration: small moves stay pixel-accurate, fast swipes cover the screen.
    final dist = math.sqrt(deltaDx * deltaDx + deltaDy * deltaDy);
    final accel = 1.0 + (dist / 18.0).clamp(0.0, 1.4);
    _relAccumX += deltaDx * _trackpadSpeed * accel;
    _relAccumY += deltaDy * _trackpadSpeed * accel;
    final sx = _relAccumX.truncate();
    final sy = _relAccumY.truncate();
    if (sx != 0 || sy != 0) {
      _relAccumX -= sx;
      _relAccumY -= sy;
      widget.bridge.sendMouseRel(sx.toDouble(), sy.toDouble(), 'move');
    }
  }

  void _releaseHeldLeftIfNeeded(Offset localPos, Rect videoRect) {
    if (_leftButtonHeld && !_dragLocked) {
      _leftButtonHeld = false;
      if (_touchMode == TouchMode.trackpad) {
        widget.bridge.sendMouseRel(0, 0, 'left_up');
      } else {
        final norm = _toNormalized(localPos, videoRect);
        widget.bridge.sendMouseAbs(norm.dx, norm.dy, 'up');
      }
    }
  }

  void _onPointerDown(PointerDownEvent e, Rect videoRect) {
    if (_touchMode == TouchMode.viewOnly) return;
    _pointers[e.pointer] = e.localPosition;

    if (_pointers.length == 1) {
      _primaryPointerId = e.pointer;
      _singleStartPos = e.localPosition;
      _lastMovePos = e.localPosition;
      _movedBeyondSlop = false;
      _longPressFired = false;
      _twoFingerMoved = false;
      _scrollAccumX = 0.0;
      _scrollAccumY = 0.0;

      final now = DateTime.now();
      _isSecondTapSequence = _lastTapTime != null &&
          _lastTapPos != null &&
          now.difference(_lastTapTime!) <= _doubleTapWindow &&
          (e.localPosition - _lastTapPos!).distance <= 28.0;

      _longPressTimer?.cancel();
      _longPressTimer = Timer(_longPressDuration, () {
        if (_pointers.length == 1 && !_movedBeyondSlop && _singleStartPos != null) {
          _longPressFired = true;
          if (_touchMode == TouchMode.trackpad) {
            widget.bridge.sendMouseRel(0, 0, 'right_click');
          } else {
            final norm = _toNormalized(_singleStartPos!, videoRect);
            widget.bridge.sendMouseAbs(norm.dx, norm.dy, 'right_click');
          }
          _spawnRipple(_singleStartPos!, const Color(0xFFF59E0B));
          HapticFeedback.mediumImpact();
        }
      });
    } else if (_pointers.length == 2) {
      _longPressTimer?.cancel();
      // Release any active drag cleanly before entering 2-finger scroll/right-click.
      _releaseHeldLeftIfNeeded(e.localPosition, videoRect);
      _twoFingerMoved = false;
      _scrollAccumX = 0.0;
      _scrollAccumY = 0.0;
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
        if (delta.distance > 1.5) {
          _twoFingerMoved = true;
          _flushScroll(
            delta.dx,
            delta.dy,
            videoRect: _touchMode == TouchMode.trackpad ? null : videoRect,
            pos: center,
          );
          _lastTwoFingerCenter = center;
        }
      }
      return;
    }

    if (_pointers.length == 1 && e.pointer == _primaryPointerId) {
      final start = _singleStartPos ?? e.localPosition;
      final prev = _lastMovePos ?? e.localPosition;
      final stepDelta = e.localPosition - prev;
      _lastMovePos = e.localPosition;

      if (!_movedBeyondSlop && (e.localPosition - start).distance > _tapSlop) {
        _movedBeyondSlop = true;
        _longPressTimer?.cancel();

        // Start mouse-down drag if in directDrag, OR if user did double-tap-and-hold in Scroll/Trackpad!
        if (_touchMode == TouchMode.directDrag) {
          _leftButtonHeld = true;
          final startNorm = _toNormalized(start, videoRect);
          widget.bridge.sendMouseAbs(startNorm.dx, startNorm.dy, 'down');
        } else if (_isSecondTapSequence) {
          _leftButtonHeld = true;
          if (_touchMode == TouchMode.trackpad) {
            widget.bridge.sendMouseRel(0, 0, 'left_down');
          } else {
            final startNorm = _toNormalized(start, videoRect);
            widget.bridge.sendMouseAbs(startNorm.dx, startNorm.dy, 'down');
          }
        }
      }

      if (!_movedBeyondSlop) return;

      if (_touchMode == TouchMode.touchScroll) {
        if (_leftButtonHeld || _dragLocked) {
          final norm = _toNormalized(e.localPosition, videoRect);
          widget.bridge.sendMouseAbs(norm.dx, norm.dy, 'move');
        } else {
          // 1-finger swipe = ultra-smooth Windows scroll!
          _flushScroll(stepDelta.dx, stepDelta.dy, videoRect: videoRect, pos: start);
        }
      } else if (_touchMode == TouchMode.directDrag) {
        final norm = _toNormalized(e.localPosition, videoRect);
        widget.bridge.sendMouseAbs(norm.dx, norm.dy, 'move');
      } else if (_touchMode == TouchMode.trackpad) {
        _flushRelativeMouse(stepDelta.dx, stepDelta.dy);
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
      if (_touchMode == TouchMode.trackpad) {
        widget.bridge.sendMouseRel(0, 0, 'right_click');
      } else {
        widget.bridge.sendMouseAbs(norm.dx, norm.dy, 'right_click');
      }
      _spawnRipple(e.localPosition, const Color(0xFFF59E0B));
      HapticFeedback.lightImpact();
      return;
    }

    if (e.pointer == _primaryPointerId && _pointers.isEmpty && !cancelled) {
      if (_longPressFired) {
        _longPressFired = false;
      } else if (_leftButtonHeld) {
        _releaseHeldLeftIfNeeded(e.localPosition, videoRect);
      } else if (!_movedBeyondSlop && _singleStartPos != null) {
        final tapPos = _singleStartPos!;
        final tapNorm = _toNormalized(tapPos, videoRect);
        if (_touchMode == TouchMode.trackpad) {
          widget.bridge.sendMouseRel(0, 0, 'click');
        } else {
          // On rapid 2nd tap, reuse exact first-tap spot if within 28px so Windows registers double-click reliably.
          final targetNorm = (_isSecondTapSequence && _lastTapNorm != null) ? _lastTapNorm! : tapNorm;
          widget.bridge.sendMouseAbs(targetNorm.dx, targetNorm.dy, 'click');
        }
        _spawnRipple(
          tapPos,
          _isSecondTapSequence ? const Color(0xFFA855F7) : const Color(0xFF38BDF8),
        );
        _lastTapTime = DateTime.now();
        _lastTapPos = tapPos;
        _lastTapNorm = tapNorm;
      }
      _movedBeyondSlop = false;
      _singleStartPos = null;
      _lastMovePos = null;
      _primaryPointerId = null;
      _isSecondTapSequence = false;
    }
  }

  void _toggleDragLock() {
    setState(() => _dragLocked = !_dragLocked);
    if (_dragLocked) {
      widget.bridge.sendMouseRel(0, 0, 'left_down');
      HapticFeedback.mediumImpact();
    } else {
      widget.bridge.sendMouseRel(0, 0, 'left_up');
      HapticFeedback.lightImpact();
    }
  }

  void _handleTextChanged(String nextText) {
    int common = 0;
    final minLen = math.min(_lastKbText.length, nextText.length);
    while (common < minLen && _lastKbText.codeUnitAt(common) == nextText.codeUnitAt(common)) {
      common++;
    }
    final deleted = _lastKbText.length - common;
    for (int i = 0; i < deleted; i++) {
      widget.bridge.sendVKey(0x08);
    }
    if (nextText.length > common) {
      widget.bridge.sendText(nextText.substring(common));
    }
    _lastKbText = nextText;
  }

  void _cycleTouchMode() {
    final modes = TouchMode.values;
    final next = modes[(modes.indexOf(_touchMode) + 1) % modes.length];
    _setTouchMode(next);
  }

  void _setTouchMode(TouchMode next) {
    if (_dragLocked || _leftButtonHeld) {
      _dragLocked = false;
      _leftButtonHeld = false;
      widget.bridge.sendMouseRel(0, 0, 'left_up');
    }
    setState(() {
      _touchMode = next;
      if (next == TouchMode.trackpad) {
        _showMouseDock = true;
      } else if (next == TouchMode.viewOnly) {
        _showMouseDock = false;
      }
    });
    _showModeHint(next);
  }

  void _openSettingsSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF0F1624),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            return SafeArea(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'Display, Touch & Mouse Settings',
                      style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 12),
                    const Text('Control Mode', style: TextStyle(color: Color(0xFF94A3B8), fontSize: 12.5)),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: TouchMode.values.map((m) {
                        final active = m == _touchMode;
                        return ChoiceChip(
                          label: Text(m.shortLabel),
                          selected: active,
                          selectedColor: const Color(0xFF0EA5E9),
                          backgroundColor: const Color(0xFF172235),
                          labelStyle: TextStyle(color: active ? Colors.white : const Color(0xFFCBD5E1)),
                          onSelected: (_) {
                            _setTouchMode(m);
                            Navigator.pop(ctx);
                          },
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 12),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      activeThumbColor: const Color(0xFF38BDF8),
                      title: const Text('Show Mouse Buttons Bar', style: TextStyle(color: Colors.white, fontSize: 13.5)),
                      subtitle: const Text('Left, Double, Drag Lock, Right, Scroll Up/Down', style: TextStyle(color: Color(0xFF94A3B8), fontSize: 11.5)),
                      value: _showMouseDock,
                      onChanged: (v) {
                        setState(() => _showMouseDock = v);
                        setSheetState(() {});
                      },
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      activeThumbColor: const Color(0xFF38BDF8),
                      title: const Text('Right-Edge Scroll Strip', style: TextStyle(color: Colors.white, fontSize: 13.5)),
                      subtitle: const Text('Slide thumb on right edge anytime to scroll PC', style: TextStyle(color: Color(0xFF94A3B8), fontSize: 11.5)),
                      value: _showEdgeScrollStrip,
                      onChanged: (v) {
                        setState(() => _showEdgeScrollStrip = v);
                        setSheetState(() {});
                      },
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      activeThumbColor: const Color(0xFF38BDF8),
                      title: const Text('Natural Touch Scrolling', style: TextStyle(color: Colors.white, fontSize: 13.5)),
                      value: _naturalScroll,
                      onChanged: (v) {
                        setState(() => _naturalScroll = v);
                        setSheetState(() {});
                      },
                    ),
                    Row(
                      children: [
                        const Text('Mouse Speed', style: TextStyle(color: Color(0xFFCBD5E1), fontSize: 12.5)),
                        Expanded(
                          child: Slider(
                            value: _trackpadSpeed,
                            min: 0.8,
                            max: 3.0,
                            divisions: 11,
                            label: '${_trackpadSpeed.toStringAsFixed(1)}x',
                            onChanged: (v) {
                              setState(() => _trackpadSpeed = v);
                              setSheetState(() {});
                            },
                          ),
                        ),
                      ],
                    ),
                    Row(
                      children: [
                        const Text('Scroll Speed', style: TextStyle(color: Color(0xFFCBD5E1), fontSize: 12.5)),
                        Expanded(
                          child: Slider(
                            value: _scrollSpeed,
                            min: 0.5,
                            max: 2.5,
                            divisions: 8,
                            label: '${_scrollSpeed.toStringAsFixed(1)}x',
                            onChanged: (v) {
                              setState(() => _scrollSpeed = v);
                              setSheetState(() {});
                            },
                          ),
                        ),
                      ],
                    ),
                    if (_monitors.isNotEmpty) ...[
                      const Divider(color: Color(0xFF1E293B)),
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

          // Visual tap feedback ripples
          ..._ripples.map(
            (r) => Positioned(
              left: r.position.dx - 22,
              top: r.position.dy - 22,
              child: IgnorePointer(
                child: TweenAnimationBuilder<double>(
                  key: ValueKey(r.id),
                  tween: Tween(begin: 0.35, end: 1.15),
                  duration: const Duration(milliseconds: 300),
                  builder: (_, val, _) => Opacity(
                    opacity: (1.2 - val).clamp(0.0, 1.0),
                    child: Transform.scale(
                      scale: val,
                      child: Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: r.color, width: 2.5),
                          color: r.color.withValues(alpha: 0.16),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),

          // Right-edge dedicated smooth scroll strip
          if (_showEdgeScrollStrip && _touchMode != TouchMode.viewOnly && !_showKeyboard)
            Positioned(
              right: 4,
              top: 76,
              bottom: _showMouseDock ? 72 : 24,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onVerticalDragStart: (d) => _lastEdgeStripY = d.localPosition.dy,
                onVerticalDragUpdate: (d) {
                  final prev = _lastEdgeStripY ?? d.localPosition.dy;
                  final dy = d.localPosition.dy - prev;
                  _lastEdgeStripY = d.localPosition.dy;
                  _flushScroll(0, dy * 1.4);
                },
                onVerticalDragEnd: (_) => _lastEdgeStripY = null,
                child: Container(
                  width: 24,
                  decoration: BoxDecoration(
                    color: const Color(0xFF0F172A).withValues(alpha: 0.42),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: const Color(0xFF38BDF8).withValues(alpha: 0.25)),
                  ),
                  child: const Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Padding(
                        padding: EdgeInsets.only(top: 6),
                        child: Icon(Icons.keyboard_arrow_up_rounded, size: 16, color: Color(0xFF94A3B8)),
                      ),
                      Icon(Icons.swap_vert_rounded, size: 14, color: Color(0xFF38BDF8)),
                      Padding(
                        padding: EdgeInsets.only(bottom: 6),
                        child: Icon(Icons.keyboard_arrow_down_rounded, size: 16, color: Color(0xFF94A3B8)),
                      ),
                    ],
                  ),
                ),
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
            top: 8,
            left: 12,
            right: 12,
            child: SafeArea(
              bottom: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Align(
                    alignment: _hudCollapsed ? Alignment.topRight : Alignment.topCenter,
                    child: _hudCollapsed ? _buildCollapsedPill() : _buildFullHud(),
                  ),
                  if (_modeHintBanner != null && !_hudCollapsed) ...[
                    const SizedBox(height: 6),
                    IgnorePointer(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                        decoration: BoxDecoration(
                          color: const Color(0xFF0F172A).withValues(alpha: 0.85),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: const Color(0xFF38BDF8).withValues(alpha: 0.35)),
                        ),
                        child: Text(
                          _modeHintBanner!,
                          style: const TextStyle(color: Color(0xFFE2E8F0), fontSize: 11.5),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),

          // Optional Mouse Quick-Action Bar
          if (_showMouseDock && !_showKeyboard)
            Positioned(
              left: 12,
              right: _showEdgeScrollStrip ? 36 : 12,
              bottom: 10,
              child: SafeArea(
                top: false,
                child: Center(child: _buildMouseDock()),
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

  Widget _buildMouseDock() {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xFF0B111C).withValues(alpha: 0.88),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFF263854)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _dockBtn('L-Click', Icons.touch_app_rounded, () {
              widget.bridge.sendMouseRel(0, 0, 'click');
            }),
            _dockBtn('2x Click', Icons.ads_click_rounded, () {
              widget.bridge.sendMouseRel(0, 0, 'double_click');
            }),
            _dockBtn(
              _dragLocked ? 'Drop' : 'Drag',
              Icons.open_with_rounded,
              _toggleDragLock,
              active: _dragLocked,
            ),
            _dockBtn('R-Click', Icons.menu_open_rounded, () {
              widget.bridge.sendMouseRel(0, 0, 'right_click');
            }),
            _dockBtn('Mid-Click', Icons.radio_button_checked_rounded, () {
              widget.bridge.sendMouseRel(0, 0, 'middle_click');
            }),
            _dockBtn('Scroll ↑', Icons.arrow_upward_rounded, () {
              widget.bridge.sendScroll(dy: 240);
            }),
            _dockBtn('Scroll ↓', Icons.arrow_downward_rounded, () {
              widget.bridge.sendScroll(dy: -240);
            }),
          ],
        ),
      ),
    );
  }

  Widget _dockBtn(String label, IconData icon, VoidCallback onTap, {bool active = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: active ? const Color(0xFF10B981).withValues(alpha: 0.25) : const Color(0xFF162033),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: active ? const Color(0xFF34D399) : const Color(0xFF283A57),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: active ? const Color(0xFF34D399) : const Color(0xFF38BDF8)),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  color: active ? const Color(0xFF34D399) : Colors.white,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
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
              '${_touchMode.shortLabel} • ${_fps.toStringAsFixed(0)} fps • ${_rttMs}ms',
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
      TouchMode.touchScroll => Icons.swipe_vertical_rounded,
      TouchMode.directDrag => Icons.touch_app_rounded,
      TouchMode.trackpad => Icons.mouse_rounded,
      TouchMode.viewOnly => Icons.zoom_in_rounded,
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
              label: _touchMode.shortLabel,
              active: true,
              onTap: _cycleTouchMode,
            ),
            const SizedBox(width: 6),
            _hudChipButton(
              icon: Icons.gamepad_rounded,
              label: 'Mouse Bar',
              active: _showMouseDock,
              onTap: () => setState(() => _showMouseDock = !_showMouseDock),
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
              tooltip: 'Display & Touch Settings',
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
                _shortcutBtn('Win+D', () => widget.bridge.sendCombo([0x5B, 0x44])),
                _shortcutBtn('Alt+Tab', () => widget.bridge.sendCombo([0x12, 0x09])),
                _shortcutBtn('Ctrl+C', () => widget.bridge.sendCombo([0x11, 0x43])),
                _shortcutBtn('Ctrl+V', () => widget.bridge.sendCombo([0x11, 0x56])),
                _shortcutBtn('Ctrl+A', () => widget.bridge.sendCombo([0x11, 0x41])),
                _shortcutBtn('Ctrl+Z', () => widget.bridge.sendCombo([0x11, 0x5A])),
                _shortcutBtn('PgUp', () => widget.bridge.sendVKey(0x21)),
                _shortcutBtn('PgDn', () => widget.bridge.sendVKey(0x22)),
                _shortcutBtn('←', () => widget.bridge.sendVKey(0x25)),
                _shortcutBtn('↑', () => widget.bridge.sendVKey(0x26)),
                _shortcutBtn('↓', () => widget.bridge.sendVKey(0x28)),
                _shortcutBtn('→', () => widget.bridge.sendVKey(0x27)),
                _shortcutBtn('Del', () => widget.bridge.sendVKey(0x2E)),
                _shortcutBtn('⌫', () => widget.bridge.sendVKey(0x08)),
                _shortcutBtn('⏎', () => widget.bridge.sendVKey(0x0D)),
                _shortcutBtn('⏯', () => widget.bridge.sendVKey(0xB3)),
                _shortcutBtn('🔉', () => widget.bridge.sendVKey(0xAE)),
                _shortcutBtn('🔊', () => widget.bridge.sendVKey(0xAF)),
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
