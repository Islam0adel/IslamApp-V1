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
    // 19 = 18 مفتاح تقرير + «عرض أسعار التكلفة» (مفتاح أرقام التكلفة الجديد)
    expect(catalogKeys.length, 19);
    expect(serviceKeys, catalogKeys);
    expect(authKeys, catalogKeys);
  });

  // من ٢٣ ديسمبر: الثابت القديم _costDerivedReportIds اتشال من اللوحتين،
  // وقايمة التقارير اللي أرقامها كلها تكلفة بقت في الصفحة المتقدمة باسم
  // _costOnlyReportIds. اللوحة بتفتح التقرير بصلاحيته وحدها، وبيانات
  // التكلفة بتختفي جوه التقرير نفسه مش الكارت.
  test('قايمة تقارير التكلفة في مكانها الجديد: صلاحية التقرير وحدها تفتحه', () {
    final ids = RegExp(r'_costOnlyReportIds = \{([^}]*)\}');
    expect(ids.firstMatch(advanced)!.group(1)!.trim(), '6, 7, 8, 9, 10, 12, 15',
        reason: 'قايمة التقارير المبنية على التكلفة في الصفحة المتقدمة');
    expect(ids.hasMatch(dashboard), isFalse,
        reason: 'اللوحة ما بقتش تحتفظ بقايمة تقارير التكلفة');
    expect(dashboard.contains('_costDerivedReportIds'), isFalse);
    expect(advanced.contains('_costDerivedReportIds'), isFalse);
    // اللوحة بتفلتر الكارت على صلاحية التقرير بس، بلا شرط صلاحية التكلفة
    expect(
        dashboard.contains("final bool hasPermission = report['permission'](perms);"),
        isTrue);
    expect(dashboard.contains('canViewCostPrices'), isFalse,
        reason: 'اللوحة ما بقتش تمنع كارت التكلفة');
    // والتقرير نفسه بيخفي أعمدة التكلفة لمن لا يملكها بدل ما يمنع الفتح
    for (final helper in [
      '_hideCostData',
      '_hideCostSummary',
      '_isCostColumn',
      '_isMoneyColumn'
    ]) {
      expect(advanced.contains(helper), isTrue, reason: 'ناقص: $helper');
    }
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
