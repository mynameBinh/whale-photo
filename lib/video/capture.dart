import 'dart:io';
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/widgets.dart';

import 'ffmpeg.dart';
import 'media.dart' show decodeFrame;

/// Lý do không mở được camera, đã viết sẵn cho người dùng.
class CaptureProblem implements Exception {
  const CaptureProblem(this.message);
  final String message;
}

/// Máy quay: phần màn Quay video cần. Bài thử thay bằng máy quay giả.
abstract class Capture {
  /// Mở camera. Ném [CaptureProblem] khi không mở được.
  Future<void> open({required bool front});
  Widget preview();
  bool get canFlip;
  bool get hasTorch;

  /// False khi người dùng không cho thu tiếng: vẫn quay được, chỉ là không có tiếng.
  bool get hasSound;
  (double, double) get zoomRange;
  Future<void> setZoom(double z);
  Future<void> setTorch(bool on);
  Future<void> focus(Offset point);
  Future<void> start();

  /// Dừng quay, trả về tệp video.
  Future<String> stop();
  Future<void> close();
}

Capture Function() newCapture = CameraCapture.new;

class CameraCapture implements Capture {
  CameraController? _c;
  List<CameraDescription> _all = const [];
  double _min = 1, _max = 1;
  bool _front = false, _sound = true;

  @override
  bool get canFlip => {for (final c in _all) c.lensDirection}.length > 1 || (Platform.isWindows && _all.length > 1);
  @override
  bool get hasTorch => !_front && (Platform.isIOS || Platform.isAndroid);
  @override
  bool get hasSound => _sound;
  @override
  (double, double) get zoomRange => (_min, _max);

  @override
  Future<void> open({required bool front}) async {
    await close();
    _front = front;
    try {
      if (_all.isEmpty) _all = await availableCameras();
    } on CameraException catch (e) {
      throw _why(e);
    }
    if (_all.isEmpty) throw const CaptureProblem('Máy này không có camera.');
    final want = front ? CameraLensDirection.front : CameraLensDirection.back;
    final cam = _all.where((c) => c.lensDirection == want).firstOrNull ?? _all[front && _all.length > 1 ? 1 : 0];
    try {
      await _start(cam, true);
      _sound = true;
    } on CameraException catch (e) {
      if (!e.code.startsWith('AudioAccess')) throw _why(e);
      try {
        await _start(cam, false);
        _sound = false;
      } on CameraException catch (e) {
        throw _why(e);
      }
    }
  }

  Future<void> _start(CameraDescription cam, bool sound) async {
    // 1080p, 10 Mbps: đủ nét cho Reels, TikTok mà một phút chỉ khoảng 75 MB.
    final c = CameraController(cam, ResolutionPreset.veryHigh, enableAudio: sound, fps: 30, videoBitrate: 10000000, audioBitrate: 128000);
    try {
      await c.initialize();
    } catch (_) {
      await c.dispose();
      rethrow;
    }
    _c = c;
    try {
      await c.prepareForVideoRecording();
      _min = await c.getMinZoomLevel();
      _max = await c.getMaxZoomLevel();
    } catch (_) {
      _min = _max = 1;
    }
  }

  static CaptureProblem _why(CameraException e) => CaptureProblem(
        e.code.contains('AccessDenied') || e.code.contains('AccessRestricted')
            ? 'Whale Photo chưa được phép dùng camera. Mở Cài đặt của máy, tìm Whale Photo rồi bật Camera và Micrô.'
            : 'Không mở được camera. Có thể app khác đang dùng.',
      );

  @override
  Widget preview() => CameraPreview(_c!);

  @override
  Future<void> setZoom(double z) async => _c?.setZoomLevel(z.clamp(_min, _max));
  @override
  Future<void> setTorch(bool on) async => _c?.setFlashMode(on ? FlashMode.torch : FlashMode.off);

  @override
  Future<void> focus(Offset point) async {
    final c = _c;
    if (c == null) return;
    if (c.value.focusPointSupported) await c.setFocusPoint(point);
    if (c.value.exposurePointSupported) await c.setExposurePoint(point);
  }

  @override
  Future<void> start() => _c!.startVideoRecording();
  @override
  Future<String> stop() async => (await _c!.stopVideoRecording()).path;

  @override
  Future<void> close() async {
    final c = _c;
    _c = null;
    await c?.dispose();
  }
}

/// Khung cuối của đoạn vừa quay, để phủ mờ canh cảnh sau cho khớp. Null khi không đọc được.
Future<ui.Image?> lastFrame(String path) async {
  final f = File('${(await videoTempDir()).path}/whale_still_${DateTime.now().microsecondsSinceEpoch}.jpg');
  try {
    final (ok, _) = await runFFmpeg(['-y', '-sseof', '-0.4', '-i', path, '-an', '-update', '1', '-vf', 'scale=540:-2', '-q:v', '5', f.path]);
    return ok && f.existsSync() ? await decodeFrame(f.path) : null;
  } catch (_) {
    return null;
  } finally {
    if (f.existsSync()) f.delete().ignore();
  }
}
