// اختبار حقيقي لمسار "إعادة محاولة عملية مرفوضة كما هي".
// (1) الرفض يعلّمها blocked_conflict وتظهر في المرفوضات.
// (2) retryRejected يشيل علامة الرفض ويرفع الدورة فترجع معلّقة (مش مرفوضة).
// (3) لما الخادم يقبلها بعد كده تخرج من الطابور تمامًا.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:islam_app/services/offline_write_queue.dart';

class ScriptedAdapter extends QueueSectionAdapter {
  @override
  final String section;
  ScriptedAdapter(this.section);

  String? Function(Map<String, dynamic> op)? decide;
  final List<String> accepted = [];

  @override
  Future<QueueUploadResult> upload(Map<String, dynamic> op) async {
    final reason = decide?.call(op);
    if (reason != null) return QueueUploadResult.rejected(reason);
    accepted.add(((op['data'] as Map)['doc_id']).toString());
    return const QueueUploadResult.ok();
  }
}

void main() {
  late Directory dir;
  late ScriptedAdapter adapter;
  final q = OfflineWriteQueue.instance;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('offline_retry_test');
    Hive.init(dir.path);
    OfflineWriteQueue.uidOverrideForTest = () => 'uid-1';
    adapter = ScriptedAdapter('purchases');
    await Hive.openBox(adapter.boxName);
    adapter.decide = (_) => 'مرفوضة لأي سبب';
  });

  tearDown(() async {
    OfflineWriteQueue.uidOverrideForTest = null;
    await Hive.close();
  });

  test('rejected op goes back to pending on retry, then leaves when accepted',
      () async {
    await q.enqueueSave(adapter,
        key: 'd1', companyCode: 'C1', data: {'doc_id': 'd1'});
    await q.syncPending(adapter, 'C1');
    expect(q.rejectedOps(adapter, 'C1').length, 1);
    // المرفوضة تفضل موجودة في الصندوق، بس مش بتترفع تاني لحد ما تتعاد المحاولة
    expect(q.pendingCount(adapter, 'C1'), 1);

    await q.retryRejected(adapter, 'd1');
    expect(q.rejectedOps(adapter, 'C1').length, 0);
    expect(q.pendingCount(adapter, 'C1'), 1);

    adapter.decide = null;
    await q.syncPending(adapter, 'C1');
    expect(q.pendingCount(adapter, 'C1'), 0);
    expect(adapter.accepted, ['d1']);
  });

  test('retry on a non-rejected key changes nothing', () async {
    await q.enqueueSave(adapter,
        key: 'd2', companyCode: 'C1', data: {'doc_id': 'd2'});
    await q.retryRejected(adapter, 'd2');
    expect(q.pendingCount(adapter, 'C1'), 1);
    expect(q.rejectedOps(adapter, 'C1').length, 0);
  });
}
