// frontend/lib/services/supplier_settlement_service.dart
import 'cache_partitions.dart';
import 'journal_cache.dart';

import 'dart:convert';
import 'package:hive_flutter/hive_flutter.dart';
import 'daily_service.dart';
import '../core/constants.dart';
import '../models/supplier_settlement_model.dart';
import 'auth_http.dart';
import 'permissions_service.dart';
import 'read_authorization_snapshot.dart';
import 'staged_changes.dart';
import 'sync_read_access.dart';
import 'dart:async';
import 'offline_write_queue.dart';

// خدمة تسويات الموردين: تحفظ التسويات محليًا وتزامنها مع الخادم
class SupplierSettlementService {
  final String baseUrl = ApiConstants.baseUrl;

  // يعيد صندوق التسويات المحلي
  Box get _box => CachePartitions.box('supplier_settlement_box');

  // ينشئ معرّف ربط جديدًا للتسوية
  String newLinkId() => 'supplier-${DateTime.now().microsecondsSinceEpoch}';

  // ============================================================
  // هل الفرع = كل الفروع؟
  // ============================================================

  // يحدد هل المقصود كل الفروع
  bool _isAllBranches(String? branchCode) =>
      branchCode == null ||
      branchCode.isEmpty ||
      branchCode == 'all' ||
      branchCode == 'الكل' ||
      branchCode == 'كل الفروع';

  // ============================================================
  // رصيد التسويات لمورد
  //
  // لو الفرع = all يتم حساب كل الفروع.
  // ============================================================

  // يحسب إجمالي تسويات المورد
  Future<double> getSupplierSettlementTotal(
    String companyCode,
    String branchCode,
    String supplierName,
  ) async {
    return CachePartitions.run(() async {
      double total = 0.0;

      for (final key in _box.keys) {
        final raw = _box.get(key);
        if (raw is! List) continue;

        for (final item in raw) {
          final map = _toMap(item);

          if (map.isEmpty || map['is_deleted'] == true) continue;
          if (map['company_code']?.toString() != companyCode) continue;

          if (!_isAllBranches(branchCode) &&
              map['branch_code']?.toString() != branchCode) {
            continue;
          }

          if (map['supplier_name']?.toString() != supplierName) {
            continue;
          }

          total += _toDouble(map['amount']);
        }
      }

      return total;
    });
  }

  // ============================================================
  // السيريال التالي
  //
  // يتم الترقيم لكل شركة + فرع.
  // ============================================================

  // lib/services/supplier_settlement_service.dart

// يحسب الرقم التسلسلي التالي
  int _getNextSerial(String companyCode, String branchCode) {
    int maxSerial = 0;

    for (final key in _box.keys) {
      final raw = _box.get(key);
      if (raw is! List) continue;

      for (final item in raw) {
        final map = _toMap(item);
        if (map.isEmpty) continue; // تشمل السجلات المحذوفة

        if (map['company_code']?.toString() != companyCode ||
            map['branch_code']?.toString() != branchCode) {
          continue;
        }

        final serial = _toInt(map['serial']);
        if (serial > maxSerial) maxSerial = serial;
      }
    }

    // المعلّقات غير المرفوعة تحجز أرقامها أيضًا
    final pendingBox =
        CachePartitions.box('supplier_settlement_pending_box');
    for (final k in pendingBox.keys) {
      final raw = pendingBox.get(k);
      if (raw is! Map || raw['discarded'] == true) continue;
      final data = raw['data'];
      if (data is! Map) continue;
      if (data['company_code']?.toString() != companyCode ||
          data['branch_code']?.toString() != branchCode) {
        continue;
      }
      final serial = _toInt(data['serial']);
      if (serial > maxSerial) maxSerial = serial;
    }

    return maxSerial + 1;
  }

  // ============================================================
  // حفظ تسوية
  // ============================================================

  // يحفظ تسوية مورد جديدة أو معدّلة
  Future<Map<String, dynamic>> saveSettlement(
    SupplierSettlementModel model,
  ) async {
    await requireOfflineWritePermission();
    return CachePartitions.run(() async {
      try {
        // --------------------------------------------------------
        // التأكد من رقم الإذن
        // --------------------------------------------------------

        if (model.serial <= 0) {
          model.serial = _getNextSerial(
            model.companyCode,
            model.branchCode,
          );
        }

        // --------------------------------------------------------
        // تحديث وقت التعديل
        // --------------------------------------------------------

        model.updatedAt = DateTime.now();

        // --------------------------------------------------------
        // حفظ محلي فوري + رفع في الخلفية (نمط الحضور)
        // الرقم المحلي مؤقت؛ الخادم يخصص الرقم الرسمي عند الرفع
        // (serial=0 للجديد — المرحلة 1ب) والإجابة تعيد الترقيم.
        // --------------------------------------------------------

        final bool isNewLocalDoc =
            model.docId == null || model.docId.toString().isEmpty;

        if (isNewLocalDoc) {
          model.docId = _newLocalDocId();
        }

        if (model.unlinkDaily) model.linkId = null;

        await _saveLocal(model, syncStatus: 'pending');

        final Map<String, dynamic> opData = _toMap(model.toMap());
        opData['doc_id'] = model.docId.toString();
        // نفس قاعدة اليومية: الرقم المؤقت يتصفّر لو التسوية جديدة أو
        // لسه ما وصلتش الخادم (doc_id لسه local-).
        if (isNewLocalDoc || model.docId.toString().startsWith('local-')) {
          opData['provisional_serial'] = true;
        }
        await OfflineWriteQueue.instance.enqueueSave(
          _settlementAdapter,
          key: model.docId.toString(),
          companyCode: model.companyCode,
          data: opData,
        );
        unawaited(
          OfflineWriteQueue.instance
              .syncPending(_settlementAdapter, model.companyCode),
        );

        return {
          'success': true,
          'doc_id': model.docId,
          'serial': model.serial,
          'action': 'pending',
        };
      } catch (e) {
        return {
          'success': false,
          'error': e.toString(),
        };
      }
    });
  }

  // ============================================================
  // حفظ محلي
  // ============================================================

  // يحفظ التسوية في التخزين المحلي
  Future<void> _saveLocal(
    SupplierSettlementModel model, {
    String syncStatus = 'synced',
  }) async {
    return CachePartitions.run(() async {
      final key = '${model.companyCode}_${model.branchCode}_${model.date}';

      List<Map<String, dynamic>> list = [];

      final raw = _box.get(key);

      if (raw is List) {
        list = raw
            .whereType<Map>()
            .map(_toMap)
            .where((e) => e.isNotEmpty && e['is_deleted'] != true)
            .toList();
      }

      final item = _toMap(model.toMap());

      item['doc_id'] = model.docId;
      item['serial'] = model.serial;
      item['employee'] = model.employee;
      item['is_deleted'] = false;
      item['sync_status'] = syncStatus;

      list.removeWhere(
        (e) => e['doc_id']?.toString() == model.docId?.toString(),
      );

      list.add(item);

      await _box.put(key, list);
    });
  }

  // ============================================================
  // جلب التسويات
  //
  // all = كل الفروع
  // ============================================================

  // يجلب تسويات الموردين
  Future<List<SupplierSettlementModel>> getSettlements({
    required String companyCode,
    String? branchCode,
    String? supplierName,
    String? startDate,
    String? endDate,
  }) async {
    return CachePartitions.run(() async {
      final List<SupplierSettlementModel> result = [];

      for (final key in _box.keys) {
        final raw = _box.get(key);
        if (raw is! List) continue;

        for (final item in raw) {
          final map = _toMap(item);

          if (map.isEmpty || map['is_deleted'] == true) continue;
          if (map['company_code']?.toString() != companyCode) continue;

          if (!_isAllBranches(branchCode) &&
              map['branch_code']?.toString() != branchCode) {
            continue;
          }

          if (supplierName != null &&
              supplierName.isNotEmpty &&
              map['supplier_name']?.toString() != supplierName) {
            continue;
          }

          final date = map['date']?.toString() ?? '';

          if (startDate != null && date.compareTo(startDate) < 0) {
            continue;
          }

          if (endDate != null && date.compareTo(endDate) > 0) {
            continue;
          }

          try {
            result.add(
              SupplierSettlementModel.fromMap(map),
            );
          } catch (e) {
            print(
              '⚠️ خطأ في تحويل التسوية: $e',
            );
          }
        }
      }

      result.sort((a, b) {
        final dateCompare = b.date.compareTo(a.date);

        if (dateCompare != 0) return dateCompare;

        return b.serial.compareTo(a.serial);
      });

      return result;
    });
  }

  // ============================================================
  // حذف تسوية
  // ============================================================

  // يحذف تسوية مورد
  Future<bool> deleteSettlement(
    String companyCode,
    String docId,
  ) async {
    await requireOfflineWritePermission();
    return CachePartitions.run(() async {
      try {
        String? linkedDailyId;
        Map<String, dynamic>? snapshot;
        for (final raw
            in _box.values.whereType<List>().expand((items) => items)) {
          if (raw is Map && raw['doc_id']?.toString() == docId) {
            linkedDailyId = raw['link_id']?.toString();
            snapshot = Map<String, dynamic>.from(raw);
            break;
          }
        }

        // حذف متفائل زي باقي الصفحات: يختفي فورًا + يدخل الطابور
        // (الحذف يكسب)، والرفض النهائي من الخادم بيرجّع الصف
        // المحلي (onRejected) عشان ما يفضلش مخفي وهو موجود عليه.

        // ============================================================
        // Soft Delete محلياً
        // ============================================================

        final keys = _box.keys.toList();

        for (final key in keys) {
          final raw = _box.get(key);
          if (raw is! List) continue;

          final List<Map<String, dynamic>> updated = [];
          bool found = false;

          for (final item in raw) {
            final map = _toMap(item);

            if (map.isEmpty) continue;

            if (map['doc_id']?.toString() == docId.toString()) {
              found = true;

              // ✅ نحتفظ به مع علامة محذوف
              map['is_deleted'] = true;
              map['updated_at'] = DateTime.now().toUtc().toIso8601String();

              updated.add(map);
              continue;
            }

            if (map['is_deleted'] == true) {
              continue;
            }

            updated.add(map);
          }

          if (!found) continue;

          if (updated.isEmpty) {
            await _box.delete(key);
          } else {
            await _box.put(key, updated);
          }

          break;
        }

        if (linkedDailyId != null && linkedDailyId.isNotEmpty) {
          final dailyBox = CachePartitions.box('daily_transactions_box');
          for (final key in dailyBox.keys.toList()) {
            final raw = dailyBox.get(key);
            if (raw is Map &&
                raw['company_code']?.toString() == companyCode &&
                raw['link_id']?.toString() == linkedDailyId) {
              await dailyBox.delete(key);
            }
          }
        }

        await OfflineWriteQueue.instance.enqueueDelete(
          _settlementAdapter,
          key: docId,
          companyCode: companyCode,
          data: snapshot,
        );
        unawaited(
          OfflineWriteQueue.instance
              .syncPending(_settlementAdapter, companyCode),
        );

        return true;
      } catch (e) {
        print(
          '❌ خطأ حذف التسوية: $e',
        );
        return false;
      }
    });
  }

  // يرجّع صف تسوية اتخفي بحذف متفائل بعد ما السيرفر رفض الحذف
  // (403/409/400): الصف لسه موجود على الخادم، فما يفضلش مخفي هنا.
  Future<void> restoreRejectedDelete(String docId) async {
    return CachePartitions.run(() async {
      for (final key in _box.keys.toList()) {
        final raw = _box.get(key);
        if (raw is! List) continue;
        bool changed = false;
        final List<dynamic> list = [];
        for (final item in raw) {
          if (item is Map && item['doc_id']?.toString() == docId.toString()) {
            final m = _toMap(item);
            m['is_deleted'] = false;
            m['sync_status'] = 'delete_rejected';
            list.add(m);
            changed = true;
          } else {
            list.add(item);
          }
        }
        if (changed) await _box.put(key, list);
      }
    });
  }

  // ============================================================
  // Full Sync
  // ============================================================

  // يجلب كل تسويات الموردين من الخادم
  Future<void> fetchAllSettlements(
    String companyCode, {
    bool replace = false,
  }) async {
    return CachePartitions.run(() async {
      final v2Candidate = await _captureV2(companyCode);

      try {
        final response = await AuthHttp.get(
          Uri.parse(
            '$baseUrl/supplier-settlement/list/$companyCode',
          ),
        );

        if (response.statusCode != 200) {
          throw Exception(
            'فشل تحميل التسويات: '
            '${response.statusCode}: '
            '${response.body}',
          );
        }

        final List<dynamic> data = jsonDecode(response.body);

        // --------------------------------------------------------
        // نضع فقط السجلات النشطة.
        // --------------------------------------------------------

        final models = <SupplierSettlementModel>[];
        for (final raw in data) {
          final map = _toMap(raw);

          if (map.isEmpty || map['is_deleted'] == true) {
            continue;
          }

          map['is_deleted'] = false;

          models.add(SupplierSettlementModel.fromMap(map));
        }

        // Epoch reconcile: replace this company's cached lists with the server copy. The old lists are
        // kept in memory and put back if a write fails, so a failed reconcile never leaves a half list.
        final Map<dynamic, dynamic> snapshot = {};
        if (replace) {
          final prefix = '${companyCode}_';
          for (final k in _box.keys.toList()) {
            if (k.toString().startsWith(prefix)) {
              snapshot[k] = _box.get(k);
              await _box.delete(k);
            }
          }
        }
        try {
          for (final model in models) {
            await _saveLocal(model);
          }
        } catch (_) {
          if (replace) {
            for (final k in _box.keys.toList()) {
              if (k.toString().startsWith('${companyCode}_'))
                await _box.delete(k);
            }
            for (final e in snapshot.entries) {
              await _box.put(e.key, e.value);
            }
          }
          rethrow;
        }

        print(
          '✅ تم FULL SYNC للتسويات '
          '(${data.length} سجل)',
        );
        await _commitV2(companyCode, v2Candidate);
        // صفوف المعلّقات ليست عند الخادم — أعد دمجها بعد أي تحديث
        await _restorePendingSettlementRows(companyCode);

      } catch (e) {
        print(
          '❌ فشل FULL SYNC للتسويات: $e',
        );
        rethrow;
      }
    });
  }

  // ============================================================
  // Staged feed (/supplier-settlement/changes-v2) checkpoint + merge
  // ============================================================

  static void Function(String company)? onCheckpointChanged;

  // يعيد مفتاح مؤشر النسخة الثانية للمزامنة
  static String v2CursorKey(String c) =>
      '${ApiConstants.LAST_SYNC_SETTLEMENT}${c}_v2';

  // يعيد مفتاح نطاق النسخة الثانية للمزامنة
  static String v2ScopeKey(String c) =>
      '${ApiConstants.LAST_SYNC_SETTLEMENT}${c}_v2scope';

  // يعيد مفتاح عهد النسخة الثانية للمزامنة
  static String v2EpochKey(String c) =>
      '${ApiConstants.LAST_SYNC_SETTLEMENT}${c}_v2epoch';

  // يلتقط مؤشر المزامنة ونطاقه وعهده قبل الجلب
  Future<({String cursor, String scope, String epoch})?> _captureV2(
      String company) async {
    try {
      final r = await AuthHttp.get(Uri.parse(
              '$baseUrl/supplier-settlement/changes-v2/$company?cursor=latest'))
          .timeout(const Duration(seconds: 5));
      if (r.statusCode != 200) return null;
      final m = jsonDecode(r.body);
      if (m is! Map ||
          m['invalid'] == true ||
          m['next_cursor'] is! String ||
          m['scope'] is! String ||
          (m['next_cursor'] as String).isEmpty ||
          (m['scope'] as String).isEmpty) return null;
      return (
        cursor: m['next_cursor'] as String,
        scope: m['scope'] as String,
        epoch: (m['epoch'] ?? '').toString()
      );
    } catch (_) {
      return null;
    }
  }

  // يثبّت المؤشر الملتقط بعد نجاح التطبيق
  Future<void> _commitV2(String company,
      ({String cursor, String scope, String epoch})? cand) async {
    if (cand == null) return;
    try {
      final prefs = await CachePartitions.preferences();
      await prefs.setString(v2CursorKey(company), cand.cursor);
      await prefs.setString(v2ScopeKey(company), cand.scope);
      await prefs.setString(v2EpochKey(company), cand.epoch);
      try {
        onCheckpointChanged?.call(company);
      } catch (_) {}
    } catch (_) {}
  }

  // يعيد نقطة تحقق للعمل المرحلي للشركة
  Future<({String cursor, String scope})?> stagedCheckpoint(
      String company) async {
    try {
      final allowed = SyncReadAccess.allows('settlement');
      final prefs = await CachePartitions.preferences();
      final c = prefs.getString(v2CursorKey(company));
      final s = prefs.getString(v2ScopeKey(company));
      if (!allowed) return null;
      if (c == null || c.isEmpty || s == null || s.isEmpty) return null;
      return (cursor: c, scope: s);
    } catch (_) {
      return null;
    }
  }

  // يطبق دفعة مرحلية واحدة من استجابة التغييرات
  /// Applies one /supplier-settlement/changes-v2 response fetched by the service worker while the app was
  /// closed. Applied only when it continues exactly from the stored cursor and scope, under the
  /// settlement read right held NOW. Returns true when applied.
  Future<bool> applyStagedBatch(String company, dynamic decoded,
      {required String fromCursor, required String fromScope}) async {
    try {
      return await CachePartitions.run(() async {
        final epoch = ReadAuthorizationEpoch.value;
        if (!SyncReadAccess.allows('settlement')) return false;
        final prefs = await CachePartitions.preferences();
        if (prefs.getString(v2CursorKey(company)) != fromCursor ||
            prefs.getString(v2ScopeKey(company)) != fromScope) return false;
        if (decoded is! Map ||
            decoded['invalid'] == true ||
            decoded['scope'] != fromScope ||
            decoded['next_cursor'] is! String ||
            (decoded['next_cursor'] as String).isEmpty ||
            decoded['items'] is! List) return false;
        final localStamp = <String, DateTime?>{};
        for (final key in _box.keys) {
          final raw = _box.get(key);
          if (raw is! List) continue;
          for (final v in raw) {
            if (v is Map)
              localStamp[v['doc_id']?.toString() ?? ''] =
                  StagedChanges.stamp(v['updated_at']);
          }
        }
        final scopeBefore = PermissionsService().effectiveScopeSignature();
        final fresh = <Map<String, dynamic>>[];
        for (final raw in decoded['items'] as List) {
          if (raw is! Map) return false;
          final m = _toMap(raw);
          if (m['company_code']?.toString() != company) return false;
          final id = m['doc_id']?.toString() ?? '';
          if (id.isEmpty) return false;
          final l = localStamp[id];
          final i = StagedChanges.stamp(m['updated_at']);
          if (l != null && i != null && l.isAfter(i)) continue;
          m.remove('tombstone');
          fresh.add(m);
        }
        if (fresh.isNotEmpty) {
          if (!SyncReadAccess.allows('settlement') ||
              epoch != ReadAuthorizationEpoch.value) return false;
          await _applyChanges(company, fresh);
        }
        if (!SyncReadAccess.allows('settlement') ||
            PermissionsService().effectiveScopeSignature() != scopeBefore) {
          // Scope (rights, branches, role, policy) moved while writing: take back this batch's rows.
          final written = {
            for (final m in fresh)
              if (m['action'] != 'delete') m['doc_id']?.toString()
          };
          if (written.isNotEmpty) {
            for (final key in _box.keys.toList()) {
              final raw = _box.get(key);
              if (raw is! List) continue;
              final keep = raw
                  .where((e) =>
                      !(e is Map && written.contains(e['doc_id']?.toString())))
                  .toList();
              if (keep.length == raw.length) continue;
              if (keep.isEmpty) {
                await _box.delete(key);
              } else {
                await _box.put(key, keep);
              }
            }
          }
          return false;
        }
        await prefs.setString(
            v2CursorKey(company), decoded['next_cursor'] as String);
        try {
          onCheckpointChanged?.call(company);
        } catch (_) {}
        return true;
      });
    } catch (_) {
      return false;
    }
  }

  // ============================================================
  // Incremental Sync
  // ============================================================

  // lib/services/supplier_settlement_service.dart

  // يطبق قائمة تغييرات على التسويات المحلية
  /// Applies a list of settlement changes (update/delete/tombstone) to the cached lists. Shared by the
  /// live incremental sync and by staged batches.
  Future<void> _applyChanges(String companyCode, List<dynamic> changes) async {
    for (final raw in changes) {
      final map = _toMap(raw);
      if (map.isEmpty) continue;

      final docId = map['doc_id']?.toString();
      if (docId == null || docId.isEmpty) {
        print('⚠️ تحديث تسوية بدون doc_id');
        continue;
      }

      final action = map['action']?.toString() ??
          (map['is_deleted'] == true ? 'delete' : 'update');

      // ========================================================
      // 1. حذف doc_id من جميع المفاتيح
      // ========================================================

      final keys = _box.keys.toList();

      for (final oldKey in keys) {
        final rawList = _box.get(oldKey);
        if (rawList is! List) continue;

        final List<Map<String, dynamic>> updatedList = [];
        bool found = false;

        for (final item in rawList) {
          final itemMap = _toMap(item);
          if (itemMap.isEmpty) continue;

          if (itemMap['doc_id']?.toString() == docId) {
            found = true;
            continue;
          }

          if (itemMap['is_deleted'] == true) continue;

          updatedList.add(itemMap);
        }

        if (!found) continue;

        if (updatedList.isEmpty) {
          await _box.delete(oldKey);
        } else {
          await _box.put(oldKey, updatedList);
        }
      }

      // ========================================================
      // 2. لو حذف → خلاص
      // ========================================================

      if (action == 'delete' || map['is_deleted'] == true) {
        print('🗑️ تم حذف التسوية [$docId] من Hive (Incremental Sync)');
        continue;
      }

      // ========================================================
      // 3. إضافة أو تحديث في المفتاح الجديد
      // ========================================================

      final company = map['company_code']?.toString() ?? companyCode;
      final branch = map['branch_code']?.toString() ?? 'all';
      final date = map['date']?.toString() ?? '';

      if (company.isEmpty || branch.isEmpty || date.isEmpty) {
        print('⚠️ بيانات المفتاح ناقصة للتسوية [$docId]');
        continue;
      }

      final newKey = '${company}_${branch}_$date';

      List<Map<String, dynamic>> list = [];

      final rawList = _box.get(newKey);
      if (rawList is List) {
        list = rawList
            .whereType<Map>()
            .map(_toMap)
            .where(
              (e) => e.isNotEmpty && e['is_deleted'] != true,
            )
            .toList();
      }

      // منع التكرار
      list.removeWhere(
        (item) => item['doc_id']?.toString() == docId,
      );

      map.remove('action');
      map['is_deleted'] = false;

      list.add(map);

      await _box.put(newKey, list);

      print('✅ تم تحديث التسوية [$docId] في المفتاح [$newKey]');
    }
  }

// يزامن تغييرات التسويات من الخادم
  Future<void> syncChangesFromServer(
    String companyCode, [
    String? lastSync,
  ]) async {
    return CachePartitions.run(() async {
      final prefs = await CachePartitions.preferences();
      final String lastSyncKey =
          '${ApiConstants.LAST_SYNC_SETTLEMENT}$companyCode';
      final String? savedLastSync = lastSync ?? prefs.getString(lastSyncKey);

      // ==========================================================
      // جهاز جديد → Full Sync
      // ==========================================================

      if (savedLastSync == null || savedLastSync.isEmpty) {
        print('📥 التسويات: لا يوجد lastSync → FULL SYNC');
        await fetchAllSettlements(companyCode);
        await prefs.setString(
          lastSyncKey,
          DateTime.now().toUtc().toIso8601String(),
        );
        return;
      }

      try {
        final v2Candidate = await _captureV2(companyCode);
        final String? storedEpoch = prefs.getString(v2EpochKey(companyCode));
        if (v2Candidate != null &&
            storedEpoch != null &&
            storedEpoch != v2Candidate.epoch) {
          print('📥 التسويات: feed epoch changed → FULL SYNC');
          final startedAt = DateTime.now().toUtc();
          await fetchAllSettlements(companyCode, replace: true);
          await prefs.setString(lastSyncKey, startedAt.toIso8601String());
          return;
        }
        final DateTime syncStartedAt = DateTime.now().toUtc();
        DateTime since = DateTime.parse(savedLastSync).toUtc();
        since = since.subtract(const Duration(minutes: 1));

        final response = await AuthHttp.get(
          Uri.parse(
            '$baseUrl/supplier-settlement/changes/$companyCode'
            '?since=${since.toIso8601String()}',
          ),
        );

        if (response.statusCode != 200) {
          throw Exception(
            'فشل مزامنة التسويات: ${response.statusCode}: ${response.body}',
          );
        }

        final List<dynamic> changes = jsonDecode(response.body);

        await _applyChanges(companyCode, changes);

        // ========================================================
        // تحديث lastSync فقط بعد نجاح الكل
        // ========================================================

        await prefs.setString(
          lastSyncKey,
          syncStartedAt.toIso8601String(),
        );
        await _commitV2(companyCode, v2Candidate);

        print(
          '✅ تمت مزامنة ${changes.length} تحديث للتسويات (Incremental Sync)',
        );
      } catch (e) {
        print('❌ فشل مزامنة التسويات: $e');
        rethrow;
      }
    });
  }

  // ============================================================
  // Helpers
  // ============================================================

  // يحوّل القيمة إلى خريطة نصية
  Map<String, dynamic> _toMap(dynamic value) {
    if (value is Map<String, dynamic>) {
      return Map<String, dynamic>.from(value);
    }

    if (value is Map) {
      return Map<String, dynamic>.from(
        value.map(
          (key, value) => MapEntry(
            key.toString(),
            value,
          ),
        ),
      );
    }

    return {};
  }

  // يحوّل قيمة ديناميكية إلى عدد عشري بأمان
  double _toDouble(dynamic value) {
    if (value is num) {
      return value.toDouble();
    }

    return double.tryParse(
          value?.toString() ?? '',
        ) ??
        0.0;
  }

  // يحوّل قيمة ديناميكية إلى عدد صحيح بأمان
  int _toInt(dynamic value) {
    if (value is num) {
      return value.toInt();
    }

    return int.tryParse(
          value?.toString() ?? '',
        ) ??
        0;
  }

  // ============================================================
  // طابور عدم الاتصال — تسويات الموردين
  // ============================================================

  static int _localDocSeq = 0;

  late final SettlementQueueAdapter _settlementAdapter =
      SettlementQueueAdapter(this);

  String _newLocalDocId() {
    _localDocSeq += 1;
    return 'local-${DateTime.now().toUtc().microsecondsSinceEpoch}-$_localDocSeq';
  }

  /// يستدعيه main.dart عند عودة الاتصال لدفع معلّقات التسويات
  Future<void> syncPendingSettlements([String? companyCode]) {
    return OfflineWriteQueue.instance
        .syncPending(_settlementAdapter, companyCode);
  }

  int pendingSettlementsCount(String companyCode) {
    return OfflineWriteQueue.instance
        .pendingCount(_settlementAdapter, companyCode);
  }

  List<Map<String, dynamic>> rejectedSettlements(String companyCode) {
    return OfflineWriteQueue.instance
        .rejectedOps(_settlementAdapter, companyCode);
  }

  /// يسقط تسوية مرفوضة بقرار المستخدم: من الطابور وإخفاء محلي فوري.
  /// لم يصل الخادم شيء (رفض) فلا قيد يومية مرتبط يحتاج عكسًا.
  /// يعيد محاولة عملية مرفوضة كما هي (بدون تعديل)
  Future<void> retryRejectedSettlement(String docId) =>
      OfflineWriteQueue.instance.retryRejected(_settlementAdapter, docId);

  Future<void> discardRejectedSettlement(String docId) async {
    await OfflineWriteQueue.instance.discard(_settlementAdapter, docId);
    await CachePartitions.run(() async {
      for (final key in _box.keys.toList()) {
        final raw = _box.get(key);
        if (raw is! List) continue;
        var changed = false;
        final updated = <Map<String, dynamic>>[];
        for (final item in raw) {
          final map = _toMap(item);
          if (map.isEmpty) continue;
          if (map['doc_id']?.toString() == docId) {
            map['is_deleted'] = true;
            map['updated_at'] = DateTime.now().toUtc().toIso8601String();
            changed = true;
          }
          updated.add(map);
        }
        if (changed) await _box.put(key, updated);
      }
    });
  }

  /// إجابة الخادم: يثبّت doc_id/الرقم + يطبّق قيد اليومية المرتبط
  Future<void> _applySaveAck(
    String oldDocId,
    Map<String, dynamic> result,
    Map<String, dynamic> opData,
  ) async {
    return CachePartitions.run(() async {
      final newDocId = result['doc_id']?.toString() ?? oldDocId;
      final newSerial = (result['serial'] as num?)?.toInt() ?? 0;
      final updatedAt = result['updated_at']?.toString();

      for (final key in _box.keys.toList()) {
        final raw = _box.get(key);
        if (raw is! List) continue;
        bool changed = false;
        final List<dynamic> list = [];
        for (final item in raw) {
          if (item is Map &&
              item['doc_id']?.toString() == oldDocId) {
            final m = _toMap(item);
            m['doc_id'] = newDocId;
            if (newSerial > 0) m['serial'] = newSerial;
            if (updatedAt != null) m['updated_at'] = updatedAt;
            m['sync_status'] = 'synced';
            m.remove('provisional_serial');
            list.add(m);
            changed = true;
          } else {
            list.add(item);
          }
        }
        if (changed) {
          await _box.put(key, list);
        }
      }

      // قيد اليومية المرتبط: كان يُطبَّق بعد نجاح السيرفر مباشرة —
      // الآن يُطبَّق عند إجابة الرفع الخلفي (نفس النقطة فعليًا)
      final linkedRaw = result['linked_transaction'];
      if (linkedRaw is Map) {
        final linked = Map<String, dynamic>.from(linkedRaw);
        final dailyBox = CachePartitions.box('daily_transactions_box');
        for (final oldKey in dailyBox.keys.toList()) {
          final old = dailyBox.get(oldKey);
          if (old is Map &&
              old['company_code']?.toString() ==
                  opData['company_code']?.toString() &&
              old['link_id']?.toString() ==
                  linked['link_id']?.toString()) {
            await dailyBox.delete(oldKey);
          }
        }
        if (linked['is_deleted'] != true) {
          await JournalCache.put(dailyBox, linked,
              expectedCompany: opData['company_code']?.toString());
        }

        final String targetBranch =
            linked['branch_code']?.toString() ??
                opData['branch_code']?.toString() ??
                '';
        await DailyService().getDailySummaryLocal(
          opData['company_code']?.toString() ?? '',
          branchCode: targetBranch,
        );
        if (!_isAllBranches(targetBranch)) {
          await DailyService().getDailySummaryLocal(
            opData['company_code']?.toString() ?? '',
            branchCode: 'all',
          );
        }
      }
    });
  }

  /// بعد FULL SYNC (replace): صفوف المعلّقات ليست عند الخادم — أعد دمجها
  Future<void> _restorePendingSettlementRows(String companyCode) async {
    return CachePartitions.run(() async {
      final pendingBox =
          CachePartitions.box('supplier_settlement_pending_box');
      for (final key in pendingBox.keys.toList()) {
        final raw = pendingBox.get(key);
        if (raw is! Map ||
            raw['discarded'] == true ||
            raw['action'] != 'save' ||
            raw['company_code']?.toString() != companyCode) {
          continue;
        }
        final data = raw['data'];
        if (data is! Map) continue;
        final map = _toMap(data);
        final docId = map['doc_id']?.toString() ?? '';
        if (docId.isEmpty) continue;

        bool exists = false;
        for (final k in _box.keys) {
          final rawList = _box.get(k);
          if (rawList is! List) continue;
          for (final item in rawList) {
            if (item is Map && item['doc_id']?.toString() == docId) {
              exists = true;
              break;
            }
          }
          if (exists) break;
        }
        if (exists) continue;

        map['is_deleted'] = false;
        map['sync_status'] = 'pending';
        final listKey =
            '${map['company_code']}_${map['branch_code']}_${map['date']}';
        final rawList = _box.get(listKey);
        final List<dynamic> list =
            rawList is List ? List.from(rawList) : [];
        list.add(map);
        await _box.put(listKey, list);
      }
    });
  }

}

/// موائم قسم تسويات الموردين لطابور الكتابة
class SettlementQueueAdapter extends QueueSectionAdapter {
  final SupplierSettlementService _svc;
  SettlementQueueAdapter(this._svc);

  @override
  String get section => 'supplier_settlement';

  @override
  Future<void> onRejected(String key, Map<String, dynamic> op) async {
    if (op['action'] != 'delete') return;
    await _svc.restoreRejectedDelete(key);
  }

  @override
  Future<QueueUploadResult> upload(Map<String, dynamic> op) async {
    final rawData = op['data'];
    if (rawData is! Map) {
      return const QueueUploadResult.rejected('عملية بلا بيانات');
    }
    final data = Map<String, dynamic>.from(rawData);

    if (op['action'] == 'delete') {
      final company = op['company_code']?.toString() ?? '';
      final docId = data['doc_id']?.toString() ?? '';
      if (docId.isEmpty || docId.startsWith('local-')) {
        // سجل لسه ما وصلش الخادم: مفيش حاجة تتحذف عنده
        return const QueueUploadResult.ok();
      }
      try {
        final r = await AuthHttp.delete(
          Uri.parse(
            '${ApiConstants.baseUrl}/supplier-settlement/delete/'
            '$company/$docId',
          ),
        ).timeout(const Duration(seconds: 15));
        if (r.statusCode == 200 || r.statusCode == 404) {
          return const QueueUploadResult.ok();
        }
        if (r.statusCode >= 500) {
          return QueueUploadResult.retry(
            'خطأ خادم مؤقت (HTTP ${r.statusCode})',
            serverSide: true,
          );
        }
        return QueueUploadResult.rejected(_serverDetailSet(r.body));
      } catch (e) {
        return QueueUploadResult.retry(friendlyConnectivityError(e));
      }
    }

    if (data['provisional_serial'] == true) {
      data['serial'] = 0; // الخادم يخصص الرقم الرسمي (المرحلة 1ب)
    }
    // معرّف محلي (لم يُرفع بعد): يتبعت كمرجع ثابت للعملية بدل doc_id،
    // فالخادم يطابق نفس العملية لو أُعيد رفعها بعد ضياع الرد (بلا تكرار).
    final localRef = data['doc_id']?.toString() ?? '';
    final hasLocalRef = localRef.startsWith('local-');
    if (hasLocalRef) {
      data['client_ref'] = localRef;
      data['doc_id'] = null;
    }

    try {
      final r = await AuthHttp.post(
        Uri.parse('${ApiConstants.baseUrl}/supplier-settlement/save'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(data),
      ).timeout(const Duration(seconds: 15));

      if (r.statusCode == 200) {
        // رد ناجح = العملية خلصت على الخادم. أي خطأ محلي في تثبيت
        // الإيصال ما يخلّيش العملية تفضل في الطابور وتترفع للأبد.
        try {
          final result = jsonDecode(r.body) as Map<String, dynamic>;
          await _svc._applySaveAck(
            hasLocalRef ? localRef : (data['doc_id']?.toString() ?? ''),
            result,
            data,
          );
        } catch (_) {
          // العملية خلصت على الخادم: خطأ محلي في تثبيت الإيصال
          // ما يخلّيهاش تفضل في الطابور وتترفع للأبد.
        }
        return const QueueUploadResult.ok();
      }
      if (r.statusCode >= 500) {
        return QueueUploadResult.retry(
          'خطأ خادم مؤقت (HTTP ${r.statusCode})',
          serverSide: true,
        );
      }
      return QueueUploadResult.rejected(_serverDetailSet(r.body));
    } catch (e) {
      return QueueUploadResult.retry(friendlyConnectivityError(e));
    }
  }
}

String _serverDetailSet(String body) {
  try {
    final j = jsonDecode(body);
    final d = j['detail'];
    if (d is String && d.isNotEmpty) return d;
    if (d is List && d.isNotEmpty) return d.first.toString();
  } catch (_) {}
  return 'رفض الخادم العملية';
}

