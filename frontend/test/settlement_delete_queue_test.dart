// اختبارات: حذف التسويات بقى داخل الطابور (نداء DELETE + تصنيف النتيجة)
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:islam_app/services/offline_write_queue.dart';
import 'package:islam_app/services/supplier_settlement_service.dart';

import 'commercial_queue_regression_test.dart' as f;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = f.FakeCore();
  FirebaseAuthPlatform.instance = f.FakeAuth();

  setUp(() => f.currentUid = 'uid-A');

  final adapter = SettlementQueueAdapter(SupplierSettlementService());

  Map<String, dynamic> deleteOp(String docId) => {
        'action': 'delete',
        'company_code': 'C1',
        'user_uid': 'uid-A',
        'revision': 1,
        'data': {'doc_id': docId, 'company_code': 'C1', 'serial': 7},
      };

  // كل الحالات في نفس الجلسة (الطلب الوهمي مربوط بالزون الحالي)
  test('حذف التسوية: المسار وتصنيف كل نتيجة', () async {
    final cases = <int, String>{200: 'ok', 404: 'ok', 403: 'reject', 500: 'retry'};

    for (final entry in cases.entries) {
      final status = entry.key;
      final expected = entry.value;
      QueueUploadResult? result;
      http.Request? seen;

      await http.runWithClient(() async {
        result = await adapter.upload(deleteOp('42'));
      }, () => MockClient((r) async {
        seen = r;
        return http.Response('{"detail":"server said no"}', status);
      }));

      expect(seen, isNotNull, reason: 'لازم يبعت طلب فعلي (HTTP $status)');
      expect(seen!.method, 'DELETE');
      expect(seen!.url.path, endsWith('/supplier-settlement/delete/C1/42'));

      if (expected == 'ok') {
        expect(result!.ok, isTrue, reason: 'HTTP $status = نجاح');
      } else if (expected == 'retry') {
        expect(result!.ok, isFalse, reason: 'HTTP $status');
        expect(result!.retryable, isTrue, reason: 'HTTP $status = مؤقت');
      } else {
        expect(result!.ok, isFalse, reason: 'HTTP $status');
        expect(result!.retryable, isFalse, reason: 'HTTP $status = نهائي');
        expect(result!.error, contains('server said no'));
      }
    }
  });

  test('سجل لسه ما وصلش الخادم (local-) ما يتبعتش له حذف', () async {
    QueueUploadResult? result;
    http.Request? seen;
    await http.runWithClient(() async {
      result = await adapter.upload(deleteOp('local-1796753670345000-1'));
    }, () => MockClient((r) async {
      seen = r;
      return http.Response('{}', 200);
    }));
    expect(result!.ok, isTrue);
    expect(seen, isNull, reason: 'مفيش نداء شبكة أصلاً');
  });
}
