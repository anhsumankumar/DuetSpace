import 'dart:async';
import 'package:flutter/services.dart';

class NativeStreamBridge {
  static const MethodChannel _method = MethodChannel('com.chalo.display/stream');
  static const EventChannel _events = EventChannel('com.chalo.display/events');

  Stream<Map<String, dynamic>>? _broadcastEvents;

  Stream<Map<String, dynamic>> get events {
    _broadcastEvents ??= _events.receiveBroadcastStream().map((event) {
      if (event is Map) {
        return Map<String, dynamic>.from(event);
      }
      return <String, dynamic>{};
    }).asBroadcastStream();
    return _broadcastEvents!;
  }

  Future<int> prepareTexture() async {
    try {
      final id = await _method.invokeMethod<int>('prepareTexture');
      return id ?? -1;
    } on MissingPluginException {
      return -1;
    }
  }

  Future<void> connect({
    required String host,
    required int port,
    required String deviceName,
    int? monitorId,
    required int fps,
    required int bitrate,
    required int maxWidth,
    required int maxHeight,
  }) async {
    try {
      await _method.invokeMethod('connect', {
        'host': host,
        'port': port,
        'deviceName': deviceName,
        'monitorId': monitorId,
        'fps': fps,
        'bitrate': bitrate,
        'maxWidth': maxWidth,
        'maxHeight': maxHeight,
      });
    } on MissingPluginException {
      // Ignored in non-Android test environments.
    }
  }

  Future<void> disconnect() async {
    try {
      await _method.invokeMethod('disconnect');
    } on MissingPluginException {
      // Ignored in non-Android test environments.
    }
  }

  Future<void> sendJson(Map<String, dynamic> payload) async {
    try {
      await _method.invokeMethod('sendJson', {'payload': payload});
    } on MissingPluginException {
      // Ignored in non-Android test environments.
    }
  }

  Future<void> sendMouseAbs(double nx, double ny, String action) async {
    await sendJson({
      'type': 'mouse_abs',
      'nx': nx,
      'ny': ny,
      'action': action,
    });
  }

  Future<void> sendMouseRel(double dx, double dy, String action) async {
    await sendJson({
      'type': 'mouse_rel',
      'dx': dx,
      'dy': dy,
      'action': action,
    });
  }

  Future<void> sendScroll({
    required int dy,
    int dx = 0,
    double? nx,
    double? ny,
  }) async {
    await sendJson({
      'type': 'scroll',
      'dy': dy,
      'dx': dx,
      'nx': ?nx,
      'ny': ?ny,
    });
  }

  Future<void> sendText(String text) async {
    await sendJson({'type': 'key', 'text': text});
  }

  Future<void> sendVKey(int vk, {bool? down}) async {
    await sendJson({
      'type': 'vkey',
      'vk': vk,
      'down': ?down,
    });
  }

  Future<void> sendCombo(List<int> vks) async {
    await sendJson({'type': 'combo', 'vks': vks});
  }

  Future<void> sendConfig({
    int? monitorId,
    int? fps,
    int? bitrate,
    int? maxWidth,
    int? maxHeight,
  }) async {
    await sendJson({
      'type': 'config',
      'monitorId': ?monitorId,
      'fps': ?fps,
      'bitrate': ?bitrate,
      'maxWidth': ?maxWidth,
      'maxHeight': ?maxHeight,
    });
  }

  Future<void> requestExtendWindows() async {
    await sendJson({'type': 'extend_windows'});
  }

  Future<void> requestMonitorResolution(int width, int height) async {
    await sendJson({
      'type': 'set_monitor_res',
      'width': width,
      'height': height,
    });
  }

  Future<void> sendPing(int tsMs) async {
    await sendJson({'type': 'ping', 'ts': tsMs});
  }

  Future<void> setStreamingMode(bool enabled) async {
    try {
      await _method.invokeMethod('setStreamingMode', {'enabled': enabled});
    } on MissingPluginException {
      // Ignored in non-Android test environments.
    }
  }

  Future<void> setMulticastLock(bool enabled) async {
    try {
      await _method.invokeMethod('setMulticastLock', {'enabled': enabled});
    } on MissingPluginException {
      // Ignored in non-Android test environments.
    }
  }

  Future<Map<String, String>> getDeviceInfo() async {
    try {
      final raw = await _method.invokeMethod<Map<Object?, Object?>>('getDeviceInfo');
      if (raw == null) return const {};
      return raw.map((k, v) => MapEntry(k.toString(), v?.toString() ?? ''));
    } on MissingPluginException {
      return const {};
    }
  }
}
