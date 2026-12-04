// frontend/test/treasury_pending_effects_test.dart
// اختبار حقيقي لدالة دمج أثر المعلّقات على أرصدة الخزائن (دالة نقية بلا Hive).
// القاعدة نفسها التي يطبقها الخادم: من الخزينة −المبلغ، إلى الخزينة +المبلغ.
import 'package:flutter_test/flutter_test.dart';
import 'package:islam_app/services/treasury_transfer_service.dart';

Map<String, dynamic> _row({
  required String id,
  required double amount,
  String from = 'الرئيسية',
  String to = 'فرعية',
  String branch = 'B1',
  String date = '2026-12-03',
}) =>
    {
      'id': id,
      'company_code': 'C1',
      'branch_code': branch,
      'amount': amount,
      'from_treasury': from,
      'to_treasury': to,
      'date': date,
    };

Map<String, dynamic> _saveOp(String key, Map<String, dynamic> data) => {
      '_key': key,
      'action': 'save',
      'data': data,
      'company_code': 'C1',
      'discarded': false,
      'blocked_conflict': false,
    };

Map<String, dynamic> _deleteOp(String key, Map<String, dynamic> data) => {
      '_key': key,
      'action': 'delete',
      'data': data,
      'company_code': 'C1',
      'discarded': false,
      'blocked_conflict': false,
    };

bool _all(Map row) => true;

void main() {
  test('حفظ معلّق جديد يحرّك الخزينتين فورًا', () {
    final out = TreasuryTransferService.mergePendingEffects(
      serverRows: const [],
      pendingOps: [_saveOp('t1', _row(id: 't1', amount: 100))],
      include: _all,
    );
    expect(out['الرئيسية'], -100);
    expect(out['فرعية'], 100);
  });

  test('بعد وصول السجل للخادم: الأثر لا يُحسب مرتين', () {
    final row = _row(id: 't1', amount: 100);
    final out = TreasuryTransferService.mergePendingEffects(
      serverRows: [row],
      pendingOps: [_saveOp('t1', row)],
      include: _all,
    );
    expect(out['الرئيسية'], 0);
    expect(out['فرعية'], 0);
  });

  test('تعديل معلّق: يُحسب الفرق فقط لا المبلغ كاملًا', () {
    final out = TreasuryTransferService.mergePendingEffects(
      serverRows: [_row(id: 't1', amount: 100)],
      pendingOps: [_saveOp('t1', _row(id: 't1', amount: 250))],
      include: _all,
    );
    expect(out['الرئيسية'], -150);
    expect(out['فرعية'], 150);
  });

  test('حذف معلّق يعكس أثر السجل الموجود على الخادم', () {
    final row = _row(id: 't1', amount: 100);
    final out = TreasuryTransferService.mergePendingEffects(
      serverRows: [row],
      pendingOps: [_deleteOp('t1', row)],
      include: _all,
    );
    expect(out['الرئيسية'], 100);
    expect(out['فرعية'], -100);
  });

  test('عملية مرفوضة أو مسقوطة بلا أثر إطلاقًا', () {
    final rejected = _saveOp('t1', _row(id: 't1', amount: 100))
      ..['blocked_conflict'] = true;
    final discarded = _saveOp('t2', _row(id: 't2', amount: 100))
      ..['discarded'] = true;
    final out = TreasuryTransferService.mergePendingEffects(
      serverRows: const [],
      pendingOps: [rejected, discarded],
      include: _all,
    );
    expect(out, isEmpty);
  });

  test('مرشّح التاريخ/الفرع يستثني العملية كما يستثني أثر الخادم', () {
    final out = TreasuryTransferService.mergePendingEffects(
      serverRows: const [],
      pendingOps: [
        _saveOp('t1', _row(id: 't1', amount: 100, branch: 'B2')),
      ],
      include: (row) => row['branch_code'] == 'B1',
    );
    expect(out, isEmpty);
  });

  test('حفظ جديد + حذف سجل آخر في نفس الخزينتين', () {
    final out = TreasuryTransferService.mergePendingEffects(
      serverRows: [_row(id: 'old', amount: 40)],
      pendingOps: [
        _deleteOp('old', _row(id: 'old', amount: 40)),
        _saveOp('new', _row(id: 'new', amount: 70)),
      ],
      include: _all,
    );
    expect(out['الرئيسية'], -30); // +40 من الحذف و -70 من الحفظ
    expect(out['فرعية'], 30);
  });
}
