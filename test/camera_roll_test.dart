import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:serene/video/camera_roll.dart';
import 'package:serene/video/project_store.dart';
import 'package:serene/video/video_state.dart';

import 'support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  final today = DateTime(2026, 12, 25, 21);
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('whale_roll');
    await fakeDevice(dir);
    useLocalFFmpeg(dir);
  });
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<FakeRoll> library() async => FakeRoll(dir, await sampleClip(dir, 'goc.mp4'));
  Future<Map<String, List<int>>> days() async => {
        for (final p in await VideoProjects.list())
          dayKey(p.daily!): [for (final x in (await VideoProjects.read(p.id))['items'] as List) DateTime.fromMillisecondsSinceEpoch((x as Map)['shotAt'] as int).hour],
      };

  test('lần đầu chỉ lấy video hôm nay, đúng thứ tự giờ; lần sau chỉ lấy cái mới', skip: !hasFFmpeg, () async {
    final lib = await library()
      ..add('sang', DateTime(2026, 12, 25, 8))
      ..add('trua', DateTime(2026, 12, 25, 12))
      ..add('homqua', DateTime(2026, 12, 24, 18));
    var now = today;
    final sync = RollSync(roll: lib, clock: () => now);
    expect(await sync.run(), 2);
    expect(await days(), {'2026-12-25': [8, 12]});
    expect(await sync.run(), 0);
    // Video tới muộn (AirDrop, đồng bộ) vẫn nằm đúng chỗ theo giờ quay.
    lib
      ..add('chieu', DateTime(2026, 12, 25, 16))
      ..add('som', DateTime(2026, 12, 25, 10));
    expect(await sync.run(), 2);
    expect(await days(), {'2026-12-25': [8, 10, 12, 16]});
    expect(lib.left, isEmpty, reason: 'không để lại tệp chép tạm');
    // Hai ngày không mở app: mỗi video về đúng ngày của nó.
    lib
      ..add('26', DateTime(2026, 12, 26, 9))
      ..add('27', DateTime(2026, 12, 27, 7));
    now = DateTime(2026, 12, 27, 20);
    expect(await RollSync(roll: lib, clock: () => now).run(), 2);
    expect(await days(), {'2026-12-25': [8, 10, 12, 16], '2026-12-26': [9], '2026-12-27': [7]});
    // Bỏ một ngày đi thì không tự quay lại.
    await VideoProjects.delete((await VideoProjects.dailyOf(DateTime(2026, 12, 27)))!);
    expect(await RollSync(roll: lib, clock: () => now).run(), 0);
    expect((await days()).keys, isNot(contains('2026-12-27')));
  });

  test('bỏ video tải về, để dành video trên iCloud, không thêm trùng', skip: !hasFFmpeg, () async {
    final lib = await library()
      ..add('taive', DateTime(2026, 12, 25, 9), kind: 'app')
      ..add('icloud', DateTime(2026, 12, 25, 10), kind: 'icloud')
      ..add('quay', DateTime(2026, 12, 25, 11));
    final sync = RollSync(roll: lib, clock: () => today);
    expect(await sync.run(), 1);
    expect(await days(), {'2026-12-25': [11]});
    lib.kinds['icloud'] = '';
    lib.copies.clear();
    expect(await sync.run(), 1);
    expect(lib.copies, ['icloud'], reason: 'video tải về đã xét rồi thì không chép lại');
    expect(await days(), {'2026-12-25': [10, 11]});
    lib.add('ban sao', DateTime(2026, 12, 25, 11));
    expect(await sync.run(), 0);
  });

  test('daily đang mở thì đợi, đóng lại mới thêm', skip: !hasFFmpeg, () async {
    final lib = await library()..add('a', DateTime(2026, 12, 25, 8));
    final sync = RollSync(roll: lib, clock: () => today);
    expect(await sync.run(), 1);
    final v = VideoState();
    await v.open((await VideoProjects.dailyOf(today))!);
    lib.add('b', DateTime(2026, 12, 25, 9));
    expect(await sync.run(), 0);
    await v.save();
    v.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(await sync.run(), 1);
    expect(await days(), {'2026-12-25': [8, 9]});
  });

  test('quyền và công tắc', () async {
    final lib = FakeRoll(dir, '${dir.path}/x.mp4')..now = RollAccess.unknown;
    final sync = RollSync(roll: lib, clock: () => today);
    expect(await sync.run(), 0);
    expect(lib.asks, 0, reason: 'mở app không tự hỏi');
    lib.answer = RollAccess.blocked;
    expect(await sync.greet(), isTrue);
    expect((lib.asks, sync.blocked, lib.opened), (1, true, 0));
    expect(await sync.greet(), isFalse, reason: 'chỉ tự hỏi một lần');
    await sync.allow(again: true);
    expect(lib.opened, 1);
    await sync.setOn(false);
    expect(sync.blocked, isFalse);
    lib.now = RollAccess.all;
    expect(await sync.run(), 0);
  });
}
