import 'package:flutter_test/flutter_test.dart';
import 'package:islam_app/models/hr_models.dart';

void main() {
  group('ساعات العمل اليومية في إعدادات الموظف', () {
    test('الافتراضي ٩ لما الحقل مش موجود', () {
      final s = HREmployeeSettingsModel.fromMap({
        'company_code': 'C1',
        'employee_code': 'E1',
      });
      expect(s.workHours, 9);
    });

    test('بيتقرأ من الخادم/الكاش', () {
      final s = HREmployeeSettingsModel.fromMap({
        'company_code': 'C1',
        'employee_code': 'E1',
        'work_hours': 8,
      });
      expect(s.workHours, 8);
    });

    test('بيرجع في toMap للحفظ', () {
      final s = HREmployeeSettingsModel(
        companyCode: 'C1',
        employeeCode: 'E1',
        workHours: 10,
      );
      expect(s.toMap()['work_hours'], 10);
    });

    test('copyWith بيغيّره ويسيب الباقي', () {
      final s = HREmployeeSettingsModel(
        companyCode: 'C1',
        employeeCode: 'E1',
        defaultCheckIn: '16:00',
        defaultCheckOut: '01:00',
      );
      final edited = s.copyWith(workHours: 7);
      expect(edited.workHours, 7);
      expect(edited.defaultCheckIn, '16:00');
      expect(edited.defaultCheckOut, '01:00');
      expect(edited.flexibleHours, isFalse);
    });

    test('قيمة غلط بترجع للافتراضي ٩', () {
      final s = HREmployeeSettingsModel.fromMap({
        'company_code': 'C1',
        'employee_code': 'E1',
        'work_hours': null,
      });
      expect(s.workHours, 9);
    });
  });
}
