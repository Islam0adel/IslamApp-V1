// اختبارات تفعيل مفاتيح الصلاحيات التي لم تكن تُفحص، وفتح التقرير الموسع
// بصلاحيته مع حماية قيم التكلفة داخله.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:islam_app/services/permissions_service.dart';

String source(String path) => File(path).readAsStringSync();

void main() {
  final ps = PermissionsService();

  group('مفتاح التكويد/اضافة موظف', () {
    test('يُقرأ من مفتاحه الحقيقي في الكتالوج', () {
      ps.debugSetPermissionsForTest(
        {
          'التكويد': {'اضافة موظف': true},
        },
        role: 'employee',
      );
      expect(ps.canAddEmployee, isTrue);

      ps.debugSetPermissionsForTest(
        {
          'التكويد': {'اضافة موظف': false},
        },
        role: 'admin',
      );
      expect(ps.canAddEmployee, isFalse);
    });

    test('إدارة الموظفين وحدها لا تمنح إضافة موظف', () {
      ps.debugSetPermissionsForTest(
        {
          'الموارد البشرية': {'canManageEmployees': true},
        },
        role: 'employee',
      );
      expect(ps.canManageEmployees, isTrue);
      expect(ps.canAddEmployee, isFalse);
    });
  });

  group('مفتاح صلاحيات عامة/صفحة الصلاحيات(الاعدادات)', () {
    test('يُقرأ من مفتاحه الحقيقي في الكتالوج', () {
      ps.debugSetPermissionsForTest(
        {
          'صلاحيات عامة': {'صفحة الصلاحيات(الاعدادات)': true},
        },
        role: 'employee',
      );
      expect(ps.canAccessPermissionsPage, isTrue);
    });

    test('دور إدارة الصلاحيات وحده لا يفتح الصفحة', () {
      ps.debugSetPermissionsForTest(
        {
          'صلاحيات عامة': {'صفحة الصلاحيات(الاعدادات)': false},
        },
        role: 'admin',
      );
      expect(ps.canManagePermissions, isTrue);
      expect(ps.canAccessPermissionsPage, isFalse);
    });

    test('المفتاح وحده بدون الدور لا يفتح الصفحة', () {
      ps.debugSetPermissionsForTest(
        {
          'صلاحيات عامة': {'صفحة الصلاحيات(الاعدادات)': true},
        },
        role: 'employee',
      );
      expect(ps.canManagePermissions, isFalse);
      expect(ps.canAccessPermissionsPage, isTrue);
    });
  });

  group('ربط الفحص بالشاشات', () {
    test('زر إضافة موظف يحتاج المفتاحين معاً', () {
      final src = source('lib/pages/hr/employees/employees_list_page.dart');
      expect(
        src.contains('PermissionsService().canManageEmployees &&\n'
            '              PermissionsService().canAddEmployee'),
        isTrue,
        reason: 'زر إضافة الموظف لازم يفحص canAddEmployee',
      );
      expect(
        src.contains('employee == null && !PermissionsService().canAddEmployee'),
        isTrue,
        reason: 'فتح نموذج الإضافة برمجياً لازم يفحص canAddEmployee',
      );
    });

    test('نموذج الموظف يمنع الإضافة بدون المفتاح', () {
      final src = source('lib/pages/hr/employees/employee_form_page.dart');
      expect(
        src.contains('widget.employee == null && !PermissionsService().canAddEmployee'),
        isTrue,
      );
    });

    test('صفحة الصلاحيات تحتاج المفتاح والدور', () {
      final settings = source('lib/views/dashboard/settings_page.dart');
      expect(settings.contains('.canAccessPermissionsPage'), isTrue);
      final page = source('lib/views/dashboard/permissions_page.dart');
      expect(
        page.contains('_accessDenied = !gate.canManagePermissions || '
            '!gate.canAccessPermissionsPage;'),
        isTrue,
      );
      expect(page.contains('if (_accessDenied) {'), isTrue);
      expect(page.contains('_buildNoAccessScreen(context)'), isTrue);
    });
  });

  group('التقرير الموسع', () {
    test('يُفتح بصلاحية canViewExtendedReport وحدها', () {
      final src = source('lib/views/dashboard/reports_page.dart');
      expect(
        src.contains('if (widget.initialReportType == 3 &&\n'
            '        PermissionsService().canViewExtendedReport) {'),
        isTrue,
      );
      expect(
        src.contains("if (PermissionsService().canViewExtendedReport) {\n"
            "      buttons.add(_reportButton(3, 'صافي الجرد الحالي'));"),
        isTrue,
      );
      // بوابة الفتح ما عادتش تشترط صلاحية التكلفة
      expect(
        src.contains('canViewExtendedReport &&\n'
            '        PermissionsService().canViewReportsPeriod'),
        isFalse,
      );
    });

    test('كارت الهوم يفتح التقرير الموسع بصلاحيته وحدها', () {
      final src = source('lib/views/dashboard/reports_dashboard_page.dart');
      expect(
        src.contains("fallback: canExtended)) {\n"
            "      cards.add(_card(\n"
            "        context,\n"
            "        'التقرير المالي الموسع / صافي الجرد الحالي',"),
        isTrue,
      );
      expect(src.contains('allowed: canExtended)'), isTrue);
    });

    test('صفوف التكلفة تُحمى بصلاحية التكلفة وحدها', () {
      final src = source('lib/views/dashboard/reports_page.dart');
      expect(src.contains('bool get _showCostFigures'), isTrue);
      // لا cast مباشر على قيم الملخص (كان بيكسر لو المفتاح مش موجود)
      expect(
        RegExp(r"_extendedSummary\['[^']+'\]\s*as double").hasMatch(src),
        isFalse,
      );
      // أقسام التكلفة مشروطة في العرض وفي PDF
      expect(src.contains('if (showCost) ...['), isTrue);
      expect(src.contains('if (_showCostFigures)'), isTrue);
      // ومفيش رسالة "غير متاح" للصفحة كلها
      expect(src.contains("'غير متاح'"), isFalse);
    });
  });
}
