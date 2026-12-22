import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';

import '../pipeline.dart';
import 'inpaint.dart';
import 'vision.dart';

/// Chạy các mô hình AI (ONNX) trên ảnh xem trước. Mô hình nạp một lần, lúc cần.
class AiModels {
  AiModels._();
  static final AiModels instance = AiModels._();

  final _ort = OnnxRuntime();
  final Map<String, Future<OrtSession>> _sessions = {};
  final _faceAnchors = ssdAnchors(128, [8, 16, 16, 16]);
  final _poseAnchors = ssdAnchors(224, [8, 16, 32, 32, 32]);

  Future<OrtSession> _session(String name) async {
    try {
      return await _sessions.putIfAbsent(name, () => _ort.createSessionFromAsset('assets/models/$name.onnx'));
    } catch (_) {
      _sessions.remove(name); // nạp hỏng (vd. thiếu bộ nhớ) thì lần sau thử lại
      rethrow;
    }
  }

  Future<Map<String, List<double>>> _run(String model, String input, Float32List data, List<int> shape) async {
    final s = await _session(model);
    final t = await OrtValue.fromList(data, shape);
    final out = await s.run({input: t});
    final res = <String, List<double>>{};
    for (final e in out.entries) {
      res[e.key] = [for (final v in await e.value.asFlattenedList()) (v as num).toDouble()];
      await e.value.dispose();
    }
    await t.dispose();
    return res;
  }

  /// Tìm mặt (kể cả mặt nhỏ ở xa), lấy 478 điểm mỗi mặt, và khung người.
  Future<Analysis> analyze(RgbaImage img) async {
    final faces = <FaceInfo>[];
    try {
      final dets = <Detection>[];
      for (final (x, y, tw, th) in scanTiles(img.width, img.height)) {
        final m = Affine(1, 0, 0, 1, -x.toDouble(), -y.toDouble()).then(Affine.letterbox(tw, th, 128));
        final o = await _run('face_detector', 'input', cropTensor(img, m, 128, signed: true), [1, 128, 128, 3]);
        final back = m.inverse();
        dets.addAll(decodeSsd(o['regressors']!, o['classificators']!, _faceAnchors, 128, 6).map((d) => d.map(back)));
      }
      for (final d in mergeTiles(dets).take(6)) {
        final f = await _landmarks(img, d);
        if (f != null) faces.add(f);
      }
    } catch (_) {
      // Không có mô hình / lỗi nền tảng: coi như không thấy mặt.
    }
    PoseInfo? pose;
    try {
      pose = await _pose(img);
    } catch (_) {}
    return Analysis(faces: faces, pose: pose);
  }

  Future<FaceInfo?> _landmarks(RgbaImage img, Detection d) async {
    final (rx, ry) = d.kps[0];
    final (lx, ly) = d.kps[1];
    FaceInfo? best;
    for (final angle in [math.atan2(ly - ry, lx - rx), 0.0]) {
      final m = Affine.roi(d.cx, d.cy, math.max(d.w, d.h) * 1.5, angle, 256);
      final o = await _run('face_landmarks', 'input_12', cropTensor(img, m, 256), [1, 256, 256, 3]);
      final lm = o['Identity']!, pres = 1 / (1 + math.exp(-o['Identity_1']![0]));
      final inv = m.inverse();
      final pts = Float32List(478 * 2);
      for (var i = 0; i < 478; i++) {
        final (x, y) = inv.apply(lm[i * 3], lm[i * 3 + 1]);
        pts[i * 2] = x / img.width;
        pts[i * 2 + 1] = y / img.height;
      }
      final f = FaceInfo(pts, pres);
      if (best == null || pres > best.presence) best = f;
      if (pres > .5) break;
    }
    return best != null && best.presence > .5 ? best : null;
  }

  Future<PoseInfo?> _pose(RgbaImage img) async {
    final lb = Affine.letterbox(img.width, img.height, 224);
    final o = await _run('pose_detector', 'input_1', cropTensor(img, lb, 224, signed: true), [1, 224, 224, 3]);
    final keys = o.keys.toList();
    final reg = o[keys.firstWhere((k) => o[k]!.length == 2254 * 12)]!, cls = o[keys.firstWhere((k) => o[k]!.length == 2254)]!;
    final dets = decodeSsd(reg, cls, _poseAnchors, 224, 4, threshold: .5);
    if (dets.isEmpty) return null;
    final d = dets.first.map(lb.inverse());
    final (x0, y0) = d.kps[0];
    final (x1, y1) = d.kps[1];
    final rad = math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0));
    final rot = math.pi / 2 - math.atan2(-(y1 - y0), x1 - x0);
    final m = Affine.roi(x0, y0, rad * 2.5, rot, 256);
    final p = await _run('pose_landmarks', 'input_1', cropTensor(img, m, 256), [1, 256, 256, 3]);
    final presence = p['Identity_1']![0];
    if (presence < .5) return null;
    final lm = p['Identity']!, seg = p['Identity_2']!;
    final inv = m.inverse();
    final pts = Float32List(33 * 3);
    for (var i = 0; i < 33; i++) {
      final (x, y) = inv.apply(lm[i * 5], lm[i * 5 + 1]);
      pts[i * 3] = x / img.width;
      pts[i * 3 + 1] = y / img.height;
      pts[i * 3 + 2] = 1 / (1 + math.exp(-lm[i * 5 + 3]));
    }
    // Mặt nạ người: chiếu từ khung cắt 256 về ảnh (độ phân giải 1/4).
    final segList = Float32List.fromList(seg);
    final iw = img.width, ih = img.height;
    final mw = math.max(1, iw ~/ 4), mh = math.max(1, ih ~/ 4);
    final mask = await Isolate.run(() {
      final out = Float32List(mw * mh);
      for (var y = 0; y < mh; y++) {
        for (var x = 0; x < mw; x++) {
          final (cx, cy) = m.apply((x + .5) * iw / mw, (y + .5) * ih / mh);
          if (cx < 0 || cy < 0 || cx >= 255 || cy >= 255) continue;
          final ix = cx.floor(), iy = cy.floor(), fx = cx - ix, fy = cy - iy;
          double at(int a, int b) => segList[b * 256 + a];
          final v = (at(ix, iy) * (1 - fx) + at(ix + 1, iy) * fx) * (1 - fy) + (at(ix, iy + 1) * (1 - fx) + at(ix + 1, iy + 1) * fx) * fy;
          out[y * mw + x] = 1 / (1 + math.exp(-v.clamp(-40.0, 40.0)));
        }
      }
      return out;
    });
    return PoseInfo(pts, mask, mw, mh);
  }

  /// Xóa vùng [mask] (0..1, cùng cỡ ảnh) bằng MI-GAN; trả về miếng vá đã hòa mép.
  Future<ErasePatch?> inpaint(RgbaImage img, Float32List mask) async {
    final job = await Isolate.run(() => InpaintJob.prepare(img, mask));
    if (job == null) return null;
    final o = await _run('migan_512', 'gen_input', job.input, [1, 4, 512, 512]);
    final out = Float32List.fromList(o.values.first);
    return Isolate.run(() => job.finish(img, mask, out));
  }
}
