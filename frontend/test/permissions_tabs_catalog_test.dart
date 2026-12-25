// test/permissions_tabs_catalog_test.dart
// تبويبات شاشة الصلاحيات ومحتواها وعددها كلهم من قائمة واحدة = أقسام الكتالوج.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:islam_app/services/permission_catalog.dart';

void main() {
  test('قائمة العرض = أقسام الكتالوج بالظبط، وعددها ١٧', () {
    final catalog = emptyPermissionCatalog();
    final sections = permissionSectionsForDisplay();
    expect(sections.length, catalog.length);
    // ١٨ بعد إضافة قسم «تكويد التسعير» (٢٥ ديسمبر)
    expect(sections.length, 18);
    expect(sections.toSet(), catalog.keys.toSet());
    // الترتيب الحالي محفوظ: الأول حركة الخزينة والآخر إدارة المستخدمين
    expect(sections.first, 'حركة الخزينة');
    expect(sections.last, 'إدارة المستخدمين');
  });

  test('أي قسم جديد في الكتالوج يظهر في القائمة من غير تعديل الشاشة', () {
    final catalog = emptyPermissionCatalog();
    final missing = catalog.keys
        .where((s) => !permissionSectionsForDisplay().contains(s))
        .toList();
    expect(missing, isEmpty);
  });

  test('الشاشة تولّد التبويبات والمحتوى والعدد من نفس القائمة', () {
    final src =
        File('lib/views/dashboard/permissions_page.dart').readAsStringSync();
    expect(src.contains('permissionSectionsForDisplay()'), isTrue);
    expect(src.contains('length: sections.length'), isTrue);
    expect(src.contains('for (final section in sections)'), isTrue);
    // عدد ثابت أو قائمة أقسام مكتوبة باليد ممنوعة
    expect(RegExp(r'length: \d+').hasMatch(src), isFalse,
        reason: 'في عدد تبويبات ثابت مكتوب باليد');
    expect(src.contains("Tab(text: '"), isFalse,
        reason: 'في تبويب مكتوب باليد');
    expect(src.contains("buildPermissionsTab('"), isFalse,
        reason: 'في محتوى تبويب مكتوب باليد');
  });

  test('العرض من الكتالوج مش من المستند', () {
    final src =
        File('lib/views/dashboard/permissions_page.dart').readAsStringSync();
    expect(src.contains('catalogPermissionView('), isTrue);
    expect(src.contains("remove('عرض قيمة الجملة')"), isFalse);
  });

  test('مراجعة الشركة بتستخدم نفس ترتيب الأقسام', () {
    final src = File('lib/views/dashboard/company_policy_review_page.dart')
        .readAsStringSync();
    expect(src.contains('permissionSectionsForDisplay()'), isTrue);
  });
}
