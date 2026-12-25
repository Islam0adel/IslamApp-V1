// frontend/test/permissions_page_sections_test.dart
// كل قسم في كتالوج الصلاحيات لازم يكون له تبويب ومحتوى في شاشة الصلاحيات.
// (القائمة كانت مكتوبة باليد، فأي قسم جديد كان بيغيب عن الشاشة.)
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:islam_app/services/permission_catalog.dart';

String source(String path) => File(path).readAsStringSync();

void main() {
  test('كل أقسام الكتالوج ليها تبويب ومحتوى في شاشة الصلاحيات', () {
    final src = source('lib/views/dashboard/permissions_page.dart');
    final catalog = emptyPermissionCatalog();

    final missingTab = <String>[];
    final missingView = <String>[];
    for (final section in catalog.keys) {
      // التبويب مكتوب إما const Tab(text: '..') أو Tab(text: '..')
      final hasTab = src.contains("Tab(text: '$section')") ||
          src.contains("text: '$section',");
      final hasView = src.contains("buildPermissionsTab('$section')") ||
          src.contains("buildPermissionsTab(\n                                  '$section',");
      if (!hasTab) missingTab.add(section);
      if (!hasView) missingView.add(section);
    }

    expect(missingTab, isEmpty,
        reason: 'أقسام في الكتالوج بدون تبويب في شاشة الصلاحيات');
    expect(missingView, isEmpty,
        reason: 'أقسام في الكتالوج بدون buildPermissionsTab');
    // عدد التبويبات = عدد أقسام الكتالوج بالظبط (مفيش قسم زيادة أو ناقص)
    // أسماء الأقسام اللي ليها محتوى: single-line أو متعدد الأسطر
    final names = RegExp(r"buildPermissionsTab\(\s*'([^']+)'")
        .allMatches(src)
        .map((m) => m.group(1)!)
        .toSet();
    expect(names.length, catalog.length,
        reason: 'عدد تبويبات الصلاحيات لازم يساوي عدد أقسام الكتالوج');
    expect(names, catalog.keys.toSet());
  });

  test('قسم الكود الافتراضى موجود في الشاشة بالاسم الصحيح', () {
    final src = source('lib/views/dashboard/permissions_page.dart');
    expect(src.contains("'الكود الافتراضى'"), isTrue);
    expect(src.contains("buildPermissionsTab('الكود الافتراضى')") ||
        src.contains("'الكود الافتراضى',"), isTrue);
  });
}
