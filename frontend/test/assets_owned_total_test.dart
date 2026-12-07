import 'package:flutter_test/flutter_test.dart';
import 'package:islam_app/views/dashboard/reports_page.dart';

void main() {
  group('computeAssetsOwnedTotal', () {
    test('sums the three displayed lines only', () {
      expect(
        computeAssetsOwnedTotal(
            inventoryValue: 1000.0, cash: 200.0, customers: 300.0),
        1500.0,
      );
    });

    test('sales treasury balances are not part of the total', () {
      const inventory = 1000.0;
      const cash = 200.0;
      const customers = 300.0;
      const salesTreasury = 500.0;

      final total = computeAssetsOwnedTotal(
          inventoryValue: inventory, cash: cash, customers: customers);

      expect(total, inventory + cash + customers);
      expect(total, isNot(closeTo(inventory + cash + customers + salesTreasury, 0.01)));
    });

    test('empty section totals zero', () {
      expect(
        computeAssetsOwnedTotal(
            inventoryValue: 0.0, cash: 0.0, customers: 0.0),
        0.0,
      );
    });
  });
}
