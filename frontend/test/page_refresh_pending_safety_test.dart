// اختبار حقيقي: زر التحديث لا يمسح أي عملية معلّقة، والعملية تفضل قابلة للرفع.
// بيئة معزولة: Hive مؤقت + محوّل وهمي + لا شبكة (فشل التحديث متوقع).
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:islam_app/services/offline_write_queue.dart';
import 'package:islam_app/services/page_refresh_service.dart';

class FakeAdapter extends QueueSectionAdapter {
  @override
  final String section;
  FakeAdapter(this.section);

  final List<String> uploaded = [];

  @override
  Future<QueueUploadResult> upload(Map<String, dynamic> op) async {
    uploaded.add((op['data'] as Map)['doc_id'].toString());
    return const QueueUploadResult.ok();
  }
}

void main() {
  late Directory dir;
  late FakeAdapter adapter;
  final q = OfflineWriteQueue.instance;

  Map<String, dynamic> doc(String id) =>
      {'doc_id': id, 'serial': 1, 'total_amount': 200.0, 'supplier_name': 'مورد'};

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('refresh_test');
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

  test('تحديث الصفحة أثناء وجود عملية معلّقة: العملية تبقى وتُرفع بعدها',
      () async {
    await q.enqueueSave(adapter,
        key: 'd1', companyCode: 'C1', data: doc('d1'));
    expect(q.pendingCount(adapter, 'C1'), 1);

    final box = Hive.box(adapter.boxName);
    final before = Map<String, dynamic>.from(box.get('d1') as Map);

    // التحديث: هيحاول يجيب من السيرفر. مفيش شبكة في الاختبار → يفشل بأمان.
    final result = await PageRefreshService.refresh(
        companyCode: 'C1', section: 'purchases');
    expect(result.ok, isFalse, reason: 'بدون شبكة التحديث لا ينجح');

    expect(q.pendingCount(adapter, 'C1'), 1);
    final after = Map<String, dynamic>.from(box.get('d1') as Map);
    expect(after['revision'], before['revision']);
    expect(after['user_uid'], before['user_uid']);
    expect(after['discarded'], isNot(true));
    expect(after['blocked_conflict'], isNot(true));

    // ولسه قابلة للرفع: لما الشبكة ترجع تُرفع وتخرج من الطابور
    await q.syncPending(adapter, 'C1');
    expect(adapter.uploaded, ['d1']);
    expect(q.pendingCount(adapter, 'C1'), 0);
  });

  test('التحديث لقسم غير مدعوم لا يفعل شيئًا', () async {
    final result = await PageRefreshService.refresh(
        companyCode: 'C1', section: 'reports');
    expect(result.status, RefreshStatus.unsupported);
  });
}
