// frontend/test/local_session_http_gate_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:islam_app/services/auth_http.dart';
import 'package:islam_app/services/local_session.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final now = DateTime(2026, 12, 7, 12, 0);

  setUp(() async {
    SharedPreferences.setMockInitialValues({'company_code': 'C1'});
    LocalSession.debugNow = () => now;
    await LocalSession.end();
  });

  tearDown(() async {
    LocalSession.debugNow = null;
    await LocalSession.end();
  });

  test('an app request is refused before any network call while unconfirmed',
      () async {
    await LocalSession.start(LocalSessionRecord(
      uid: 'u1',
      email: 'a@b.c',
      companyCode: 'C1',
      userName: 'Islam',
      companyName: 'Co',
      verifiedAt: now,
    ));
    await expectLater(
      AuthHttp.get(Uri.parse('https://example.test/api/daily')),
      throwsA(isA<LocalSessionUnconfirmed>()),
    );
  });

  test('a confirmed session is not stopped by the local session gate', () async {
    await LocalSession.start(LocalSessionRecord(
      uid: 'u1',
      email: 'a@b.c',
      companyCode: 'C1',
      userName: 'Islam',
      companyName: 'Co',
      verifiedAt: now,
    ));
    LocalSession.markConfirmed();
    // مش متوقع LocalSessionUnconfirmed — أي خطأ تاني (مفيش Firebase في الاختبار) مقبول
    try {
      await AuthHttp.get(Uri.parse('https://example.test/api/daily'));
    } catch (e) {
      expect(e, isNot(isA<LocalSessionUnconfirmed>()));
    }
  });
}
