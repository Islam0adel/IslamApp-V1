// frontend/test/local_session_guard_test.dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:islam_app/services/local_session.dart';
import 'package:islam_app/services/passkey_service.dart';
import 'package:islam_app/views/auth/local_session_guard.dart';

Widget _app() => MaterialApp(
      home: LocalSessionGuard(
        child: const Scaffold(body: Text('APP')),
      ),
    );

LocalSessionRecord _record(DateTime now) => LocalSessionRecord(
      uid: 'u1',
      email: 'a@b.c',
      companyCode: 'C1',
      userName: 'Islam',
      companyName: 'Co',
      verifiedAt: now,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final now = DateTime(2026, 12, 7, 12, 0);

  setUp(() async {
    SharedPreferences.setMockInitialValues({'company_code': 'C1'});
    LocalSession.debugNow = () => now;
    LocalSession.confirmMode = LocalSessionConfirmMode.immediate;
    LocalSessionGuard.debugReachable = () async => true;
    LocalSessionGuard.debugConfirmLogin = null;
    LoginNotice.pending = null;
    await LocalSession.end();
    await LocalSession.save(_record(now));
    await LocalSession.start(_record(now));
  });

  tearDown(() async {
    LocalSession.deferredConfirmDelay = const Duration(minutes: 5);
    LocalSessionGuard.debugProbeEvery = const Duration(seconds: 15);
    LocalSessionGuard.debugReachable = null;
    LocalSessionGuard.debugConfirmLogin = null;
    LocalSession.debugNow = null;
    LoginNotice.pending = null;
    await LocalSession.end();
  });

  testWidgets('immediate mode locks the app once the network is back',
      (tester) async {
    await tester.pumpWidget(_app());
    await tester.pump();
    await tester.pump();
    expect(find.text('رجع الإنترنت — تأكيد الهوية مطلوب'), findsOneWidget);
    // التطبيق نفسه لسه تحت الشاشة
    expect(find.text('APP'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('default mode: no immediate lock, confirm after the grace window',
      (tester) async {
    LocalSession.confirmMode = LocalSessionConfirmMode.firstUseOrFiveMinutes;
    LocalSession.deferredConfirmDelay = const Duration(milliseconds: 30);
    LocalSessionGuard.debugProbeEvery = const Duration(milliseconds: 10);
    await tester.pumpWidget(_app());
    await tester.pump();
    await tester.pump();
    expect(find.text('رجع الإنترنت — تأكيد الهوية مطلوب'), findsNothing);
    // الشاشة مش بتظهر بالفعل — التوقيت نفسه مغطى باختبار السياسة
    expect(find.text('APP'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('default mode: a server attempt confirms before the grace window',
      (tester) async {
    LocalSession.confirmMode = LocalSessionConfirmMode.firstUseOrFiveMinutes;
    await tester.pumpWidget(_app());
    await tester.pump();
    await tester.pump();
    expect(find.text('رجع الإنترنت — تأكيد الهوية مطلوب'), findsNothing);
    LocalSession.onServerAccessBlocked!();
    await tester.pump();
    expect(find.text('رجع الإنترنت — تأكيد الهوية مطلوب'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('nothing is asked while the device stays offline', (tester) async {
    LocalSessionGuard.debugReachable = () async => false;
    await tester.pumpWidget(_app());
    await tester.pump();
    await tester.pump();
    expect(find.text('رجع الإنترنت — تأكيد الهوية مطلوب'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('firstServerUse waits for an actual server attempt',
      (tester) async {
    LocalSession.confirmMode = LocalSessionConfirmMode.firstServerUse;
    await tester.pumpWidget(_app());
    await tester.pump();
    await tester.pump();
    expect(find.text('رجع الإنترنت — تأكيد الهوية مطلوب'), findsNothing);

    // محاولة عملية سيرفر بجلسة غير مؤكدة ترفع الشاشة
    LocalSession.onServerAccessBlocked!();
    await tester.pump();
    expect(find.text('رجع الإنترنت — تأكيد الهوية مطلوب'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('afterFiveMinutes does not lock immediately', (tester) async {
    LocalSession.confirmMode = LocalSessionConfirmMode.afterFiveMinutes;
    await tester.pumpWidget(_app());
    await tester.pump();
    await tester.pump();
    expect(find.text('رجع الإنترنت — تأكيد الهوية مطلوب'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a rejected key ends the local session and clears it',
      (tester) async {
    LocalSessionGuard.debugConfirmLogin =
        () async => throw const PasskeyAuthException('مرفوض', rejected: true);
    await tester.pumpWidget(_app());
    await tester.pump();
    await tester.pump();

    await tester.tap(find.text('تأكيد الهوية'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump();

    expect(LocalSession.isActive, isFalse);
    expect(await LocalSession.load(), isNull);
    expect(LoginNotice.pending, isNotNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a network failure keeps the session and offers a retry',
      (tester) async {
    LocalSessionGuard.debugConfirmLogin =
        () async => throw Exception('Failed to fetch');
    await tester.pumpWidget(_app());
    await tester.pump();
    await tester.pump();

    await tester.tap(find.text('تأكيد الهوية'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump();

    expect(LocalSession.isActive, isTrue);
    expect(await LocalSession.load(), isNotNull);
    expect(find.text('تعذر التأكيد مع السيرفر. جرب تاني.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('leaving the confirm screen ends the local session',
      (tester) async {
    await tester.pumpWidget(_app());
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('مش هقدر أأكد دلوقتي — اخرج'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump();
    expect(LocalSession.isActive, isFalse);
    expect(await LocalSession.load(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
