// اختبارات مسودة الكتابة المحلية — بيئة معزولة ببيانات وهمية
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:islam_app/services/form_draft_store.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('draft_test');
    Hive.init(dir.path);
    FormDraftStore.ownerOverrideForTest = 'uid-1';
    FormDraftStore.companyOverrideForTest = 'C1';
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  Map<String, dynamic> payload([String name = 'صنف']) =>
      {'statement': name, 'amount': '150'};

  test('يحفظ المسودة ويسترجعها لنفس الصفحة والسجل', () async {
    await FormDraftStore.save(
        page: DraftPages.sales, record: null, data: payload());
    final loaded = await FormDraftStore.load(page: DraftPages.sales);
    expect(loaded, isNotNull);
    expect(loaded!['statement'], 'صنف');
    expect(loaded['amount'], '150');
  });

  test('مسودة سجل تعديل لا تظهر لسجل جديد ولا لصفحة أخرى', () async {
    await FormDraftStore.save(
        page: DraftPages.sales, record: 'doc-9', data: payload());
    expect(await FormDraftStore.load(page: DraftPages.sales), isNull);
    expect(await FormDraftStore.load(page: DraftPages.sales, record: 'doc-8'),
        isNull);
    expect(await FormDraftStore.load(page: DraftPages.purchase, record: 'doc-9'),
        isNull);
    expect(
        (await FormDraftStore.load(page: DraftPages.sales, record: 'doc-9'))![
            'amount'],
        '150');
  });

  test('المسح يزيل المسودة فقط', () async {
    await FormDraftStore.save(
        page: DraftPages.sales, record: null, data: payload());
    await FormDraftStore.save(
        page: DraftPages.journal, record: null, data: payload());
    await FormDraftStore.clear(page: DraftPages.sales);
    expect(await FormDraftStore.load(page: DraftPages.sales), isNull);
    expect(await FormDraftStore.load(page: DraftPages.journal), isNotNull);
  });

  test('مسح كل مسودات الصفحة يشمل كل سجلاتها', () async {
    await FormDraftStore.save(
        page: DraftPages.sales, record: null, data: payload());
    await FormDraftStore.save(
        page: DraftPages.sales, record: 'doc-1', data: payload());
    await FormDraftStore.save(
        page: DraftPages.purchase, record: null, data: payload());
    await FormDraftStore.clearPage(DraftPages.sales);
    expect(await FormDraftStore.load(page: DraftPages.sales), isNull);
    expect(await FormDraftStore.load(page: DraftPages.sales, record: 'doc-1'),
        isNull);
    expect(await FormDraftStore.load(page: DraftPages.purchase), isNotNull);
  });

  test('مسح كل مسودات الشركة الحالية فقط', () async {
    await FormDraftStore.save(
        page: DraftPages.sales, record: null, data: payload());
    FormDraftStore.companyOverrideForTest = 'C2';
    await FormDraftStore.save(
        page: DraftPages.sales, record: null, data: payload('شركة تانية'));
    await FormDraftStore.clearCompany('C1');
    expect(await FormDraftStore.load(page: DraftPages.sales), isNotNull);
    FormDraftStore.companyOverrideForTest = 'C1';
    expect(await FormDraftStore.load(page: DraftPages.sales), isNull);
  });

  test('مسح الجلسة عند الخروج لا يمس حسابًا آخر', () async {
    await FormDraftStore.save(
        page: DraftPages.sales, record: null, data: payload());
    FormDraftStore.ownerOverrideForTest = 'uid-2';
    await FormDraftStore.save(
        page: DraftPages.sales, record: null, data: payload('حساب تاني'));
    FormDraftStore.ownerOverrideForTest = 'uid-1';
    await FormDraftStore.clearForSession();
    expect(await FormDraftStore.load(page: DraftPages.sales), isNull);
    FormDraftStore.ownerOverrideForTest = 'uid-2';
    expect(await FormDraftStore.load(page: DraftPages.sales), isNotNull);
  });

  test('الكتابة تحفظ المسودة بعد التوقف، والاسترجاع يطبقها ويمسحها', () async {
    final controller = TextEditingController();
    Map<String, dynamic> restored = {};
    var restoredCalls = 0;
    final draft = FormDraft(
      pageId: DraftPages.sales,
      snapshot: () => {'note': controller.text},
      restore: (data) async {
        restoredCalls++;
        restored = data;
      },
      debounce: const Duration(milliseconds: 10),
    );
    await draft.load();
    expect(draft.hasDraft.value, isFalse);
    draft.bind([controller]);
    controller.text = 'بند أول';
    await Future<void>.delayed(const Duration(milliseconds: 60));
    final saved = await FormDraftStore.load(page: DraftPages.sales);
    expect(saved, isNotNull);
    expect(saved!['note'], 'بند أول');

    final reopened = FormDraft(
      pageId: DraftPages.sales,
      snapshot: () => {'note': controller.text},
      restore: (data) async {
        restoredCalls++;
        restored = data;
      },
    );
    await reopened.load();
    expect(reopened.hasDraft.value, isTrue);
    await reopened.applyPending();
    expect(restoredCalls, 1);
    expect(restored['note'], 'بند أول');
    expect(reopened.hasDraft.value, isFalse);
    expect(await FormDraftStore.load(page: DraftPages.sales), isNull);

    controller.dispose();
    draft.dispose();
    reopened.dispose();
  });

  test('مسودة معلقة لا تُستبدل بكتابة جديدة قبل قرار المستخدم', () async {
    await FormDraftStore.save(
        page: DraftPages.sales, record: null, data: payload('القديمة'));
    final controller = TextEditingController();
    final draft = FormDraft(
      pageId: DraftPages.sales,
      snapshot: () => {'note': controller.text},
      restore: (_) async {},
      debounce: const Duration(milliseconds: 10),
    );
    await draft.load();
    expect(draft.hasDraft.value, isTrue);
    draft.bind([controller]);
    controller.text = 'الجديدة';
    await Future<void>.delayed(const Duration(milliseconds: 60));
    final saved = await FormDraftStore.load(page: DraftPages.sales);
    expect(saved!['statement'], 'القديمة');

    await draft.discard();
    expect(draft.hasDraft.value, isFalse);
    expect(await FormDraftStore.load(page: DraftPages.sales), isNull);
    controller.dispose();
    draft.dispose();
  });

  test('الحفظ الفوري قبل الإغلاق يكتب آخر كتابة', () async {
    final controller = TextEditingController();
    final draft = FormDraft(
      pageId: DraftPages.journal,
      snapshot: () => {'note': controller.text},
      restore: (_) async {},
      debounce: const Duration(seconds: 30),
    );
    await draft.load();
    draft.bind([controller]);
    controller.text = 'آخر سطر';
    draft.flushNow();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final saved = await FormDraftStore.load(page: DraftPages.journal);
    expect(saved!['note'], 'آخر سطر');
    controller.dispose();
    draft.dispose();
  });

  test('الحفظ الناجح يمسح المسودة', () async {
    final controller = TextEditingController(text: 'x');
    final draft = FormDraft(
      pageId: DraftPages.coding,
      snapshot: () => {'name': controller.text},
      restore: (_) async {},
      debounce: const Duration(milliseconds: 10),
    );
    await draft.load();
    draft.bind([controller]);
    controller.text = 'y';
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(await FormDraftStore.load(page: DraftPages.coding), isNotNull);
    await draft.clear();
    expect(await FormDraftStore.load(page: DraftPages.coding), isNull);
    controller.dispose();
    draft.dispose();
  });
}
