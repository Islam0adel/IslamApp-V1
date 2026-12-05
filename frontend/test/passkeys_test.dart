// frontend/test/passkeys_test.dart
import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:islam_app/services/passkey_platform_types.dart';
import 'package:islam_app/services/passkey_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('base64url helpers', () {
    test('round trip with and without padding', () {
      final rng = Random(42);
      for (final len in [1, 2, 3, 16, 32, 64, 255]) {
        final bytes = List<int>.generate(len, (_) => rng.nextInt(256));
        final enc = passkeyB64urlEncode(bytes);
        expect(enc.contains('='), isFalse);
        expect(passkeyB64urlDecode(enc), bytes);
        // نفس البايتات بصيغة base64 قياسية مع مساواة تُقبل أيضًا
        expect(passkeyB64urlDecode(base64Encode(bytes)), bytes);
      }
    });
  });

  group('PasskeyPlatformException mapping', () {
    test('cancel/gesture names', () {
      expect(const PasskeyPlatformException('NotAllowedError').isCancelOrGesture, isTrue);
      expect(const PasskeyPlatformException('AbortError').isCancelOrGesture, isTrue);
      expect(const PasskeyPlatformException('SecurityError').isCancelOrGesture, isFalse);
    });
    test('unsupported names', () {
      expect(const PasskeyPlatformException('SecurityError').isUnsupported, isTrue);
      expect(const PasskeyPlatformException('NotSupportedError').isUnsupported, isTrue);
      expect(const PasskeyPlatformException('NotAllowedError').isUnsupported, isFalse);
    });
  });

  group('PasskeyInfo.fromJson', () {
    test('parses backend payload', () {
      final info = PasskeyInfo.fromJson({
        'id': 'abc123',
        'device_label': 'iPhone',
        'rp_id': 'example.com',
        'created_at': '2026-12-05T10:00:00.000Z',
        'last_used_at': null,
      });
      expect(info.id, 'abc123');
      expect(info.deviceLabel, 'iPhone');
      expect(info.rpId, 'example.com');
      expect(info.createdAt, isNotNull);
      expect(info.lastUsedAt, isNull);
    });

    test('defaults for missing fields', () {
      final info = PasskeyInfo.fromJson({});
      expect(info.deviceLabel, 'جهاز');
      expect(info.createdAt, isNull);
    });
  });

  group('local passkey flag', () {
    test('default is false, set true, then cleared', () async {
      SharedPreferences.setMockInitialValues({});
      final service = PasskeyService();
      expect(await service.hasLocalPasskey(), isFalse);
      await service.setLocalPasskey(true);
      expect(await service.hasLocalPasskey(), isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(PasskeyService.kAvailabilityFlag), isTrue);
      await service.setLocalPasskey(false);
      expect(await service.hasLocalPasskey(), isFalse);
      expect(prefs.getBool(PasskeyService.kAvailabilityFlag), isNull);
    });
  });

  group('oneTimeLegacyCleanup', () {
    test('removes legacy remember-me keys once', () async {
      SharedPreferences.setMockInitialValues({
        'saved_password': 'secret',
        'saved_email': 'a@b.c',
        'remember_me': true,
        'unrelated_key': 'keepme',
      });
      await PasskeyService.oneTimeLegacyCleanup();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('saved_password'), isNull);
      expect(prefs.getString('saved_email'), isNull);
      expect(prefs.getBool('remember_me'), isNull);
      expect(prefs.getString('unrelated_key'), 'keepme');
      expect(prefs.getBool(PasskeyService.kLegacyCleanupFlag), isTrue);

      // المرة الثانية لا تمس شيئًا جديدًا
      await prefs.setString('remember_me', 'x');
      await PasskeyService.oneTimeLegacyCleanup();
      expect(prefs.getString('remember_me'), 'x');
    });
  });
}
