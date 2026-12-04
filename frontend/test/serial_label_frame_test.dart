// عرض رقم الإذن فوق صفحات المبيعات: الإطار يعرض serialLabel تحت العنوان
// ولا يعرض شيئًا لو مفيش serialLabel (باقي الصفحات ما تتغيرش).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:islam_app/views/dashboard/commercial/commercial_shared.dart';

void main() {
  testWidgets('serial label shows under the title', (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: CommercialPageFrame(
            title: 'فاتورة مبيعات',
            serialLabel: 'إذن رقم: 4',
            child: SizedBox())));
    expect(find.text('فاتورة مبيعات'), findsOneWidget);
    expect(find.text('إذن رقم: 4'), findsOneWidget);
    expect(find.textContaining('مؤقت'), findsNothing);
  });

  testWidgets('no serial label means nothing extra', (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: CommercialPageFrame(title: 'تقرير', child: SizedBox())));
    expect(find.textContaining('إذن رقم'), findsNothing);
  });
}
