// اختبارات: إرجاع الصف المحلي بعد رفض السيرفر لحذف متفائل
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:islam_app/services/inventory_service.dart';
import 'package:islam_app/services/supplier_service.dart';
import 'package:islam_app/services/supplier_settlement_service.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('delete_restore_test');
    Hive.init(dir.path);
    await Hive.openBox('supplier_box');
    await Hive.openBox('supplier_settlement_box');
    await Hive.openBox('inventory_box');
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  Map<String, dynamic> row(String docId) => {
        'doc_id': docId,
        'company_code': 'C1',
        'branch_code': 'B1',
        'store_code': 'S1',
        'serial': 7,
        'date': '2026-12-29',
        'is_deleted': true,
        'sync_status': 'pending',
      };

  test('المشتريات: الصف المخفي بيرجع بعد رفض الحذف', () async {
    final box = Hive.box('supplier_box');
    await box.put('C1_B1_2026-12-29', [row('d1'), row('d2')]);

    await SupplierService().restoreRejectedDelete('d1');

    final list = (box.get('C1_B1_2026-12-29') as List).cast<Map>();
    final restored = list.firstWhere((e) => e['doc_id'] == 'd1');
    expect(restored['is_deleted'], false, reason: 'السجل لسه على الخادم');
    expect(restored['sync_status'], 'delete_rejected');
    final other = list.firstWhere((e) => e['doc_id'] == 'd2');
    expect(other['is_deleted'], true, reason: 'صف تاني ما يتغيّرش');
  });

  test('التسويات: الصف المخفي بيرجع بعد رفض الحذف', () async {
    final box = Hive.box('supplier_settlement_box');
    await box.put('C1_B1_2026-12-29', [row('s1')]);

    await SupplierSettlementService().restoreRejectedDelete('s1');

    final list = (box.get('C1_B1_2026-12-29') as List).cast<Map>();
    expect(list.single['is_deleted'], false);
    expect(list.single['sync_status'], 'delete_rejected');
  });

  test('الجرد: الصف اللي اتشال بيرجع في مفتاحه الصح', () async {
    final box = Hive.box('inventory_box');
    await InventoryService().restoreRejectedDelete(row('i1'));

    final list = (box.get('C1_B1_S1_2026-12-29') as List).cast<Map>();
    expect(list.length, 1);
    expect(list.single['doc_id'], 'i1');
    expect(list.single['is_deleted'], false);
    expect(list.single['sync_status'], 'delete_rejected');

    // الإرجاع مرتين ما يعملش صف مكرر
    await InventoryService().restoreRejectedDelete(row('i1'));
    final again = (box.get('C1_B1_S1_2026-12-29') as List).cast<Map>();
    expect(again.length, 1);
  });
}
