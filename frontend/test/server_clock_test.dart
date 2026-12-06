// اختبارات ساعة السيرفر في نقاط الاستكمال
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:islam_app/services/server_clock.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('server_time في الرد هو المصدر الأول', () {
    expect(
        ServerClock.resolve(
            payload: {'server_time': '2026-12-06T08:00:00+00:00'},
            rows: [
              {'updated_at': '2026-12-06T07:00:00Z'}
            ]),
        '2026-12-06T08:00:00.000Z');
  });

  test('من غير server_time نستخدم أكبر updated_at في الصفوف', () {
    expect(
        ServerClock.resolve(payload: null, rows: [
          {'updated_at': '2026-12-06T07:00:00Z'},
          {'updated_at': '2026-12-06T09:30:00Z'},
          {'id': 3},
        ]),
        '2026-12-06T09:30:00.000Z');
  });

  test('رد فاضي تمامًا لا يقدّم النقطة ولا يكتب ساعة الجهاز', () async {
    expect(ServerClock.resolve(payload: const {}, rows: const []), isNull);
    SharedPreferences.setMockInitialValues({'k': '2026-12-01T00:00:00.000Z'});
    final prefs = await SharedPreferences.getInstance();
    final wrote =
        await ServerClock.store((k, v) => prefs.setString(k, v), 'k', null);
    expect(wrote, false);
    expect(prefs.getString('k'), '2026-12-01T00:00:00.000Z');
  });
}
