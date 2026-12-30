// تجاهل عملية مشتريات معلّقة: تتشال من الانتظار وما تت رفعش تاني.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:islam_app/services/offline_write_queue.dart';

class _CountingAdapter extends QueueSectionAdapter {
  @override
  final String section = 'purchases';
  int uploads = 0;

  @override
  Future<QueueUploadResult> upload(Map<String, dynamic> op) async {
    uploads++;
    return const QueueUploadResult.ok();
  }
}

void main() {
  late Directory dir;
  late _CountingAdapter adapter;
  final q = OfflineWriteQueue.instance;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('discard_pending_test');
    Hive.init(dir.path);
    OfflineWriteQueue.uidOverrideForTest = () => 'uid-1';
    q.forceNextDrain = false;
    adapter = _CountingAdapter();
    await Hive.openBox(adapter.boxName);
  });

  tearDown(() async {
    OfflineWriteQueue.uidOverrideForTest = null;
    await Hive.close();
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('العملية المتجاهلة ما بتترفعش وما بتتحسبش في الانتظار', () async {
    await q.enqueueSave(
      adapter,
      key: 'doc-103',
      companyCode: 'C1',
      data: {'doc_id': 'doc-103', 'serial': 78, 'total': 100869.8},
    );
    expect(q.pendingCount(adapter, 'C1'), 1);

    await q.discard(adapter, 'doc-103');
    expect(q.pendingCount(adapter, 'C1'), 0,
        reason: 'المتجاهلة ما تتحسبش في الانتظار');

    await q.syncPending(adapter, 'C1');
    expect(adapter.uploads, 0, reason: 'المتجاهلة ما تترفعش أبدًا');
  });
}
