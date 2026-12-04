// ترتيب إفراغ الطوابير: التكويد قبل المبيعات (في المسارين).
// السبب: عميل اتضاف أوفلاين لازم يوصل السيرفر قبل فاتورة بتشاور على كوده،
// وإلا الفاتورة تتحسب على سجل تاني بنفس الكود عند موظف مختلف.
import 'package:flutter_test/flutter_test.dart';
import 'package:islam_app/services/queue_drain_order.dart';

void main() {
  test('coding queue drains before the commercial queue', () async {
    final calls = <String>[];
    await drainCodingBeforeCommercial(
      companyCode: 'C1',
      coding: (c) async => calls.add('coding:$c'),
      commercial: (c) async => calls.add('commercial:$c'),
    );
    expect(calls, ['coding:C1', 'commercial:C1']);
  });

  test('a coding failure still lets the sales queue drain', () async {
    final calls = <String>[];
    await expectLater(
      drainCodingBeforeCommercial(
        companyCode: 'C1',
        coding: (c) async {
          calls.add('coding:$c');
          throw StateError('coding failed');
        },
        commercial: (c) async => calls.add('commercial:$c'),
      ),
      throwsStateError,
    );
    expect(calls, ['coding:C1', 'commercial:C1']);
  });
}
