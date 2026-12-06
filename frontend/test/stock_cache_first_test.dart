
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:islam_app/models/inventory_model.dart';
import 'package:islam_app/services/stock_balance_service.dart';
import 'commercial_queue_regression_test.dart' as f;

// مقارنة مساري الحساب على نفس البيانات:
//  - الصناديق الحية (sales/returns/transfers) لما liveBoxesCover=true
//  - صندوق المشتقات commercial_stock_events_box لما liveBoxesCover=false
// ولازم الأرقام تكون متطابقة بالحرف، من غير أي طلب شبكة.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = f.FakeCore();
  FirebaseAuthPlatform.instance = f.FakeAuth();
  late Directory dir;
  const names = [
    'inventory_box',
    'supplier_box',
    'coding_box',
    'sales_box',
    'sales_returns_box',
    'stock_transfers_box',
    'commercial_stock_events_box',
    'commercial_pending_box'
  ];
  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('stock_cache_first_');
    Hive.init(dir.path);
    for (final n in names) {
      await Hive.openBox(n);
    }
  });
  tearDownAll(() async {
    await Hive.close();
    dir.deleteSync(recursive: true);
  });

  Map<String, dynamic> rec(String id, String store, String date, double qty,
          {String company = 'C1', bool deleted = false}) =>
      {
        'id': id,
        'company_code': company,
        'branch_code': 'B1',
        'store_code': store,
        'date': date,
        'sync_status': 'synced',
        'is_deleted': deleted,
        'items': [
          {'code': 'P1', 'quantity': qty}
        ],
      };

  Map<String, dynamic> event(String type, String id, String store,
          String date, double qty) =>
      {
        'id': id,
        'company_code': 'C1',
        'branch_code': 'B1',
        'store_code': store,
        'date': date,
        'event_type': type,
        'positive': type == 'return' || type == 'transfer_in',
        'items': [
          {'code': 'P1', 'quantity': qty}
        ],
      };

  setUp(() async {
    for (final n in names) {
      await Hive.box(n).clear();
    }
    await Hive.box('inventory_box').put('opening', [
      InventoryModel(
        companyCode: 'C1',
        branchCode: 'B1',
        storeCode: 'S1',
        date: '2026-11-20',
        docId: 'opening',
        items: [InventoryItem(code: 'P1', name: 'product', quantity: 10)],
      ).toMap()
    ]);
    // بيانات حية: بيع 2، بيع تاني 1، مرتجع 4، بيع محذوف (يتجاهل)،
    // بيع شركة تانية (يتجاهل)، تحويل 3 من S1 إلى S2
    await Hive.box('sales_box').put('C1_B1_day', [
      rec('s1', 'S1', '2026-11-21', 2),
      rec('s2', 'S1', '2026-11-22', 1),
      rec('s3', 'S1', '2026-11-21', 9, deleted: true),
      rec('x1', 'S1', '2026-11-21', 7, company: 'C2'),
    ]);
    await Hive.box('sales_returns_box')
        .put('C1_B1_day', [rec('r1', 'S1', '2026-11-21', 4)]);
    await Hive.box('stock_transfers_box').put('C1_B1_day', [
      {
        ...rec('t1', 'S1', '2026-11-21', 3),
        'from_branch_code': 'B1',
        'from_store_code': 'S1',
        'to_branch_code': 'B1',
        'to_store_code': 'S2',
      }
    ]);
  });

  // نفس البيانات بالشكل اللي الـendpoint بيرجّعه (مشتقات)
  List<Map<String, dynamic>> derived() => [
        event('sale', 's1', 'S1', '2026-11-21', 2),
        event('sale', 's2', 'S1', '2026-11-22', 1),
        event('return', 'r1', 'S1', '2026-11-21', 4),
        event('transfer_out', 't1:transfer_out', 'S1', '2026-11-21', 3),
        event('transfer_in', 't1:transfer_in', 'S2', '2026-11-21', 3),
      ];

  Future<Map<String, double>> run(bool cover, String store, DateTime day,
      List<String> requests) async {
    return http.runWithClient(() async {
      final rows = await StockBalanceService.calculateBalances(
          companyCode: 'C1',
          branchCode: 'B1',
          storeCode: store,
          toDate: day,
          liveBoxesCover: cover);
      return {
        for (final r in rows) r['code'].toString(): (r['quantity'] as num).toDouble()
      };
    }, () => MockClient((r) async {
      requests.add(r.url.path);
      return http.Response('[]', 200);
    }));
  }

  test('الصناديق الحية وصندوق المشتقات بيدّوا نفس الأرقام ومن غير شبكة',
      () async {
    final requests = <String>[];
    for (final store in ['S1', 'S2']) {
      for (final day in [
        DateTime(2026, 11, 20),
        DateTime(2026, 11, 21),
        DateTime(2026, 11, 22),
        DateTime(2026, 11, 30)
      ]) {
        await Hive.box('commercial_stock_events_box').clear();
        final live = await run(true, store, day, requests);
        await Hive.box('commercial_stock_events_box').put('C1', derived());
        final fromDerived = await run(false, store, day, requests);
        expect(live, fromDerived, reason: '$store $day');
      }
    }
    // قيمة مرجعية: S1 يوم 22 = 10 - 2 - 1 + 4 - 3
    await Hive.box('commercial_stock_events_box').clear();
    expect((await run(true, 'S1', DateTime(2026, 11, 22), requests))['P1'], 8);
    expect(requests, isEmpty);
  });

  test('الصناديق الحية ليها الأولوية على لقطة مشتقات قديمة متبقية', () async {
    // لقطة قديمة بأرقام غلط: لو اتقرت هتغير النتيجة
    await Hive.box('commercial_stock_events_box')
        .put('C1', [event('sale', 'old', 'S1', '2026-11-21', 100)]);
    final requests = <String>[];
    final live = await run(true, 'S1', DateTime(2026, 11, 22), requests);
    expect(live['P1'], 8);
    // ومن غير الصناديق الحية (liveBoxesCover=false) اللقطة هي الأساس
    final stale = await run(false, 'S1', DateTime(2026, 11, 22), requests);
    expect(stale['P1'], -90);
    expect(requests, isEmpty);
  });

  test('أوفلاين: الحساب من الكاش بدون طلب وبيرجع الأرقام', () async {
    final rows = await http.runWithClient(
        () => StockBalanceService.calculateTotalWholesale(
            companyCode: 'C1',
            branchCode: 'B1',
            storeCode: 'S1',
            toDate: DateTime(2026, 11, 22)),
        () => MockClient((r) async => throw http.ClientException('offline')));
    expect(rows, isA<double>());
  });
}
