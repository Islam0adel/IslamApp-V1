// frontend/test/offline_open_after_logout_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:islam_app/services/cache_partitions.dart';
import 'package:islam_app/services/local_session.dart';
import 'package:islam_app/services/passkey_platform_types.dart';
import 'package:islam_app/services/passkey_service.dart';

// ============================================================
// الفتح الأوفلاين بعد تسجيل الخروج
// ============================================================
// تسجيل الخروج بيمسح company_code وuser_name وcompany_name وuser_email من
// التفضيلات (قرار المستخدم)، ومش بيمسح مفتاح البصمة ولا سجل الجلسة المحلية.
// سجل الجلسة هو مصدر الحقيقة للـ uid والشركة، والكاش لازم يفتح منه.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final now = DateTime(2026, 12, 7, 12, 0);

  final record = LocalSessionRecord(
    uid: 'u1',
    email: 'a@b.c',
    companyCode: 'C1',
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

  late Directory dir;

  setUpAll(() {
    dir = Directory.systemTemp.createTempSync('offline_open_');
    Hive.init(dir.path);
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await LocalSession.end();
    // حالة ما بعد الخروج بالحرف: مفيش company_code في التفضيلات،
    // ومفتاح البصمة وسجل الجلسة المحلية موجودين زي ما هما.
    SharedPreferences.setMockInitialValues({
      'passkey_local_key': jsonEncode(key.toJson()),
      'local_session_v1': jsonEncode(record.toJson()),
    });
    LocalSession.debugNow = () => now;
    CachePartitions.enable();
    CachePartitions.suspend();
  });

  tearDown(() async {
    LocalSession.debugNow = null;
    await LocalSession.end();
    CachePartitions.suspend();
  });

  tearDownAll(() async {
    await Hive.close();
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('الخروج بيسيب سجل الجلسة والفتح الأوفلاين يشتغل بعده', () async {
    // نفس اللي _handleLogout بيعمله: مسح هوية التفضيلات وتعليق الكاش
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('user_name');
    await prefs.remove('company_name');
    await prefs.remove('company_code');
    await prefs.remove('user_email');
    CachePartitions.suspend();
    await LocalSession.end(clearRecord: false);

    expect(prefs.getString('company_code'), isNull);
    final record = await LocalSession.load();
    expect(record, isNotNull,
        reason: 'الخروج مش المفروض يمسح سجل الجلسة المحلية');

    await LocalSession.start(record!);
    await CachePartitions.activate(record.uid, record.companyCode);
    expect(CachePartitions.isReady, isTrue);
    final after = await SharedPreferences.getInstance();
    expect(after.getString('company_code'), 'C1');
  });

  test('فحص الفتح الأوفلاين يعدّي بعد الخروج', () async {
    final loadedKey = await PasskeyService().loadLocalKey();
    final loaded = await LocalSession.load();
    final check = LocalSession.evaluate(
      key: loadedKey,
      record: loaded,
      boxesExist: true,
      offlineAllowed: true,
    );
    expect(check.allowed, isTrue, reason: check.message);
  });

  test('فتح الجلسة المحلية بعد الخروج يفعّل الكاش من سجل الجلسة', () async {
    final loaded = (await LocalSession.load())!;
    // نفس ترتيب offline_unlock_screen: الجلسة الأول، وبعدها تفعيل الكاش
    await LocalSession.start(loaded);
    await CachePartitions.activate(loaded.uid, loaded.companyCode);

    expect(CachePartitions.isReady, isTrue);
    expect(CachePartitions.ownerUid, 'u1');
    expect(CachePartitions.companyCode, 'C1');

    // الهوية رجعت للتفضيلات من السجل، فباقي الشاشات تلاقي شركتها
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('company_code'), 'C1');
    expect(prefs.getString('user_name'), 'Islam');
  });
}
