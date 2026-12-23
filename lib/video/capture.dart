import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/services.dart';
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

  /// Các mốc tiêu cự để bấm nhanh, 1 là ống kính chính (.5 góc rộng, 2, 3, 5 tele).
  List<double> get stops;

  /// Khoảng phóng của ống kính đang dùng, tính theo ống kính chính.
  (double, double) get zoomRange;
  Future<void> setZoom(double z);

  /// Mốc [z] nằm ở ống kính khác: phải [useLens] thay vì chỉ phóng.
  bool otherLens(double z);
  Future<void> useLens(double z);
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

  /// Các ống kính sau và hệ số phóng của chúng so với ống kính chính, từ rộng tới xa.
  /// iPhone tách từng ống kính; Android gộp thành một camera và tự đổi ống kính theo mức phóng.
  List<(CameraDescription, double)> _lenses = const [];
  int _lens = 0;

  double get _factor => _front || _lenses.isEmpty ? 1 : _lenses[_lens].$2;

  @override
  bool get canFlip => {for (final c in _all) c.lensDirection}.length > 1 || (Platform.isWindows && _all.length > 1);
  @override
  bool get hasTorch => !_front && (Platform.isIOS || Platform.isAndroid);
  @override
  bool get hasSound => _sound;
  @override
  (double, double) get zoomRange => (_min * _factor, math.max(_min, math.min(_max, 10)) * _factor);

  @override
  List<double> get stops => zoomStops([for (final l in _front ? const <(CameraDescription, double)>[] : _lenses) l.$2], _min, _max);

  int _lensFor(double z) {
    var k = 0;
    for (var i = 0; i < _lenses.length; i++) {
      if (_lenses[i].$2 <= z + .01) k = i;
    }
    return k;
  }

  @override
  bool otherLens(double z) => !_front && _lenses.length > 1 && _lensFor(z) != _lens;

  @override
  Future<void> useLens(double z) async {
    final c = _c;
    if (c == null) return;
    final to = _lensFor(z), was = _lens;
    try {
      _lens = to;
      await c.setDescription(_lenses[to].$1);
    } catch (_) {
      // Ống kính này không mở được: quay về ống kính cũ.
      _lens = was;
      await c.setDescription(_lenses[was].$1);
    }
    await _ready(c);
    await setZoom(z);
  }

  @override
  Future<void> open({required bool front}) async {
    await close();
    _front = front;
    try {
      if (_all.isEmpty) {
        _all = await availableCameras();
        _lenses = await _measure([for (final c in _all) if (c.lensDirection == CameraLensDirection.back) c]);
      }
    } on CameraException catch (e) {
      throw _why(e);
    }
    if (_all.isEmpty) throw const CaptureProblem('Máy này không có camera.');
    _lens = math.max(0, _lenses.indexWhere((l) => l.$2 == 1));
    final want = front ? CameraLensDirection.front : CameraLensDirection.back;
    final cam = !front && _lenses.isNotEmpty ? _lenses[_lens].$1 : _all.where((c) => c.lensDirection == want).firstOrNull ?? _all[front && _all.length > 1 ? 1 : 0];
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

  /// Hệ số phóng thật của từng ống kính iPhone, đo từ góc nhìn của nó (xem AppDelegate.swift).
  static Future<List<(CameraDescription, double)>> _measure(List<CameraDescription> back) async {
    if (!Platform.isIOS || back.isEmpty) return [if (back.isNotEmpty) (back.first, 1)];
    Map<String, double> real = const {};
    try {
      real = await const MethodChannel('whale/lens').invokeMapMethod<String, double>('factors') ?? const {};
    } catch (_) {}
    final out = <(CameraDescription, double)>[
      for (final c in back)
        switch (c.lensType) {
          CameraLensType.wide => (c, 1.0),
          CameraLensType.ultraWide => (c, .5),
          CameraLensType.telephoto => (c, teleFactor(real[c.name])),
          _ => (c, 1.0),
        },
    ];
    final seen = <double>{};
    return out.where((l) => seen.add(l.$2)).toList()..sort((a, b) => a.$2.compareTo(b.$2));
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
    await _ready(c);
  }

  Future<void> _ready(CameraController c) async {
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
  Future<void> setZoom(double z) async => _c?.setZoomLevel((z / _factor).clamp(_min, math.max(_min, _max)));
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

/// Hệ số tele hiện cho người dùng: làm tròn nửa đơn vị như tên gọi quen thuộc (2x, 2.5x, 3x, 5x).
double teleFactor(double? measured) => measured == null || !measured.isFinite || measured < 1.5 ? 2 : (measured * 2).round() / 2;

/// Mốc tiêu cự: mỗi ống kính một mốc, thêm 2x khi còn trống giữa ống kính chính và tele.
/// [min], [max] là khoảng phóng của camera đang mở (Android đổi ống kính bằng chính mức phóng này).
List<double> zoomStops(List<double> lenses, double min, double max) {
  if (lenses.length > 1) return ({...lenses, 2.0}.toList()..sort());
  return [if (min < .8) min, 1.0, if (max >= 2) 2.0, if (max >= 5) 5.0];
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
