// اختبارات نواة طابور الكتابة — بيئة معزولة ببيانات وهمية
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:islam_app/services/offline_write_queue.dart';

class FakeAdapter extends QueueSectionAdapter {
  @override
  final String section;
  FakeAdapter(this.section);

  Map<String, String> behavior = {};
  List<String> uploadedOrder = [];

  @override
  Future<QueueUploadResult> upload(Map<String, dynamic> op) async {
    final key = (op['data'] as Map)['doc_id'].toString();
    uploadedOrder.add(key);
    switch (behavior[key] ?? 'ok') {
      case 'retry':
        return const QueueUploadResult.retry('شبكة');
      case 'reject':
        return const QueueUploadResult.rejected('رفض الخادم: سبب');
      default:
        return const QueueUploadResult.ok();
    }
  }
}

class EditingAdapter extends QueueSectionAdapter {
  @override
  final String section;
  EditingAdapter(this.section);
  int uploads = 0;

  @override
  Future<QueueUploadResult> upload(Map<String, dynamic> op) async {
    uploads++;
    // تعديل المستخدم أثناء الرفع: محتوى جديد + مراجعة أعلى
    await OfflineWriteQueue.instance.enqueueSave(this,
        key: 'd9', companyCode: 'C1', data: {'doc_id': 'd9', 'serial': 2});
    return const QueueUploadResult.ok();
  }
}

void main() {
  late Directory dir;
  late FakeAdapter adapter;
  final q = OfflineWriteQueue.instance;

  Map<String, dynamic> doc(String id, [int serial = 1]) =>
      {'doc_id': id, 'serial': serial, 'total': 100};

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('queue_test');
    Hive.init(dir.path);
    OfflineWriteQueue.uidOverrideForTest = () => 'uid-1';
    adapter = FakeAdapter('purchases');
    await Hive.openBox(adapter.boxName);
  });

  tearDown(() async {
    OfflineWriteQueue.uidOverrideForTest = null;
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('حفظ ثم دفع ناجح يزيل العملية', () async {
    await q.enqueueSave(adapter,
        key: 'd1', companyCode: 'C1', data: doc('d1'));
    expect(q.pendingCount(adapter, 'C1'), 1);
    await q.syncPending(adapter, 'C1');
    expect(q.pendingCount(adapter, 'C1'), 0);
    expect(adapter.uploadedOrder, ['d1']);
  });

  test('الحذف يكتسح حفظًا معلقًا لنفس المفتاح (الحذف يكسب)', () async {
    await q.enqueueSave(adapter,
        key: 'd1', companyCode: 'C1', data: doc('d1'));
    await q.enqueueDelete(adapter, key: 'd1', companyCode: 'C1');
    final box = Hive.box(adapter.boxName);
    expect(box.get('d1')['action'], 'delete');
    await q.syncPending(adapter, 'C1');
    expect(q.pendingCount(adapter, 'C1'), 0);
  });

  test('خطأ شبكة يبقي العملية لإعادة المحاولة', () async {
    adapter.behavior['d1'] = 'retry';
    await q.enqueueSave(adapter,
        key: 'd1', companyCode: 'C1', data: doc('d1'));
    await q.syncPending(adapter, 'C1');
    expect(q.pendingCount(adapter, 'C1'), 1);
    expect(Hive.box(adapter.boxName).get('d1')['blocked_conflict'],
        isNot(true));
  });

  test('رفض الخادم يعلّم blocked_conflict ويظهر في rejectedOps', () async {
    adapter.behavior['d1'] = 'reject';
    await q.enqueueSave(adapter,
        key: 'd1', companyCode: 'C1', data: doc('d1'));
    await q.syncPending(adapter, 'C1');
    expect(q.pendingCount(adapter, 'C1'), 1);
    final rejected = q.rejectedOps(adapter, 'C1');
    expect(rejected.length, 1);
    expect(rejected.first['last_error'], contains('رفض'));
    await q.syncPending(adapter, 'C1');
    expect(adapter.uploadedOrder.where((k) => k == 'd1').length, 1);
  });

  test('تجاهل المرفوضة يخرجها من العد والرفع', () async {
    adapter.behavior['d1'] = 'reject';
    await q.enqueueSave(adapter,
        key: 'd1', companyCode: 'C1', data: doc('d1'));
    await q.syncPending(adapter, 'C1');
    await q.discard(adapter, 'd1');
    expect(q.pendingCount(adapter, 'C1'), 0);
    expect(q.rejectedOps(adapter, 'C1'), isEmpty);
  });

  test('تعديل أثناء الرفع يحفظ المحتوى الأحدث (لقطة مطابقة)', () async {
    final editing = EditingAdapter('purchases');
    await q.enqueueSave(editing,
        key: 'd9', companyCode: 'C1', data: doc('d9', 1));
    await q.syncPending(editing, 'C1');
    expect(editing.uploads, 1);
    expect(Hive.box(editing.boxName).get('d9')['revision'], 2);
    expect(q.pendingCount(editing, 'C1'), 1);
  });

  test('عملية بلا هوية مالك لا تُرفع وتُعلّم ownership_unverified', () async {
    final box = Hive.box(adapter.boxName);
    await box.put('orphan', {
      'action': 'save',
      'data': doc('orphan'),
      'company_code': 'C1',
      'user_uid': '',
      'revision': 1,
      'enqueued_at': DateTime.now().toUtc().toIso8601String(),
      'blocked_conflict': false,
      'discarded': false,
    });
    await q.syncPending(adapter, 'C1');
    expect(box.get('orphan')['ownership_unverified'], true);
    expect(adapter.uploadedOrder, isNot(contains('orphan')));
  });
}
