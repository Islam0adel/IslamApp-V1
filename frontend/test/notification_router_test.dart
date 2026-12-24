// test/notification_router_test.dart
//
// Tests for lib/services/notification_router.dart: which section an incoming
// notification may open, and what happens when the user no longer has the right
// to it (lost section permission, branch outside the user's scope, deleted item,
// item that has not synced yet, missing company code).
//
// يغطي كمان فحص الفرع (_branchFromNotification / _branchAllowed) للأقسام
// اللي بتفتح صفحة سجل بفرع الإشعار مباشرة:
//   sales / sales_returns / customer_payments / stock_transfers
//
// فحص الفرع fail-closed: قائمة فروع مش محسوبة (null) = مفيش صلاحية فرع.
// و registration_requests له case في _canAccessSection بشرط canReviewUserRequests
// (سوبر أدمن، أو مدير عنده "الموافقة على طلب"/"رفض طلب") — نفس شرط الصفحة نفسها.
// والقسم بيتقص (trim) قبل المطابقة، والرسائل كلها consts في أول الكلاس.
//
// Scope note: only the guard/refusal paths are pumped here. An allowed section
// builds a real Dashboard/HR page that talks to the API, so those page
// constructions are deliberately NOT opened in a test.
//
// Real Hive on a temp dir, fake FirebaseAuth platform, mocked SharedPreferences.
// No network, no backend, no Firebase init.
import 'dart:io';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:islam_app/core/navigator_key.dart';
import 'package:islam_app/services/notification_router.dart';
import 'package:islam_app/services/permissions_service.dart';

import 'commercial_queue_regression_test.dart' as f;

// رسائل الرفض/التنبيه كما هي في lib/services/notification_router.dart
// (كلها consts في أول الكلاس، سطور 46-50)
const sectionDenied = 'ليس لديك صلاحية الوصول لهذا القسم'; // سطور 64-68
const branchDenied = 'ليس لديك صلاحية الوصول لهذا الفرع'; // سطور 91-96 و 122-126
const itemGone = 'هذا العنصر لم يعد متاحاً'; // سطور 106-109
const itemLoading = 'جاري تحميل العنصر'; // سطور 117-121
const noCompany = 'افتح التطبيق وسجّل الدخول'; // سطور 77-80

// كل الأقسام اللي _canAccessSection بتعرفها (سطور 307-342)
const routedSections = <String>[
  'daily',
  'purchases',
  'settlements',
  'coding',
  'inventory',
  'hr_attendance',
  'hr_vacations',
  'hr_adjustments',
  'hr_employees',
  'sales',
  'sales_returns',
  'customer_payments',
  'stock_transfers',
  'treasury_transfers',
  'registration_requests',
];

// الأقسام اللي بيفحص فيها فرع الإشعار مباشرة (NotificationRouter._branchFromNotification)
const branchFromNotification = <String>[
  'sales',
  'sales_returns',
  'customer_payments',
  'stock_transfers',
];

// صلاحية قسم "حركة الخزينة" (daily) زي ما canShowTreasury بيقراها
const dailyAllowed = <String, dynamic>{
  'صلاحيات عامة': {'إظهار حركة الخزينة': true},
};

// مفاتيح صلاحية الأقسام الأربعة اللي بتفتح صفحة سجل بفرع الإشعار
const sectionAllowed = <String, Map<String, dynamic>>{
  'sales': {
    'المبيعات': {'معاينة': true}
  },
  'sales_returns': {
    'المرتجعات': {'معاينة': true}
  },
  'customer_payments': {
    'حسابات العملاء': {'معاينة': true}
  },
  'stock_transfers': {
    'التحويلات المخزنية': {'معاينة': true}
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = f.FakeCore();
  FirebaseAuthPlatform.instance = f.FakeAuth();

  late Directory directory;

  setUp(() async {
    f.currentUid = 'uid-A';
    directory = Directory.systemTemp.createTempSync('notification_router_');
    Hive.init(directory.path);
    for (final name in const [
      'daily_transactions_box',
      'supplier_box',
      'supplier_settlement_box',
      'inventory_box',
      'notifications_box',
    ]) {
      await Hive.openBox(name);
    }
    SharedPreferences.setMockInitialValues({
      'company_code': 'C1',
      'user_name': 'مستخدم تجريبي',
      'selected_branch_code': 'all',
    });
  });

  tearDown(() async {
    await Hive.close();
    directory.deleteSync(recursive: true);
  });

  void rights(
    Map<String, dynamic> perms, {
    List<String> branches = const ['all'],
    bool loaded = true,
  }) {
    PermissionsService().debugSetPermissionsForTest(
      perms,
      role: 'employee',
      branches: branches,
      loaded: loaded,
    );
  }

  // Hive بيكتب على الملف بشكل حقيقي. جوه testWidgets الوقت وهمي والـawait على
  // كتابة ملف بيفضل معلّق للأبد، فلازم runAsync. من غيرها التست بيهنج.
  Future<void> seed(
          WidgetTester tester, String boxName, dynamic key, dynamic value) =>
      tester.runAsync(() => Hive.box(boxName).put(key, value));

  Future<void> pumpApp(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      navigatorKey: appNavigatorKey,
      home: const Scaffold(body: Text('home')),
    ));
  }

  // يعرض الـSnackBar ويكد أن نصه هو المتوقع
  Future<void> expectSnack(WidgetTester tester, String message) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text(message), findsOneWidget);
  }

  // يتأكد إن الإشعار عدّى فحص القسم وفحص الفرع من غير ما يتبني الصفحة الحقيقية.
  // الطريقة: بنسيب الميكروتاسك تشتغل (فحص الصلاحية + فحص الفرع بيحصلوا قبل أول
  // await حقيقي وبيرجعوا فوراً بالرسالة لو مرفوض)، وبعدين بنفك الشجرة قبل مهلة
  // الـ50ms (سطور 241-242)، فالـpush بيطلع من غير ما الصفحة تتبني (context.mounted=false).
  Future<void> expectNotRefused(
      WidgetTester tester, Map<String, dynamic> notification) async {
    var done = false;
    final pending = NotificationRouter.openNotification(notification)
        .whenComplete(() => done = true);
    await tester.pump();
    await tester.pump();
    // مفيش رفض: الرسائل مش موجودة، والـfuture لسه ما خلصش (واقف على مهلة الـ50ms)
    expect(find.byType(SnackBar), findsNothing);
    expect(find.text(sectionDenied), findsNothing);
    expect(find.text(branchDenied), findsNothing);
    expect(done, isFalse);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 60));
    await pending;
    // الوظيفة رجعت كاملة من غير ما تعرض أي رسالة رفض
    expect(done, isTrue);
    expect(find.byType(SnackBar), findsNothing);
  }

  // ⚠️ لازم يفضل أول تست في الملف: PermissionsService singleton وبيعتفظ بآخر
  // allowedBranches، و debugSetPermissionsForTest مش بيصفّرها لما متتمررش.
  testWidgets('allowedBranches == null معناها مفيش صلاحية فرع (fail-closed)',
      (tester) async {
    await pumpApp(tester);
    // بدون branches: نفس اللي بيحصل قبل ما الفروع تتحسب
    PermissionsService().debugSetPermissionsForTest(sectionAllowed['sales'],
        role: 'employee', loaded: true);
    expect(PermissionsService().allowedBranches, isNull);
    // سطور 260-264: _branchAllowed بترجع false لما allowed == null
    await NotificationRouter.openNotification(
        {'section': 'sales', 'branch_code': 'B9'});
    await expectSnack(tester, branchDenied);
    expect(find.text('home'), findsOneWidget);
  });

  // برضه قبل أي rights(): لازم الفروع تفضل null
  testWidgets('allowedBranches == null بترفض فرع السجل كمان (fail-closed)',
      (tester) async {
    await pumpApp(tester);
    PermissionsService().debugSetPermissionsForTest(dailyAllowed,
        role: 'employee', loaded: true);
    expect(PermissionsService().allowedBranches, isNull);
    await seed(tester, 'daily_transactions_box', '2026-12-08', [
      {
        'id': 'T1',
        'company_code': 'C1',
        'branch_code': 'B2',
        'date': '2026-12-08',
      }
    ]);
    await NotificationRouter.openNotification(
        {'section': 'daily', 'entity_id': 'T1', 'branch_code': 'B2'});
    // سطور 122-126: فحص فرع السجل بينادي نفس _branchAllowed
    await expectSnack(tester, branchDenied);
    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('لا يفعل شيئاً قبل تركيب الـnavigator', (tester) async {
    rights({});
    expect(appNavigatorKey.currentState, isNull); // سطور 56-57: يرجع فوراً
    await NotificationRouter.openNotification({'section': 'daily', 'entity_id': 'T1'});
    expect(appNavigatorKey.currentState, isNull);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('إشعار بدون قسم لا يفتح شيئاً', (tester) async {
    await pumpApp(tester);
    rights({});
    // سطور 61-62: section فاضي → return
    await NotificationRouter.openNotification({});
    await NotificationRouter.openNotification({'section': ''});
    await NotificationRouter.openNotification({'section': '   '});
    await tester.pump();
    expect(find.text('home'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  // فحص القسم بيحصل قبل فحص الفرع، فالأقسام الأربعة هنا بتترفض برسالة القسم
  // حتى وهي حاملة فرع مش مسموح (الترتيب مقصود ومغطى تحت في تستات الفرع).
  for (final section in routedSections) {
    testWidgets('القسم $section مرفوض لمستخدم مفيهوش الصلاحية', (tester) async {
      await pumpApp(tester);
      rights({}); // كل الصلاحيات false
      await NotificationRouter.openNotification(
          {'section': section, 'entity_id': 'X1', 'branch_code': 'B1'});
      // سطور 64-68: فحص الصلاحية قبل أي قراءة من Hive وقبل فحص الفرع
      await expectSnack(tester, sectionDenied);
      expect(find.text('home'), findsOneWidget);
    });
  }

  testWidgets('الصلاحيات غير المحمّلة ترفض كل الأقسام (fail-closed)', (tester) async {
    await pumpApp(tester);
    rights(dailyAllowed, loaded: false); // سطر 305: !ps.isLoaded → false
    await NotificationRouter.openNotification({'section': 'daily', 'entity_id': 'T1'});
    await expectSnack(tester, sectionDenied);
  });

  testWidgets('قسم غير معروف مرفوض', (tester) async {
    await pumpApp(tester);
    rights({});
    await NotificationRouter.openNotification({'section': 'unknown_section'});
    // سطور 340-341: default → false
    await expectSnack(tester, sectionDenied);
  });

  testWidgets('registration_requests مرفوض للموظف العادي', (tester) async {
    await pumpApp(tester);
    // سطور 336-339: canReviewUserRequests = سوبر أدمن أو صلاحية مراجعة الطلبات
    PermissionsService().debugSetPermissionsForTest({},
        role: 'employee', branches: const ['all'], loaded: true);
    await NotificationRouter.openNotification(
        {'section': 'registration_requests'});
    await expectSnack(tester, sectionDenied);
    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('registration_requests: مدير شركة بدون صلاحية المراجعة مرفوض',
      (tester) async {
    await pumpApp(tester);
    // مدير عنده سياسة شركة، لكن مفيهوش "الموافقة على طلب" ولا "رفض طلب"
    PermissionsService().debugSetPermissionsForTest(
        {
          'إدارة المستخدمين': {'معاينة': true}
        },
        role: 'admin',
        branches: const ['all'],
        loaded: true,
        companyPolicyActive: true);
    await NotificationRouter.openNotification(
        {'section': 'registration_requests'});
    await expectSnack(tester, sectionDenied);
  });

  testWidgets('registration_requests: مدير شركة عنده مراجعة الطلبات بيعدّي',
      (tester) async {
    await pumpApp(tester);
    // canReviewUserRequests = canUserManagementAction('الموافقة على طلب') ||
    // canUserManagementAction('رفض طلب')
    PermissionsService().debugSetPermissionsForTest(
        {
          'إدارة المستخدمين': {'الموافقة على طلب': true}
        },
        role: 'admin',
        branches: const ['all'],
        loaded: true,
        companyPolicyActive: true);
    expect(PermissionsService().canReviewUserRequests, isTrue);
    await expectNotRefused(tester, {'section': 'registration_requests'});
  });

  testWidgets('registration_requests للسوبر أدمن بيعدّي فحص القسم',
      (tester) async {
    await pumpApp(tester);
    // السوبر أدمن بيعدي من canUserManagementAction بدون ما يحتاج مفتاح
    PermissionsService().debugSetPermissionsForTest({},
        role: 'super_admin', branches: const ['all'], loaded: true);
    expect(PermissionsService().canReviewUserRequests, isTrue);
    await expectNotRefused(tester, {'section': 'registration_requests'});
  });

  testWidgets('الرفض بيقفل الصفحة المفتوحة ويرجع للرئيسية', (tester) async {
    await pumpApp(tester);
    rights({});
    appNavigatorKey.currentState!.push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('opened-page'))));
    await tester.pumpAndSettle();
    expect(find.text('opened-page'), findsOneWidget);

    await NotificationRouter.openNotification({'section': 'daily', 'entity_id': 'T1'});
    // سطر 287: popUntil أول route قبل الرسالة
    await expectSnack(tester, sectionDenied);
    // الصفحة بتتشال من الشجرة بعد ما حركة الخروج (300ms) تخلص، مش في نفس الفريم
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('opened-page'), findsNothing);
    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('إشعار بحذف العنصر يرجع للرئيسية برسالة "لم يعد متاحاً"',
      (tester) async {
    await pumpApp(tester);
    rights(dailyAllowed);
    // سطور 106-109: action == 'delete' → مفيش فتح للعنصر، والرسالة القديمة زي ما هي
    await NotificationRouter.openNotification(
        {'section': 'daily', 'entity_id': 'T1', 'action': 'delete'});
    await expectSnack(tester, itemGone);
    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('عنصر لسه ما وصلش لـHive: 5 محاولات × 200ms وبعدها رسالة الانتظار',
      (tester) async {
    await pumpApp(tester);
    rights(dailyAllowed);
    final pending =
        NotificationRouter.openNotification({'section': 'daily', 'entity_id': 'T1'});
    // سطور 112-116: 5 محاولات × 200ms = ثانية واحدة قبل الحكم
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    await pending;
    // سطور 117-121: مش محذوف، يعني لسه بيتحمّل
    await expectSnack(tester, itemLoading);
    expect(find.text(itemGone), findsNothing);
    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('عنصر في فرع خارج صلاحية المستخدم مرفوض (قسم بيدعم التركيز)',
      (tester) async {
    await pumpApp(tester);
    rights(dailyAllowed, branches: ['B1']);
    await seed(tester, 'daily_transactions_box', '2026-12-08', [
      {
        'id': 'T1',
        'company_code': 'C1',
        'branch_code': 'B2',
        'date': '2026-12-08',
      }
    ]);
    await NotificationRouter.openNotification(
        {'section': 'daily', 'entity_id': 'T1', 'branch_code': 'B2'});
    // سطور 122-126: فرع السجل مش في allowedBranches → رفض
    await expectSnack(tester, branchDenied);
    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('company_code بيتقرأ من الإعدادات والسجل المطابق بيتلقى',
      (tester) async {
    await pumpApp(tester);
    rights(dailyAllowed, branches: ['B1']);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('company_code'), 'C1'); // سطر 72: نفس المفتاح
    await seed(tester, 'daily_transactions_box', '2026-12-08', [
      {'id': 'T1', 'company_code': 'C1', 'branch_code': 'B1', 'date': '2026-12-08'}
    ]);
    // لو كود الشركة كان ناقص كان هيطلع رسالة noCompany بدل ما يكمّل
    await expectNotRefused(tester, {'section': 'daily', 'entity_id': 'T1'});
  });

  testWidgets('رقم العنصر والفرع الناقصين بيتكمّلوا من نسخة الإشعار المحفوظة',
      (tester) async {
    await pumpApp(tester);
    rights(dailyAllowed, branches: ['B1']);
    // الإشعار الجاي من الـpush فيه event_id بس (سطور 99-100)
    await seed(tester, 'notifications_box', 'E1', {
      'entity_id': 'T1',
      'branch_code': 'B2',
      'date': '2026-12-08',
      'action': 'edit',
    });
    await seed(tester, 'daily_transactions_box', '2026-12-08', [
      {'id': 'T1', 'company_code': 'C1', 'branch_code': 'B2'}
    ]);
    await NotificationRouter.openNotification({'section': 'daily', 'event_id': 'E1'});
    // الوصول لرسالة الفرع معناه إن entity_id و branch_code اتقروا من النسخة
    // المحفوظة (سطور 267-283)، لأن الإشعار نفسه مفيهوش غير event_id
    await expectSnack(tester, branchDenied);
  });

  testWidgets('عنصر محذوف محلياً يتراجع بعد المحاولات برسالة الانتظار',
      (tester) async {
    await pumpApp(tester);
    rights(dailyAllowed);
    await seed(tester, 'daily_transactions_box', 'k1', [
      {'id': 'T1', 'company_code': 'C1', 'branch_code': 'B1', 'is_deleted': true}
    ]);
    final pending =
        NotificationRouter.openNotification({'section': 'daily', 'entity_id': 'T1'});
    // سطور 112-116: المحاولات بتخلص في ثانية، والمحذوف مش بيتلاقى
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    await pending;
    await expectSnack(tester, itemLoading);
  });

  testWidgets('بدون كود شركة المستخدم بيشوف رسالة تسجيل الدخول', (tester) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('company_code');
    await pumpApp(tester);
    rights(dailyAllowed);
    await NotificationRouter.openNotification({'section': 'daily', 'entity_id': 'T1'});
    // سطور 77-80: company_code فاضي → رسالة بدل الصمت
    await expectSnack(tester, noCompany);
    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('قسم بمسافة بيتقص ويفتح عادي', (tester) async {
    await pumpApp(tester);
    rights(sectionAllowed['sales']!, branches: ['B1']);
    // سطر 61: section بيتقص قبل المطابقة، و fromMap بيقصه كمان
    await expectNotRefused(tester, {'section': ' sales ', 'branch_code': 'B1'});
  });

  // ─── فحص الفرع للأقسام اللي بتفتح صفحة سجل بفرع الإشعار ───
  for (final section in branchFromNotification) {
    testWidgets('$section: إشعار من فرع خارج صلاحية المستخدم بيترفض قبل أي صفحة',
        (tester) async {
      await pumpApp(tester);
      rights(sectionAllowed[section]!, branches: ['B1']);
      await NotificationRouter.openNotification(
          {'section': section, 'branch_code': 'B2', 'entity_id': 'X1'});
      // سطور 91-96: الفحص بيحصل قبل تحميل العنصر من Hive وقبل بناء الصفحة
      await expectSnack(tester, branchDenied);
      expect(find.text('home'), findsOneWidget);
    });

    testWidgets('$section: فرع مسموح ما بيترفضش وبيكمل', (tester) async {
      await pumpApp(tester);
      rights(sectionAllowed[section]!, branches: ['B1']);
      // البناء الفعلي للصفحة بيضرب الـAPI، فالتست بيثبت إن الإشعار عدّى الفحصين
      // ووصل لمرحلة الـpush من غير أي رسالة رفض.
      await expectNotRefused(
          tester, {'section': section, 'branch_code': 'B1'});
    });
  }

  testWidgets('sales: إشعار بدون فرع بيتخطى فحص الفرع ويفتح الصفحة بفرع المستخدم',
      (tester) async {
    await pumpApp(tester);
    rights(sectionAllowed['sales']!, branches: ['B1']);
    // سطر 92: الشرط بيشتغل بس لما notifBranch مش فاضي، فبياخد الفرع المختار
    await expectNotRefused(tester, {'section': 'sales'});
  });

  testWidgets('sales: allowedBranches فيها all معناها كل الفروع مسموحة',
      (tester) async {
    await pumpApp(tester);
    rights(sectionAllowed['sales']!, branches: ['all']);
    // سطر 263: allowed.contains('all') → مسموح
    await expectNotRefused(tester, {'section': 'sales', 'branch_code': 'B7'});
  });
}
