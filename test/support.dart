import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:google_fonts/src/google_fonts_base.dart' as gf;
import 'package:image/image.dart' as img;
import 'package:serene/state/editor_state.dart';
import 'package:serene/video/camera_roll.dart';
import 'package:serene/video/ffmpeg.dart';
import 'package:serene/video/project_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Giả lập máy: thư mục app nằm trong [dir], phông chữ lấy từ bản kèm app (không ra mạng).
Future<void> fakeDevice(Directory dir) async {
  SharedPreferences.setMockInitialValues({});
  VideoProjects.reset();
  final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  m.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (_) async => dir.path);
  // Máy thử không có bộ chạy mô hình: báo lỗi sau một lúc, như khi nạp thật bị hỏng.
  m.setMockMethodCallHandler(const MethodChannel('flutter_onnxruntime'), (_) async {
    await Future<void>.delayed(const Duration(milliseconds: 150));
    throw MissingPluginException();
  });
  m.setMockMessageHandler('flutter/assets', (msg) async {
    final key = Uri.decodeFull(utf8.decode(msg!.buffer.asUint8List(msg.offsetInBytes, msg.lengthInBytes)));
    final own = File('build/unit_test_assets/$key');
    final f = own.existsSync() ? own : (key.endsWith('.ttf') ? File('assets/fonts/BeVietnamPro-SemiBold.ttf') : null);
    return f == null ? null : ByteData.sublistView(f.readAsBytesSync());
  });
  gf.assetManifest = _Fonts();
  Future<void> font(String family, List<String> files) async {
    final l = FontLoader(family);
    for (final f in files) {
      l.addFont(Future.value(ByteData.sublistView(File(f).readAsBytesSync())));
    }
    await l.load();
  }

  final root = Platform.environment['FLUTTER_ROOT'] ?? 'D:/dev/flutter';
  // Tên tệp viết hoa khác nhau giữa các hệ điều hành.
  final icons = Directory('$root/bin/cache/artifacts/material_fonts').listSync().map((f) => f.path).where((f) => f.toLowerCase().endsWith('materialicons-regular.otf'));
  await font('MaterialIcons', [icons.first]);
  await font('WhaleIcons', ['assets/fonts/WhaleIcons.ttf']);
  await font('WhaleSerif', ['assets/fonts/Lora.ttf']);
  await font('WhaleHand', ['assets/fonts/DancingScript.ttf']);
  await font('WhaleCond', ['assets/fonts/Oswald.ttf']);
  await font('WhaleMono', ['assets/fonts/RobotoMono.ttf']);
  await font('WhaleSans', ['assets/fonts/BeVietnamPro-SemiBold.ttf', 'assets/fonts/BeVietnamPro-ExtraBold.ttf']);
}

class _Fonts implements AssetManifest {
  @override
  List<String> listAssets() => [for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) 'fake/BeVietnamPro-$w.ttf', 'fake/Pacifico-Regular.ttf'];
  @override
  List<AssetMetadata>? getAssetVariants(String key) => null;
}

/// Ảnh thử: trời xanh, đất nâu, mặt trời lệch phải trên.
String samplePhoto(Directory dir, String name, {int w = 900, int h = 1200, int tone = 0}) {
  final im = img.Image(width: w, height: h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final v = y / h;
      v < .6 ? im.setPixelRgb(x, y, 90 + tone + (v * 160).round(), 140 + (v * 100).round(), 210 - tone) : im.setPixelRgb(x, y, 130 + tone, 100, 70 + (x * 60 ~/ w));
    }
  }
  img.fillCircle(im, x: w * 3 ~/ 4, y: h ~/ 5, radius: w ~/ 10, color: img.ColorRgb8(255, 240, 190));
  final f = File('${dir.path}/$name')..writeAsBytesSync(img.encodeJpg(im, quality: 92));
  return f.path;
}

/// Đợi tới khi [ok] đúng (gọi trong runAsync).
Future<void> until(bool Function() ok, {String what = '', int seconds = 25}) async {
  final sw = Stopwatch()..start();
  while (!ok()) {
    if (sw.elapsed.inSeconds > seconds) fail('Đợi quá lâu: $what');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

/// Đóng sau khi việc tìm mặt chạy nền đã xong, để lỗi của nó không rơi sang bài thử sau.
Future<void> closeState(EditorState s) async {
  await until(() => !s.photos.any((ph) => ph.analyzing), what: 'tìm mặt');
  s.dispose();
}

Future<void> settled(EditorState s) => until(() => s.photo?.rendered != null && (!s.photo!.stale || (s.cropping && s.photo!.wholeFrame)), what: 'vẽ ảnh');

bool _has(String exe) {
  try {
    return Process.runSync(exe, ['-version']).exitCode == 0;
  } catch (_) {
    return false;
  }
}

final hasFFmpeg = _has('ffmpeg') && _has('ffprobe');

/// Dùng FFmpeg của máy thay cho bản nằm trong app.
void useLocalFFmpeg(Directory dir) {
  videoTempDir = () async => dir;
  runFFmpeg = (a) async {
    final r = await Process.run('ffmpeg', ['-hide_banner', '-loglevel', 'error', ...a]);
    return (r.exitCode == 0, '${r.stderr}');
  };
  probeMedia = (p) async {
    final r = await Process.run('ffprobe', ['-v', 'error', '-show_entries', 'format=duration:stream=codec_type,codec_name,width,height,pix_fmt,color_transfer,color_space', '-of', 'default=nw=1', p]);
    final s = '${r.stdout}';
    if (r.exitCode != 0) return null;
    String at(String k) => colour(RegExp('$k=(\\S+)').firstMatch(s)?.group(1));
    return MediaInfo(double.tryParse(RegExp(r'duration=([\d.]+)').firstMatch(s)?.group(1) ?? '') ?? 0, hasVideo: s.contains('codec_type=video'), hasAudio: s.contains('codec_type=audio'),
        width: int.tryParse(at('width')) ?? 0, height: int.tryParse(at('height')) ?? 0, codec: at('codec_name'), deep: at('pix_fmt').contains('10'), transfer: at('color_transfer'), space: at('color_space'));
  };
}

/// Clip 6 giây: 3 giây đầu đỏ, 3 giây sau xanh; tiếng gõ 120 lần mỗi phút nếu [sound].
Future<String> sampleClip(Directory dir, String name, {bool sound = true}) async {
  final p = '${dir.path}/$name';
  final (ok, log) = await runFFmpeg([
    '-y', '-f', 'lavfi', '-i', 'color=c=red:s=320x568:r=30:d=3', '-f', 'lavfi', '-i', 'color=c=blue:s=320x568:r=30:d=3', //
    if (sound) ...['-f', 'lavfi', '-i', r"aevalsrc='0.8*sin(2*PI*90*t)*exp(-30*mod(t\,0.5))':d=6:s=44100"],
    '-filter_complex', '[0:v][1:v]concat=n=2:v=1[v]', '-map', '[v]', if (sound) ...['-map', '2:a'], '-pix_fmt', 'yuv420p', p,
  ]);
  expect(ok, isTrue, reason: log);
  return p;
}

/// Thư viện giả của máy: mỗi video là một bản chép của [clip].
class FakeRoll extends CameraRoll {
  FakeRoll(this.dir, this.clip);
  final Directory dir;
  final String clip;
  final clips = <RollClip>[];

  /// '': quay bằng camera. 'app': tải về. 'icloud': chưa có trong máy.
  final kinds = <String, String>{};
  final copies = <String>[];
  RollAccess now = RollAccess.all, answer = RollAccess.all;
  int asks = 0, opened = 0;

  void add(String id, DateTime at, {String kind = ''}) {
    clips.add((id: id, at: at, seconds: 6));
    kinds[id] = kind;
  }

  List<String> get left => [for (final f in dir.listSync()) if (f.path.contains('roll_')) f.path];

  @override
  bool get here => true;
  @override
  Future<RollAccess> access({bool ask = false}) async {
    if (!ask) return now;
    asks++;
    return now = answer;
  }

  @override
  Future<List<RollClip>> since(DateTime since) async => [for (final c in clips) if (!c.at.isBefore(since)) c]..sort((a, b) => a.at.compareTo(b.at));
  @override
  Future<RollCopy> copy(String id) async {
    copies.add(id);
    if (kinds[id] == 'app') return (path: null, later: false);
    if (kinds[id] == 'icloud') return (path: null, later: true);
    return (path: File(clip).copySync('${dir.path}/roll_${copies.length}.mp4').path, later: false);
  }

  /// Bộ đổi màu giả của máy.
  Future<String?> Function(String path)? turn;
  int stops = 0;

  @override
  Future<String?> plain(String path) async => turn?.call(path);
  @override
  Future<void> stop() async => stops++;
  @override
  Future<void> openSettings() async => opened++;
}
