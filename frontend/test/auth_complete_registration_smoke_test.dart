// frontend/test/auth_complete_registration_smoke_test.dart
//
// شبكة أمان (smoke) لشاشة إكمال التسجيل:
// lib/views/auth/complete_registration_screen.dart
// كل expect تحته تعليق بمكان القاعدة في الكود. ملفات تست فقط.
//
// ملاحظة: مسار الإرسال الناجح مش متغطي هنا — أول خطوة فيه إنشاء حساب
// Firebase (api_service.dart:152) والـfake الموجود في المشروع مش بينفّذها،
// فالتستات دي بتغطي الفتح والتحقق من المدخلات ورسائل الخطأ بس.

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:islam_app/views/auth/complete_registration_screen.dart';

import 'auth_login_smoke_test.dart';
import 'commercial_queue_regression_test.dart' as identity;

// يكتب قيم في خانات الشاشة بترتيب ظهورها
Future<void> fillFields(WidgetTester tester, Map<int, String> values) async {
  for (final entry in values.entries) {
    await tester.enterText(find.byType(TextField).at(entry.key), entry.value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = identity.FakeCore();
  FirebaseAuthPlatform.instance = identity.FakeAuth();

  setUp(prepareAuthSmokeTest);
  tearDown(cleanupAuthSmokeTest);

  // ------------------------------------------------------------
  // 1) الشاشة بتفتح (مستخدم عادي)
  // ------------------------------------------------------------
  testWidgets('الشاشة بتفتح للمستخدم العادي وبتورّي بياناته', (tester) async {
    useTallScreen(tester);
    await tester.pumpWidget(const MaterialApp(
        home: CompleteRegistrationScreen(
      userName: 'أحمد',
      companyName: 'شركة التجربة',
      branchCode: 'B1',
    )));
    await tester.pump();

    expect(tester.takeException(), isNull);
    // complete_registration_screen.dart:206-215
    expect(find.text('إكمال التسجيل'), findsOneWidget);
    // complete_registration_screen.dart:239-252 — بيانات من الأدمن (للقراءة فقط)
    expect(find.text('الشركة:'), findsOneWidget);
    expect(find.text('شركة التجربة'), findsOneWidget);
    expect(find.text('أحمد'), findsOneWidget);
    // complete_registration_screen.dart:320-328 — كود الموظف للمستخدم العادي بس
    expect(find.text('كود الموظف في HR (اختياري)'), findsOneWidget);
    expect(find.text('إنشاء الحساب'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  // ------------------------------------------------------------
  // 2) وضع السوبر أدمن
  // ------------------------------------------------------------
  testWidgets('وضع السوبر أدمن بيطلب الاسم ومفيش كود موظف', (tester) async {
    useTallScreen(tester);
    await tester.pumpWidget(const MaterialApp(
        home: CompleteRegistrationScreen(
      userName: 'إسلام عادل',
      companyName: 'الشركة الافتراضية',
      branchCode: '',
      isSuperAdminSetup: true,
    )));
    await tester.pump();

    // complete_registration_screen.dart:207-209
    expect(find.text('إعداد حساب السوبر أدمن'), findsOneWidget);
    // complete_registration_screen.dart:263-269 — خانة الاسم للسوبر أدمن بس
    expect(find.text('الاسم الكامل'), findsOneWidget);
    // complete_registration_screen.dart:320 — كود الموظف مخفي في الوضع ده
    expect(find.text('كود الموظف في HR (اختياري)'), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  // ------------------------------------------------------------
  // 3) البريد الجاي من الشاشة السابقة مقفول
  // ------------------------------------------------------------
  testWidgets('البريد المجهّز من الشاشة السابقة بيبان ومقفول', (tester) async {
    useTallScreen(tester);
    await tester.pumpWidget(const MaterialApp(
        home: CompleteRegistrationScreen(
      userName: 'أحمد',
      companyName: 'شركة التجربة',
      branchCode: 'B1',
      prefilledEmail: 'x@y.com',
    )));
    await tester.pump();

    final emailField = tester.widgetList<TextField>(find.byType(TextField)).first;
    // complete_registration_screen.dart:51-53 + 278
    expect(emailField.controller?.text, 'x@y.com');
    expect(emailField.enabled, isFalse);

    await tester.pumpWidget(const SizedBox());
  });

  // ------------------------------------------------------------
  // 4) التحقق: حقول مطلوبة فاضية
  // ------------------------------------------------------------
  testWidgets('إرسال بحقول فاضية بيعرض رسالة', (tester) async {
    useTallScreen(tester);
    await tester.pumpWidget(const MaterialApp(
        home: CompleteRegistrationScreen(
      userName: 'أحمد',
      companyName: 'شركة التجربة',
      branchCode: 'B1',
    )));
    await tester.pump();

    await tester.tap(find.text('إنشاء الحساب'));
    await tester.pump();

    // complete_registration_screen.dart:80-86
    expect(find.text('برجاء ملء كل الحقول المطلوبة'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  // ------------------------------------------------------------
  // 5) التحقق: صيغة البريد
  // ------------------------------------------------------------
  testWidgets('بريد بصيغة غلط بيعرض رسالة', (tester) async {
    useTallScreen(tester);
    await tester.pumpWidget(const MaterialApp(
        home: CompleteRegistrationScreen(
      userName: 'أحمد',
      companyName: 'شركة التجربة',
      branchCode: 'B1',
    )));
    await tester.pump();

    await fillFields(tester, {0: 'abc', 1: '123456', 2: '123456'});
    await tester.tap(find.text('إنشاء الحساب'));
    await tester.pump();

    // complete_registration_screen.dart:96-103
    expect(find.text('البريد الإلكتروني غير صحيح'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  // ------------------------------------------------------------
  // 6) التحقق: طول كلمة المرور
  // ------------------------------------------------------------
  testWidgets('كلمة مرور أقل من 6 حروف بتترفض', (tester) async {
    useTallScreen(tester);
    await tester.pumpWidget(const MaterialApp(
        home: CompleteRegistrationScreen(
      userName: 'أحمد',
      companyName: 'شركة التجربة',
      branchCode: 'B1',
    )));
    await tester.pump();

    await fillFields(tester, {0: 'a@b.co', 1: '12345', 2: '12345'});
    await tester.tap(find.text('إنشاء الحساب'));
    await tester.pump();

    // complete_registration_screen.dart:105-111
    expect(find.text('كلمة المرور يجب أن تكون 6 أحرف على الأقل'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  // ------------------------------------------------------------
  // 7) التحقق: تطابق كلمتي المرور
  // ------------------------------------------------------------
  testWidgets('كلمتين مرور مختلفتين بيترفضوا', (tester) async {
    useTallScreen(tester);
    await tester.pumpWidget(const MaterialApp(
        home: CompleteRegistrationScreen(
      userName: 'أحمد',
      companyName: 'شركة التجربة',
      branchCode: 'B1',
    )));
    await tester.pump();

    await fillFields(tester, {0: 'a@b.co', 1: '123456', 2: '1234567'});
    await tester.tap(find.text('إنشاء الحساب'));
    await tester.pump();

    // complete_registration_screen.dart:113-119
    expect(find.text('كلمتا المرور غير متطابقتين'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  // ------------------------------------------------------------
  // 8) التحقق: صيغة اسم المستخدم
  // ------------------------------------------------------------
  testWidgets('اسم مستخدم قصير بيترفض', (tester) async {
    useTallScreen(tester);
    await tester.pumpWidget(const MaterialApp(
        home: CompleteRegistrationScreen(
      userName: 'أحمد',
      companyName: 'شركة التجربة',
      branchCode: 'B1',
    )));
    await tester.pump();

    await fillFields(
        tester, {0: 'a@b.co', 1: '123456', 2: '123456', 3: 'ab'});
    await tester.tap(find.text('إنشاء الحساب'));
    await tester.pump();

    // complete_registration_screen.dart:121-128
    expect(find.text('اسم المستخدم يجب أن يكون 3-30 حرف (a-z, 0-9, _)'),
        findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  // ------------------------------------------------------------
  // 9) السوبر أدمن لازم يكتب اسمه
  // ------------------------------------------------------------
  testWidgets('السوبر أدمن من غير اسم بيترفض', (tester) async {
    useTallScreen(tester);
    await tester.pumpWidget(const MaterialApp(
        home: CompleteRegistrationScreen(
      userName: '',
      companyName: 'الشركة الافتراضية',
      branchCode: '',
      isSuperAdminSetup: true,
    )));
    await tester.pump();

    // خانات السوبر أدمن: الاسم(0)، البريد(1)، كلمة المرور(2)، التأكيد(3)
    await fillFields(tester, {1: 'a@b.co', 2: '123456', 3: '123456'});
    await tester.tap(find.text('إنشاء الحساب'));
    await tester.pump();

    // complete_registration_screen.dart:88-94
    expect(find.text('الاسم مطلوب'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });
}
