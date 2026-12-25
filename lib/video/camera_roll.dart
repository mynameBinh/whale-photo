import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'daily.dart';
import 'ffmpeg.dart';
import 'tone.dart';

/// Một video quay bằng camera của máy, còn nằm trong thư viện.
typedef RollClip = ({String id, DateTime at, double seconds});

/// Quyền xem thư viện. [some]: chỉ vài video người dùng tự chọn. [blocked]: chỉ còn mở được trong Cài đặt của máy.
enum RollAccess { unknown, all, some, none, blocked }

/// Kết quả lấy một video: tệp chép ra, để lần sau (chưa tải từ iCloud), hoặc không phải quay bằng camera.
typedef RollCopy = ({String? path, bool later});

/// Cửa sang thư viện của máy.
class CameraRoll {
  const CameraRoll();
  static const _ch = MethodChannel('whale/roll');

  bool get here => Platform.isIOS || Platform.isAndroid;

  Future<RollAccess> access({bool ask = false}) async => RollAccess.values.asNameMap()[await _ch.invokeMethod<String>('access', ask)] ?? RollAccess.none;

  /// Video có từ lúc [since], cũ trước mới sau.
  Future<List<RollClip>> since(DateTime since) async => [
        for (final m in await _ch.invokeListMethod<Map<Object?, Object?>>('list', since.millisecondsSinceEpoch) ?? const <Map<Object?, Object?>>[])
          (id: m['id']! as String, at: DateTime.fromMillisecondsSinceEpoch((m['at']! as num).toInt()), seconds: (m['seconds']! as num).toDouble()),
      ]..sort((a, b) => a.at.compareTo(b.at));

  Future<RollCopy> copy(String id) async {
    final m = await _ch.invokeMapMethod<String, Object?>('copy', id);
    return (path: m?['path'] as String?, later: m?['later'] == true);
  }

  /// Đổi clip HDR sang màu thường bằng bộ đổi màu của iPhone. Null khi máy không làm được; ném lỗi khi bị dừng giữa chừng.
  Future<String?> plain(String path) async => Platform.isIOS ? await _ch.invokeMethod<String>('plain', path) : null;

  /// Dừng lượt đổi màu đang chạy.
  Future<void> stop() async {
    if (Platform.isIOS) await _ch.invokeMethod<void>('stop');
  }

  Future<void> openSettings() => _ch.invokeMethod('settings');
}

/// Đưa video quay bằng camera của máy vào daily của đúng ngày quay, mỗi lần app được mở ra.
class RollSync extends ChangeNotifier {
  RollSync({this.roll = const CameraRoll(), DateTime Function()? clock}) : _now = clock ?? DateTime.now;
  static RollSync instance = RollSync();

  final CameraRoll roll;
  final DateTime Function() _now;

  static const _kOff = 'roll.off', _kAsked = 'roll.asked', _kUpTo = 'roll.upto', _kSeen = 'roll.seen', _kWrong = 'roll.wrong';

  /// Lâu không mở app thì lấy lại tối đa chừng này ngày.
  static const lookBack = 7;

  bool get here => roll.here;
  bool on = true;
  RollAccess access = RollAccess.unknown;

  /// Đã từng hỏi quyền: không tự hỏi lại.
  bool asked = false;

  /// Đang thêm video thứ [done] trong [total].
  int done = 0, total = 0;
  bool get busy => total > 0;

  /// Cần người dùng cho phép xem thư viện.
  bool get blocked => here && on && asked && access != RollAccess.all && access != RollAccess.unknown;

  Future<int>? _run;

  /// Video đang chép dở, null khi không chép gì.
  Future<void>? _step;
  bool _held = false, _again = false, _turning = false;

  Future<SharedPreferences> _load() async {
    final p = await SharedPreferences.getInstance();
    on = !(p.getBool(_kOff) ?? false);
    asked = p.getBool(_kAsked) ?? false;
    return p;
  }

  /// Lấy các video mới. Trả về số video vừa thêm. Gọi chồng nhau thì chỉ chạy một lượt, và chỉ nơi gọi đầu tiên nhận được con số.
  Future<int> run() {
    _held = false;
    if (_run case final r?) {
      _again = true;
      return r.then((_) => 0);
    }
    return _run = () async {
      var n = 0;
      try {
        do {
          _again = false;
          n += await _sync();
        } while (_again && !_held);
      } catch (e) {
        debugPrint('Chưa lấy được video trong thư viện: $e');
      } finally {
        _run = null;
        done = total = 0;
        notifyListeners();
      }
      return n;
    }();
  }

  /// Dừng sau video đang chép, để mở một dự án mà không bị ghi chồng lên nhau.
  Future<void> hold() async {
    _held = true;
    if (_step == null) return;
    // Đang đổi màu một video dài: dừng luôn, lần sau làm lại, không bắt người dùng chờ.
    if (_turning) await roll.stop().catchError((_) {});
    await _step;
  }

  /// Lần đầu vào Daily: hỏi quyền một lần. Trả về true nếu vừa hỏi.
  Future<bool> greet() async {
    if (!here) return false;
    await _load();
    if (!on || asked) return false;
    await allow();
    return true;
  }

  /// Hỏi quyền xem thư viện. [again]: người dùng bấm nút, nếu máy không cho hỏi nữa thì mở Cài đặt.
  Future<void> allow({bool again = false}) async {
    if (!here) return;
    final p = await _load();
    asked = true;
    await p.setBool(_kAsked, true);
    final was = access;
    access = await roll.access(ask: true);
    notifyListeners();
    if (again && (access == RollAccess.blocked || access == RollAccess.some && was == RollAccess.some)) await roll.openSettings();
  }

  Future<void> setOn(bool v) async {
    final p = await SharedPreferences.getInstance();
    on = v;
    await p.setBool(_kOff, !v);
    // Bật lại thì tính từ hôm nay, không kéo về những ngày đã tắt.
    if (!v) await p.remove(_kUpTo);
    notifyListeners();
    if (!v) return hold();
    if (access != RollAccess.all) await allow();
  }

  Future<int> _sync() async {
    if (!here) return 0;
    final p = await _load();
    if (!on) return 0;
    final was = access;
    access = await roll.access();
    if (access != was) notifyListeners();
    if (access != RollAccess.all && access != RollAccess.some) return 0;

    final now = _now(), today = DateTime(now.year, now.month, now.day);
    var from = today;
    if (p.getInt(_kUpTo) case final ms?) {
      final d = DateTime.fromMillisecondsSinceEpoch(ms), last = DateTime(d.year, d.month, d.day), most = DateTime(now.year, now.month, now.day - lookBack);
      from = last.isAfter(today) ? today : (last.isBefore(most) ? most : last);
    }
    // Mã các video đã xét, kèm lúc quay để bỏ dần mã cũ.
    final seen = {
      for (final s in p.getStringList(_kSeen) ?? const <String>[])
        if (int.tryParse(s.split('|').first) case final at? when at >= from.millisecondsSinceEpoch - 86400000) s.substring(s.indexOf('|') + 1): at,
    };
    final fresh = [for (final c in await roll.since(from)) if (!seen.containsKey(c.id) && c.seconds >= .5) c];
    var n = 0, left = false;
    for (final (i, c) in fresh.indexed) {
      if (_held) {
        left = true;
        break;
      }
      done = i + 1;
      total = fresh.length;
      notifyListeners();
      final gate = Completer<void>();
      _step = gate.future;
      try {
        switch (await _take(c)) {
          case null:
            left = true;
            continue;
          case true:
            n++;
          case false:
        }
        seen[c.id] = c.at.millisecondsSinceEpoch;
        // Ghi sau từng video: app bị tắt giữa chừng cũng không thêm trùng.
        await p.setStringList(_kSeen, [for (final e in seen.entries) '${e.value}|${e.key}']);
      } catch (e) {
        left = true;
        debugPrint('Chưa thêm được một video vào daily: $e');
      } finally {
        _step = null;
        gate.complete();
      }
    }
    // Còn video chưa lấy được thì lần sau vẫn tìm lại từ ngày này.
    if (!left) await p.setInt(_kUpTo, now.millisecondsSinceEpoch);
    if (left && !p.containsKey(_kUpTo)) await p.setInt(_kUpTo, from.millisecondsSinceEpoch);
    return n;
  }

  /// true: đã thêm. false: không cần thêm. null: để lần sau.
  Future<bool?> _take(RollClip c) async {
    if (await hasTake(c.at)) return false;
    final got = await roll.copy(c.id);
    if (got.later) return null;
    var path = got.path;
    if (path == null) return false;
    try {
      path = await _plain(path);
      if (_held) return null;
      final t = await saveTake(path, c.at, seconds: c.seconds, unlessOpen: true);
      t?.last?.dispose();
      return t == null ? null : true;
    } finally {
      for (final p in {got.path!, path!}) {
        final f = File(p);
        if (f.existsSync()) f.delete().ignore();
      }
    }
  }

  /// Clip HDR thì đổi sang màu thường một lần lúc nhập, sau này xem và xuất đều nhẹ máy.
  /// Không đổi được, hoặc máy đổi ra sai màu, thì giữ nguyên clip: app tự đổi màu lúc xem và lúc xuất.
  Future<String> _plain(String path) async {
    final was = await probeMedia(path);
    if (was?.hdr == null || _held) return path;
    // Máy này đã đổi sai màu hai lần liền: thôi, khỏi nóng máy vô ích.
    final p = await SharedPreferences.getInstance(), bad = p.getInt(_kWrong) ?? 0;
    if (bad >= 2) return path;
    _turning = true;
    try {
      final to = await roll.plain(path);
      if (to == null) return path;
      final now = await probeMedia(to);
      if (now != null && now.hasVideo && now.hdr == null && now.hasAudio == was!.hasAudio && (now.seconds - was.seconds).abs() < .3) {
        final same = await sameColours(path, to, was.seconds);
        await p.setInt(_kWrong, same ? 0 : bad + 1);
        if (same) return to;
      }
      File(to).delete().ignore();
      return path;
    } finally {
      _turning = false;
    }
  }
}
