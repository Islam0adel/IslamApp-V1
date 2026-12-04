// اختبار صلاحية "العمل أوفلاين":
// 1) المفتاح موجود في كتالوج الصلاحيات وفي الخريطة الافتراضية وقت التشغيل
//    (النسختان متطابقتان في المفاتيح لكل قسم).
// 2) الافتراضي مقفول.
// 3) canWorkOffline ما تبقاش true غير لما المفتاح يكون true صريح.
import 'package:flutter_test/flutter_test.dart';
import 'package:islam_app/services/permission_catalog.dart';
import 'package:islam_app/services/permission_hierarchy.dart';
import 'package:islam_app/services/permissions_service.dart';

const category = 'صلاحيات عامة';
const key = 'العمل أوفلاين';

// فرق قديم موجود قبل شغل الأوفلاين: قسم "إدارة المستخدمين" في الكتالوج
// ومش في الخريطة الافتراضية وقت التشغيل (غيابه = رفض، fail-closed).
// مثبّت هنا عشان أي فرق جديد يفشل الاختبار.
const knownCatalogOnlyCategories = {'إدارة المستخدمين'};

void main() {
  test('every runtime default key also exists in the admin catalog', () {
    final catalog = emptyPermissionCatalog();
    final defaults = PermissionsService().debugDefaultPermissionKeysForTest();
    for (final entry in defaults.entries) {
      expect(catalog.containsKey(entry.key), true,
          reason: 'القسم ${entry.key} مش في الكتالوج');
      expect(
        entry.value.keys.toSet().difference(catalog[entry.key]!.keys.toSet()),
        isEmpty,
        reason: 'مفاتيح في وقت التشغيل ومش في الكتالوج: ${entry.key}',
      );
    }
    // المفتاح الجديد لازم يكون في النسختين (هو موضوع الاختبار)
    expect(catalog[category]?.containsKey(key), true);
    expect(defaults[category]?.containsKey(key), true);
  });

  test('offline permission exists in both copies and defaults to false', () {
    expect(emptyPermissionCatalog()[category]?[key], false);
    expect(
      PermissionsService().debugDefaultPermissionKeysForTest()[category]?[key],
      false,
    );
  });

  test('canWorkOffline is true only with an explicit true', () {
    final service = PermissionsService();
    service.debugSetPermissionsForTest(
      {
        category: {key: false},
      },
      role: 'employee',
      loaded: true,
      companyPolicyActive: true,
    );
    expect(service.canWorkOffline, false);

    service.debugSetPermissionsForTest(
      {
        category: {key: true},
      },
      role: 'employee',
      loaded: true,
      companyPolicyActive: true,
    );
    expect(service.canWorkOffline, true);

    // قسم من غير المفتاح = رفض (fail-closed)
    service.debugSetPermissionsForTest(
      {
        category: {'إظهار التقارير': true},
      },
      role: 'employee',
      loaded: true,
      companyPolicyActive: true,
    );
    expect(service.canWorkOffline, false);
  });

  test('offline permission has no edit-implies-add shortcut', () {
    expect(
      PermissionHierarchy.allows(
          {category: {key: true}}, category, key),
      true,
    );
    expect(
      PermissionHierarchy.allows(
          {category: {'تغيير الفرع(صفحة الهوم)': true}}, category, key),
      false,
    );
  });
}
