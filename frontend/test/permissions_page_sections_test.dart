// frontend/test/permissions_page_sections_test.dart
// كل قسم في كتالوج الصلاحيات لازم يكون له تبويب ومحتوى في شاشة الصلاحيات.
// (بعد التنظيف: الشاشة بتولّد التبويبات والمحتوى من قائمة واحدة = الكتالوج،
// فالضمان بقى على القائمة المشتركة مش على سطور مكتوبة باليد.)
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:islam_app/services/permission_catalog.dart';

String source(String path) => File(path).readAsStringSync();

void main() {
  test('كل أقسام الكتالوج ليها تبويب ومحتوى في شاشة الصلاحيات', () {
    final src = source('lib/views/dashboard/permissions_page.dart');
    final catalog = emptyPermissionCatalog();
    final sections = permissionSectionsForDisplay();

    // القائمة المشتركة فيها كل أقسام الكتالوج بالظبط
    expect(sections.toSet(), catalog.keys.toSet());
    expect(sections.length, catalog.length);

    // والشاشة بتستخدمها للتبويبات والمحتوى والعدد
    expect(src.contains('permissionSectionsForDisplay()'), isTrue);
    expect(src.contains('for (final section in sections)'), isTrue);
    expect(src.contains('length: sections.length'), isTrue);
  });

  test('قسم الكود الافتراضى موجود في الشاشة بالاسم الصحيح', () {
    expect(permissionSectionsForDisplay(), contains('الكود الافتراضى'));
    final src = source('lib/views/dashboard/permissions_page.dart');
    expect(src.contains('permissionSectionsForDisplay()'), isTrue);
  });
}
