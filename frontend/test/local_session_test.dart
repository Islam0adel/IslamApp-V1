// frontend/test/local_session_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:islam_app/services/local_session.dart';
import 'package:islam_app/services/passkey_platform_types.dart';
import 'package:islam_app/services/permissions_service.dart';

LocalPasskeyKey _key({String uid = 'uid-1'}) => LocalPasskeyKey(
      credentialIdB64: 'cred-1',
      rpId: 'example.com',
      uid: uid,
      xB64: 'x',
      yB64: 'y',
    );

LocalSessionRecord _record({
  String uid = 'uid-1',
  String company = 'C1',
  DateTime? verifiedAt,
}) =>
    LocalSessionRecord(
      uid: uid,
      email: 'a@b.c',
      companyCode: company,
      userName: 'Islam',
      companyName: 'Co',
      verifiedAt: verifiedAt,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final fixedNow = DateTime(2026, 12, 7, 12, 0);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    LocalSession.debugNow = () => fixedNow;
    LocalSession.confirmMode = LocalSessionConfirmMode.immediate;
    await LocalSession.end();
  });

  tearDown(() async {
    await LocalSession.end();
    LocalSession.debugNow = null;
  });

  group('evaluate', () {
    test('allows a fresh session with key, cache and offline permission', () {
      final check = LocalSession.evaluate(
        key: _key(),
        record: _record(verifiedAt: fixedNow.subtract(const Duration(days: 3))),
        boxesExist: true,
        offlineAllowed: true,
      );
      expect(check.status, OfflineOpenStatus.allowed);
      expect(check.allowed, isTrue);
      expect(check.message, isEmpty);
    });

    test('no key on the device', () {
      final check = LocalSession.evaluate(
        key: null,
        record: _record(verifiedAt: fixedNow),
        boxesExist: true,
        offlineAllowed: true,
      );
      expect(check.status, OfflineOpenStatus.noKey);
      expect(check.message, contains('بصمة'));
    });

    test('no saved session', () {
      final check = LocalSession.evaluate(
        key: _key(),
        record: null,
        boxesExist: true,
        offlineAllowed: true,
      );
      expect(check.status, OfflineOpenStatus.noSession);
    });

    test('key belongs to another account than the saved session', () {
      final check = LocalSession.evaluate(
        key: _key(uid: 'other'),
        record: _record(verifiedAt: fixedNow),
        boxesExist: true,
        offlineAllowed: true,
      );
      expect(check.status, OfflineOpenStatus.noSession);
    });

    test('29 days offline is still allowed', () {
      final check = LocalSession.evaluate(
        key: _key(),
        record: _record(verifiedAt: fixedNow.subtract(const Duration(days: 29))),
        boxesExist: true,
        offlineAllowed: true,
      );
      expect(check.status, OfflineOpenStatus.allowed);
    });

    test('exactly 30 days is still allowed', () {
      final check = LocalSession.evaluate(
        key: _key(),
        record: _record(verifiedAt: fixedNow.subtract(const Duration(days: 30))),
        boxesExist: true,
        offlineAllowed: true,
      );
      expect(check.status, OfflineOpenStatus.allowed);
    });

    test('more than 30 days needs the server', () {
      final check = LocalSession.evaluate(
        key: _key(),
        record: _record(
            verifiedAt: fixedNow.subtract(const Duration(days: 30, hours: 1))),
        boxesExist: true,
        offlineAllowed: true,
      );
      expect(check.status, OfflineOpenStatus.expired);
      expect(check.message, contains('30'));
    });

    test('session without a verification time counts as expired', () {
      final check = LocalSession.evaluate(
        key: _key(),
        record: _record(),
        boxesExist: true,
        offlineAllowed: true,
      );
      expect(check.status, OfflineOpenStatus.expired);
    });

    test('no cache on this device', () {
      final check = LocalSession.evaluate(
        key: _key(),
        record: _record(verifiedAt: fixedNow),
        boxesExist: false,
        offlineAllowed: true,
      );
      expect(check.status, OfflineOpenStatus.noCache);
    });

    test('account without the offline permission', () {
      final check = LocalSession.evaluate(
        key: _key(),
        record: _record(verifiedAt: fixedNow),
        boxesExist: true,
        offlineAllowed: false,
      );
      expect(check.status, OfflineOpenStatus.noOfflinePermission);
    });
  });

  group('saved session record', () {
    test('captureFromCurrentLogin stores identity and verification time',
        () async {
      SharedPreferences.setMockInitialValues({
        'company_code': 'C9',
        'user_email': 'islam@example.com',
        'user_name': 'Islam Adel',
        'company_name': 'شركة',
      });
      await LocalSession.captureFromCurrentLogin(uid: 'uid-9');
      final rec = await LocalSession.load();
      expect(rec, isNotNull);
      expect(rec!.uid, 'uid-9');
      expect(rec.companyCode, 'C9');
      expect(rec.email, 'islam@example.com');
      expect(rec.userName, 'Islam Adel');
      expect(rec.companyName, 'شركة');
      expect(rec.verifiedAt, fixedNow);
    });

    test('capture without company does nothing', () async {
      SharedPreferences.setMockInitialValues({});
      await LocalSession.captureFromCurrentLogin(uid: 'uid-9');
      expect(await LocalSession.load(), isNull);
    });

    test('markServerVerifiedNow refreshes the 30-day clock', () async {
      SharedPreferences.setMockInitialValues({'company_code': 'C9'});
      await LocalSession.captureFromCurrentLogin(uid: 'uid-9');
      final before = (await LocalSession.load())!.verifiedAt;
      final later = fixedNow.add(const Duration(days: 10));
      LocalSession.debugNow = () => later;
      await LocalSession.markServerVerifiedNow();
      final after = (await LocalSession.load())!.verifiedAt;
      expect(before, fixedNow);
      expect(after, later);
    });

    test('end clears the record by default', () async {
      SharedPreferences.setMockInitialValues({'company_code': 'C9'});
      await LocalSession.captureFromCurrentLogin(uid: 'uid-9');
      expect(await LocalSession.load(), isNotNull);
      await LocalSession.end();
      expect(await LocalSession.load(), isNull);
    });

    test('end keeps the record when asked', () async {
      SharedPreferences.setMockInitialValues({'company_code': 'C9'});
      await LocalSession.captureFromCurrentLogin(uid: 'uid-9');
      await LocalSession.end(clearRecord: false);
      expect(await LocalSession.load(), isNotNull);
    });
  });

  group('confirm policy', () {
    final online = fixedNow;

    test('user decision: first server use or five minutes, whichever first', () {
      LocalSession.confirmMode = LocalSessionConfirmMode.firstUseOrFiveMinutes;
      expect(
          LocalSession.shouldConfirmOnProbe(
              reachable: false, onlineSince: null, now: online),
          isFalse);
      expect(
          LocalSession.shouldConfirmOnProbe(
              reachable: true, onlineSince: online, now: online),
          isFalse);
      expect(
          LocalSession.shouldConfirmOnProbe(
              reachable: true,
              onlineSince: online,
              now: online.add(const Duration(minutes: 4, seconds: 59))),
          isFalse);
      expect(
          LocalSession.shouldConfirmOnProbe(
              reachable: true,
              onlineSince: online,
              now: online.add(const Duration(minutes: 5))),
          isTrue);
    });

    test('immediate mode confirms as soon as the network is back', () {
      LocalSession.confirmMode = LocalSessionConfirmMode.immediate;
      expect(
          LocalSession.shouldConfirmOnProbe(
              reachable: true, onlineSince: null, now: online),
          isTrue);
    });

    test('firstServerUse never fires from the connection probe', () {
      LocalSession.confirmMode = LocalSessionConfirmMode.firstServerUse;
      expect(
          LocalSession.shouldConfirmOnProbe(
              reachable: true,
              onlineSince: online,
              now: online.add(const Duration(hours: 2))),
          isFalse);
    });
  });

  group('server access gate', () {
    test('a normal (Firebase) session is never blocked', () {
      expect(LocalSession.isActive, isFalse);
      expect(
          LocalSession.blocksServerAccess(Uri.parse('https://x/api/daily')),
          isFalse);
      expect(
          () => LocalSession.requireServerAccess(
              Uri.parse('https://x/api/daily')),
          returnsNormally);
    });

    test('an unconfirmed local session blocks app requests', () async {
      await LocalSession.start(_record(verifiedAt: fixedNow));
      expect(LocalSession.isActive, isTrue);
      expect(LocalSession.confirmed, isFalse);
      expect(
          LocalSession.blocksServerAccess(Uri.parse('https://x/api/daily')),
          isTrue);
      expect(
          () => LocalSession.requireServerAccess(
              Uri.parse('https://x/api/daily')),
          throwsA(isA<LocalSessionUnconfirmed>()));
    });

    test('the confirmation calls themselves are allowed', () async {
      await LocalSession.start(_record(verifiedAt: fixedNow));
      for (final path in [
        '/auth/passkeys/login/options',
        '/auth/passkeys/login/verify',
        '/auth/verify-user',
      ]) {
        expect(
            LocalSession.blocksServerAccess(Uri.parse('https://x$path')),
            isFalse);
      }
    });

    test('confirmed local session passes', () async {
      await LocalSession.start(_record(verifiedAt: fixedNow));
      LocalSession.markConfirmed();
      expect(LocalSession.confirmed, isTrue);
      expect(
          LocalSession.blocksServerAccess(Uri.parse('https://x/api/daily')),
          isFalse);
    });

    test('blocked access notifies the guard once per attempt', () async {
      var calls = 0;
      LocalSession.onServerAccessBlocked = () => calls++;
      await LocalSession.start(_record(verifiedAt: fixedNow));
      for (var i = 0; i < 3; i++) {
        expect(
            () => LocalSession.requireServerAccess(
                Uri.parse('https://x/api/daily')),
            throwsA(isA<LocalSessionUnconfirmed>()));
      }
      expect(calls, 3);
      await LocalSession.end();
      expect(LocalSession.onServerAccessBlocked, isNull);
    });
  });

  group('session identity', () {
    test('falls back to the local session uid when Firebase has no user',
        () async {
      // في الاختبار مفيش Firebase App، فالمصدر هو الجلسة المحلية
      expect(LocalSession.sessionUidSync(), isNull);
      await LocalSession.start(_record(verifiedAt: fixedNow));
      expect(LocalSession.sessionUidSync(), 'uid-1');
      expect(LocalSession.sessionEmailSync(), 'a@b.c');
      await LocalSession.end();
      expect(LocalSession.sessionUidSync(), isNull);
    });
  });

  group('cached offline permission', () {
    Map<String, dynamic> snapshot({Object? offline}) => {
          'permissions': {
            PermissionsService.offlinePermissionCategory: {
              PermissionsService.offlinePermissionKey: offline,
            },
          },
        };

    test('true means the cached profile may work offline', () {
      expect(PermissionsService.allowsOfflineFromCachedProfile(snapshot(offline: true)),
          isTrue);
    });

    test('missing or false means no offline work', () {
      expect(
          PermissionsService.allowsOfflineFromCachedProfile(
              snapshot(offline: false)),
          isFalse);
      expect(PermissionsService.allowsOfflineFromCachedProfile({}), isFalse);
      expect(
          PermissionsService.allowsOfflineFromCachedProfile({
            'permissions': {
              PermissionsService.offlinePermissionCategory: {}
            }
          }),
          isFalse);
      expect(PermissionsService.allowsOfflineFromCachedProfile(null), isFalse);
    });
  });
}
