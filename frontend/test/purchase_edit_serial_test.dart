// اختبارات: تعديل إذن مشتريات — الرقم المؤقت للسجل المحلي، وإيصال الرفع
// بيثبّت الرقم الرسمي على الصف المحلي (ما بيتكتبش فوقه برقم قديم).
import 'dart:convert';
import 'dart:io';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:islam_app/models/supplier_transaction_model.dart';
import 'package:islam_app/services/permissions_service.dart';
import 'package:islam_app/services/supplier_service.dart';

import 'commercial_queue_regression_test.dart' as f;

String mode = 'ok';
int serverSerial = 7;
final List<Map<String, dynamic>> sentBodies = [];

Future<http.Response> handle(http.Request r) async {
  if (mode == 'offline') throw const SocketException('offline');
  Map<String, dynamic> b = {};
  try {
    b = jsonDecode(r.body) as Map<String, dynamic>;
  } catch (_) {}
  sentBodies.add(b);
  final rec = {
    ...b,
    'doc_id': '5',
    'serial': serverSerial,
    'updated_at': '2026-12-30T00:00:01Z',
    'is_deleted': false,
  };
  return http.Response(
    jsonEncode({
      'status': 'success',
      'doc_id': '5',
      'serial': serverSerial,
      'updated_at': '2026-12-30T00:00:01Z',
      'record': rec,
    }),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );
}

SupplierTransactionModel purchase({String? docId, int serial = 0, double price = 10}) {
  return SupplierTransactionModel(
    companyCode: 'C1',
    branchCode: 'B1',
    storeCode: 'S1',
    serial: serial,
    date: '2026-12-30',
    supplierName: 'مورد',
    paymentMethod: 'نقدي',
    treasury: 'الرئيسية',
    items: [SupplierItem(code: 'P1', name: 'صنف', quantity: 2, price: price)],
    docId: docId,
  );
}

Map<String, dynamic>? localRow(String docId) {
  final box = Hive.box('supplier_box');
  for (final key in box.keys) {
    final raw = box.get(key);
    if (raw is! List) continue;
    for (final item in raw) {
      if (item is Map && item['doc_id']?.toString() == docId) {
        return Map<String, dynamic>.from(item);
      }
    }
  }
  return null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = f.FakeCore();
  FirebaseAuthPlatform.instance = f.FakeAuth();

  setUp(() async {
    PermissionsService().debugSetPermissionsForTest(
        {'صلاحيات عامة': {'العمل أوفلاين': true}},
        role: 'employee', loaded: true, companyPolicyActive: true);
    SharedPreferences.setMockInitialValues({'company_code': 'C1'});
    await Hive.close();
    final d = Directory.systemTemp.createTempSync('p_edit_');
    Hive.init(d.path);
    for (final n in [
      'supplier_box',
      'coding_box',
      'purchases_pending_box',
    ]) {
      await Hive.openBox(n);
    }
    await Hive.box('coding_box').put('C1_items', [
      {'code': 'P1', 'name': 'صنف'}
    ]);
    f.currentUid = 'uid-A';
    mode = 'ok';
    serverSerial = 7;
    sentBodies.clear();
  });

  test('تعديل إذن لسه ما اترفعش: يتبعت client_ref وserial = 0', () async {
    await http.runWithClient(() async {
      // ١) حفظ جديد والسيرفر مش متاح: العملية تفضل معلقة بمرجع محلي
      mode = 'offline';
      await SupplierService().saveSupplierTransaction(purchase());
      await Future<void>.delayed(const Duration(milliseconds: 300));

      final pending = Hive.box('purchases_pending_box');
      expect(pending.length, 1, reason: 'العملية لسه في الطابور');
      final localRef =
          (pending.get(pending.keys.first) as Map)['data']['doc_id'].toString();
      expect(localRef.startsWith('local-'), isTrue);

      // ٢) المستخدم عدّل نفس الإذن قبل ما يترفع
      mode = 'ok';
      final row = localRow(localRef)!;
      await SupplierService().saveSupplierTransaction(purchase(
        docId: localRef,
        serial: int.tryParse(row['serial'].toString()) ?? 0,
        price: 25,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }, () => MockClient(handle));

    final edit = sentBodies.last;
    expect(edit['serial'], 0,
        reason: 'الخادم هو اللي يخصص الرقم، مش رقم محلي ثابت');
    expect(edit['client_ref'], isNotNull);
    expect(edit['doc_id'], isNull);
    expect(edit['total_amount'], 50, reason: 'بيانات التعديل الجديدة وصلت');
  });

  test('إيصال الرفع بيثبّت الرقم الرسمي على الصف المحلي', () async {
    await http.runWithClient(() async {
      await SupplierService().saveSupplierTransaction(purchase());
      await Future<void>.delayed(const Duration(milliseconds: 300));

      final row = localRow('5')!;
      expect(row['serial'], 7, reason: 'الرقم الرسمي من إيصال الرفع');
      expect(row['sync_status'], 'synced');

      // تعديل الإذن الموجود، والسيرفر بيرد برقم رسمي جديد
      serverSerial = 9;
      await SupplierService().saveSupplierTransaction(
          purchase(docId: '5', serial: 7, price: 30));
      await Future<void>.delayed(const Duration(milliseconds: 400));

      final edited = localRow('5')!;
      expect(edited['serial'], 9,
          reason: 'الإيصال هو المرجع، ما يتكتبش فوقه رقم قديم');
      expect(edited['sync_status'], 'synced');
    }, () => MockClient(handle));

    expect(Hive.box('purchases_pending_box').length, 0,
        reason: 'مافيش عمليات معلقة بعد الإيصال');
  });
}
