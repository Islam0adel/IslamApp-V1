// اختبارات طبقة صندوق التغييرات المرحلية — lib/services/staged_inbox.dart
//
// معظم الملف ده لصق بين Firebase وIndexedDB والشبكة، فالتست هنا بيغطي اللي
// ليه قاعدة في الكود وممكن يتكسر من غير ما حد ياخد باله:
//   1) مفتاح النطاق (currentScopeKey): هو اللي بيقرر أي دفعات تخص الحساب ده،
//      وغلطه معناه دمج بيانات حساب تاني أو فقد بيانات الحساب نفسه.
//   2) بادئات الأقسام التجارية: لازم تطابق اللي في الـservice worker، وإلا
//      الدفعة بتتحفظ في مكان والبرنامج بيدور في مكان تاني.
//   3) إن الدمج بيتخطى من غير مستخدم، وبيتنفذ مرة واحدة (single flight).
//   4) إن الخادم لو مااتسألش، الدفعات تفضل مرحلية وماتتعرضش للمستخدم، وإنه
//      لو رفض أو نطاق القراءة اتغيّر، الدفعات بتترمي قبل ما تتعرض.
//   5) إن كل مداخل الدمج بتبلع الفشل — دي بتتنادى في بداية التشغيل.
//
// اللي مش مغطى هنا: منطق الدمج نفسه (مغطى بالكامل في staged_changes_test.dart
// على بدائل)، ومسار الدمج الكامل بعد موافقة الخادم (محتاج كورسور يومية محفوظ
// وصندوق Hive حقيقي)، ومسار الويب (staged-sync-page.js بلغة JS).
import 'dart:io';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:islam_app/services/permissions_service.dart';
import 'package:islam_app/services/staged_changes.dart';
import 'package:islam_app/services/staged_inbox.dart';
import 'package:islam_app/services/staged_inbox_stub.dart';

// بدائل Firebase الجاهزة في الريبو (uid ثابت + توكن وهمي)
import 'commercial_queue_regression_test.dart' as fx;

const company = 'C1';
const uid = 'uid-A';

Map<String, dynamic> stagedBatch(String key, {String id = 'b1'}) => {
      'id': id,
      'scopeKey': key,
      'sinceUsed': '2026-01-01T00:00:00',
      'to': '2026-01-01T00:10:00',
      'items': [
        {
          'id': 'j1',
          'serial': '1',
          'branch_code': 'B1',
          'updated_at': '2026-01-01T00:05:00',
        }
      ],
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = fx.FakeCore();
  FirebaseAuthPlatform.instance = fx.FakeAuth();

  late Directory dir;

  setUpAll(() {
    dir = Directory.systemTemp.createTempSync('staged_inbox_test_');
    Hive.init(dir.path);
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    StubStagedStore.reset();
    fx.currentUid = uid;
    if (!Hive.isBoxOpen('daily_transactions_box')) {
      await Hive.openBox('daily_transactions_box');
    }
    await Hive.box('daily_transactions_box').clear();
    PermissionsService().debugSetPermissionsForTest(
      {
        'المبيعات': {'إضافة': true},
      },
      role: 'admin',
      loaded: true,
      branches: ['B1', 'B2'],
    );
  });

  group('currentScopeKey — مفتاح نطاق الحساب', () {
    test('نفس الحقوق بترتيب فروع مختلف = نفس المفتاح', () {
      // الفروع بتترتب جوه StagedChanges.scopeKey (سطر 117)، فترتيبها مش فارق
      PermissionsService().debugSetPermissionsForTest(
          {
            'المبيعات': {'إضافة': true}
          },
          role: 'admin',
          branches: ['B2', 'B1']);
      final a = StagedInbox.currentScopeKey(uid, company);
      PermissionsService().debugSetPermissionsForTest(
          {
            'المبيعات': {'إضافة': true}
          },
          role: 'admin',
          branches: ['B1', 'B2']);
      expect(StagedInbox.currentScopeKey(uid, company), a);
    });

    test('تغيير الحساب أو الشركة أو الدور أو الفروع أو الصلاحيات = مفتاح جديد',
        () {
      PermissionsService().debugSetPermissionsForTest(
          {
            'المبيعات': {'إضافة': true}
          },
          role: 'admin',
          branches: ['B1']);
      final base = StagedInbox.currentScopeKey(uid, company);

      // سطر 139-148: المفتاح = uid + شركة + دور + فروع + توقيع الصلاحيات
      expect(StagedInbox.currentScopeKey('uid-B', company), isNot(base));
      expect(StagedInbox.currentScopeKey(uid, 'C2'), isNot(base));

      PermissionsService().debugSetPermissionsForTest(
          {
            'المبيعات': {'إضافة': true}
          },
          role: 'employee',
          branches: ['B1']);
      expect(StagedInbox.currentScopeKey(uid, company), isNot(base));

      PermissionsService().debugSetPermissionsForTest(
          {
            'المبيعات': {'إضافة': true}
          },
          role: 'admin',
          branches: ['B1', 'B9']);
      expect(StagedInbox.currentScopeKey(uid, company), isNot(base));

      PermissionsService().debugSetPermissionsForTest(
          {
            'المبيعات': {'إضافة': false}
          },
          role: 'admin',
          branches: ['B1']);
      expect(StagedInbox.currentScopeKey(uid, company), isNot(base));
    });

    test('المفتاح hex بطول 64 (sha256)', () {
      expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(
              StagedInbox.currentScopeKey(uid, company)),
          isTrue);
    });
  });

  group('commercialPrefix — بادئات الأقسام التجارية', () {
    test('مطابقة لعقد الـservice worker', () {
      // web/staged-sync-sw.js سطر 734: SS_CM = sales c1, returns c2,
      // customer-payments c3, transfers c4, hr-attendance c5, hr-vacations c6,
      // hr-adjustments c7, hr-settings c8. لو البادئة اتغيرت في طرف واحد بس،
      // الدفعة بتتحفظ تحت بادئة والبرنامج بيدور تحت بادئة تانية.
      expect(StagedInbox.commercialPrefix, {
        'sales': 'c1',
        'returns': 'c2',
        'customer-payments': 'c3',
        'transfers': 'c4',
        'hr-attendance': 'c5',
        'hr-vacations': 'c6',
        'hr-adjustments': 'c7',
        'hr-settings': 'c8',
      });
    });

    test('مفيش بادئين متساويين', () {
      final values = StagedInbox.commercialPrefix.values.toList();
      expect(values.toSet().length, values.length);
    });
  });

  group('وقت الدفعة عند حدود الصندوق', () {
    test('دفعة بدون لاحقة Z بتتقرأ UTC زي ما الـworker بيكتب بـZ', () {
      // أي كاتب غير الـworker (أو دفعة قديمة) ممكن تكتب بدون منطقة؛ القاعدة واحدة:
      // بدون لاحقة = UTC، مش توقيت جهاز المستخدم (القاهرة +02:00).
      final b = StagedBatch.fromJson(stagedBatch('k'));
      expect(b.sinceUsed.isUtc, isTrue);
      expect(b.to.isUtc, isTrue);
      expect(b.sinceUsed, DateTime.utc(2026, 1, 1));
      expect(b.to, DateTime.utc(2026, 1, 1, 0, 10));
    });
  });

  group('mergeDaily', () {
    // فحص اليومية بيعدي على AuthHttp.get، فالرد بنتحكم فيه من بره (مفيش شبكة)
    Future<void> mergeWith(int status, String body) => http.runWithClient(
          () => StagedInbox.mergeDaily(company),
          () => MockClient((_) async => http.Response(body, status)),
        );

    test('مفيش دفعات: "nothing staged" ومفيش أي صفوف بتتكتب', () async {
      await StagedInbox.mergeDaily(company);
      // سطر 220-223
      expect(StagedInbox.lastOutcome, 'nothing staged');
      expect(Hive.box('daily_transactions_box').isEmpty, isTrue);
    });

    test('مفيش مستخدم داخل: الدمج بيتخطى من غير ما يغيّر النتيجة', () async {
      fx.currentUid = '';
      StagedInbox.lastOutcome = 'sentinel';
      await StagedInbox.mergeDaily(company);
      // سطر 197-198
      expect(StagedInbox.lastOutcome, 'sentinel');
    });

    test('الخادم رفض (403): الدفعات بتترمي قبل ما تتعرض', () async {
      final key = StagedInbox.currentScopeKey(uid, company);
      StubStagedStore.batches['$key|b1'] = stagedBatch(key);
      await mergeWith(403, '{}');
      // سطر 253-258: الصلاحية اتسحبت = مفيش صف واحد بيتعرض
      expect(StagedInbox.lastOutcome,
          'access or scope changed, staged data dropped');
      expect(StubStagedStore.batches, isEmpty);
      expect(Hive.box('daily_transactions_box').isEmpty, isTrue);
    });

    test('نطاق القراءة اتغيّر عن آخر مزامنة: الدفعات بتترمي', () async {
      // البصمة المحفوظة من آخر مزامنة
      SharedPreferences.setMockInitialValues(
          {'last_sync_daily_${company}_v2scope': 'old-scope'});
      final key = StagedInbox.currentScopeKey(uid, company);
      StubStagedStore.batches['$key|b1'] = stagedBatch(key);
      await mergeWith(200, '{"scope":"new-scope"}');
      // سطر 376-384: بصمة مختلفة = نطاق قراءة تاني، فالبيانات القديمة ماتعرضش
      expect(StagedInbox.lastOutcome,
          'access or scope changed, staged data dropped');
      expect(StubStagedStore.batches, isEmpty);
    });

    test('الخادم مش متاح: الدفعة تفضل مرحلية ومفيش صفوف بتتعرض', () async {
      final key = StagedInbox.currentScopeKey(uid, company);
      StubStagedStore.batches['$key|b1'] = stagedBatch(key);
      await mergeWith(500, 'boom');
      // سطر 248-252: "verification not completed, data left staged"
      expect(StagedInbox.lastOutcome,
          'verification not completed, data left staged');
      expect(StubStagedStore.batches.containsKey('$key|b1'), isTrue);
      expect(Hive.box('daily_transactions_box').isEmpty, isTrue);
    });

    test('نداءين متزامنين = دمج واحد (single flight)', () async {
      final first = StagedInbox.mergeDaily(company);
      final second = StagedInbox.mergeDaily(company);
      // سطر 184-190: نداء تاني وهو شغال بيرجع نفس الـFuture
      expect(identical(first, second), isTrue);
      await first;
      final third = StagedInbox.mergeDaily(company);
      expect(identical(first, third), isFalse);
      await third;
    });
  });

  group('مداخل الدمج التانية', () {
    test('كلها بتخلص من غير ما ترمي وبتبلّغ "nothing staged"', () async {
      // دي بتتنادى في بداية التشغيل، وأي استثناء فيها بيوقف الإقلاع
      await StagedInbox.mergeTreasury(company);
      expect(StagedInbox.lastTreasuryOutcome, 'nothing staged');

      await StagedInbox.mergeCoding(company);
      expect(StagedInbox.lastCodingOutcome, 'nothing staged');

      await StagedInbox.mergeEmployees(company);
      expect(StagedInbox.lastEmployeesOutcome, 'nothing staged');

      await StagedInbox.mergeSupplier(company);
      expect(StagedInbox.lastSupplierOutcome, 'nothing staged');

      await StagedInbox.mergeInventory(company);
      expect(StagedInbox.lastInventoryOutcome, 'nothing staged');

      await StagedInbox.mergeSettlement(company);
      expect(StagedInbox.lastSettlementOutcome, 'nothing staged');

      await StagedInbox.mergeNotifications(company);
      expect(StagedInbox.lastNotificationsOutcome, 'nothing staged');

      await StagedInbox.mergeCommercial('sales', company);
      expect(StagedInbox.lastCommercialOutcome['sales'], 'nothing staged');

      // كل الأقسام التجارية بالترتيب من غير ما ترمي
      await StagedInbox.mergeAllCommercial(company);
    });

    test('مفيش حساب: peekStagedCount بيرجع -1 (يعني غير معروف)', () async {
      fx.currentUid = '';
      // سطر 158-168: -1 = اشتغل الدمج، مش "مفيش دفعات"
      expect(await StagedInbox.peekStagedCount(), -1);
    });
  });

  group('الحذف المؤكد', () {
    test('حذف حساب تاني بيرجع false ومايمسحش', () async {
      final key = StagedInbox.currentScopeKey(uid, company);
      StubStagedStore.batches['$key|b1'] = stagedBatch(key);
      // النطاق المنشور بتاع حساب مختلف
      StubStagedStore.scope = {
        'uid': 'uid-B',
        'company': company,
        'scopeKey': key,
      };
      // سطر 400-409: "drop staged bytes that belong to this uid + company only"
      expect(await StagedInbox.clearFor(uid, company), isFalse);
      expect(StubStagedStore.batches, isNotEmpty);
    });

    test('حذف نفس الحساب بيرجع true وبيمسح', () async {
      final key = StagedInbox.currentScopeKey(uid, company);
      StubStagedStore.batches['$key|b1'] = stagedBatch(key);
      StubStagedStore.scope = {
        'uid': uid,
        'company': company,
        'scopeKey': key,
      };
      expect(await StagedInbox.clearFor(uid, company), isTrue);
      expect(StubStagedStore.batches, isEmpty);
    });
  });
}
