// اختبار الوحدة: الطابور يبعت معرّف العملية المحلي كـclient_ref بدل doc_id
// (الخادم بيرفض doc_id غير رقمي، والمرجع بيمنع تكرار السجل لو أُعيد الرفع).
// بيئة معزولة بلا شبكة حقيقية.
import 'dart:convert';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:islam_app/services/inventory_service.dart';
import 'package:islam_app/services/offline_write_queue.dart';
import 'package:islam_app/services/supplier_service.dart';
import 'package:islam_app/services/supplier_settlement_service.dart';

import 'commercial_queue_regression_test.dart' as f;

const localRef = 'local-1796753670345000-1';

Map<String, dynamic> _op(String docId, {bool provisional = true}) => {
      'action': 'save',
      'company_code': 'C1',
      'user_uid': 'uid-A',
      'revision': 1,
      'data': {
        'company_code': 'C1',
        'branch_code': 'B1',
        'doc_id': docId,
        'serial': 0,
        if (provisional) 'provisional_serial': true,
      },
    };

final _adapters = <String, QueueSectionAdapter>{
  'purchases': PurchasesQueueAdapter(SupplierService()),
  'inventory': InventoryQueueAdapter(InventoryService()),
  'settlements': SettlementQueueAdapter(SupplierSettlementService()),
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = f.FakeCore();
  FirebaseAuthPlatform.instance = f.FakeAuth();

  setUp(() => f.currentUid = 'uid-A');

  Future<Map<String, dynamic>> sentBody(
      QueueSectionAdapter adapter, Map<String, dynamic> op) async {
    Map<String, dynamic>? sent;
    await http.runWithClient(() async {
      await adapter.upload(op);
    }, () => MockClient((r) async {
      sent = jsonDecode(r.body) as Map<String, dynamic>;
      return http.Response('{"detail":"boom"}', 500);
    }));
    return sent!;
  }

  for (final entry in _adapters.entries) {
    test('${entry.key}: المعرّف المحلي يتبعت client_ref وdoc_id يبقى null', () async {
      final body = await sentBody(entry.value, _op(localRef));
      expect(body['client_ref'], localRef,
          reason: 'المرجع الثابت للعملية لازم يوصل للخادم');
      expect(body['doc_id'], isNull,
          reason: 'الخادم بيرفض doc_id غير رقمي، فمايوصلش خالص');
      expect(body['serial'], 0, reason: 'الرقم الرسمي بيتحدد على الخادم');
    });

    test('${entry.key}: السجل المرفوع قبل كده يفضل بيتبعت بـdoc_id الرقمي', () async {
      final body = await sentBody(entry.value, _op('42', provisional: false));
      expect(body['doc_id'], '42');
      expect(body.containsKey('client_ref'), isFalse,
          reason: 'مرجع العميل للسجلات الجديدة بس');
    });
  }
}
