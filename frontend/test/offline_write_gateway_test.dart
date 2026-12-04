// اختبار بوابة الكتابة أوفلاين (requireOfflineWritePermission) في الحالات الأربعة:
// 1) متصل فعلاً + بدون صلاحية  → يمر (السلوك القديم زي ما هو).
// 2) أوفلاين + بدون صلاحية      → يرمي رسالة الرفض الموحّدة.
// 3) أوفلاين + معاه الصلاحية    → يمر من غير أي فحص شبكة.
// 4) متصل + معاه الصلاحية       → يمر فورًا كذلك.
//
// ملاحظة: الحالة (2) بتتأسس على دليل اتصال حقيقي (ConnectivityState)، مش على
// navigator.onLine — بنحقن الدليل من نتائج فعلية مسجّلة (markOffline/markOnline)
// اللي بتتكتب أصلًا من فشل/نجاح الطلبات الحقيقية.
import 'package:flutter_test/flutter_test.dart';
import 'package:islam_app/services/connectivity_state.dart';
import 'package:islam_app/services/offline_write_queue.dart';
import 'package:islam_app/services/permissions_service.dart';

const category = 'صلاحيات عامة';
const key = 'العمل أوفلاين';

void setOfflinePermission(bool value) {
  PermissionsService().debugSetPermissionsForTest(
    {
      category: {key: value},
    },
    role: 'employee',
    loaded: true,
    companyPolicyActive: true,
  );
}

void main() {
  tearDown(() {
    ConnectivityState.markUnknown();
  });

  test('online + no permission passes (old behaviour kept)', () async {
    setOfflinePermission(false);
    ConnectivityState.markOnline();
    await expectLater(requireOfflineWritePermission(), completes);
  });

  test('offline + no permission is refused with the unified message', () async {
    setOfflinePermission(false);
    ConnectivityState.markOffline();
    await expectLater(
      requireOfflineWritePermission(),
      throwsA(equals(offlineWriteDeniedMessage)),
    );
  });

  test('offline + permission passes', () async {
    setOfflinePermission(true);
    ConnectivityState.markOffline();
    await expectLater(requireOfflineWritePermission(), completes);
  });

  test('online + permission passes', () async {
    setOfflinePermission(true);
    ConnectivityState.markOnline();
    await expectLater(requireOfflineWritePermission(), completes);
  });
}
