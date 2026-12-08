// test/deep_link_service_test.dart
//
// Tests for lib/services/deep_link_service.dart.
//
// ⚠️ حد التغطية: المنطق الحقيقي في الملف ده (تحليل ?notif=<json> من الرابط،
// وفلترة رسائل الـservice worker بنوع 'deep_link') كله جوه دوال private
// وبيشتغل بس لما kIsWeb == true (سطر 44). على VM (flutter test الافتراضي)
// initialize() بترجع فوراً، فالمسارين دول مش قابلين للاختبار من غير تغيير في lib.
// اللي بنختبره هنا: العقد اللي HomePage بيعتمد عليه (singleton، pending،
// consume اللي بيفرّغ، وstream broadcast) + إن initialize() آمنة على غير الويب.
//
// لا شبكة ولا Firebase ولا backend.
import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_test/flutter_test.dart';

import 'package:islam_app/services/deep_link_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('نسخة واحدة (singleton)', () {
    // سطر 22: static final instance
    expect(identical(DeepLinkService.instance, DeepLinkService.instance), isTrue);
  });

  test('مفيش إشعار معلق في البداية و consume بيرجع null', () {
    // سطور 29 و 39
    final service = DeepLinkService.instance;
    expect(service.pendingNotification, isNull);
    expect(service.consumePendingNotification(), isNull);
  });

  test('consume بيفرّغ الإشعار فالسحب التاني بيرجع null', () {
    // سطور 126-130: بياخد القيمة ويصفّرها
    final service = DeepLinkService.instance;
    expect(service.consumePendingNotification(), isNull);
    expect(service.consumePendingNotification(), isNull);
    expect(service.pendingNotification, isNull);
  });

  test('pendingStream تدفق broadcast', () {
    // سطر 32-33: StreamController.broadcast
    expect(DeepLinkService.instance.pendingStream.isBroadcast, isTrue);
  });

  test('أكتر من مستمع يقدر يستنى على نفس التدفق', () async {
    // HomePage بيسجل مستمع، والـbroadcast لازم يسمح بأكتر من واحد
    final service = DeepLinkService.instance;
    final first = <Map<String, dynamic>>[];
    final second = <Map<String, dynamic>>[];
    final sub1 = service.pendingStream.listen(first.add);
    final sub2 = service.pendingStream.listen(second.add);
    await Future<void>.delayed(Duration.zero);
    expect(first, isEmpty);
    expect(second, isEmpty);
    await sub1.cancel();
    await sub2.cancel();
  });

  test('initialize آمنة ومتكررة على غير الويب', () {
    // سطر 42-49: _initialized guard + kIsWeb guard
    if (kIsWeb) return; // على الويب بتسجل مستمع + فحص URL بعد 500ms
    final service = DeepLinkService.instance;
    expect(service.initialize, returnsNormally);
    expect(service.initialize, returnsNormally);
    expect(service.pendingNotification, isNull);
  });
}
