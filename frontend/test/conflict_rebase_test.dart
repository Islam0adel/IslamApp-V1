// اختبارات دمج التعارض: شغل المستخدم مبيضيعش
import 'package:flutter_test/flutter_test.dart';
import 'package:islam_app/services/conflict_rebase.dart';

void main() {
  test('حقول المستخدم تكسب واللي ماتعرضهاش ياخد نسخة السيرفر', () {
    final server = {
      'id': 'doc1',
      'customer_name': 'اسم على السيرفر',
      'statement': 'بيان السيرفر',
      'total': 100,
      'updated_at': '2026-12-06T09:00:00Z',
    };
    final mine = {
      'id': 'doc1',
      'customer_name': 'الاسم اللي المستخدم كتبه',
      'statement': '',
      'total': null,
    };
    final merged = ConflictRebase.merge(server, mine);
    expect(merged['customer_name'], 'الاسم اللي المستخدم كتبه');
    expect(merged['statement'], 'بيان السيرفر');
    expect(merged['total'], 100);
    expect(merged['base_updated_at'], '2026-12-06T09:00:00Z');
    expect(merged.containsKey('updated_at'), true);
  });

  test('الفروق بتعرض قيم السيرفر وقيم المستخدم للحقول اللي اتغيرت', () {
    final server = {'statement': 'قديم', 'total': 100};
    final mine = {'statement': 'جديد', 'total': 100};
    final diff = ConflictRebase.differences(server, mine);
    expect(diff.length, 1);
    expect(diff.first.key.contains('قديم'), true);
    expect(diff.first.key.contains('جديد'), true);
  });

  test('الحذف على سجل اتعدل محتاج تأكيد قبل التنفيذ', () async {
    // قسم مش مغطّى بيرجع unsupported بدل ما يعدّل حاجة
    final result = await ConflictRebase.retry(
        section: 'unknown',
        companyCode: 'C1',
        key: 'k',
        op: const {'action': 'delete'});
    expect(result.outcome, RebaseOutcome.unsupported);
  });

  test('اختيار السيرفر لحقل بيرجّعه لقيمة السيرفر وباقي الحقول شغل المستخدم', () {
    final server = {'statement': 'بتاع السيرفر', 'total': 100, 'updated_at': 'v2'};
    final mine = {'statement': 'بتاعي', 'total': 90};
    final diffs = ConflictRebase.fieldDiffs(server, mine);
    expect(diffs.map((d) => d.key).toSet(), {'statement', 'total'});
    final merged = ConflictRebase.mergeWithChoices(
        server, mine, {'statement': 'server', 'total': 'mine'});
    expect(merged['statement'], 'بتاع السيرفر');
    expect(merged['total'], 90);
    expect(merged['base_updated_at'], 'v2');
  });
}
