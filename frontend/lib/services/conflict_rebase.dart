// frontend/lib/services/conflict_rebase.dart
//
// إعادة المحاولة بعد التعارض: بنجيب أحدث نسخة من السيرفر، بندمج عليها شغل
// المستخدم، بنحسب base جديد، وبنرجّع العملية للطابور. شغل المستخدم مبيضيعش.
import 'dart:convert';

import 'commercial_service.dart';
import 'daily_service.dart';

enum RebaseOutcome {
  requeued, // العملية رجعت للطابور بالنسخة الجديدة
  needsConfirmation, // حذف على سجل اتعدل عند حد تاني — محتاج تأكيد المستخدم
  serverMissing, // السجل مش موجود على السيرفر خلاص
  needsResolution, // نفس الحقل مختلف عند السيرفر: المستخدم لازم يختار
  unsupported, // قسم لسه مش مغطّى
}

// حقل مختلف بين نسخة السيرفر ونسخة المستخدم (للعرض جنب بعض)
class FieldDiff {
  final String key;
  final String server;
  final String mine;
  const FieldDiff(this.key, this.server, this.mine);
}

// نتيجة الدمج لعرضها في شاشة الفروق لما الدمج مش ممكن
class RebaseResult {
  final RebaseOutcome outcome;
  final List<MapEntry<String, String>> differences;
  // الحقول المختلفة (لما محتاج المستخدم يختار) أو قيم المستخدم (لما السجل اتحذف)
  final List<FieldDiff> fields;
  const RebaseResult(this.outcome,
      [this.differences = const [], this.fields = const []]);
}

class ConflictRebase {
  const ConflictRebase._();

  // مفاتيح إدارية مش جزء من شغل المستخدم
  static const Set<String> _meta = {
    'id',
    'serial',
    'company_code',
    'branch_code',
    'base_updated_at',
    'updated_at',
    'is_deleted',
    'operation_id',
    'revision',
    'attempted',
    'provisional_serial',
    'provisional',
    'created_at',
  };

  // حقول المستخدم تكسب، واللي هو ماتعرضهاش تاخد نسخة السيرفر
  static Map<String, dynamic> merge(
      Map<String, dynamic> server, Map<String, dynamic> mine) {
    final out = <String, dynamic>{...server};
    mine.forEach((key, value) {
      if (_meta.contains(key)) return;
      if (value == null) return;
      if (value is String && value.trim().isEmpty) return;
      out[key] = value;
    });
    final base = server['updated_at']?.toString();
    if (base != null && base.isNotEmpty) out['base_updated_at'] = base;
    return out;
  }

  // الفروق بين نسخة السيرفر ونسخة المستخدم (للحقول اللي المستخدم عدّلها)
  static List<MapEntry<String, String>> differences(
      Map<String, dynamic> server, Map<String, dynamic> mine) {
    final out = <MapEntry<String, String>>[];
    mine.forEach((key, value) {
      if (_meta.contains(key)) return;
      if (value == null) return;
      final mineText = value.toString();
      final serverText = server[key]?.toString() ?? '';
      if (mineText.isEmpty) return;
      if (mineText == serverText) return;
      out.add(MapEntry('$key: السيرفر «$serverText» / عندك «$mineText»', ''));
    });
    return out;
  }

  static String _show(dynamic v) =>
      v == null ? '' : (v is String ? v : (v is num || v is bool ? '$v' : jsonEncode(v)));

  // الحقول اللي قيمة المستخدم فيها مختلفة عن السيرفر، بشكل منظم للشاشة
  static List<FieldDiff> fieldDiffs(
      Map<String, dynamic> server, Map<String, dynamic> mine) {
    final out = <FieldDiff>[];
    mine.forEach((key, value) {
      if (_meta.contains(key)) return;
      if (value == null) return;
      final mineText = _show(value);
      if (mineText.trim().isEmpty) return;
      final serverText = _show(server[key]);
      if (mineText == serverText) return;
      out.add(FieldDiff(key, serverText, mineText));
    });
    return out;
  }

  // يطبّق اختيار المستخدم: الحقول المختارة 'server' ترجع لقيمة السيرفر
  static Map<String, dynamic> mergeWithChoices(Map<String, dynamic> server,
      Map<String, dynamic> mine, Map<String, String> choices) {
    final merged = merge(server, mine);
    choices.forEach((key, pick) {
      if (pick == 'server') {
        if (server.containsKey(key)) {
          merged[key] = server[key];
        } else {
          merged.remove(key);
        }
      }
    });
    return merged;
  }

  // يعيد المحاولة: يجيب أحدث نسخة، يدمج، ويحدّث العملية في الطابور
  static Future<RebaseResult> retry({
    required String section,
    required String companyCode,
    required String key,
    required Map<String, dynamic> op,
    bool confirmDelete = false,
    Map<String, String>? choices,
  }) async {
    switch (section) {
      case 'commercial':
        return _retryCommercial(companyCode, key, op, confirmDelete, choices);
      case 'journal':
        return _retryJournal(companyCode, key, op, confirmDelete, choices);
      default:
        return const RebaseResult(RebaseOutcome.unsupported);
    }
  }

  static Future<RebaseResult> _retryCommercial(String companyCode, String key,
      Map<String, dynamic> op, bool confirmDelete,
      [Map<String, String>? choices]) async {
    final kind = op['kind']?.toString() ?? '';
    final id = op['id']?.toString() ?? '';
    final service = CommercialService();
    // نحدّث النسخة المحلية من السيرفر الأول
    try {
      await service.syncChangesFromServer(kind, companyCode);
    } catch (_) {}
    final server = await service.cachedRecord(kind, companyCode, id);
    if (server == null) {
      final gone = op['data'] is Map
          ? fieldDiffs(const {}, Map<String, dynamic>.from(op['data'] as Map))
          : const <FieldDiff>[];
      return RebaseResult(RebaseOutcome.serverMissing, const [], gone);
    }
    final isDelete = op['action'] == 'delete';
    final base = server['updated_at']?.toString() ?? '';
    if (isDelete) {
      final changed = base.isNotEmpty &&
          op['base_updated_at'] != null &&
          op['base_updated_at'].toString() != base;
      if (changed && !confirmDelete) {
        return const RebaseResult(RebaseOutcome.needsConfirmation);
      }
      await service.rebasePendingDelete(key, base);
      return const RebaseResult(RebaseOutcome.requeued);
    }
    final mine = op['data'] is Map
        ? Map<String, dynamic>.from(op['data'] as Map)
        : <String, dynamic>{};
    final diffs = fieldDiffs(server, mine);
    if (choices == null && diffs.isNotEmpty) {
      return RebaseResult(RebaseOutcome.needsResolution, const [], diffs);
    }
    final merged = mergeWithChoices(server, mine, choices ?? const {});
    await service.rebasePendingSave(key, merged);
    return const RebaseResult(RebaseOutcome.requeued);
  }

  static Future<RebaseResult> _retryJournal(String companyCode, String key,
      Map<String, dynamic> op, bool confirmDelete,
      [Map<String, String>? choices]) async {
    final data = op['data'] is Map
        ? Map<String, dynamic>.from(op['data'] as Map)
        : <String, dynamic>{};
    final branch = data['branch_code']?.toString() ?? '';
    final serial = int.tryParse(data['serial']?.toString() ?? '') ?? 0;
    final service = DailyService();
    try {
      await service.syncChangesFromServer(companyCode);
    } catch (_) {}
    final server = await service.cachedJournalRecord(companyCode, branch, serial);
    if (server == null) {
      return RebaseResult(
          RebaseOutcome.serverMissing, const [], fieldDiffs(const {}, data));
    }
    final base = server['updated_at']?.toString() ?? '';
    if (op['action'] == 'delete') {
      final changed = base.isNotEmpty &&
          data['base_updated_at'] != null &&
          data['base_updated_at'].toString() != base;
      if (changed && !confirmDelete) {
        return const RebaseResult(RebaseOutcome.needsConfirmation);
      }
      await service.rebasePendingDelete(key, base);
      return const RebaseResult(RebaseOutcome.requeued);
    }
    final diffs = fieldDiffs(server, data);
    if (choices == null && diffs.isNotEmpty) {
      return RebaseResult(RebaseOutcome.needsResolution, const [], diffs);
    }
    final merged = mergeWithChoices(server, data, choices ?? const {});
    await service.rebasePendingSave(key, merged);
    return const RebaseResult(RebaseOutcome.requeued);
  }
}
