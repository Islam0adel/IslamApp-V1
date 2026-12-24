// frontend/test/socket_cache_activation_inbound_test.dart
// يثبت أن رسالة السوكت التي تصل بعد تفعيل جلسة الكاش تتعالج وتوصل للصندوق،
// ولا تُرمى بسبب تغيّر جيل الكاش.
import 'dart:io';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:islam_app/services/cache_partitions.dart';
import 'package:islam_app/services/permissions_service.dart';
import 'package:islam_app/services/websocket_sync_service.dart';

import 'commercial_queue_regression_test.dart' as f;

String _inventoryMessage(String docId) =>
    '{"type":"inventory","action":"update","data":{'
    '"doc_id":"$docId","company_code":"C1","branch_code":"B1",'
    '"store_code":"S1","date":"2026-12-24","items":[]}}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('رسالة بعد تفعيل الكاش تتعالج وتوصل للصندوق، وبعد التعليق تُتخطّى',
      () async {
    FirebasePlatform.instance = f.FakeCore();
    FirebaseAuthPlatform.instance = f.FakeAuth();
    f.currentUid = 'uid-A';
    SharedPreferences.setMockInitialValues({'company_code': 'C1'});
    final dir = Directory.systemTemp.createTempSync('socket_activation_');
    Hive.init(dir.path);
    CachePartitions.enable();

    PermissionsService().debugSetPermissionsForTest(
        {'صلاحيات عامة': {'إظهار الإشعارات': true}},
        role: 'super_admin', loaded: true);

    final service = WebSocketSyncService();
    service.debugBindCompanyForTest('C1');
    await CachePartitions.activate('uid-A', 'C1');

    // الحالة الواقعية: السوكت اتصل قبل التفعيل، فجيله أقدم من جيل الكاش
    // (نفس الحساب والشركة — جيل الهوية ما اتغيّرش).
    service.debugSetIdentityEpochForTest(CachePartitions.identityEpoch);
    service.debugSetCacheGeneration(CachePartitions.generation - 1);
    expect(service.lastInboundAt, isNull);

    service.handleMessageForTest('{"type":"ping"}');

    // الرسالة عدّت البوابة ووصلت للمعالجة، وجيل السوكت اتزامن مع الكاش.
    expect(service.lastInboundAt, isNotNull,
        reason: 'رسالة وصلت بعد تفعيل الكاش لازم تتعالج مش تترمي');
    expect(service.debugCacheGeneration, CachePartitions.generation);

    // تعليق الجلسة: الكاش مش جاهز → الرسالة تُتخطّى (بدون أي سحب بيانات).
    final before = service.lastInboundAt;
    CachePartitions.suspend();
    service.debugSetCacheGeneration(CachePartitions.generation);
    service.handleMessageForTest(_inventoryMessage('doc-skipped'));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(service.lastInboundAt, before,
        reason: 'كاش مش جاهز: الرسالة متعالجتش لحد ما الجلسة تجهز');
    // الصندوق نفسه مقفول بعد التعليق (CachePartitions.box يرفض)، والرسالة
    // ما وصلتش للمعالجة أصلًا: مفيش سحب بيانات ومفيش كتابة.

    // رجوع الجلسة: رسالة بيانات بجيل سوكت قديم لازم توصل للصندوق فعلًا.
    await CachePartitions.activate('uid-A', 'C1');
    service.debugSetCacheGeneration(CachePartitions.generation - 1);
    service.handleMessageForTest(_inventoryMessage('doc-after-activate'));
    await Future<void>.delayed(const Duration(milliseconds: 400));

    final landed =
        CachePartitions.box('inventory_box').get('C1_B1_S1_2026-12-24');
    expect(landed, isNotNull, reason: 'رسالة بعد التفعيل لازم تكتب في الصندوق');
    expect((landed as List).any((e) => e is Map && e['doc_id'] == 'doc-after-activate'),
        isTrue);

    await Hive.close();
    dir.deleteSync(recursive: true);
  });
}
