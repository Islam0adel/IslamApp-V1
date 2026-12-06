// اختبارات صورة المخزون: إصدار وفرق وتأكيد دوري
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'commercial_queue_regression_test.dart' as fake;
import 'package:islam_app/services/cache_partitions.dart';
import 'package:islam_app/services/stock_snapshot_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;

  setUpAll(() async {
    FirebasePlatform.instance = fake.FakeCore();
    FirebaseAuthPlatform.instance = fake.FakeAuth();
    dir = Directory.systemTemp.createTempSync('snapshot_');
    Hive.init(dir.path);
    SharedPreferences.setMockInitialValues({'company_code': 'C1'});
    CachePartitions.enable();
    await CachePartitions.activate('uid-A', 'C1');
  });

  tearDownAll(() async {
    CachePartitions.suspend();
    await Hive.close();
    dir.deleteSync(recursive: true);
  });

  test('الصورة تتحفظ وتُقرأ بنفس الإصدار، وتضيع لما الإصدار يتغير', () async {
    final box = CachePartitions.box('inventory_box');
    await box.clear();
    await box.put('C1_1', [
      {'doc_id': 'd1', 'updated_at': '2026-12-06T08:00:00Z'}
    ]);
    final version1 = await StockSnapshot.versionFor('C1');
    final day = DateTime(2026, 12, 6);
    await StockSnapshot.save(
      companyCode: 'C1',
      branchCode: 'B1',
      storeCode: 'S1',
      toDate: day,
      version: version1,
      items: [
        {'code': 'P1', 'quantity': 5.0}
      ],
    );
    final hit = await StockSnapshot.load(
      companyCode: 'C1',
      branchCode: 'B1',
      storeCode: 'S1',
      toDate: day,
      version: version1,
    );
    expect(hit, isNotNull);
    expect(hit!.first['code'], 'P1');

    // حركة جديدة → إصدار مختلف → الصورة القديمة ما تُستخدمش
    await box.put('C1_1', [
      {'doc_id': 'd1', 'updated_at': '2026-12-06T09:00:00Z'},
      {'doc_id': 'd2', 'updated_at': '2026-12-06T09:00:00Z'},
    ]);
    final version2 = await StockSnapshot.versionFor('C1');
    expect(version2, isNot(version1));
    final miss = await StockSnapshot.load(
      companyCode: 'C1',
      branchCode: 'B1',
      storeCode: 'S1',
      toDate: day,
      version: version2,
    );
    expect(miss, isNull);
  });

  test('التأكيد الدوري: الصورة أقدم من ٢٤ ساعة ما تُستخدمش', () async {
    final version = await StockSnapshot.versionFor('C1');
    final day = DateTime(2026, 12, 6);
    await StockSnapshot.save(
      companyCode: 'C1',
      branchCode: 'B1',
      storeCode: 'S2',
      toDate: day,
      version: version,
      items: [
        {'code': 'P2', 'quantity': 1.0}
      ],
    );
    final stale = await StockSnapshot.load(
      companyCode: 'C1',
      branchCode: 'B1',
      storeCode: 'S2',
      toDate: day,
      version: version,
      now: DateTime.now().add(const Duration(hours: 25)),
    );
    expect(stale, isNull);
  });
}
