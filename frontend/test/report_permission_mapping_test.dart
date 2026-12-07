import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

// حارس على صلاحيات التقارير: كل كارت بيستخدم صلاحيته الخاصة، والمفاتيح
// متطابقة بين الفرونت والكتالوج وقالب السيرفر، وقايمة تقارير التكلفة واحدة.
void main() {
  String read(String path) => File(path).readAsStringSync();

  final dashboard = read('lib/views/dashboard/reports_dashboard_page.dart');
  final advanced = read('lib/views/dashboard/advanced_reports_page.dart');
  final service = read('lib/services/permissions_service.dart');
  final catalog = read('lib/services/permission_catalog.dart');
  final authPy = read('../backend/app/routes/auth.py');

  Set<String> reportKeys(String source, String open, String close) {
    // بنختار البلوك اللي فيه مفتاح تقرير معروف، عشان ممكن يكون فيه أكتر من
    // قسم بنفس الاسم في نفس الملف.
    for (var start = source.indexOf(open);
        start > -1;
        start = source.indexOf(open, start + 1)) {
      final end = source.indexOf(close, start);
      final block = source.substring(start, end);
      if (!block.contains('تحليل تجميع المنتجات')) continue;
      return RegExp(r"""['"]([^'"]+)['"]\s*:""")
          .allMatches(block)
          .map((m) => m.group(1)!)
          .where((k) => k != 'التقارير')
          .toSet();
    }
    fail('مفيش قسم التقارير في $open');
  }

  test('كل كارت تقرير بيستخدم صلاحيته الخاصة مش صلاحية كارت تاني', () {
    final cards = RegExp(
            r"""'id': (\d+),\s*'name': '([^']+)',\s*'permission': \(PermissionsService p\) => p\.(\w+)""")
        .allMatches(dashboard)
        .toList();
    expect(cards.length, 14);
    for (final card in cards) {
      final id = int.parse(card.group(1)!);
      expect(card.group(3), 'canViewAdvancedReport$id',
          reason: 'كارت $id (${card.group(2)}) بيستخدم ${card.group(3)}');
    }
    // التقارير الأساسية بصلاحياتها الخاصة برضه
    expect(dashboard.contains('canViewReportsSales'), isTrue);
    expect(dashboard.contains('canViewReportsPeriod'), isTrue);
    expect(dashboard.contains('canViewExtendedReport'), isTrue);
  });

  test('مفاتيح التقارير متطابقة بين الكتالوج والخدمة وقالب السيرفر', () {
    final catalogKeys = reportKeys(catalog, "'التقارير': {", '},');
    final serviceKeys = reportKeys(service, "'التقارير': {", '},');
    final authKeys = reportKeys(authPy, '"التقارير": {', '},');
    expect(catalogKeys.length, 18);
    expect(serviceKeys, catalogKeys);
    expect(authKeys, catalogKeys);
  });

  test('قايمة تقارير التكلفة واحدة في اللوحتين', () {
    final ids = RegExp(r'_costDerivedReportIds = \{([^}]*)\}');
    final dashboardIds = ids.firstMatch(dashboard)!.group(1)!.trim();
    final advancedIds = ids.firstMatch(advanced)!.group(1)!.trim();
    expect(dashboardIds, advancedIds);
    expect(dashboardIds, '6, 7, 8, 9, 10, 12, 15');
  });

  test('كل getter صلاحية بيشاور على مفتاح موجود في الكتالوج', () {
    final getters = RegExp(
            r"""bool get (can\w+)\s*=>\s*hasPermission\(\s*'([^']+)'\s*,\s*'([^']+)'""",
            dotAll: true)
        .allMatches(service);
    expect(getters, isNotEmpty);
    for (final g in getters) {
      final category = g.group(2)!;
      final key = g.group(3)!;
      final start = catalog.indexOf("'$category': {");
      expect(start, greaterThan(-1), reason: 'قسم $category مش في الكتالوج');
      final end = catalog.indexOf('}', start);
      expect(catalog.substring(start, end).contains("'$key'"), isTrue,
          reason: '${g.group(1)} بيشاور على مفتاح مش موجود: $category / $key');
    }
  });

  test('كل كارت ليه مفتاح ظهور صفحة في الفرونت والسيرفر والعقد', () {
    final visibility = read('lib/services/page_visibility.dart');
    final contract =
        jsonDecode(read('../contracts/page_visibility.json')) as Map;
    final contractKeys = (contract['keys'] as List).cast<String>().toSet();
    final backend = read('../backend/app/core/page_visibility.py');
    final names = RegExp(r"'name': '([^']+)'")
        .allMatches(dashboard)
        .map((m) => m.group(1)!)
        .toList();
    expect(names.length, 14);
    for (final name in names) {
      final key = 'إظهار $name';
      expect(visibility.contains("'$key'"), isTrue, reason: 'مفتاح ناقص: $key');
      expect(contractKeys.contains(key), isTrue, reason: 'العقد ناقص: $key');
      expect(backend.contains("'$key'"), isTrue, reason: 'السيرفر ناقص: $key');
    }
  });
}
