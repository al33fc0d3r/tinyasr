import 'dart:async';

import 'package:flutter/services.dart';

class PlatformService {
  static const MethodChannel _channel = MethodChannel('dev.measure.app/platform');
  static const EventChannel _events = EventChannel('dev.measure.app/events');

  Stream<Map<String, dynamic>>? _eventStream;

  Stream<Map<String, dynamic>> get events {
    return _eventStream ??= _events.receiveBroadcastStream().map((event) {
      if (event is Map<Object?, Object?>) {
        return event.map((k, v) => MapEntry(k.toString(), v));
      }
      return <String, dynamic>{};
    });
  }

  Future<Map<String, bool>> requestPermissions() async {
    final res = await _channel.invokeMapMethod<String, dynamic>('requestPermissions');
    return {
      'recordAudio': res?['recordAudio'] as bool? ?? false,
      'notifications': res?['notifications'] as bool? ?? false,
    };
  }

  Future<Map<String, dynamic>> getDeviceInfo() async {
    final res = await _channel.invokeMapMethod<String, dynamic>('getDeviceInfo');
    return res ?? <String, dynamic>{};
  }

  Future<Map<String, dynamic>> getRuntimeTelemetry() async {
    final res = await _channel.invokeMapMethod<String, dynamic>('getRuntimeTelemetry');
    return res ?? <String, dynamic>{};
  }

  Future<Map<String, dynamic>> startRecording({
    required String outputPath,
    required String source,
    required bool stereo,
  }) async {
    final res = await _channel.invokeMapMethod<String, dynamic>(
      'startRecording',
      <String, dynamic>{
        'outputPath': outputPath,
        'source': source,
        'stereo': stereo,
      },
    );
    return res ?? <String, dynamic>{};
  }

  Future<Map<String, dynamic>> stopRecording() async {
    final res = await _channel.invokeMapMethod<String, dynamic>('stopRecording');
    return res ?? <String, dynamic>{};
  }

  Future<double> getRecordingDuration() async {
    final res = await _channel.invokeMethod<num>('getRecordingDuration');
    return res?.toDouble() ?? 0.0;
  }

  Future<List<Map<String, dynamic>>> probeStereoSources({
    int durationMs = 1500,
  }) async {
    final res = await _channel.invokeListMethod<dynamic>(
      'probeStereoSources',
      <String, dynamic>{'durationMs': durationMs},
    );
    if (res == null) return const [];
    return res
        .whereType<Map<Object?, Object?>>()
        .map((m) => m.map((k, v) => MapEntry(k.toString(), v)))
        .toList();
  }

  Future<Map<String, dynamic>?> pickAudioFile() async {
    final res = await _channel.invokeMapMethod<String, dynamic>('pickAudioFile');
    return res;
  }

  Future<Map<String, dynamic>> decodeAudioToWav({
    required String uriOrPath,
    required String outputPath,
  }) async {
    final res = await _channel.invokeMapMethod<String, dynamic>(
      'decodeAudioToWav',
      <String, dynamic>{
        'uriOrPath': uriOrPath,
        'outputPath': outputPath,
      },
    );
    return res ?? <String, dynamic>{};
  }

  Future<void> playWavRange({
    required String path,
    required double startSec,
    required double endSec,
    required String playId,
  }) async {
    await _channel.invokeMethod<void>(
      'playWavRange',
      <String, dynamic>{
        'path': path,
        'startSec': startSec,
        'endSec': endSec,
        'playId': playId,
      },
    );
  }

  Future<void> stopPlayback() async {
    await _channel.invokeMethod<void>('stopPlayback');
  }

  Future<void> startForegroundService({
    required String mode,
    required String title,
    required String text,
  }) async {
    await _channel.invokeMethod<void>(
      'startForegroundService',
      <String, dynamic>{
        'mode': mode,
        'title': title,
        'text': text,
      },
    );
  }

  Future<void> updateForegroundService({
    required String title,
    required String text,
  }) async {
    await _channel.invokeMethod<void>(
      'updateForegroundService',
      <String, dynamic>{
        'title': title,
        'text': text,
      },
    );
  }

  Future<void> stopForegroundService() async {
    await _channel.invokeMethod<void>('stopForegroundService');
  }

  Future<void> notifyComplete({
    required String title,
    required String text,
    bool onlyIfBackground = true,
  }) async {
    await _channel.invokeMethod<void>(
      'notifyComplete',
      <String, dynamic>{
        'title': title,
        'text': text,
        'onlyIfBackground': onlyIfBackground,
      },
    );
  }

  Future<Map<String, dynamic>> dumpLogcat(String outputPath) async {
    final res = await _channel.invokeMapMethod<String, dynamic>(
      'dumpLogcat',
      <String, dynamic>{'outputPath': outputPath},
    );
    return res ?? <String, dynamic>{};
  }

  Future<void> shareFile({
    required String path,
    required String mimeType,
    required String title,
  }) async {
    await _channel.invokeMethod<void>(
      'shareFile',
      <String, dynamic>{
        'path': path,
        'mimeType': mimeType,
        'title': title,
      },
    );
  }

  Future<void> shareText({
    required String text,
    required String title,
  }) async {
    await _channel.invokeMethod<void>(
      'shareText',
      <String, dynamic>{
        'text': text,
        'title': title,
      },
    );
  }
}
