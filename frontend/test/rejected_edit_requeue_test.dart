// اختبار حقيقي لمسار "تعديل عملية مرفوضة وإعادة رفعها".
// الحالات: (1) مرفوضة بسبب صنف غير موجود → تُعدَّل لصنف صحيح → تُقبل وتخرج من
// الطابور. (2) تُعدَّل ويرفضها الخادم تاني → ترجع للمرفوضات بالسبب الجديد.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:islam_app/services/offline_write_queue.dart';
import 'package:islam_app/services/page_refresh_service.dart';

class ScriptedAdapter extends QueueSectionAdapter {
  @override
  final String section;
  ScriptedAdapter(this.section);

  // يرجع سبب الرفض أو null لو مقبولة
  String? Function(Map<String, dynamic> op)? decide;
  final List<String> accepted = [];
  int uploads = 0;

  @override
  Future<QueueUploadResult> upload(Map<String, dynamic> op) async {
    uploads++;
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

  Map<String, dynamic> purchase(String itemCode) => {
        'doc_id': 'd1',
        'serial': 1,
        'company_code': 'C1',
        'branch_code': 'B1',
        'supplier_name': 'مورد تجريبي',
        'item_code': itemCode,
        'total_amount': 100.0,
      };

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('rejected_edit_test');
    Hive.init(dir.path);
    OfflineWriteQueue.uidOverrideForTest = () => 'uid-1';
    adapter = ScriptedAdapter('purchases');
    await Hive.openBox(adapter.boxName);
    // الخادم يرفض أي صنف غير IT1 بسبب واضح
    adapter.decide = (op) {
      final data = op['data'] as Map;
      return data['item_code'] == 'IT1' ? null : 'الصنف ${data['item_code']} غير موجود';
    };
  });

  tearDown(() async {
    OfflineWriteQueue.uidOverrideForTest = null;
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('مرفوضة بسبب صنف → تُعدَّل لصنف صحيح → تُقبل وتخرج من الطابور', () async {
    await q.enqueueSave(adapter,
        key: 'd1', companyCode: 'C1', data: purchase('MISSING'));
    await q.syncPending(adapter, 'C1');

    var rejected = q.rejectedOps(adapter, 'C1');
    expect(rejected.length, 1);
    expect(rejected.first['last_error'], contains('MISSING'));

    final box = Hive.box(adapter.boxName);
    final before = Map<String, dynamic>.from(box.get('d1') as Map);
    expect(before['blocked_conflict'], isTrue);

    // المستخدم يعدّل ويحفظ من نفس الشاشة (نفس المفتاح ونفس الهوية)
    await q.enqueueSave(adapter,
        key: 'd1', companyCode: 'C1', data: purchase('IT1'));

    // 1) سبب الرفض اتمسح والعملية رجعت معلّقة عادية
    expect(q.rejectedOps(adapter, 'C1'), isEmpty);
    final afterEdit = Map<String, dynamic>.from(box.get('d1') as Map);
    expect(afterEdit['blocked_conflict'], isFalse);
    expect(afterEdit['last_error'], isNull);
    expect(afterEdit['discarded'], isNot(true));

    // 2) نفس الهوية: نفس المفتاح ونفس doc_id ونفس الرقم التسلسلي
    expect(box.keys.toList(), ['d1']);
    expect((afterEdit['data'] as Map)['doc_id'], 'd1');
    expect((afterEdit['data'] as Map)['serial'], 1);

    // 3) مراجعة أعلى (مش استبدال بنسخة قديمة)
    expect(afterEdit['revision'],
        greaterThan((before['revision'] as num).toInt()));

    // 4) التحديث لا يمسحها
    final refresh =
        await PageRefreshService.refresh(companyCode: 'C1', section: 'purchases');
    expect(refresh.ok, isFalse);
    expect(q.pendingCount(adapter, 'C1'), 1);

    // 5) وبعد كده تُرفع وتُقبل وتخرج من الطابور
    await q.syncPending(adapter, 'C1');
    expect(adapter.accepted, ['d1']);
    expect(q.pendingCount(adapter, 'C1'), 0);
    expect(q.rejectedOps(adapter, 'C1'), isEmpty);
  });

  test('تُعدَّل ويرفضها الخادم تاني → ترجع للمرفوضات بالسبب الجديد', () async {
    await q.enqueueSave(adapter,
        key: 'd1', companyCode: 'C1', data: purchase('MISSING'));
    await q.syncPending(adapter, 'C1');
    expect(q.rejectedOps(adapter, 'C1').first['last_error'],
        contains('MISSING'));

    await q.enqueueSave(adapter,
        key: 'd1', companyCode: 'C1', data: purchase('BAD2'));
    expect(q.rejectedOps(adapter, 'C1'), isEmpty);
    await q.syncPending(adapter, 'C1');

    final again = q.rejectedOps(adapter, 'C1');
    expect(again.length, 1, reason: 'رجعت للمرفوضات بعد الرفض التاني');
    expect(again.first['last_error'], contains('BAD2'));
    expect(again.first['_key'], 'd1');
    expect(adapter.accepted, isEmpty);
  });
}
