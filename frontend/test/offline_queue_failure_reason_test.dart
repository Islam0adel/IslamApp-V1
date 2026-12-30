// اختبارات: سبب الفشل وتباعد المحاولات وإرجاع الصف بعد رفض الحذف
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:islam_app/services/offline_write_queue.dart';

class RecordingAdapter extends QueueSectionAdapter {
  @override
  final String section;
  RecordingAdapter(this.section);

  String behavior = 'retry';
  String retryReason = 'تعذّر الوصول للخادم. تحقق من الاتصال بالإنترنت ثم أعد المحاولة.';
  int uploads = 0;
  final List<Map<String, dynamic>> rejectedOps = [];

  @override
  Future<QueueUploadResult> upload(Map<String, dynamic> op) async {
    uploads++;
    if (behavior == 'retry') return QueueUploadResult.retry(retryReason);
    if (behavior == 'server') {
      return QueueUploadResult.retry('خطأ خادم مؤقت (HTTP 500)',
          serverSide: true);
    }
    if (behavior == 'reject') return const QueueUploadResult.rejected('رفض الخادم: سبب');
    return const QueueUploadResult.ok();
  }

  @override
  Future<void> onRejected(String key, Map<String, dynamic> op) async {
    rejectedOps.add({'key': key, 'action': op['action']});
  }
}

void main() {
  late Directory dir;
  late RecordingAdapter adapter;
  final q = OfflineWriteQueue.instance;

  Map<String, dynamic> doc(String id, [int serial = 1]) =>
      {'doc_id': id, 'serial': serial, 'total': 100};

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('queue_reason_test');
    Hive.init(dir.path);
    OfflineWriteQueue.uidOverrideForTest = () => 'uid-1';
    q.forceNextDrain = false;
    adapter = RecordingAdapter('purchases');
    await Hive.openBox(adapter.boxName);
  });

  tearDown(() async {
    OfflineWriteQueue.uidOverrideForTest = null;
    q.forceNextDrain = false;
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('فشل شبكة: السبب وعدد المحاولات بيتسجلوا وبلا تباعد', () async {
    await q.enqueueSave(adapter, key: 'd1', companyCode: 'C1', data: doc('d1'));
    await q.syncPending(adapter, 'C1');

    final op = Hive.box(adapter.boxName).get('d1') as Map;
    expect(q.pendingCount(adapter, 'C1'), 1, reason: 'ما بتتحذفش');
    expect(op['blocked_conflict'], isNot(true), reason: 'مش رفض نهائي');
    expect(op['last_error'], adapter.retryReason);
    expect(op['attempts'], 1);
    expect(op['next_attempt_at'], isNull,
        reason: 'مشكلة شبكة: أول ما الاتصال يرجع نرفع فورًا');

    // رجوع الاتصال: نفس الدورة بترفع فورًا
    adapter.behavior = 'ok';
    await q.syncPending(adapter, 'C1');
    expect(adapter.uploads, 2);
    expect(q.pendingCount(adapter, 'C1'), 0);
  });

  test('خطأ خادم: تباعد يمنع الرفع الفوري والزر اليدوي يتجاوزه', () async {
    adapter.behavior = 'server';
    await q.enqueueSave(adapter, key: 'd1', companyCode: 'C1', data: doc('d1'));
    await q.syncPending(adapter, 'C1');
    expect(adapter.uploads, 1);

    final op = Hive.box(adapter.boxName).get('d1') as Map;
    expect(op['attempts'], 1);
    final next = DateTime.parse(op['next_attempt_at'].toString());
    expect(next.isAfter(DateTime.now().toUtc()), isTrue);

    await q.syncPending(adapter, 'C1');
    expect(adapter.uploads, 1, reason: 'داخل فترة التباعد');

    q.forceNextDrain = true;
    await q.syncPending(adapter, 'C1');
    expect(adapter.uploads, 2, reason: 'الإعادة اليدوية تتجاوز التباعد');
    expect((Hive.box(adapter.boxName).get('d1') as Map)['attempts'], 2);
  });

  test('عدّاد المحاولات بيكبر والتباعد بيتقفل عند ٥ دقائق', () async {
    adapter.behavior = 'server';
    await q.enqueueSave(adapter, key: 'd1', companyCode: 'C1', data: doc('d1'));
    for (var i = 0; i < 8; i++) {
      q.forceNextDrain = true;
      await q.syncPending(adapter, 'C1');
    }
    final op = Hive.box(adapter.boxName).get('d1') as Map;
    expect(op['attempts'], 8);
    final gap = DateTime.parse(op['next_attempt_at'].toString())
        .difference(DateTime.now().toUtc());
    expect(gap.inMinutes, lessThanOrEqualTo(5));
    expect(q.pendingCount(adapter, 'C1'), 1);
  });

  test('رفض الحذف بينادي onRejected عشان الصف المحلي يرجع', () async {
    adapter.behavior = 'reject';
    await q.enqueueDelete(adapter, key: 'd7', companyCode: 'C1');
    await q.syncPending(adapter, 'C1');
    expect(adapter.rejectedOps.length, 1);
    expect(adapter.rejectedOps.first['key'], 'd7');
    expect(adapter.rejectedOps.first['action'], 'delete');
  });

  test('الرفض النهائي بينادي onRejected والقسم هو اللي بيقرر', () async {
    adapter.behavior = 'reject';
    await q.enqueueSave(adapter, key: 'd8', companyCode: 'C1', data: doc('d8'));
    await q.syncPending(adapter, 'C1');
    expect(adapter.rejectedOps.length, 1);
    expect(adapter.rejectedOps.first['action'], 'save');
  });

  test('إعادة المحاولة اليدوية للمرفوضة بتمسح العدّاد والتباعد', () async {
    adapter.behavior = 'server';
    await q.enqueueSave(adapter, key: 'd1', companyCode: 'C1', data: doc('d1'));
    await q.syncPending(adapter, 'C1');
    expect((Hive.box(adapter.boxName).get('d1') as Map)['attempts'], 1);

    adapter.behavior = 'reject';
    q.forceNextDrain = true;
    await q.syncPending(adapter, 'C1');
    expect(q.rejectedOps(adapter, 'C1').length, 1);

    await q.retryRejected(adapter, 'd1');
    final op = Hive.box(adapter.boxName).get('d1') as Map;
    expect(op['blocked_conflict'], isNot(true));
    expect(op['attempts'], isNull);
    expect(op['next_attempt_at'], isNull);

    adapter.behavior = 'ok';
    await q.syncPending(adapter, 'C1');
    expect(q.pendingCount(adapter, 'C1'), 0);
  });

  test('حفظ جديد لنفس المفتاح بيبدأ محاولة جديدة بلا تباعد', () async {
    await q.enqueueSave(adapter, key: 'd1', companyCode: 'C1', data: doc('d1'));
    await q.syncPending(adapter, 'C1');
    expect((Hive.box(adapter.boxName).get('d1') as Map)['attempts'], 1);

    await q.enqueueSave(adapter, key: 'd1', companyCode: 'C1', data: doc('d1', 2));
    final fresh = Hive.box(adapter.boxName).get('d1') as Map;
    expect(fresh['attempts'], isNull);
    expect(fresh['next_attempt_at'], isNull);
    expect(fresh['last_error'], isNull);

    adapter.behavior = 'ok';
    await q.syncPending(adapter, 'C1');
    expect(q.pendingCount(adapter, 'C1'), 0);
  });
}
