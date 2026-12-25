import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'ffmpeg.dart';
import 'media.dart' show decodeFrame;
import 'tone.dart';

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

  /// Các mốc tiêu cự để bấm nhanh, 1 là ống kính chính (.5 góc rộng, 2, 3, 5 tele).
  List<double> get stops;

  /// Khoảng phóng, tính theo ống kính chính. Đi hết khoảng này không phải mở lại camera: máy tự đổi ống kính.
  (double, double) get zoomRange;
  Future<void> setZoom(double z);

  /// Nhờ máy tự lướt tới mức [z] trong [time]. False nếu máy không làm được.
  Future<bool> rampZoom(double z, Duration time);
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

  /// Camera sau gộp mọi ống kính của iPhone (như app Camera của máy): phóng tới đâu máy tự đổi ống kính tới đó,
  /// hình không ngắt. [_base] là mức phóng của máy ứng với 1x, [_marks] là các mốc ống kính tính theo 1x.
  /// Android gộp sẵn các ống kính nên không cần phần này.
  CameraDescription? _merged;
  double _base = 1;
  List<double> _marks = const [];
  String? _id;
  static const _lens = MethodChannel('whale/lens');

  double get _unit => _id == _merged?.name ? _base : 1;

  @override
  bool get canFlip => {for (final c in _all) c.lensDirection}.length > 1 || (Platform.isWindows && _all.length > 1);
  @override
  bool get hasTorch => !_front && (Platform.isIOS || Platform.isAndroid);
  @override
  bool get hasSound => _sound;
  @override
  (double, double) get zoomRange => zoomLimits(_min / _unit, _max / _unit, _front ? const [] : _marks);

  @override
  List<double> get stops => _front ? const [1] : zoomStops(_marks, _min / _unit, _max / _unit);

  @override
  Future<void> open({required bool front}) async {
    await close();
    _front = front;
    try {
      if (_all.isEmpty) {
        _all = await availableCameras();
        if (Platform.isIOS) await _merge();
      }
    } on CameraException catch (e) {
      throw _why(e);
    }
    if (_all.isEmpty) throw const CaptureProblem('Máy này không có camera.');
    final want = front ? CameraLensDirection.front : CameraLensDirection.back;
    final facing = _all.where((c) => c.lensDirection == want).toList();
    final plain = facing.where((c) => c.lensType == CameraLensType.wide).firstOrNull ?? facing.firstOrNull ?? _all[front && _all.length > 1 ? 1 : 0];
    final merged = front ? null : _merged;
    try {
      await _enter(merged ?? plain);
    } on CaptureProblem {
      if (merged == null) rethrow;
      // Camera gộp không mở được trên máy này: dùng riêng ống kính chính.
      _merged = null;
      _marks = const [];
      await _enter(plain);
    }
  }

  Future<void> _enter(CameraDescription cam) async {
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

  /// Tìm camera gộp của iPhone (xem AppDelegate.swift).
  Future<void> _merge() async {
    try {
      final m = await _lens.invokeMapMethod<String, dynamic>('merged');
      if (m == null) return;
      _base = (m['base'] as num).toDouble();
      _marks = [for (final x in m['marks'] as List) ((x as num) * 10).round() / 10];
      _merged = CameraDescription(name: m['id'] as String, lensDirection: CameraLensDirection.back, sensorOrientation: 90);
    } catch (_) {}
  }

  Future<void> _start(CameraDescription cam, bool sound) async {
    // 1080p, 8 Mbps: đủ nét cho Reels, TikTok mà một phút chỉ khoảng 60 MB.
    final c = CameraController(cam, ResolutionPreset.veryHigh, enableAudio: sound, fps: 30, videoBitrate: 8000000, audioBitrate: 128000);
    try {
      await c.initialize();
    } catch (_) {
      await c.dispose();
      rethrow;
    }
    _c = c;
    _id = cam.name;
    await _ready(c);
  }

  Future<void> _ready(CameraController c) async {
    // Khung ngắm đứng yên khi xoay máy; chiều cầm được ghi vào tệp sau khi quay (turnClip).
    try {
      await c.lockCaptureOrientation(DeviceOrientation.portraitUp);
    } catch (_) {}
    // Chống rung mạnh nhất máy có. iPhone: chỉ tệp video được chống rung, khung ngắm không trễ (packages/camera_avfoundation).
    // Windows và máy không hỗ trợ thì thôi.
    if (Platform.isIOS || Platform.isAndroid) {
      try {
        await c.setVideoStabilizationMode(VideoStabilizationMode.level3);
      } catch (_) {}
    }
    try {
      await c.prepareForVideoRecording();
      _min = await c.getMinZoomLevel();
      _max = await c.getMaxZoomLevel();
    } catch (_) {
      _min = _max = 1;
    }
    // Camera gộp mở ra ở ống kính góc rộng nhất: về 1x trước khi hiện hình.
    await setZoom(1).catchError((_) {});
  }

  static CaptureProblem _why(CameraException e) => CaptureProblem(
        e.code.contains('AccessDenied') || e.code.contains('AccessRestricted')
            ? 'Whale Photo chưa được phép dùng camera. Mở Cài đặt của máy, tìm Whale Photo rồi bật Camera và Micrô.'
            : 'Không mở được camera. Có thể app khác đang dùng.',
      );

  @override
  Widget preview() => CameraPreview(_c!); // luôn theo chiều cầm đứng, xem _ready

  @override
  Future<void> setZoom(double z) async {
    final double to = (z * _unit).clamp(_min, math.max(_min, _max)).toDouble();
    // iPhone: đặt thẳng vào camera, không xếp hàng sau việc khác của gói camera nên bám kịp từng khung hình.
    if (Platform.isIOS && _id != null) return _lens.invokeMethod('zoom', {'id': _id, 'to': to});
    return _c?.setZoomLevel(to);
  }

  @override
  Future<bool> rampZoom(double z, Duration time) async {
    if (!Platform.isIOS || _id == null) return false;
    return await _lens.invokeMethod<bool>('zoom', {'id': _id, 'to': (z * _unit).clamp(_min, math.max(_min, _max)), 'seconds': time.inMilliseconds / 1000}) ?? false;
  }

  @override
  Future<void> setTorch(bool on) async => _c?.setFlashMode(on ? FlashMode.torch : FlashMode.off);

  @override
  Future<void> focus(Offset point) async {
    final c = _c;
    if (c == null) return;
    // Gói camera của iPhone hiểu điểm chạm theo chiều cầm máy, còn khung ngắm thì luôn đứng.
    if (Platform.isIOS) {
      point = switch (c.value.deviceOrientation) {
        DeviceOrientation.portraitUp => point,
        DeviceOrientation.landscapeLeft => Offset(point.dy, 1 - point.dx),
        DeviceOrientation.landscapeRight => Offset(1 - point.dy, point.dx),
        DeviceOrientation.portraitDown => Offset(1 - point.dx, 1 - point.dy),
      };
    }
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

/// Khoảng phóng cho người dùng: tới ba lần ống kính xa nhất, quá nữa thì hình vỡ.
(double, double) zoomLimits(double min, double max, List<double> marks) => (min, math.max(min, math.min(max, math.max(8, 3 * marks.fold<double>(1, math.max)))));

/// Mốc tiêu cự: mỗi ống kính một mốc, thêm 2x khi còn trống giữa ống kính chính và tele.
/// [marks] rỗng (Android, máy một ống kính) thì đoán theo khoảng phóng của camera.
List<double> zoomStops(List<double> marks, double min, double max) {
  if (marks.length > 1) {
    final far = marks.reduce(math.max);
    return {...marks, if (far < 1.5 || far >= 3) 2.0}.toList()..sort();
  }
  return [if (min < .8) min, 1.0, if (max >= 2) 2.0, if (max >= 5) 5.0];
}

/// Khung cuối của đoạn vừa quay, để phủ mờ canh cảnh sau cho khớp. Null khi không đọc được.
Future<ui.Image?> lastFrame(String path) async {
  final f = File('${(await videoTempDir()).path}/whale_still_${DateTime.now().microsecondsSinceEpoch}.jpg');
  try {
    final (ok, _) = await runFFmpeg(['-y', '-sseof', '-0.4', '-i', path, '-an', '-update', '1', '-vf', await clipFilter(path, 540), '-q:v', '5', f.path]);
    return ok && f.existsSync() ? await decodeFrame(f.path) : null;
  } catch (_) {
    return null;
  } finally {
    if (f.existsSync()) f.delete().ignore();
  }
}
