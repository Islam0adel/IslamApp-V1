// frontend/test/offline_unlock_no_wipe_test.dart
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:islam_app/services/cache_partitions.dart';
import 'package:islam_app/services/local_session.dart';
import 'package:islam_app/services/passkey_platform_types.dart';
import 'package:islam_app/services/passkey_service.dart';
import 'package:islam_app/views/auth/offline_unlock_screen.dart';

// ============================================================
// محاولة فتح أوفلاين فاشلة ما بتمسحش سجل الجلسة المحلية
// ============================================================
// البصمة بتنجح، وبعدها فتح الكاش بيفشل. المحاولة الفاشلة لازم تعرض رسالة
// وتسيب سجل الجلسة زي ما هو، عشان المستخدم يقدر يحاول تاني.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final now = DateTime(2026, 12, 7, 12, 0);

  // السجل المحفوظ على الجهاز: سليم، وهو اللي لازم يعيش بعد المحاولة الفاشلة
  final stored = LocalSessionRecord(
    uid: 'u1',
    email: 'a@b.c',
    companyCode: 'C1',
    userName: 'Islam',
    companyName: 'Co',
    credentialId: 'cred-1',
    verifiedAt: now,
  );

  // سجل ناقص الشركة يخلّي تفعيل الكاش يفشل فورًا (بدون Hive ولا شبكة)
  final broken = LocalSessionRecord(
    uid: 'u1',
    email: 'a@b.c',
    companyCode: '',
    userName: 'Islam',
    companyName: 'Co',
    credentialId: 'cred-1',
    verifiedAt: now,
  );

  const key = LocalPasskeyKey(
    credentialIdB64: 'cred-1',
    rpId: 'localhost',
    uid: 'u1',
    xB64: 'x',
    yB64: 'y',
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'passkey_local_key': jsonEncode(key.toJson()),
      'local_session_v1': jsonEncode(stored.toJson()),
    });
    LocalSession.debugNow = () => now;
    CachePartitions.enable();
    CachePartitions.suspend();
    PasskeyService.debugSupported = true;
    // بصمة ناجحة، والفشل جاي من فتح الكاش بعدها
    PasskeyService.debugUnlockLocal =
        () async => const LocalUnlockResult(LocalUnlockStatus.unlocked);
  });

  tearDown(() async {
    PasskeyService.debugSupported = null;
    PasskeyService.debugUnlockLocal = null;
    LocalSession.debugNow = null;
    SharedPreferences.setMockInitialValues({});
    await LocalSession.end();
    CachePartitions.suspend();
  });

  testWidgets('محاولة فتح فاشلة تسيب سجل الجلسة موجود', (tester) async {
    final check =
        OfflineOpenCheck(OfflineOpenStatus.allowed, record: broken, key: key);

    await tester.pumpWidget(
      MaterialApp(home: OfflineUnlockScreen(check: check)),
    );
    await tester.pump(); // postFrameCallback -> _attempt
    await tester.pump(); // unlockLocally
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('تعذر فتح البيانات المحفوظة. سجّل الدخول وأنت متصل.'),
        findsOneWidget);

    final still = await LocalSession.load();
    expect(still, isNotNull,
        reason: 'المحاولة الفاشلة مش المفروض تمسح سجل الجلسة المحلية');
    expect(still!.companyCode, 'C1');
    expect(still.uid, 'u1');

    await tester.pumpWidget(const SizedBox());
  });
}
