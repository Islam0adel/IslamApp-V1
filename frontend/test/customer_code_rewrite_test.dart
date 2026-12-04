// إعادة ترقيم كود عميل اتضاف أوفلاين: المراجع المعلقة بس بتتصلح.
// (1) عملية مبيعات معلقة في الطابور بتشاور على العميل القديم → بتتحول للجديد.
// (2) سجل محلي لسه معلّق (sync_status=pending) → بيتحول.
// (3) سجل محلي اترفع خلاص (synced) → ما بيتلمسش.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:islam_app/services/cache_partitions.dart';
import 'package:islam_app/services/coding_service.dart';
import 'package:islam_app/services/offline_write_queue.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('customer_rewrite_test');
    Hive.init(dir.path);
    CachePartitions.uidOverrideForTest = () => 'uid-1';
    OfflineWriteQueue.uidOverrideForTest = () => 'uid-1';
    for (final name in [
      'commercial_pending_box',
      'sales_box',
      'sales_returns_box',
      'customer_payments_box',
      'coding_box',
    ]) {
      await Hive.openBox(name);
    }
  });

  tearDown(() async {
    CachePartitions.uidOverrideForTest = null;
    OfflineWriteQueue.uidOverrideForTest = null;
    await Hive.close();
  });

  test('pending references move to the new customer code, synced ones do not',
      () async {
    final pending = Hive.box('commercial_pending_box');
    await pending.put('sales:s1', {
      'action': 'save',
      'company_code': 'C1',
      'data': {'id': 's1', 'company_code': 'C1', 'customer_code': '7'},
    });
    await pending.put('sales:s2', {
      'action': 'save',
      'company_code': 'C1',
      'data': {'id': 's2', 'company_code': 'C1', 'customer_code': '9'},
    });

    final sales = Hive.box('sales_box');
    await sales.put('C1_B1', [
      {'id': 's1', 'company_code': 'C1', 'customer_code': '7', 'sync_status': 'pending'},
      {'id': 's0', 'company_code': 'C1', 'customer_code': '7', 'sync_status': 'synced'},
    ]);

    await CodingService().rewritePendingCustomerCode('C1', '7', '8');

    expect((pending.get('sales:s1')['data'] as Map)['customer_code'], '8');
    expect((pending.get('sales:s2')['data'] as Map)['customer_code'], '9');
    final rows = (sales.get('C1_B1') as List).cast<Map>();
    expect(rows.firstWhere((r) => r['id'] == 's1')['customer_code'], '8');
    expect(rows.firstWhere((r) => r['id'] == 's0')['customer_code'], '7');
  });
}
