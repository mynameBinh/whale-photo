import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';

import '../pipeline.dart';
import 'inpaint.dart';
import 'select.dart';
import 'vision.dart';

/// Đầu vào của mô hình: tên → (dữ liệu, kích thước).
typedef ModelInputs = Map<String, (Float32List, List<int>)>;

/// Chạy một mô hình, trả về các đầu ra dạng phẳng. Bài thử có thể thay bằng bộ chạy khác.
typedef ModelRunner = Future<Map<String, Float32List>> Function(String model, ModelInputs inputs, Set<String>? want);
ModelRunner? modelRunner;

/// Chạy các mô hình nhận diện (ONNX) trên ảnh xem trước. Mô hình nạp một lần, lúc cần.
class AiModels {
  AiModels._();
  static final AiModels instance = AiModels._();

  final _ort = OnnxRuntime();
  final Map<String, Future<OrtSession>> _sessions = {};
  final _faceAnchors = ssdAnchors(128, [8, 16, 16, 16]);
  final _poseAnchors = ssdAnchors(224, [8, 16, 32, 32, 32]);

  /// Đổi số này mỗi khi thay tệp mô hình, để máy Android bỏ bản đã chép ra từ lần trước.
  static const edition = 1;

  /// Tệp mô hình nằm sẵn trong gói cài trên iPhone và Windows: đọc thẳng, khỏi chép thêm gần 100 MB ra ngoài.
  /// Null trên Android (gói cài là tệp nén).
  static String? packed(String name) {
    if (!Platform.isIOS && !Platform.isWindows) return null;
    final home = File(Platform.resolvedExecutable).parent.path;
    final p = Platform.isIOS ? '$home/Frameworks/App.framework/flutter_assets/assets/models/$name.onnx' : '$home/data/flutter_assets/assets/models/$name.onnx';
    return File(p).existsSync() ? p : null;
  }

  Future<OrtSession> _open(String name) async {
    // Hai luồng: nhiều luồng hơn không nhanh hơn bao nhiêu mà lúc chờ vẫn quay vòng tốn pin.
    final how = OrtSessionOptions(intraOpNumThreads: Platform.isWindows ? null : 2);
    if (packed(name) case final p?) {
      try {
        return await _ort.createSession(p, options: how);
      } catch (_) {}
    }
    return _ort.createSessionFromAsset('assets/models/$name.onnx', options: how);
  }

  Future<OrtSession> _session(String name) async {
    try {
      return await _sessions.putIfAbsent(name, () => _open(name));
    } catch (_) {
      _sessions.remove(name); // nạp hỏng (vd. thiếu bộ nhớ) thì lần sau thử lại
      rethrow;
    }
  }

  /// Trả lại bộ nhớ của mô hình lớn khi không còn cần.
  Future<void> _unload(String name) async {
    final s = _sessions.remove(name);
    if (s == null) return;
    try {
      await (await s).close();
    } catch (_) {}
  }

  Future<Map<String, Float32List>> _run(String model, ModelInputs inputs, {Set<String>? want}) async {
    if (modelRunner case final run?) return run(model, inputs, want);
    final s = await _session(model);
    final feed = <String, OrtValue>{};
    Map<String, OrtValue> out = const {};
    try {
      for (final e in inputs.entries) {
        feed[e.key] = await OrtValue.fromList(e.value.$1, e.value.$2);
      }
      out = await s.run(feed);
      final res = <String, Float32List>{};
      for (final e in out.entries) {
        if (want != null && !want.contains(e.key)) continue;
        final v = await e.value.asFlattenedList();
        res[e.key] = v is Float32List ? v : Float32List.fromList([for (final x in v) (x as num).toDouble()]);
      }
      return res;
    } finally {
      for (final t in [...feed.values, ...out.values]) {
        await t.dispose();
      }
    }
  }

  /// Tìm mặt (kể cả mặt nhỏ ở xa), lấy 478 điểm mỗi mặt, và khung người.
  Future<Analysis> analyze(RgbaImage img) async {
    final faces = <FaceInfo>[];
    String? problem;
    try {
      final dets = <Detection>[];
      for (final (x, y, tw, th) in scanTiles(img.width, img.height)) {
        final m = Affine(1, 0, 0, 1, -x.toDouble(), -y.toDouble()).then(Affine.letterbox(tw, th, 128));
        final o = await _run('face_detector', {'input': (cropTensor(img, m, 128, signed: true), const [1, 128, 128, 3])});
        final back = m.inverse();
        dets.addAll(decodeSsd(o['regressors']!, o['classificators']!, _faceAnchors, 128, 6).map((d) => d.map(back)));
      }
      for (final d in mergeTiles(dets).take(6)) {
        final f = await _landmarks(img, d);
        if (f != null) faces.add(f);
      }
    } catch (e) {
      problem = _short(e);
    }
    PoseInfo? pose;
    try {
      pose = await _pose(img);
    } catch (e) {
      problem ??= _short(e);
    }
    return Analysis(faces: faces, pose: pose, problem: problem);
  }

  static String _short(Object e) {
    final t = '$e'.replaceAll('\n', ' ');
    return t.length > 140 ? '${t.substring(0, 140)}…' : t;
  }

  Future<FaceInfo?> _landmarks(RgbaImage img, Detection d) async {
    final (rx, ry) = d.kps[0];
    final (lx, ly) = d.kps[1];
    FaceInfo? best;
    for (final angle in [math.atan2(ly - ry, lx - rx), 0.0]) {
      final m = Affine.roi(d.cx, d.cy, math.max(d.w, d.h) * 1.5, angle, 256);
      final o = await _run('face_landmarks', {'input_12': (cropTensor(img, m, 256), const [1, 256, 256, 3])});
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
    final o = await _run('pose_detector', {'input_1': (cropTensor(img, lb, 224, signed: true), const [1, 224, 224, 3])});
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
    final p = await _run('pose_landmarks', {'input_1': (cropTensor(img, m, 256), const [1, 256, 256, 3])});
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
    final segList = seg;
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

  // ── Chọn vật ──
  Object? _seenKey;
  SeenImage? _seen;
  Future<SeenImage>? _seeing;

  /// Đọc ảnh một lần cho việc chọn vật (khoảng một giây); các lần chạm sau chỉ mất một thoáng.
  Future<SeenImage> look(RgbaImage img) async {
    if (identical(_seenKey, img)) return _seen ?? await _seeing!;
    _seenKey = img;
    _seen = null;
    final f = _seeing = _look(img);
    try {
      final r = await f;
      if (identical(_seenKey, img)) _seen = r;
      return r;
    } catch (_) {
      if (identical(_seenKey, img)) _seenKey = null;
      rethrow;
    }
  }

  Future<SeenImage> _look(RgbaImage img) async {
    final (data, w, h) = await Isolate.run(() => samInput(img));
    final o = await _run('sam_encoder', {'input_image': (data, [h, w, 3])});
    // Bộ đọc ảnh tốn nhiều bộ nhớ, chỉ cần một lần cho mỗi ảnh.
    await _unload('sam_encoder');
    return SeenImage(o.values.first, w, h);
  }

  /// Các vùng có thể là vật mà người dùng chỉ vào, từ hẹp đến rộng.
  Future<List<ObjectMask>> objectsAt(RgbaImage img, List<Hint> hints) async {
    final seen = await look(img);
    final n = hints.length + 1;
    final pts = Float32List(n * 2), lab = Float32List(n)..[n - 1] = -1;
    for (var i = 0; i < hints.length; i++) {
      pts[i * 2] = hints[i].u * seen.w;
      pts[i * 2 + 1] = hints[i].v * seen.h;
      lab[i] = hints[i].kind.toDouble();
    }
    final o = await _run('sam_decoder', {
      'image_embeddings': (seen.embedding, const [1, 256, 64, 64]),
      'point_coords': (pts, [1, n, 2]),
      'point_labels': (lab, [1, n]),
      'mask_input': (Float32List(256 * 256), const [1, 1, 256, 256]),
      'has_mask_input': (Float32List(1), const [1]),
      // Chỉ dùng mặt nạ cỡ nhỏ; để cỡ ra thật bé cho đỡ tốn bộ nhớ.
      'orig_im_size': (Float32List.fromList([16, 16]), const [2]),
    }, want: {'low_res_masks', 'iou_predictions'});
    final low = o['low_res_masks']!, iou = o['iou_predictions']!;
    return Isolate.run(() => decodeObjects(low, iou, seen.w, seen.h, hints));
  }

  /// Xóa vùng [mask] (0..1, cùng cỡ ảnh). Mỗi vật rời nhau được xử lý riêng ở độ nét cao nhất có thể.
  /// [other] > 0: vẽ lại theo cách khác (đổi giữa mô hình và chất liệu quanh đó, hoặc đổi chỗ lấy mẫu).
  Future<List<ErasePatch>> inpaint(RgbaImage img, Float32List mask, {int other = 0, void Function(double)? onProgress}) async {
    var work = await Isolate.run(() => InpaintWork.plan(img, mask));
    final total = work.pending.length;
    final out = <ErasePatch>[];
    while (work.pending.isNotEmpty) {
      final w = work;
      if (w.nextIsLarge == other.isEven) {
        final done = await Isolate.run(() => w.copyNext(seed: 1 + other));
        if (done != null) {
          out.add(done.$1);
          work = done.$2;
          onProgress?.call(1 - work.pending.length / total);
          continue;
        }
      }
      final job = await Isolate.run(() => w.next());
      final o = await _run('migan_512', {'gen_input': (job.input, const [1, 4, 512, 512])});
      final fill = o.values.first;
      final (patch, rest) = await Isolate.run(() => w.finish(job, fill));
      out.add(patch);
      work = rest;
      onProgress?.call(1 - work.pending.length / total);
    }
    return out;
  }
}
