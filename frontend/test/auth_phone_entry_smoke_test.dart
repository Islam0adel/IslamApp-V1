// frontend/test/auth_phone_entry_smoke_test.dart
//
// شبكة أمان (smoke) لشاشة إدخال الموبايل/البريد:
// lib/views/auth/phone_entry_screen.dart
// كل expect تحته تعليق بمكان القاعدة في الكود. ملفات تست فقط.

import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:islam_app/views/auth/phone_entry_screen.dart';

import 'auth_login_smoke_test.dart';
import 'commercial_queue_regression_test.dart' as identity;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FirebasePlatform.instance = identity.FakeCore();
  FirebaseAuthPlatform.instance = identity.FakeAuth();

  setUp(prepareAuthSmokeTest);
  tearDown(cleanupAuthSmokeTest);

  // ------------------------------------------------------------
  // 1) الشاشة بتفتح
  // ------------------------------------------------------------
  testWidgets('الشاشة بتفتح من غير أي استثناء', (tester) async {
    useTallScreen(tester);
    await tester.pumpWidget(MaterialApp(home: PhoneEntryScreen()));
    await tester.pump(const Duration(milliseconds: 900));

    expect(tester.takeException(), isNull);
    expect(find.text('إنشاء حساب'), findsOneWidget);
    expect(find.text('رقم الموبايل أو البريد'), findsOneWidget);
    expect(find.text('متابعة'), findsOneWidget);
    expect(find.text('لديك حساب بالفعل؟ سجل دخولك'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  // ------------------------------------------------------------
  // 2) التحقق الأساسي: فاضي
  // ------------------------------------------------------------
  testWidgets('حقل فاضي بيعرض رسالة ومش بيبعت طلب', (tester) async {
    useTallScreen(tester);
    final requests = <http.Request>[];
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: PhoneEntryScreen()));
      await tester.pump(const Duration(milliseconds: 900));

      await tester.tap(find.text('متابعة'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // phone_entry_screen.dart:47-53
      expect(find.text('برجاء إدخال رقم الموبايل أو البريد الإلكتروني'),
          findsOneWidget);
      expect(requests, isEmpty);
      await tester.pumpWidget(const SizedBox());
    }, () => MockClient((request) async {
          requests.add(request);
          return jsonReply({'found': true});
        }));
  });

  // ------------------------------------------------------------
  // 3) التحقق الأساسي: صيغة غلط (حروف من غير @)
  // ------------------------------------------------------------
  testWidgets('مدخل مش بريد ومش رقم بيعرض رسالة صيغة', (tester) async {
    useTallScreen(tester);
    final requests = <http.Request>[];
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: PhoneEntryScreen()));
      await tester.pump(const Duration(milliseconds: 900));

      // ملاحظة: اسم مستخدم زي islam_adel مش مقبول هنا (مفيش @ ومش أرقام)
      await tester.enterText(find.byType(TextField), 'islam_adel');
      await tester.tap(find.text('متابعة'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // phone_entry_screen.dart:56-65
      expect(find.text('أدخل رقم موبايل صحيح أو بريد إلكتروني صحيح'),
          findsOneWidget);
      expect(requests, isEmpty);
      await tester.pumpWidget(const SizedBox());
    }, () => MockClient((request) async {
          requests.add(request);
          return jsonReply({'found': true});
        }));
  });

  // ------------------------------------------------------------
  // 4) حدود طول الرقم: 8-15 رقم
  // ------------------------------------------------------------
  testWidgets('رقم 7 أرقام مرفوض ورقم 8 أرقام مقبول', (tester) async {
    useTallScreen(tester);
    final requests = <http.Request>[];
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: PhoneEntryScreen()));
      await tester.pump(const Duration(milliseconds: 900));

      await tester.enterText(find.byType(TextField), '1234567');
      await tester.tap(find.text('متابعة'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      // phone_entry_screen.dart:57 — الحد الأدنى 8
      expect(find.text('أدخل رقم موبايل صحيح أو بريد إلكتروني صحيح'),
          findsOneWidget);
      expect(requests, isEmpty);

      await tester.enterText(find.byType(TextField), '12345678');
      await tester.tap(find.text('متابعة'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
      // عدّى التحقق وطلب السيرفر
      expect(requests, hasLength(1));
      expect(requests.single.url.path, '/auth/check-phone');
      // api_service.dart:128 — الرقم بيتبعت زي ما هو مقطوع المسافات
      expect(jsonDecode(requests.single.body)['phone_number'], '12345678');

      await tester.pumpWidget(const SizedBox());
    }, () => MockClient((request) async {
          requests.add(request);
          return jsonReply({'found': true, 'has_account': false});
        }));
  });

  // ------------------------------------------------------------
  // 5) زر الإرسال بيتعطّل أثناء التحميل + رسالة رفض السيرفر
  // ------------------------------------------------------------
  testWidgets('أثناء التحميل مفيش زرار متابعة، وبعد رفض السيرفر تظهر رسالته',
      (tester) async {
    useTallScreen(tester);
    final gate = Completer<http.Response>();
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: PhoneEntryScreen()));
      await tester.pump(const Duration(milliseconds: 900));

      await tester.enterText(find.byType(TextField), 'user@example.com');
      await tester.tap(find.text('متابعة'));
      await tester.pump();

      // phone_entry_screen.dart:67 + 333-339
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('متابعة'), findsNothing);

      gate.complete(jsonReply({'detail': 'الرقم غير مسجل في الشركة'}, 400));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // phone_entry_screen.dart:176-177
      expect(find.text('الرقم غير مسجل في الشركة'), findsOneWidget);
      expect(find.text('متابعة'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    }, () => MockClient((request) => gate.future));
  });

  // ------------------------------------------------------------
  // 6) غير مسجل → نافذة طلب الانضمام، والإلغاء بيقفلها
  // ------------------------------------------------------------
  testWidgets('غير مسجل بيعرض نافذة طلب الانضمام والإلغاء بيقفلها',
      (tester) async {
    useTallScreen(tester);
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: PhoneEntryScreen()));
      await tester.pump(const Duration(milliseconds: 900));

      await tester.enterText(find.byType(TextField), 'user@example.com');
      await tester.tap(find.text('متابعة'));
      // pumpAndSettle بيستنى الشاشة تهدى، وفيه أنيميشن شغال باستمرار فبيرمي timeout.
      // بنقدّم الوقت يدوياً لحد ما النافذة تظهر.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // phone_entry_screen.dart:72-123
      expect(find.text('غير مسجل في النظام'), findsOneWidget);
      expect(find.textContaining('هل تريد إرسال طلب انضمام للشركة؟'),
          findsOneWidget);

      await tester.tap(find.text('إلغاء'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('غير مسجل في النظام'), findsNothing);

      await tester.pumpWidget(const SizedBox());
    }, () => MockClient((request) async => jsonReply({'found': false})));
  });

  // ------------------------------------------------------------
  // 7) حساب كامل بالفعل
  // ------------------------------------------------------------
  testWidgets('حساب كامل بيعرض رسالة إنه مسجل بالفعل', (tester) async {
    useTallScreen(tester);
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: PhoneEntryScreen()));
      await tester.pump(const Duration(milliseconds: 900));

      await tester.enterText(find.byType(TextField), 'user@example.com');
      await tester.tap(find.text('متابعة'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // phone_entry_screen.dart:154-159
      expect(find.text('هذا الحساب مسجل بالفعل. اضغط "تسجيل الدخول".'),
          findsOneWidget);
      // ومفيش انتقال لأي شاشة
      expect(find.text('إكمال التسجيل'), findsNothing);

      await tester.pumpWidget(const SizedBox());
    }, () => MockClient((request) async => jsonReply(
        {'found': true, 'has_account': true})));
  });

  // ------------------------------------------------------------
  // 8) سوبر أدمن محتاج إعداد → شاشة إكمال التسجيل
  // ------------------------------------------------------------
  testWidgets('سوبر أدمن مش متسجل بينتقل لإعداد حساب السوبر أدمن',
      (tester) async {
    useTallScreen(tester);
    await http.runWithClient(() async {
      await tester.pumpWidget(MaterialApp(home: PhoneEntryScreen()));
      await tester.pump(const Duration(milliseconds: 900));

      await tester.enterText(find.byType(TextField), 'owner@example.com');
      await tester.tap(find.text('متابعة'));
      await tester.pumpAndSettle();

      // phone_entry_screen.dart:135-151
      expect(find.text('إعداد حساب السوبر أدمن'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    }, () => MockClient((request) async => jsonReply({
          'found': true,
          'is_super_admin': true,
          'needs_setup': true,
          'name': 'إسلام عادل',
          'company_name': 'الشركة الافتراضية',
        })));
  });
}
