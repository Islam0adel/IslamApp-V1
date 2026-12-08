// اختبارات منطق التغييرات المرحلية — lib/services/staged_changes.dart
//
// القاعدة اللي الملف ده بيحرسها: الدفعة المرحلية تتكتب في Hive كلها وبعد كده
// يتحرك المؤشر، أو المؤشر مايتحركش خالص. أي خلل هنا معناه تغيير مكتوب مرتين،
// أو تغيير ضايع من غير أي رسالة خطأ للمستخدم.
//
// التستات دي بتشتغل على المخزن والهدف ببدائل (fake) — مفيش Hive ولا شبكة ولا
// Flutter، وكل expect جاي من سطر في الكود ومكتوب جنبه مكان القاعدة.
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:islam_app/services/staged_changes.dart';

const scopeA = 'scope-A';

// دفعة مرحلية بشكل الـJSON اللي الـservice worker بيكتبه
StagedBatch batch({
  String id = 'b1',
  String scopeKey = scopeA,
  String since = '2026-01-01T00:00:00',
  String? to,
  String? fromCursor,
  String? toCursor,
  String? fingerprint,
  List<Map<String, dynamic>> items = const [],
}) {
  return StagedBatch(
    id: id,
    scopeKey: scopeKey,
    sinceUsed: DateTime.parse('${since}Z'),
    to: DateTime.parse('${to ?? since}Z'),
    fromCursor: fromCursor,
    toCursor: toCursor,
    fingerprint: fingerprint,
    items: items,
  );
}

Map<String, dynamic> row(String id, String updatedAt,
        {String action = 'upsert'}) =>
    {'id': id, 'updated_at': updatedAt, 'action': action, 'name': 'incoming-$id'};

// مخزن مرحلي بديل: بيحفظ الدفعات فعليًا عشان إعادة المحاولة تقرأ نفس الحالة
class FakeStore implements StagedStore {
  FakeStore(this.batches);
  final List<StagedBatch> batches;
  final List<List<String>> removed = [];
  final Map<String, int> failures = {};
  int reads = 0;

  @override
  Future<List<StagedBatch>> read(String scopeKey) async {
    reads++;
    return List<StagedBatch>.of(batches);
  }

  @override
  Future<void> remove(String scopeKey, List<String> batchIds) async {
    removed.add(List<String>.of(batchIds));
    batches.removeWhere((b) => batchIds.contains(b.id));
  }

  @override
  Future<int> recordFailure(String scopeKey, String batchId) async {
    final n = (failures[batchId] ?? 0) + 1;
    failures[batchId] = n;
    return n;
  }
}

// هدف دمج بديل: صفوف في الذاكرة + كورسور + عدّاد كتابات
class FakeTarget implements StagedTarget {
  final Map<String, Map<String, dynamic>> rows = {};
  DateTime? cursor;
  final List<String> applied = [];
  final List<DateTime> cursorWrites = [];
  int cursorReads = 0;

  // عنصر بالـid ده بيرمي استثناء عند التطبيق (شكل فشل كتابة Hive)
  String? failOn;

  @override
  DateTime? localStamp(Map<String, dynamic> item) {
    final existing = rows[item['id']];
    return existing == null
        ? null
        : StagedChanges.stamp(existing['updated_at']);
  }

  @override
  Future<void> apply(Map<String, dynamic> item) async {
    if (failOn != null && item['id'] == failOn) {
      throw StateError('write failed');
    }
    rows[item['id'] as String] = Map<String, dynamic>.from(item);
    applied.add(item['id'] as String);
  }

  @override
  Future<DateTime?> readCursor() async {
    cursorReads++;
    return cursor;
  }

  @override
  Future<void> writeCursor(DateTime value) async {
    cursor = value;
    cursorWrites.add(value);
  }
}

void main() {
  group('scopeKey — مفتاح النطاق', () {
    test('نفس المدخلات بتطلع نفس المفتاح، وترتيب الفروع مش فارق', () {
      final a = StagedChanges.scopeKey(
          uid: 'u1',
          company: 'C1',
          role: 'admin',
          branches: ['B2', 'B1'],
          permissionSignature: 'p1');
      final b = StagedChanges.scopeKey(
          uid: 'u1',
          company: 'C1',
          role: 'admin',
          branches: ['B1', 'B2'],
          permissionSignature: 'p1');
      // الفروع بتترتب قبل الهاش (سطر 116: branches.toList()..sort())
      expect(a, b);
      expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(a), isTrue);
    });

    test('أي جزء في النطاق بيغيّر المفتاح', () {
      String key({
        String uid = 'u1',
        String company = 'C1',
        String role = 'admin',
        List<String> branches = const ['B1'],
        String sig = 'p1',
      }) =>
          StagedChanges.scopeKey(
              uid: uid,
              company: company,
              role: role,
              branches: branches,
              permissionSignature: sig);

      final base = key();
      // كل عنصر في الهاش معناه: الدفعات القديمة ماتدمجش لو ده اتغيّر
      expect(key(uid: 'u2'), isNot(base));
      expect(key(company: 'C2'), isNot(base));
      expect(key(role: 'employee'), isNot(base));
      expect(key(branches: ['B1', 'B2']), isNot(base));
      expect(key(sig: 'p2'), isNot(base));
    });
  });

  group('stamp — تحويل updated_at', () {
    test('نص بدون منطقة = UTC مش توقيت القاهرة', () {
      // سطر 124-130: الباكند بيكتب UTC بدون لاحقة، والقاعدة إن بدون لاحقة = UTC
      final v = StagedChanges.stamp('2026-01-01T10:00:00');
      expect(v!.isUtc, isTrue);
      expect(v, DateTime.utc(2026, 1, 1, 10));
    });

    test('نص بـZ = UTC زي ما هو', () {
      expect(StagedChanges.stamp('2026-01-01T10:00:00Z'),
          DateTime.utc(2026, 1, 1, 10));
    });

    test('نص بإزاحة +02:00 بيتحوّل للـUTC', () {
      expect(StagedChanges.stamp('2026-01-01T10:00:00+02:00'),
          DateTime.utc(2026, 1, 1, 8));
    });

    test('اللاحقة Z والبدون لاحقة بيدّوا نفس اللحظة', () {
      expect(StagedChanges.stamp('2026-01-01T10:00:00'),
          StagedChanges.stamp('2026-01-01T10:00:00Z'));
    });

    test('null ونص مش تاريخ بيرجعوا null', () {
      expect(StagedChanges.stamp(null), isNull);
      expect(StagedChanges.stamp(''), isNull);
      expect(StagedChanges.stamp('مش تاريخ'), isNull);
      expect(StagedChanges.stamp('2026-13-45T99:99:99'), isNull);
    });
  });

  group('parseCursor / compareCursor', () {
    test('"tx:id" بيتحوّل لزوج BigInt', () {
      // سطر 229-235
      expect(StagedChanges.parseCursor('12:34'), [BigInt.from(12), BigInt.from(34)]);
      expect(StagedChanges.parseCursor('0:0'), [BigInt.zero, BigInt.zero]);
    });

    test('الكورسور التالف بيرجع null', () {
      expect(StagedChanges.parseCursor(null), isNull);
      expect(StagedChanges.parseCursor('12'), isNull);
      expect(StagedChanges.parseCursor('12:34:56'), isNull);
      expect(StagedChanges.parseCursor('x:1'), isNull);
      expect(StagedChanges.parseCursor('1:y'), isNull);
      expect(StagedChanges.parseCursor(''), isNull);
    });

    test('الأرقام الأكبر من 64-bit بتتقارن صح (BigInt)', () {
      final big = StagedChanges.parseCursor('99999999999999999999:1')!;
      final bigger = StagedChanges.parseCursor('99999999999999999998:9')!;
      expect(StagedChanges.compareCursor(big, bigger), greaterThan(0));
    });

    test('المقارنة: الجزء الأول بيمسك الترتيب قبل الثاني', () {
      int cmp(String a, String b) => StagedChanges.compareCursor(
          StagedChanges.parseCursor(a)!, StagedChanges.parseCursor(b)!);
      // سطر 238-241: مقارنة أول عنصر ثم الثاني
      expect(cmp('9:100', '10:0'), lessThan(0));
      expect(cmp('10:1', '10:2'), lessThan(0));
      expect(cmp('10:2', '10:2'), 0);
      expect(cmp('11:0', '10:99'), greaterThan(0));
    });
  });

  group('merge — النسخة القديمة (updated_at)', () {
    test('مفيش دفعات: مفيش قراءة كورسور ولا حذف', () async {
      final store = FakeStore([]);
      final target = FakeTarget();
      final r = await StagedChanges.merge(
          currentScopeKey: scopeA,
          store: store,
          target: target,
          scopeStillCurrent: () => true);
      // سطر 146-147: بيرجع قبل ما يقرأ الكورسور
      expect(store.reads, 1);
      expect(target.cursorReads, 0);
      expect(store.removed, isEmpty);
      expect(r.batchesMerged, 0);
      expect(r.failed, isFalse);
    });

    test('مفيش كورسور محفوظ: كل الدفعات بتترمي من غير تطبيق', () async {
      final store = FakeStore([batch(), batch(id: 'b2')]);
      final target = FakeTarget()..cursor = null;
      final r = await StagedChanges.merge(
          currentScopeKey: scopeA,
          store: store,
          target: target,
          scopeStillCurrent: () => true);
      // سطر 148-154: نزّل كامل مطلوب الأول
      expect(r.batchesDiscarded, 2);
      expect(target.applied, isEmpty);
      expect(store.removed.single, ['b1', 'b2']);
    });

    test('دفعة اتحصلت بعد مزامنة أحدث: بتترمي مش بتتطبق', () async {
      final store = FakeStore([
        batch(
            since: '2026-01-01T00:00:00',
            to: '2026-01-01T01:00:00',
            items: [row('i1', '2026-01-01T00:30:00')]),
      ]);
      final target = FakeTarget()..cursor = DateTime.utc(2026, 1, 1, 2);
      final r = await StagedChanges.merge(
          currentScopeKey: scopeA,
          store: store,
          target: target,
          scopeStillCurrent: () => true);
      // سطر 162-167
      expect(r.batchesDiscarded, 1);
      expect(r.itemsApplied, 0);
      expect(target.applied, isEmpty);
      expect(target.cursorWrites, isEmpty);
    });

    test('فجوة: بداية الدفعة بعد الكورسور = وقفة ورمي الكل', () async {
      final store = FakeStore([
        batch(
            since: '2026-01-01T05:00:00',
            to: '2026-01-01T06:00:00',
            items: [row('i1', '2026-01-01T05:30:00')]),
      ]);
      final target = FakeTarget()..cursor = DateTime.utc(2026, 1, 1, 1);
      final r = await StagedChanges.merge(
          currentScopeKey: scopeA,
          store: store,
          target: target,
          scopeStillCurrent: () => true);
      // سطر 168-174: الفجوة ماتتخطاش — المزامنة العادية هي اللي تغطيها
      expect(r.stoppedAtGap, isTrue);
      expect(target.applied, isEmpty);
      expect(store.removed.single, ['b1']);
    });

    test('الترتيب الطبيعي: تطبيق ثم كتابة كورسور ثم حذف الدفعة', () async {
      final store = FakeStore([
        batch(
            since: '2026-01-01T00:00:00',
            to: '2026-01-01T01:00:00',
            items: [
              row('i1', '2026-01-01T00:10:00'),
              row('i2', '2026-01-01T00:20:00'),
            ]),
      ]);
      final target = FakeTarget()..cursor = DateTime.utc(2026, 1, 1);
      final r = await StagedChanges.merge(
          currentScopeKey: scopeA,
          store: store,
          target: target,
          scopeStillCurrent: () => true);
      // سطر 175-202: العناصر بترتيبها، والمؤشر بيتكتب بعد آخر عنصر
      expect(target.applied, ['i1', 'i2']);
      expect(target.cursorWrites, [DateTime.utc(2026, 1, 1, 1)]);
      expect(store.removed.single, ['b1']);
      expect(r.batchesMerged, 1);
      expect(r.itemsApplied, 2);
      expect(r.failed, isFalse);
    });

    test('دفعتين متسلسلتين: بيتطبقوا بالترتيب والكورسور بيتحرك مرتين',
        () async {
      final store = FakeStore([
        batch(
            id: 'b1',
            since: '2026-01-01T00:00:00',
            to: '2026-01-01T01:00:00',
            items: [row('i1', '2026-01-01T00:30:00')]),
        batch(
            id: 'b2',
            since: '2026-01-01T01:00:00',
            to: '2026-01-01T02:00:00',
            items: [row('i2', '2026-01-01T01:30:00')]),
      ]);
      final target = FakeTarget()..cursor = DateTime.utc(2026, 1, 1);
      final r = await StagedChanges.merge(
          currentScopeKey: scopeA,
          store: store,
          target: target,
          scopeStillCurrent: () => true);
      expect(target.applied, ['i1', 'i2']);
      expect(target.cursorWrites,
          [DateTime.utc(2026, 1, 1, 1), DateTime.utc(2026, 1, 1, 2)]);
      expect(r.batchesMerged, 2);
      expect(store.removed.single, ['b1', 'b2']);
    });

    test('العنصر الأقدم من المحلي بيتخطى (حارس stale)', () async {
      final store = FakeStore([
        batch(
            since: '2026-01-01T00:00:00',
            to: '2026-01-01T05:00:00',
            items: [
              row('i1', '2026-01-01T04:00:00'),
              row('i2', '2026-01-01T04:30:00'),
            ]),
      ]);
      final target = FakeTarget()..cursor = DateTime.utc(2026, 1, 1);
      target.rows['i1'] = {'id': 'i1', 'updated_at': '2026-01-01T05:00:00'};
      final r = await StagedChanges.merge(
          currentScopeKey: scopeA,
          store: store,
          target: target,
          scopeStillCurrent: () => true);
      // سطر 178-183: المحلي الأحدث بيمسك
      expect(r.itemsSkippedStale, 1);
      expect(r.itemsApplied, 1);
      expect(target.applied, ['i2']);
      expect(target.rows['i1']!['updated_at'], '2026-01-01T05:00:00');
    });

    test('عنصر مالوش updated_at بيتطبق من غير فحص', () async {
      final store = FakeStore([
        batch(
            since: '2026-01-01T00:00:00',
            to: '2026-01-01T01:00:00',
            items: [
              {'id': 'i1', 'name': 'no stamp'}
            ]),
      ]);
      final target = FakeTarget()..cursor = DateTime.utc(2026, 1, 1);
      target.rows['i1'] = {'id': 'i1', 'updated_at': '2026-01-01T05:00:00'};
      final r = await StagedChanges.merge(
          currentScopeKey: scopeA,
          store: store,
          target: target,
          scopeStillCurrent: () => true);
      // سطر 178: incoming != null شرط للحارس
      expect(r.itemsApplied, 1);
      expect(r.itemsSkippedStale, 0);
    });

    test('نفس الختم موجود محليًا: مفيش كتابة تانية في النسخة القديمة', () async {
      final store = FakeStore([
        batch(
            since: '2026-01-01T00:00:00',
            to: '2026-01-01T01:00:00',
            items: [row('i1', '2026-01-01T00:30:00')]),
      ]);
      final target = FakeTarget()..cursor = DateTime.utc(2026, 1, 1);
      target.rows['i1'] = {
        'id': 'i1',
        'updated_at': '2026-01-01T00:30:00',
        'name': 'already-here',
      };
      final r = await StagedChanges.merge(
          currentScopeKey: scopeA,
          store: store,
          target: target,
          scopeStillCurrent: () => true);
      // سطر 184-191: حارس "نفس النسخة" زي mergeV2 (سطر 324-331) — المحاولة السابقة
      // طبقت نفس العنصر، فمفيش كتابة تانية.
      expect(r.itemsAlreadyCurrent, 1);
      expect(r.itemsApplied, 0);
      expect(target.applied, isEmpty);
      expect(target.rows['i1']!['name'], 'already-here');
      expect(r.batchesMerged, 1);
      expect(store.removed.single, ['b1']);
    });

    test('الحذف بيتطبق دايمًا ولو النسخة نفسها (النسخة القديمة)', () async {
      final store = FakeStore([
        batch(
            since: '2026-01-01T00:00:00',
            to: '2026-01-01T01:00:00',
            items: [row('i1', '2026-01-01T00:30:00', action: 'delete')]),
      ]);
      final target = FakeTarget()..cursor = DateTime.utc(2026, 1, 1);
      target.rows['i1'] = {'id': 'i1', 'updated_at': '2026-01-01T00:30:00'};
      final r = await StagedChanges.merge(
          currentScopeKey: scopeA,
          store: store,
          target: target,
          scopeStillCurrent: () => true);
      // سطر 185: حارس النسخة بيستثني action == delete زي mergeV2 (سطر 325)
      expect(r.itemsApplied, 1);
      expect(r.itemsAlreadyCurrent, 0);
      expect(target.applied, ['i1']);
    });

    test('فشل كتابة: الدفعة بتفضل والكورسور مايتحركش', () async {
      final store = FakeStore([
        batch(
            since: '2026-01-01T00:00:00',
            to: '2026-01-01T01:00:00',
            items: [
              row('i1', '2026-01-01T00:10:00'),
              row('i2', '2026-01-01T00:20:00'),
            ]),
      ]);
      final target = FakeTarget()
        ..cursor = DateTime.utc(2026, 1, 1)
        ..failOn = 'i2';
      final r = await StagedChanges.merge(
          currentScopeKey: scopeA,
          store: store,
          target: target,
          scopeStillCurrent: () => true);
      // سطر 203-216: المؤشر بيتحرك بعد الدفعة كلها بس
      expect(r.failed, isTrue);
      expect(target.applied, ['i1']);
      expect(target.cursorWrites, isEmpty);
      expect(store.removed, isEmpty);
      expect(store.failures['b1'], 1);
      expect(r.poisonDropped, isFalse);
    });

    test('إعادة المحاولة بعد إصلاح السبب بتكمّل لنفس النتيجة', () async {
      final store = FakeStore([
        batch(
            since: '2026-01-01T00:00:00',
            to: '2026-01-01T01:00:00',
            items: [
              row('i1', '2026-01-01T00:10:00'),
              row('i2', '2026-01-01T00:20:00'),
            ]),
      ]);
      final target = FakeTarget()
        ..cursor = DateTime.utc(2026, 1, 1)
        ..failOn = 'i2';
      await StagedChanges.merge(
          currentScopeKey: scopeA,
          store: store,
          target: target,
          scopeStillCurrent: () => true);
      target.failOn = null;
      final r = await StagedChanges.merge(
          currentScopeKey: scopeA,
          store: store,
          target: target,
          scopeStillCurrent: () => true);
      // سطر 204: "Re-merge is idempotent" — الدفعة لسه موجودة فبتتطبق تاني
      expect(r.failed, isFalse);
      expect(r.batchesMerged, 1);
      expect(target.rows.keys.toSet(), {'i1', 'i2'});
      // حارس النسخة: i1 اتكتب مرة واحدة في المحاولة الأولى، والتانية عدّته
      expect(target.applied, ['i1', 'i2']);
      expect(r.itemsAlreadyCurrent, 1);
      expect(target.cursorWrites.last, DateTime.utc(2026, 1, 1, 1));
      expect(store.removed.single, ['b1']);
    });

    test('الدفعة السامة: بعد 3 محاولات بتترمي والدمج بيقف', () async {
      final store = FakeStore([
        batch(
            since: '2026-01-01T00:00:00',
            to: '2026-01-01T01:00:00',
            items: [row('i1', '2026-01-01T00:10:00')]),
      ]);
      final target = FakeTarget()
        ..cursor = DateTime.utc(2026, 1, 1)
        ..failOn = 'i1';

      Future<StagedMergeReport> attempt() => StagedChanges.merge(
          currentScopeKey: scopeA,
          store: store,
          target: target,
          scopeStillCurrent: () => true);

      expect((await attempt()).poisonDropped, isFalse);
      expect((await attempt()).poisonDropped, isFalse);
      final third = await attempt();
      // سطر 206-215: tries >= maxAttempts (3) → تتشال والمزامنة العادية تغطيها
      expect(third.failed, isTrue);
      expect(third.poisonDropped, isTrue);
      expect(store.failures['b1'], 3);
      expect(store.removed.single, ['b1']);
      expect(store.batches, isEmpty);
      expect(target.cursorWrites, isEmpty);
    });

    test('الدفعة السامة بتشيل المتعطلة بس وتسيب الباقي', () async {
      final store = FakeStore([
        batch(
            id: 'b1',
            since: '2026-01-01T00:00:00',
            to: '2026-01-01T01:00:00',
            items: [row('i1', '2026-01-01T00:10:00')]),
        batch(
            id: 'b2',
            since: '2026-01-01T01:00:00',
            to: '2026-01-01T02:00:00',
            items: [row('i2', '2026-01-01T01:10:00')]),
      ]);
      final target = FakeTarget()
        ..cursor = DateTime.utc(2026, 1, 1)
        ..failOn = 'i1';

      Future<StagedMergeReport> attempt() => StagedChanges.merge(
          currentScopeKey: scopeA,
          store: store,
          target: target,
          scopeStillCurrent: () => true);

      await attempt();
      await attempt();
      final third = await attempt();
      // سطر 208-213: done.add(batch.id) — المتعطلة بس، مش كل الدفعات
      expect(third.poisonDropped, isTrue);
      expect(store.removed.single, ['b1']);
      expect(store.batches.map((b) => b.id), ['b2']);
      expect(target.cursorWrites, isEmpty);
      expect(target.applied, isEmpty);
    });

    test('دفعة لنطاق تاني بتتخطى وبتفضل مكانها', () async {
      final store = FakeStore([
        batch(
            scopeKey: 'scope-B',
            since: '2026-01-01T00:00:00',
            to: '2026-01-01T01:00:00',
            items: [row('i1', '2026-01-01T00:10:00')]),
      ]);
      final target = FakeTarget()..cursor = DateTime.utc(2026, 1, 1);
      final r = await StagedChanges.merge(
          currentScopeKey: scopeA,
          store: store,
          target: target,
          scopeStillCurrent: () => true);
      // سطر 157: دفاعي — مش بتتطبق ومش بتتحذف
      expect(target.applied, isEmpty);
      expect(store.removed, isEmpty);
      expect(r.batchesMerged, 0);
      expect(r.failed, isFalse);
    });

    test('النطاق اتغيّر قبل أي دفعة: مفيش تطبيق ومفيش حذف', () async {
      final store = FakeStore([
        batch(
            since: '2026-01-01T00:00:00',
            to: '2026-01-01T01:00:00',
            items: [row('i1', '2026-01-01T00:10:00')]),
      ]);
      final target = FakeTarget()..cursor = DateTime.utc(2026, 1, 1);
      final r = await StagedChanges.merge(
          currentScopeKey: scopeA,
          store: store,
          target: target,
          scopeStillCurrent: () => false);
      // سطر 158-161
      expect(r.failed, isTrue);
      expect(target.applied, isEmpty);
      expect(store.removed, isEmpty);
    });

    test('النطاق اتغيّر بعد دفعة ناجحة: الناجحة بتتحفظ والدمج بيقف', () async {
      final store = FakeStore([
        batch(
            id: 'b1',
            since: '2026-01-01T00:00:00',
            to: '2026-01-01T01:00:00',
            items: [row('i1', '2026-01-01T00:30:00')]),
        batch(
            id: 'b2',
            since: '2026-01-01T01:00:00',
            to: '2026-01-01T02:00:00',
            items: [row('i2', '2026-01-01T01:30:00')]),
      ]);
      final target = FakeTarget()..cursor = DateTime.utc(2026, 1, 1);
      // النطاق بيفضل سليم لحد ما كورسور أول دفعة يتكتب، وبعدها بيتغيّر
      final r = await StagedChanges.merge(
          currentScopeKey: scopeA,
          store: store,
          target: target,
          scopeStillCurrent: () => target.cursorWrites.isEmpty);
      // سطر 219-223: اللي اتطبق بالكامل وكورسوره اتكتب بيتشال حتى لو النطاق اتغيّر
      expect(r.failed, isTrue);
      expect(r.batchesMerged, 1);
      expect(target.applied, ['i1']);
      expect(store.removed.single, ['b1']);
      expect(store.batches.map((b) => b.id), ['b2']);
    });
  });

  group('mergeV2 — خلاصة الكورسور (tx:id)', () {
    Future<StagedMergeReport> runV2(
      FakeStore store,
      FakeTarget target, {
      String? Function()? cursor,
      void Function(String)? onWrite,
      String? fingerprint,
      Future<DateTime?> Function(Map<String, dynamic>)? deletedStamp,
      DateTime? now,
      bool Function()? scopeStillCurrent,
      int maxAttempts = 3,
    }) {
      var current = cursor?.call();
      return StagedChanges.mergeV2(
        currentScopeKey: scopeA,
        store: store,
        target: target,
        readCursor: () async => current,
        writeCursor: (c) async {
          current = c;
          onWrite?.call(c);
        },
        scopeStillCurrent: scopeStillCurrent ?? () => true,
        currentFingerprint: fingerprint,
        deletedStamp: deletedStamp,
        now: now,
        maxAttempts: maxAttempts,
      );
    }

    test('دفعات من غير toCursor بتتجاهل ومفيش قراءة كورسور', () async {
      final store = FakeStore([
        batch(since: '2026-01-01T00:00:00', items: [row('i1', '2026-01-01T00:10:00')]),
      ]);
      final target = FakeTarget();
      final r = await runV2(store, target, cursor: () => '10:1');
      // سطر 261-264: الخلاصة الجديدة بس هي اللي بتتدمج هنا
      expect(r.batchesMerged, 0);
      expect(target.applied, isEmpty);
      expect(store.removed, isEmpty);
    });

    test('كورسور تالف: كل حاجة بتترمي', () async {
      final store = FakeStore([
        batch(
            id: 'b1',
            fromCursor: '10:1',
            toCursor: '10:2',
            items: [row('i1', '2026-01-01T00:10:00')]),
      ]);
      final target = FakeTarget();
      final r = await runV2(store, target, cursor: () => 'مش كورسور');
      // سطر 266-271
      expect(r.batchesDiscarded, 1);
      expect(target.applied, isEmpty);
      expect(store.removed.single, ['b1']);
    });

    test('دفعة خلصت (to <= الكورسور) بتترمي', () async {
      final store = FakeStore([
        batch(id: 'b1', fromCursor: '10:1', toCursor: '10:5', items: [row('i1', '2026-01-01T00:10:00')]),
      ]);
      final target = FakeTarget();
      final r = await runV2(store, target, cursor: () => '10:5');
      // سطر 305-309
      expect(r.batchesDiscarded, 1);
      expect(target.applied, isEmpty);
    });

    test('فجوة (from > الكورسور): وقفة ورمي الكل', () async {
      final store = FakeStore([
        batch(id: 'b1', fromCursor: '10:9', toCursor: '10:10', items: [row('i1', '2026-01-01T00:10:00')]),
      ]);
      final target = FakeTarget();
      final r = await runV2(store, target, cursor: () => '10:5');
      // سطر 310-314
      expect(r.stoppedAtGap, isTrue);
      expect(target.applied, isEmpty);
      expect(store.removed.single, ['b1']);
    });

    test('بصمة نطاق مختلفة: الدفعة بتترمي', () async {
      final store = FakeStore([
        batch(
            id: 'b1',
            fromCursor: '10:1',
            toCursor: '10:2',
            fingerprint: 'old-fp',
            items: [row('i1', '2026-01-01T00:10:00')]),
      ]);
      final target = FakeTarget();
      final r = await runV2(store, target,
          cursor: () => '10:1', fingerprint: 'new-fp');
      // سطر 291-297: بصمة مختلفة = صلاحيات/فروع اتغيرت
      expect(r.batchesDiscarded, 1);
      expect(target.applied, isEmpty);
    });

    test('بصمة فاضية = مفيش فحص بصمة', () async {
      final store = FakeStore([
        batch(
            id: 'b1',
            fromCursor: '10:1',
            toCursor: '10:2',
            fingerprint: 'old-fp',
            items: [row('i1', '2026-01-01T00:10:00')]),
      ]);
      final target = FakeTarget();
      final r = await runV2(store, target, cursor: () => '10:1', fingerprint: '');
      expect(r.batchesMerged, 1);
      expect(target.applied, ['i1']);
    });

    test('دفعة أقدم من 7 أيام بتترمي، والحديثة بتتطبق', () async {
      final now = DateTime.utc(2026, 1, 20);
      final oldMs = DateTime.utc(2026, 1, 1).millisecondsSinceEpoch;
      final newMs = DateTime.utc(2026, 1, 19).millisecondsSinceEpoch;
      final store = FakeStore([
        batch(
            id: '$oldMs-1',
            fromCursor: '10:1',
            toCursor: '10:2',
            items: [row('i-old', '2026-01-01T00:10:00')]),
        batch(
            id: '$newMs-1',
            fromCursor: '10:1',
            toCursor: '10:3',
            items: [row('i-new', '2026-01-19T00:10:00')]),
      ]);
      final target = FakeTarget();
      final r = await runV2(store, target, cursor: () => '10:1', now: now);
      // سطر 279-290: سجل الحذف بيغطي 14 يوم، فالأقدم من 7 أيام مش موثوق
      expect(target.applied, ['i-new']);
      expect(r.batchesDiscarded, 1);
      expect(r.batchesMerged, 1);
    });

    test('id من غير شرطة: مفيش فحص عمر', () async {
      final store = FakeStore([
        batch(
            id: 'nodash',
            fromCursor: '10:1',
            toCursor: '10:2',
            items: [row('i1', '2026-01-01T00:10:00')]),
      ]);
      final target = FakeTarget();
      final r = await runV2(store, target,
          cursor: () => '10:1', now: DateTime.utc(2030, 1, 1));
      expect(r.batchesMerged, 1);
    });

    test('نفس النسخة موجودة محليًا: مفيش كتابة تانية', () async {
      final store = FakeStore([
        batch(
            id: 'b1',
            fromCursor: '10:1',
            toCursor: '10:2',
            items: [row('i1', '2026-01-01T00:10:00')]),
      ]);
      final target = FakeTarget();
      target.rows['i1'] = {'id': 'i1', 'updated_at': '2026-01-01T00:10:00'};
      final r = await runV2(store, target, cursor: () => '10:1');
      // سطر 324-331: محاولة سابقة طبّقت نفس العنصر
      expect(r.itemsAlreadyCurrent, 1);
      expect(r.itemsApplied, 0);
      expect(target.applied, isEmpty);
      expect(r.batchesMerged, 1);
    });

    test('الحذف بيتطبق دايمًا ولو النسخة نفسها', () async {
      final store = FakeStore([
        batch(
            id: 'b1',
            fromCursor: '10:1',
            toCursor: '10:2',
            items: [row('i1', '2026-01-01T00:10:00', action: 'delete')]),
      ]);
      final target = FakeTarget();
      target.rows['i1'] = {'id': 'i1', 'updated_at': '2026-01-01T00:10:00'};
      final r = await runV2(store, target, cursor: () => '10:1');
      // سطر 325 و 332: حارس النسخة وسجل الحذف بيستثنوا action == delete
      expect(r.itemsApplied, 1);
      expect(r.itemsAlreadyCurrent, 0);
      expect(target.applied, ['i1']);
    });

    test('سجل الحذف أحدث من التغيير: العنصر بيتخطى', () async {
      final store = FakeStore([
        batch(
            id: 'b1',
            fromCursor: '10:1',
            toCursor: '10:2',
            items: [row('i1', '2026-01-01T00:10:00')]),
      ]);
      final target = FakeTarget();
      final r = await runV2(store, target,
          cursor: () => '10:1',
          deletedStamp: (item) async => DateTime.utc(2026, 1, 1, 0, 20));
      // سطر 332-340: تغيير أقدم من الحذف مايرجّعش الصف
      expect(r.itemsSkippedStale, 1);
      expect(r.itemsApplied, 0);
      expect(target.applied, isEmpty);
    });

    test('تغيير أحدث من الحذف: بيتطبق', () async {
      final store = FakeStore([
        batch(
            id: 'b1',
            fromCursor: '10:1',
            toCursor: '10:2',
            items: [row('i1', '2026-01-01T00:30:00')]),
      ]);
      final target = FakeTarget();
      final r = await runV2(store, target,
          cursor: () => '10:1',
          deletedStamp: (item) async => DateTime.utc(2026, 1, 1, 0, 20));
      expect(r.itemsApplied, 1);
      expect(target.applied, ['i1']);
    });

    test('الكورسور بيتكتب نص الدفعة زي ما هو', () async {
      final written = <String>[];
      final store = FakeStore([
        batch(
            id: 'b1',
            fromCursor: '10:1',
            toCursor: '10:2',
            items: [row('i1', '2026-01-01T00:10:00')]),
      ]);
      final target = FakeTarget();
      await runV2(store, target, cursor: () => '10:1', onWrite: written.add);
      // سطر 345: بيتكتب toCursor الأصلي مش ختم وقت
      expect(written, ['10:2']);
    });

    test('دفعتين متسلسلتين: التطبيق بالترتيب والكورسور بيتحرك لكل دفعة',
        () async {
      final written = <String>[];
      final store = FakeStore([
        batch(
            id: 'b1',
            fromCursor: '10:1',
            toCursor: '10:2',
            items: [row('i1', '2026-01-01T00:10:00')]),
        batch(
            id: 'b2',
            fromCursor: '10:2',
            toCursor: '10:3',
            items: [row('i2', '2026-01-01T00:20:00')]),
      ]);
      final target = FakeTarget();
      final r = await runV2(store, target, cursor: () => '10:1', onWrite: written.add);
      expect(target.applied, ['i1', 'i2']);
      expect(written, ['10:2', '10:3']);
      expect(r.batchesMerged, 2);
      expect(store.removed.single, ['b1', 'b2']);
    });

    test('فشل في v2: الدفعة بتفضل والكورسور مايتحركش', () async {
      final written = <String>[];
      final store = FakeStore([
        batch(
            id: 'b1',
            fromCursor: '10:1',
            toCursor: '10:2',
            items: [
              row('i1', '2026-01-01T00:10:00'),
              row('i2', '2026-01-01T00:20:00'),
            ]),
      ]);
      final target = FakeTarget()..failOn = 'i2';
      final r = await runV2(store, target, cursor: () => '10:1', onWrite: written.add);
      // سطر 349-360
      expect(r.failed, isTrue);
      expect(written, isEmpty);
      expect(store.removed, isEmpty);
      expect(store.failures['b1'], 1);
      expect(target.applied, ['i1']);
    });

    test('الدفعة السامة في v2 بتترمي بعد maxAttempts', () async {
      final store = FakeStore([
        batch(
            id: 'b1',
            fromCursor: '10:1',
            toCursor: '10:2',
            items: [row('i1', '2026-01-01T00:10:00')]),
      ]);
      final target = FakeTarget()..failOn = 'i1';
      StagedMergeReport? last;
      for (var i = 0; i < 3; i++) {
        last = await runV2(store, target, cursor: () => '10:1');
      }
      // سطر 353-357
      expect(last!.poisonDropped, isTrue);
      expect(store.removed.single, ['b1']);
      expect(store.batches, isEmpty);
    });

    test('الدفعة السامة في v2 بتشيل المتعطلة بس وتسيب الباقي', () async {
      final store = FakeStore([
        batch(
            id: 'b1',
            fromCursor: '10:1',
            toCursor: '10:2',
            items: [row('i1', '2026-01-01T00:10:00')]),
        batch(
            id: 'b2',
            fromCursor: '10:2',
            toCursor: '10:3',
            items: [row('i2', '2026-01-01T00:20:00')]),
      ]);
      final target = FakeTarget()..failOn = 'i1';
      StagedMergeReport? last;
      for (var i = 0; i < 3; i++) {
        last = await runV2(store, target, cursor: () => '10:1');
      }
      // سطر 353-357: المتعطلة بس اللي بتتشال والباقي بيفضل مرحلي
      expect(last!.poisonDropped, isTrue);
      expect(store.removed.single, ['b1']);
      expect(store.batches.map((b) => b.id), ['b2']);
    });
  });

  group('StagedShowThenVerify — دمج ثم تحقق', () {
    // دفعة v2 بسيطة: عنصرين فوق صف قديم + صف جديد
    FakeStore twoItemStore() => FakeStore([
          batch(
              id: 'b1',
              fromCursor: '10:1',
              toCursor: '10:2',
              fingerprint: 'f1',
              items: [
                row('i1', '2026-01-01T00:30:00'),
                row('i2', '2026-01-01T00:40:00'),
              ]),
        ]);

    Future<ShowThenVerifyReport> run(
      FakeStore store,
      FakeTarget target,
      StagedVerdict verdict, {
      List<String>? events,
      List<String>? undoOrder,
      void Function(String)? onCursor,
    }) {
      return StagedShowThenVerify.run(
        currentScopeKey: scopeA,
        store: store,
        target: target,
        readCursor: () async => '10:1',
        writeCursor: (c) async {
          onCursor?.call(c);
        },
        scopeStillCurrent: () => true,
        currentFingerprint: 'f1',
        capture: (item) async {
          final id = item['id'] as String;
          final before = target.rows[id] == null
              ? null
              : Map<String, dynamic>.from(target.rows[id]!);
          return () async {
            undoOrder?.add(id);
            if (before == null) {
              target.rows.remove(id);
            } else {
              target.rows[id] = before;
            }
          };
        },
        verify: () async {
          events?.add('verify');
          return verdict;
        },
        onShown: () => events?.add('shown'),
      );
    }

    FakeTarget seeded() {
      final t = FakeTarget();
      t.rows['i1'] = {'id': 'i1', 'updated_at': '2025-12-01T00:00:00', 'name': 'old'};
      return t;
    }

    test('مسموح: الصفوف بتتطبق من غير تراجع', () async {
      final store = twoItemStore();
      final target = seeded();
      final events = <String>[];
      final r = await run(store, target, StagedVerdict.allowed, events: events);
      expect(events, ['shown', 'verify']);
      expect(r.verdict, StagedVerdict.allowed);
      expect(r.rolledBack, 0);
      expect(r.merge.batchesMerged, 1);
      expect(target.rows['i1']!['name'], 'incoming-i1');
      expect(target.rows['i2']!['name'], 'incoming-i2');
    });

    test('مرفوض: كل صف بيرجع لحالته بالعكس والكورسور بيرجع', () async {
      final store = twoItemStore();
      final target = seeded();
      final undoOrder = <String>[];
      var cursor = '';
      final r = await run(store, target, StagedVerdict.denied,
          undoOrder: undoOrder, onCursor: (c) => cursor = c);
      // سطر 447-453: التراجع بالعكس ثم إرجاع الكورسور
      expect(r.verdict, StagedVerdict.denied);
      expect(r.rolledBack, 2);
      expect(undoOrder, ['i2', 'i1']);
      expect(target.rows['i1']!['name'], 'old');
      expect(target.rows.containsKey('i2'), isFalse);
      expect(cursor, '10:1');
    });

    test('الخادم مش متاح: الصفوف بتفضل معروضة ومفيش تراجع', () async {
      final store = twoItemStore();
      final target = seeded();
      final r = await run(store, target, StagedVerdict.unreachable);
      // سطر 419-420: غير متاح = بتفضل ظاهرة ومبلَّغ عنها كغير مؤكدة
      expect(r.verdict, StagedVerdict.unreachable);
      expect(r.rolledBack, 0);
      expect(target.rows['i1']!['name'], 'incoming-i1');
      expect(target.rows['i2']!['name'], 'incoming-i2');
    });
  });

  group('StagedBatch.fromJson', () {
    test('بيقرأ الدفعة كما يكتبها الـworker', () {
      // الـworker بيكتب sinceUsed/to بـtoISOString() (staged-sync-sw.js سطر 157-178)
      // يعني دائمًا منتهية بـZ، فالقراءة بترجع UTC صح.
      final b = StagedBatch.fromJson({
        'id': 7,
        'scopeKey': 'k',
        'sinceUsed': '2026-01-01T00:00:00Z',
        'to': '2026-01-01T01:00:00Z',
        'fromCursor': '10:1',
        'toCursor': '10:2',
        'fingerprint': 'fp',
        'items': [
          {'id': 'i1', 'updated_at': '2026-01-01T00:30:00'}
        ],
      });
      expect(b.id, '7');
      expect(b.scopeKey, 'k');
      // سطر 50-53: القيمة بترجع UTC، وبدون قيمة = epoch
      expect(b.sinceUsed, DateTime.utc(2026, 1, 1));
      expect(b.to, DateTime.utc(2026, 1, 1, 1));
      expect(b.fromCursor, '10:1');
      expect(b.toCursor, '10:2');
      expect(b.fingerprint, 'fp');
      expect(b.items.single['id'], 'i1');
    });

    test('نص بدون منطقة في sinceUsed/to = UTC مش توقيت الجهاز', () {
      // القاعدة اتوحدت مع StagedChanges.stamp: بدون لاحقة = UTC.
      final b = StagedBatch.fromJson({
        'id': '1',
        'scopeKey': 'k',
        'sinceUsed': '2026-01-01T00:00:00',
        'to': '2026-01-01T01:00:00',
        'items': [],
      });
      expect(b.sinceUsed.isUtc, isTrue);
      expect(b.to.isUtc, isTrue);
      expect(b.sinceUsed, DateTime.utc(2026, 1, 1));
      expect(b.to, DateTime.utc(2026, 1, 1, 1));
      expect(b.sinceUsed, StagedChanges.stamp('2026-01-01T00:00:00'));
      expect(b.to, StagedChanges.stamp('2026-01-01T01:00:00'));
    });

    test('نص فيه إزاحة في sinceUsed/to بيتحوّل للـUTC', () {
      final b = StagedBatch.fromJson({
        'id': '1',
        'scopeKey': 'k',
        'sinceUsed': '2026-01-01T02:00:00+02:00',
        'to': '2026-01-01T02:10:00+02:00',
        'items': [],
      });
      expect(b.sinceUsed, DateTime.utc(2026, 1, 1));
      expect(b.to, DateTime.utc(2026, 1, 1, 0, 10));
    });

    test('حقول ناقصة: أصفار بدل ما ترمي', () {
      final b = StagedBatch.fromJson({'id': '1', 'scopeKey': 'k', 'items': []});
      expect(b.sinceUsed, DateTime.fromMillisecondsSinceEpoch(0, isUtc: true));
      expect(b.to, DateTime.fromMillisecondsSinceEpoch(0, isUtc: true));
      expect(b.fromCursor, isNull);
      expect(b.toCursor, isNull);
      expect(b.fingerprint, isNull);
      expect(b.items, isEmpty);
    });
  });

  group('تقرير الدمج', () {
    test('toString بيطلّع كل العدادات', () {
      final r = StagedMergeReport(batchesMerged: 1, itemsApplied: 2)
        ..itemsAlreadyCurrent = 3
        ..itemsSkippedStale = 4
        ..batchesDiscarded = 5;
      expect(r.toString(),
          'merged=1 applied=2 same=3 stale=4 discarded=5 gap=false failed=false');
    });

    test('sha256 من crypto بيتطابق مع مفتاح النطاق', () {
      // نفس حساب سطر 117-120 مكتوب هنا بشكل مستقل
      final sorted = ['B1', 'B2'];
      final expected = sha256
          .convert(utf8.encode(jsonEncode(['u1', 'C1', 'admin', sorted, 'p1'])))
          .toString();
      expect(
          StagedChanges.scopeKey(
              uid: 'u1',
              company: 'C1',
              role: 'admin',
              branches: ['B2', 'B1'],
              permissionSignature: 'p1'),
          expected);
    });
  });
}
