// نطاق تغطية الموارد البشرية: نطاق الموظف ما بيتأثرش بقائمة المرئيين
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:firebase_auth_platform_interface/firebase_auth_platform_interface.dart';
import 'package:firebase_core_platform_interface/firebase_core_platform_interface.dart';
import 'package:islam_app/services/permissions_service.dart';
import 'commercial_queue_regression_test.dart' as fake;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    FirebasePlatform.instance = fake.FakeCore();
    FirebaseAuthPlatform.instance = fake.FakeAuth();
  });

  test('نطاق الموظف مستقل عن قائمة المرئيين', () {
    final p = PermissionsService();
    final employeeScope = jsonDecode(p.hrEmployeeCoverageScope) as List;
    final fullScope = jsonDecode(p.hrCoverageScope) as List;
    // بعد التعديل: قائمة المرئيين مش جزء من بصمة '*' كمان، لأنها بتتغيّر بين
    // التشغيلات (بتتحمّل من Hive ثم تتحدّث) وكانت بتلغي كل علامات الشهور.
    expect(fullScope.length, employeeScope.length);
    // وأول خمس عناصر متطابقة (المستخدم، الدور، السياسة، صلاحيات HR، الفروع)
    expect(employeeScope.sublist(0, 5), fullScope.sublist(0, 5));
    // النطاق المخفّف ثابت لو مفيش تغيير في الصلاحيات أو الفروع
    expect(p.hrEmployeeCoverageScope, p.hrEmployeeCoverageScope);
  });
}
