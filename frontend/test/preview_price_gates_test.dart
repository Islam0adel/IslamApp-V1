// test/preview_price_gates_test.dart
// كل سعر/مبلغ في صفحات المعاينة والتصدير لازم يكون مقفول بنفس مفتاح
// الشاشة. الاختبار ده بيقرأ الملفات نفسها ويفشل لو لقى سطر بيعرض أو
// بيصدّر سعر من غير بوّابة صلاحية فوقه.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _gateMarkers = [
  'if (canCosts)',
  'if (canCost)',
  'if (_canViewCosts)',
  'if (_canViewWholesale)',
  'if (_canViewAmounts)',
  'if (_canViewSettlementAmounts)',
  // صيغة الشرط الثلاثي: final x = _canViewCosts ? ... : null
  '= _canViewCosts',
  '= _canViewSettlementAmounts',
  'if (!PermissionsService()',
  'if (!_canView',
  'visiblePricesFor(',
  'priceColumnVisible(',
];

const _files = <String, List<String>>{
  'lib/views/dashboard/supplier_history_page.dart': [
    'item.price',
    'item.discountAmount',
    'item.total',
    't.totalAmount',
    'inv.totalAmount',
    '_totalPurchases',
    '_totalSettlements',
  ],
  'lib/views/dashboard/inventory_history_page.dart': [
    'inv.totalWholesale',
    'item.wholesalePrice',
    'item.wholesaleValue',
    'totalWholesale',
  ],
  'lib/views/dashboard/supplier_settlement_history_page.dart': [
    "item['amount']",
    '_totalSettlements',
    '_totalPurchases',
    '_remainingBalance',
    '_totalAmount',
  ],
};

// سطور بتعرّف القيمة أو بتفلترها — مش عرض
const _definitionMarkers = [
  'get _totalAmount',
  'double get ',
  'double _total',
  'final double ',
  '=> _total',
  '_totalPurchases =',
  '_totalSettlements =',
  '_remainingBalance =',
  'sum + ',
  'fold<double>(',
  'fold(',
  '+= ',
  'final balance',
  'double balance',
  'double expected',
];

bool _gated(List<String> lines, int index) {
  for (var i = index; i >= 0 && i >= index - 16; i--) {
    final line = lines[i];
    if (_gateMarkers.any(line.contains)) return true;
  }
  return false;
}

bool _definition(String line) =>
    _definitionMarkers.any(line.contains) ||
    line.trimLeft().startsWith('//') ||
    line.contains('_formatCurrency(double') ||
    line.contains('String _formatCurrency');

void main() {
  _files.forEach((path, tokens) {
    test('كل سعر/مبلغ في $path مقفول بمفتاح', () {
      final lines = File(path).readAsLinesSync();
      final offenders = <String>[];
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (_definition(line)) continue;
        final hit = tokens.where(line.contains).toList();
        if (hit.isEmpty) continue;
        if (!_gated(lines, i)) offenders.add('${i + 1}: ${line.trim()}');
      }
      expect(offenders, isEmpty,
          reason: 'سطور بتعرض/تصدّر سعر من غير بوّابة:\n${offenders.join('\n')}');
    });
  });

  test('بطاقة رصيد المورد مقفولة بمفتاح عرض المبالغ', () {
    final src =
        File('lib/views/dashboard/supplier_settlement_page.dart').readAsStringSync();
    expect(src.contains('canViewSupplierSettlementAmounts'), isTrue);
    final card = src.substring(src.indexOf('Widget _buildBalanceCard()'));
    expect(card.contains('canViewSupplierSettlementAmounts'), isTrue);
  });
}
