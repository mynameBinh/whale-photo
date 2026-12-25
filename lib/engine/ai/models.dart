import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';

import '../pipeline.dart';
import 'inpaint.dart';
import 'select.dart';
import 'spatial.dart' show faceOval;
import 'attached.dart';
import 'face_mesh.dart';
import 'head.dart';
import 'matte.dart';
import 'raster.dart' show smoothstep;
import 'reshape.dart' show behindPeople;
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
      faces.addAll(await findFaces(img));
    } catch (e) {
      problem = _short(e);
    }
    // Tóc rủ, tay che và màu tóc: thiếu thì trang điểm vẫn chạy như thường.
    try {
      for (final f in faces) {
        final parts = await faceParts(img, f);
        f
          ..cover = parts.cover(f, img.width, img.height)
          ..edge = parts.edge(f, img)
          ..hair = parts.hair(img);
      }
    } catch (_) {}
    var bodies = <int, PoseInfo>{};
    try {
      bodies = await followBodies(img, const {}, faces.asMap(), maskSide: math.max(1, img.width ~/ 4), search: true, most: 5);
      // Người không thấy mặt: đánh số tiếp sau các khuôn mặt.
      var n = faces.length;
      bodies = {for (final e in bodies.entries) (e.key < 0 ? n++ : e.key): e.value};
    } catch (e) {
      problem ??= _short(e);
    }
    return Analysis(faces: faces, pose: everybody(bodies.values), bodies: bodies, problem: problem);
  }

  /// Các khuôn mặt trong ảnh. [quick]: chỉ quét cả khung và các ô vuông lớn (cho video, chạy nhiều lần).
  Future<List<FaceInfo>> findFaces(RgbaImage img, {bool quick = false}) async {
    final faces = <FaceInfo>[], big = math.min(img.width, img.height);
    final dets = <Detection>[];
    for (final (x, y, tw, th) in scanTiles(img.width, img.height)) {
      if (quick && math.min(tw, th) < big) continue;
      final m = Affine(1, 0, 0, 1, -x.toDouble(), -y.toDouble()).then(Affine.letterbox(tw, th, 128));
      final o = await _run('face_detector', {'input': (cropTensor(img, m, 128, signed: true), const [1, 128, 128, 3])});
      final back = m.inverse();
      dets.addAll(decodeSsd(o['regressors']!, o['classificators']!, _faceAnchors, 128, 6).map((d) => d.map(back)));
    }
    for (final d in mergeTiles(dets).take(6)) {
      final f = await _landmarks(img, d);
      if (f != null) faces.add(f);
    }
    return faces;
  }

  /// Tìm lại khuôn mặt [last] ở hình kế tiếp, không cần dò từ đầu. Null khi mặt đã rời khung hay bị che.
  Future<FaceInfo?> followFace(RgbaImage img, FaceInfo last, {double least = .5}) async {
    final w = img.width, h = img.height;
    var x0 = double.infinity, y0 = double.infinity, x1 = -double.infinity, y1 = -double.infinity;
    for (var i = 0; i < 468; i++) {
      x0 = math.min(x0, last.u(i) * w);
      x1 = math.max(x1, last.u(i) * w);
      y0 = math.min(y0, last.v(i) * h);
      y1 = math.max(y1, last.v(i) * h);
    }
    if (x1 < 0 || y1 < 0 || x0 > w || y0 > h) return null;
    final f = await _landmarksAt(img, Affine.roi((x0 + x1) / 2, (y0 + y1) / 2, math.max(x1 - x0, y1 - y0) * 1.5, math.atan2((last.v(263) - last.v(33)) * h, (last.u(263) - last.u(33)) * w), 256));
    return f.presence > least ? f : null;
  }

  /// Tóc, da, quần áo quanh khuôn mặt [f]: để son phấn không lem lên tóc rủ hay bàn tay đang che mặt.
  Future<FaceParts> faceParts(RgbaImage img, FaceInfo f) async {
    // Khung cắt đặt theo cả khối đầu, để quay ngang vẫn thấy gáy và tóc phía sau.
    final head = HeadFrame(f, img.width.toDouble(), img.height.toDouble());
    // Chừa rộng phía trên cho tóc cao, búi tóc, mũ: sát mép khung cắt thì không biết đâu là nền.
    final m = Affine.roi(head.cx, head.cy, math.max(head.half * 3.1, head.fs * 3.1), math.atan2(head.uy, head.ux), 256);
    final o = await _run('face_parts', {'input': (evenLight(cropTensor(img, m, 256)), const [1, 256, 256, 3])});
    return FaceParts(o['parts']!, m);
  }

  /// Cộng balo, túi, mũ, giáp vai... vào vùng của từng người trong [people]. Không chạy được thì giữ nguyên như bộ dò dáng thấy.
  /// [on]: cùng cảnh với lần gọi ngay trước, là khung liền sau nó.
  Future<void> addAttached(RgbaImage img, Iterable<PoseInfo> people, {bool on = false}) async {
    final before = on ? _matted : null;
    _matted = null;
    if (people.isEmpty) return;
    try {
      final (w, h) = Attached.sizeFor(img.width, img.height);
      final im = Attached.input(img, w, h), o = await _run('person_matte', {'input': (im, [1, 3, h, w])});
      final now = _matted = Attached(o.values.first, w, h, im);
      now.giveTo(people, before);
    } catch (_) {}
  }

  Attached? _matted;

  /// Trả lại bộ nhớ sau khi dò xong clip.
  Future<void> releaseVideo() async {
    _matted = null;
    await _unload('face_parts');
    await _unload('migan_512');
    await _unload('person_matte');
  }

  /// Dáng của từng người trong khung. [last]: dáng ở hình trước, [faces]: mặt đang thấy, cùng số thứ tự.
  /// [search]: dò thêm người quay lưng, không thấy mặt; người mới tìm ra mang số âm.
  Future<Map<int, PoseInfo>> followBodies(RgbaImage img, Map<int, PoseInfo> last, Map<int, FaceInfo> faces, {required int maskSide, bool search = false, int most = 3}) async {
    final w = img.width, h = img.height, out = <int, PoseInfo>{};
    double gap(double ax, double ay, double bx, double by) => math.sqrt(math.pow((ax - bx) * w, 2) + math.pow((ay - by) * h, 2));
    double wide(FaceInfo f) => math.max(4, gap(f.u(454), f.v(454), f.u(234), f.v(234)));
    double span(PoseInfo p) => math.max(4, gap((p.u(11) + p.u(12)) / 2, (p.v(11) + p.v(12)) / 2, (p.u(23) + p.u(24)) / 2, (p.v(23) + p.v(24)) / 2));
    bool taken(PoseInfo p) => out.values.any((o) => gap(o.u(0), o.v(0), p.u(0), p.v(0)) < span(o) * .3);
    // Mặt của ai thì dáng của người đó: mũi ở hai bộ dò phải trùng chỗ.
    bool fits(PoseInfo p, FaceInfo f) => gap(p.u(0), p.v(0), f.u(1), f.v(1)) < wide(f) * .7;

    for (final e in last.entries) {
      final roi = e.value.roi, f = faces[e.key];
      if (roi == null || out.length >= most) continue;
      final p = await _poseAt(img, roi, maskSide: maskSide);
      if (p != null && !taken(p) && (f == null || fits(p, f))) out[e.key] = p;
    }
    var n = -1;
    if (search && out.length < most) {
      for (final roi in await _findBodies(img)) {
        if (out.length >= most) break;
        if (out.values.any((o) => gap((o.u(23) + o.u(24)) / 2, (o.v(23) + o.v(24)) / 2, roi.$1 / w, roi.$2 / h) < span(o) * .5)) continue;
        final p = await _poseAt(img, roi, maskSide: maskSide);
        if (p == null || taken(p)) continue;
        final own = faces.keys.where((k) => !out.containsKey(k) && fits(p, faces[k]!)).firstOrNull;
        out[own ?? n--] = p;
      }
    }
    // Vừa lạc sang người bên cạnh thì dò lại ngay từ khuôn mặt của họ, khỏi chờ lượt tìm sau.
    final rest = [for (final k in faces.keys) if (!out.containsKey(k) && (search || last.containsKey(k))) k]..sort((a, b) => wide(faces[b]!).compareTo(wide(faces[a]!)));
    for (final k in rest) {
      if (out.length >= most) break;
      final f = faces[k]!, cx = (f.u(10) + f.u(152)) / 2 * w, cy = (f.v(10) + f.v(152)) / 2 * h;
      final dx = (f.u(152) - f.u(10)) * w, dy = (f.v(152) - f.v(10)) * h;
      // Hông nằm dưới giữa mặt chừng bốn lần chiều cao mặt.
      final hx = cx + dx * .8, hy = cy + dy.abs() * 4;
      var p = await _poseAt(img, (hx, hy, hx, hy - math.sqrt(dx * dx + dy * dy) * 4.8), maskSide: maskSide);
      // Khung đoán từ mặt còn thô: nhìn lại một lần nữa bằng khung vừa tìm được.
      if (p?.roi case final r?) p = await _poseAt(img, r, maskSide: maskSide) ?? p;
      if (p != null && !taken(p) && fits(p, f)) out[k] = p;
    }
    return out;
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
      final f = await _landmarksAt(img, Affine.roi(d.cx, d.cy, math.max(d.w, d.h) * 1.5, angle, 256));
      if (best == null || f.presence > best.presence) best = f;
      if (f.presence > .5) break;
    }
    return best != null && best.presence > .5 ? best : null;
  }

  Future<FaceInfo> _landmarksAt(RgbaImage img, Affine m) async {
    final o = await _run('face_landmarks', {'input_12': (cropTensor(img, m, 256), const [1, 256, 256, 3])});
    final lm = o['Identity']!, inv = m.inverse();
    final pts = Float32List(478 * 2);
    for (var i = 0; i < 478; i++) {
      final (x, y) = inv.apply(lm[i * 3], lm[i * 3 + 1]);
      pts[i * 2] = x / img.width;
      pts[i * 2 + 1] = y / img.height;
    }
    return FaceInfo(pts, 1 / (1 + math.exp(-o['Identity_1']![0])));
  }

  /// Khung quanh từng người: giữa hông và một điểm trên vòng tròn bao người.
  Future<List<(double, double, double, double)>> _findBodies(RgbaImage img) async {
    final lb = Affine.letterbox(img.width, img.height, 224);
    final o = await _run('pose_detector', {'input_1': (cropTensor(img, lb, 224, signed: true), const [1, 224, 224, 3])});
    final keys = o.keys.toList();
    final reg = o[keys.firstWhere((k) => o[k]!.length == 2254 * 12)]!, cls = o[keys.firstWhere((k) => o[k]!.length == 2254)]!;
    final dets = decodeSsd(reg, cls, _poseAnchors, 224, 4, threshold: .5);
    final back = lb.inverse();
    return [
      for (final d in dets.map((d) => d.map(back))) (d.kps[0].$1, d.kps[0].$2, d.kps[1].$1, d.kps[1].$2),
    ];
  }

  Future<PoseInfo?> _poseAt(RgbaImage img, (double, double, double, double) roi, {required int maskSide}) async {
    final (x0, y0, x1, y1) = roi;
    final rad = math.sqrt((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0));
    final rot = math.pi / 2 - math.atan2(-(y1 - y0), x1 - x0);
    final m = Affine.roi(x0, y0, rad * 2.5, rot, 256);
    final p = await _run('pose_landmarks', {'input_1': (evenLight(cropTensor(img, m, 256)), const [1, 256, 256, 3])});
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
    final mw = maskSide, mh = math.max(1, (maskSide * ih / iw).round());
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
    // Hai điểm phụ cuối cùng của mô hình: khung tìm cho hình kế tiếp.
    final (ax, ay) = inv.apply(lm[33 * 5], lm[33 * 5 + 1]);
    final (bx, by) = inv.apply(lm[34 * 5], lm[34 * 5 + 1]);
    return PoseInfo(pts, mask, mw, mh, roi: (ax, ay, bx, by));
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

  /// Vẽ nền phía sau người trong ảnh [im], để nắn đầu, nắn dáng mà nền đứng yên. Null khi không có ai.
  Future<(List<ErasePatch>, Matte?)?> behind(Analysis ai, RgbaImage im) async {
    final found = await Isolate.run(() => behindPeople(ai, im));
    if (found == null) return null;
    final (hole, matte) = found;
    final drawn = await inpaint(im, hole, other: 1);
    return (await Isolate.run(() => calmFill(im, hole, drawn)), matte);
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

/// Cảnh tối, ngả màu thì mô hình lẫn tóc, áo với nền: kéo về độ sáng và màu bình thường trước khi cho xem. Cảnh vốn đẹp thì gần như giữ nguyên.
Float32List evenLight(Float32List rgb) {
  final tone = [
    for (var c = 0; c < 3; c++)
      () {
        final n = Int32List(256);
        for (var i = c; i < rgb.length; i += 3 * 5) {
          n[(rgb[i] * 255).round().clamp(0, 255)]++;
        }
        final all = n.reduce((a, b) => a + b);
        double at(double q) {
          var s = 0;
          for (var v = 0; v < 256; v++) {
            if ((s += n[v]) >= all * q) return v / 255;
          }
          return 1;
        }

        return (at(.01), at(.5), at(.985));
      }(),
  ];
  // Màu chỉ kéo về một nửa: áo đỏ, tường xanh vẫn còn là đỏ là xanh.
  double mix(double Function((double, double, double)) f, int c) => (f(tone[c]) + tone.map(f).reduce((a, b) => a + b) / 3) / 2;
  final out = Float32List(rgb.length);
  for (var c = 0; c < 3; c++) {
    final low = mix((t) => t.$1, c) * .8, high = math.max(low + .15, mix((t) => t.$3, c)), mid = ((mix((t) => t.$2, c) - low) / (high - low)).clamp(.02, .98);
    final g = (math.log(.42) / math.log(mid)).clamp(.45, 1.0);
    for (var i = c; i < rgb.length; i += 3) {
      out[i] = math.pow(((rgb[i] - low) / (high - low)).clamp(0.0, 1.0), g).toDouble();
    }
  }
  return out;
}

/// Từng điểm quanh khuôn mặt là gì: nền, tóc, da người (tay, cổ), da mặt, quần áo, đồ vật.
class FaceParts {
  FaceParts(this._raw, this._m);
  final Float32List _raw; // 256×256×6, chưa chuẩn hóa
  final Affine _m;
  static const _n = 256;

  List<double> _at(int x, int y) {
    final o = (y.clamp(0, _n - 1) * _n + x.clamp(0, _n - 1)) * 6, v = [for (var k = 0; k < 6; k++) math.exp(_raw[o + k])];
    final sum = v.reduce((a, b) => a + b);
    return [for (final a in v) a / sum];
  }

  /// Phần còn nhìn thấy (0..255) ở từng đỉnh của lưới mặt [mesh]. Null = không bị gì che.
  Uint8List? seen(Float32List mesh) {
    final v = Float32List(meshPoints);
    var hidden = 0.0, lost = 0.0, face = 0.0, low = 1.0;
    for (var i = 0; i < 468; i++) {
      final (x, y) = _m.apply(mesh[i * 2], mesh[i * 2 + 1]);
      final xi = x.round(), yi = y.round();
      var p = 0.0;
      for (final (dx, dy) in const [(0, 0), (-2, 0), (2, 0), (0, -2), (0, 2)]) {
        final a = _at(xi + dx, yi + dy);
        p += a[3] / 5;
        hidden += a[1] + a[2] + a[5];
        lost += a[0] + a[4];
      }
      face += p;
      v[i] = smoothstep(.25, .6, p);
      low = math.min(low, v[i]);
    }
    // Không nhận ra khuôn mặt (ngược sáng, tranh vẽ…): đừng dựa vào.
    if (low > .9 || face / 468 < .4 && hidden < lost) return null;
    for (final (k, i) in faceOval.indexed) {
      v[468 + k] = v[i];
    }
    return Uint8List.fromList([for (final a in v) (a * 255).round()]);
  }

  /// Như [seen] nhưng cho ảnh tĩnh: cả một lưới mịn quanh mặt.
  FaceCover? cover(FaceInfo f, int w, int h) {
    if (seen(meshOf(f, w.toDouble(), h.toDouble())) == null) return null;
    const side = _n ~/ 2;
    final out = Uint8List(side * side);
    for (var y = 0; y < side; y++) {
      for (var x = 0; x < side; x++) {
        final p = (_at(x * 2, y * 2)[3] + _at(x * 2 + 1, y * 2 + 1)[3]) / 2;
        out[y * side + x] = (smoothstep(.25, .6, p) * 255).round();
      }
    }
    return FaceCover(side, out, Affine(_m.a * w / 2, _m.b * h / 2, _m.c * w / 2, _m.d * h / 2, _m.tx / 2, _m.ty / 2));
  }

  /// Viền đầu: từ tâm đầu ra tới chỗ hết người. Null khi không nhận ra nổi khuôn mặt.
  HeadEdge? edge(FaceInfo f, RgbaImage im) {
    if (_lost(f, im.width, im.height)) return null;
    _fit(im);
    return HeadEdge.find(f, im.width, im.height, look, im.pixels);
  }

  /// Phần là người sau khi dời mép về đúng chỗ màu đổi. Mô hình hay lưỡng lự ở tóc sẫm trên nền tối nên mép thô rộng hơn tóc thật.
  Float32List? _own;
  void _fit(RgbaImage im) {
    final inv = _m.inverse(), px = Uint8List(_n * _n * 4), who = Float32List(_n * _n);
    for (var y = 0, i = 0; y < _n; y++) {
      for (var x = 0; x < _n; x++, i++) {
        final (u, v) = inv.apply(x + .5, y + .5);
        final o = (v.floor().clamp(0, im.height - 1) * im.width + u.floor().clamp(0, im.width - 1)) * 4;
        px.setRange(i * 4, i * 4 + 4, im.pixels, o);
        who[i] = 1 - _at(x, y)[0];
      }
    }
    _own = Matte.fit(RgbaImage(_n, _n, px), who, _n, _n, side: _n, reach: 6).a;
  }

  /// Độ chắc của nền và của quần áo (0..1) ở một điểm ảnh. Null = ngoài khung cắt.
  (double, double)? look(double px, double py) {
    final (a, b) = _m.apply(px, py);
    final x = a - .5, y = b - .5, x0 = x.floor(), y0 = y.floor(), fx = x - x0, fy = y - y0;
    if (x0 < 0 || y0 < 0 || x0 >= _n - 1 || y0 >= _n - 1) return null;
    (double, double) at(int x, int y) {
      final o = (y * _n + x) * 6;
      var s = 0.0;
      for (var k = 0; k < 6; k++) {
        s += math.exp(math.min(60.0, _raw[o + k] - _raw[o]));
      }
      final back = 1 / s, cloth = math.exp(math.min(60.0, _raw[o + 4] - _raw[o])) / s, own = _own?[y * _n + x];
      // Chỗ mô hình đã chắc thì giữ, chỗ lưỡng lự thì nghe theo màu.
      if (own == null || back < .02 || back > .98) return (back, cloth);
      return (1 - own, cloth * own / math.max(1e-3, 1 - back));
    }

    final (p, q, u, v) = (at(x0, y0), at(x0 + 1, y0), at(x0, y0 + 1), at(x0 + 1, y0 + 1));
    return ((p.$1 * (1 - fx) + q.$1 * fx) * (1 - fy) + (u.$1 * (1 - fx) + v.$1 * fx) * fy, (p.$2 * (1 - fx) + q.$2 * fx) * (1 - fy) + (u.$2 * (1 - fx) + v.$2 * fx) * fy);
  }

  /// Giữa khuôn mặt mà lại bảo là nền thì kết quả không tin được.
  bool _lost(FaceInfo f, int w, int h) {
    var s = 0.0;
    const spots = [1, 9, 50, 280, 152, 10, 205, 425];
    for (final i in spots) {
      final (x, y) = _m.apply(f.u(i) * w, f.v(i) * h);
      s += _at(x.round(), y.round())[0] / spots.length;
    }
    return s > .35;
  }

  /// Màu tóc trung bình, null khi không thấy tóc.
  int? hair(RgbaImage im) {
    final inv = _m.inverse();
    var r = 0.0, g = 0.0, b = 0.0, n = 0;
    for (var y = 2; y < _n; y += 4) {
      for (var x = 2; x < _n; x += 4) {
        if (_at(x, y)[1] < .8) continue;
        final (u, v) = inv.apply(x + .5, y + .5);
        final px = u.floor(), py = v.floor();
        if (px < 0 || py < 0 || px >= im.width || py >= im.height) continue;
        final o = (py * im.width + px) * 4;
        r += im.pixels[o];
        g += im.pixels[o + 1];
        b += im.pixels[o + 2];
        n++;
      }
    }
    return n < 40 ? null : (r / n).round() << 16 | (g / n).round() << 8 | (b / n).round();
  }
}
