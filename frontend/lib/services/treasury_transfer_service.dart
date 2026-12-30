// frontend/lib/services/treasury_transfer_service.dart
import 'cache_partitions.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:firebase_auth/firebase_auth.dart';
import '../core/constants.dart';
import 'auth_http.dart';
import 'offline_write_queue.dart';
import 'permissions_service.dart';
import 'read_authorization_snapshot.dart';

// استثناء فشل تحويل الخزينة
class TreasuryTransferFailure implements Exception {
  final int statusCode;
  const TreasuryTransferFailure(this.statusCode);

  // يحدد هل نتيجة الطلب غير مؤكدة
  bool get uncertain => statusCode >= 500 || statusCode == 408;

  // يعيد رسالة الفشل للعرض
  @override
  String toString() {
    if (statusCode == 403) return 'ليس لديك صلاحية لهذه العملية.';
    if (statusCode == 409)
      return 'تغيّر التحويل أو إصدار البيانات. حدّث السجل قبل المحاولة.';
    if (statusCode == 404) return 'التحويل غير موجود أو تم حذفه. حدّث السجل.';
    if (statusCode == 400 || statusCode == 422)
      return 'رفض الحفظ. راجع المبلغ والخزينتين والفرع.';
    return 'لم يتم تأكيد الحفظ ($statusCode)';
  }
}

// خدمة تحويلات الخزائن: حفظ متفائل محلي فوري + رفع في الخلفية
/// Optimistic save in the attendance style (Dec 3 decision). The transfer keeps
/// its client-generated id end to end, so the queue uploads the same row the
/// user sees; the server stays the only serial allocator (serial 0 for a new
/// transfer, its number replaces the provisional one on ack). The server's
/// revision protocol is unchanged: the queue only bypasses the old echo
/// verification, because a lost reply now retries the identical payload and the
/// server answers "unchanged" for the same id and values.
class TreasuryTransferService implements QueueSectionAdapter {
  static const recordsBox = 'treasury_transfers_box';
  static const effectsBox = 'treasury_effects_box';
  static const pendingBox = 'treasury_pending_box';

  // قسم الطابور (اسم الصندوق = treasury_pending_box)
  @override
  String get section => 'treasury';

  @override
  String get boxName => pendingBox;
  static final Map<String, Future<void>> _reads = {};

  // يعيد خدمة الصلاحيات
  PermissionsService get _permissions => PermissionsService();

  // يعيد معرّف المستخدم الحالي
  String? get _uid => FirebaseAuth.instance.currentUser?.uid;

  // يبني مفتاح المستخدم والشركة
  String _key(String uid, String company) => jsonEncode([uid, company]);

  // يعيد عنوان تحويلات الخزائن في الخادم
  String get _base => '${ApiConstants.baseUrl}/treasury-transfers';

  // ينشئ معرّفًا جديدًا للتحويل
  String newId() {
    final random = Random.secure();
    final bytes = List.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 15) | 64;
    bytes[8] = (bytes[8] & 63) | 128;
    final hex = bytes.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  // يحدد هل الصندوق مسموح به
  /// Pending rows are the same records, so they follow the records permission.
  bool _allowed(String box) => box == effectsBox
      ? _permissions.canReadTreasuryEffects
      : _permissions.canViewTreasuryTransfers;

  // يقيّد القيمة بسجلات الشركة
  List<Map<String, dynamic>> _scoped(dynamic value, String company) {
    if (value is! List) return [];
    return value
        .whereType<Map>()
        .where((row) =>
            row['company_code'] == company &&
            row['is_deleted'] != true &&
            _permissions.canAccessBranch(row['branch_code']?.toString() ?? ''))
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
  }

  // يقرأ السجلات المحلية للشركة
  List<Map<String, dynamic>> _local(String boxName, String company) {
    final uid = _uid;
    if (uid == null ||
        !_allowed(boxName) ||
        !CachePartitions.isBoxOpen(boxName)) return [];
    final envelope = CachePartitions.box(boxName).get(_key(uid, company));
    if (envelope is! Map ||
        envelope['owner_uid'] != uid ||
        envelope['company_code'] != company) return [];
    return _scoped(envelope['records'], company);
  }

  // يحدد نطاق القراءة للصندوق
  String _readScope(String box) {
    final branches = List<String>.from(_permissions.allowedBranches ?? [])
      ..sort();
    return jsonEncode([_allowed(box), branches]);
  }

  // يحدد هل توجد لقطة محققة للصندوق
  /// Empty verified snapshots are data too, not a reason to fetch on every open.
  bool hasSnapshot(String box, String company) {
    final uid = _uid;
    if (uid == null || !_allowed(box) || !CachePartitions.isBoxOpen(box))
      return false;
    final value = CachePartitions.box(box).get(_key(uid, company));
    return value is Map &&
        (box != recordsBox || value['protocol'] == 2) &&
        value['owner_uid'] == uid &&
        value['company_code'] == company &&
        value['records'] is List &&
        value['read_scope'] == _readScope(box);
  }

  // يضمن تحميل بيانات الخزائن
  Future<void> ensureCached(String company) async {
    return CachePartitions.run(() async {
      await Future.wait([
        if (_allowed(recordsBox) && !hasSnapshot(recordsBox, company))
          refreshRecords(company),
        if (_allowed(effectsBox) && !hasSnapshot(effectsBox, company))
          refreshEffects(company),
      ]);
    });
  }

  // يعيد السجلات المحلية للشركة (خادم + معلّقات)
  /// Pending saves win over the server row of the same id (an edit not yet
  /// uploaded must not flip back to the old values), and a pending delete hides
  /// the row immediately. Nothing here writes to the records snapshot.
  List<Map<String, dynamic>> localRecords(String company,
      {String? branchCode}) {
    final byId = <String, Map<String, dynamic>>{};
    for (final row in _local(recordsBox, company)) {
      final id = row['id']?.toString() ?? '';
      if (id.isNotEmpty) byId[id] = row;
    }
    for (final op in _pendingOps(company)) {
      final id = op['_key']?.toString() ?? '';
      if (id.isEmpty || op['discarded'] == true) continue;
      if (op['action'] == 'delete') {
        byId.remove(id);
        continue;
      }
      final data = op['data'];
      if (data is! Map) continue;
      byId[id] = {
        ...Map<String, dynamic>.from(data),
        'sync_status': op['blocked_conflict'] == true ? 'rejected' : 'pending',
      };
    }
    final records = byId.values
        .where((r) => r['is_deleted'] != true)
        .where((r) => _branchMatches(branchCode, r['branch_code']))
        .toList();
    records.sort((a, b) =>
        ((b['serial'] as num?) ?? 0).compareTo((a['serial'] as num?) ?? 0));
    return records;
  }

  // يعيد العمليات المعلقة للشركة (للدمج في العرض والأرصدة)
  List<Map<String, dynamic>> _pendingOps(String company) {
    final uid = _uid;
    if (uid == null || !CachePartitions.isBoxOpen(pendingBox)) return [];
    final box = CachePartitions.box(pendingBox);
    final out = <Map<String, dynamic>>[];
    for (final key in box.keys.toList()) {
      final raw = box.get(key);
      if (raw is! Map) continue;
      if (raw['user_uid'] != uid ||
          raw['company_code']?.toString() != company) continue;
      out.add({...Map<String, dynamic>.from(raw), '_key': key.toString()});
    }
    return out;
  }

  /// رقم الإذن المعروض أعلى الصفحة: آخر رقم محلي + 1 للفرع (عرض فقط).
  int nextSerialPreview(String company, String branch) =>
      _nextLocalSerial(company, branch);

  // يعيد رقم تسلسلي محلي مؤقت (الخادم هو المرقّم النهائي)
  /// Reserves the next free number for this branch, counting pending rows so
  /// two offline saves never show the same number.
  int _nextLocalSerial(String company, String branch) {
    var maxSerial = 0;
    for (final row in _local(recordsBox, company)) {
      if (row['branch_code']?.toString() != branch) continue;
      final serial = (row['serial'] as num?)?.toInt() ?? 0;
      if (serial > maxSerial) maxSerial = serial;
    }
    for (final op in _pendingOps(company)) {
      if (op['discarded'] == true || op['action'] != 'save') continue;
      final data = op['data'];
      if (data is! Map || data['branch_code']?.toString() != branch) continue;
      final serial = (data['serial'] as num?)?.toInt() ?? 0;
      if (serial > maxSerial) maxSerial = serial;
    }
    return maxSerial + 1;
  }

  // يحسب أثر التحويلات على الأرصدة
  /// Minimal signed effects only. They must not enter gross receipts/payments.
  /// Server aggregate + the local delta of pending operations, so a transfer
  /// saved offline moves the balances immediately and stops counting as soon as
  /// the server aggregate contains it.
  Map<String, double> balanceEffects(String company,
      {String? branchCode, DateTime? fromDate, DateTime? toDate}) {
    final result = <String, double>{};
    bool include(Map row) {
      if (!_branchMatches(branchCode, row['branch_code'])) return false;
      final date = row['date']?.toString() ?? '';
      if (fromDate != null && date.compareTo(_day(fromDate)) < 0) return false;
      if (toDate != null && date.compareTo(_day(toDate)) > 0) return false;
      return true;
    }

    for (final row in _local(effectsBox, company)) {
      if (!include(row)) continue;
      final treasury = row['treasury']?.toString() ?? '';
      final amount =
          double.tryParse(row['signed_amount']?.toString() ?? '') ?? 0;
      if (treasury.isNotEmpty && amount.isFinite)
        result[treasury] = (result[treasury] ?? 0) + amount;
    }

    final pending = mergePendingEffects(
      serverRows: _local(recordsBox, company),
      pendingOps: _pendingOps(company),
      include: include,
    );
    for (final entry in pending.entries) {
      result[entry.key] = (result[entry.key] ?? 0) + entry.value;
    }
    return result;
  }

  // يدمج أثر المعلّقات على الأرصدة (دالة نقية — قابلة للاختبار)
  /// A pending save adds its row's effect, a pending delete removes the server
  /// row's effect. For an edit both apply, so only the difference is counted.
  /// A rejected or discarded operation has no effect at all. When the row is
  /// already in the server snapshot (post-ack) the two sides cancel exactly.
  static Map<String, double> mergePendingEffects({
    required Iterable<Map> serverRows,
    required Iterable<Map> pendingOps,
    required bool Function(Map row) include,
  }) {
    final out = <String, double>{};
    final serverById = <String, Map>{};
    for (final row in serverRows) {
      final id = row['id']?.toString() ?? '';
      if (id.isNotEmpty) serverById[id] = row;
    }

    void addRow(Map row, int sign) {
      if (!include(row)) return;
      final amount = double.tryParse(row['amount']?.toString() ?? '') ?? 0;
      if (!amount.isFinite || amount == 0) return;
      final from = row['from_treasury']?.toString() ?? '';
      final to = row['to_treasury']?.toString() ?? '';
      if (from.isNotEmpty) out[from] = (out[from] ?? 0) - sign * amount;
      if (to.isNotEmpty) out[to] = (out[to] ?? 0) + sign * amount;
    }

    for (final op in pendingOps) {
      if (op['discarded'] == true || op['blocked_conflict'] == true) continue;
      final key = op['_key']?.toString() ?? '';
      if (key.isEmpty) continue;
      final base = serverById[key];
      final data = op['data'];
      final target =
          (op['action'] != 'delete' && data is Map) ? data : null;
      if (base != null) addRow(base, -1);
      if (target != null) addRow(target, 1);
    }
    return out;
  }

  // يحوّل التاريخ ليوم نصي
  static String _day(DateTime date) => date.toIso8601String().substring(0, 10);

  // يحدد هل الفرع يطابق المرشح
  bool _branchMatches(String? filter, dynamic value) =>
      filter == null ||
      {'', 'all', 'الكل', 'كل الفروع'}.contains(filter) ||
      value?.toString() == filter;

  // يبني سجلًا مختصرًا من القيد
  Map<String, dynamic> _projectEntry(Map raw, String box) =>
      Map<String, dynamic>.from(raw);

  // يعيد السجلات غير المحذوفة
  List<Map<String, dynamic>> _records(
          List<Map<String, dynamic>> entries, String box, String company) =>
      entries.where((e) => e['is_deleted'] != true).toList();

  static Future<void> _eventTail = Future<void>.value();

  // يطبق حدثًا واردًا على البيانات المحلية
  Future<void> applyEvent(Map<String, dynamic> raw, {required bool effects}) {
    final receivedUid = _uid;
    final receivedEpoch = ReadAuthorizationEpoch.value;
    final work = _eventTail.then((_) => CachePartitions.run(() async {
          if (_uid != receivedUid ||
              ReadAuthorizationEpoch.value != receivedEpoch) return;
          final boxName = effects ? effectsBox : recordsBox;
          if (effects) {
            await _refresh(effectsBox, raw['company_code']?.toString() ?? '');
            return;
          }
          final company = raw['company_code']?.toString() ?? '';
          final uid = _uid;
          if (uid == null ||
              !_allowed(boxName) ||
              !CachePartitions.isBoxOpen(boxName)) return;
          final box = CachePartitions.box(boxName);
          final key = _key(uid, company);
          final old = box.get(key);
          if (old is! Map ||
              old['protocol'] != 2 ||
              old['read_scope'] != _readScope(boxName)) {
            await _refresh(boxName, company);
            return;
          }
          if (raw['revision'] is! int ||
              raw['id'] is! String ||
              !_permissions.canAccessBranch(
                  raw['branch_code']?.toString() ?? '')) return;
          final entries = <String, Map<String, dynamic>>{
            for (final value in (old['entries'] as List))
              value['id'].toString(): Map<String, dynamic>.from(value)
          };
          final previous = entries[raw['id']];
          if (previous != null &&
              (previous['revision'] as int) >= (raw['revision'] as int)) return;
          entries[raw['id']] = _projectEntry(raw, boxName);
          await box.put(key, {
            ...Map<String, dynamic>.from(old),
            'entries': entries.values.toList(),
            'records': _records(entries.values.toList(), boxName, company)
          });
        }));
    _eventTail = work.catchError((Object _) {});
    return work;
  }

  // يحدّث البيانات من الخادم
  Future<List<Map<String, dynamic>>> _refresh(
      String boxName, String company) async {
    return CachePartitions.run(() async {
      final epoch = ReadAuthorizationEpoch.value;
      final readScope = _readScope(boxName);
      final uid = _uid;
      if (uid == null) throw StateError('يلزم تسجيل الدخول');
      if (!CachePartitions.isBoxOpen(boxName))
        await CachePartitions.openBox(boxName);
      final box = CachePartitions.box(boxName);
      final key = _key(uid, company);
      if (!_allowed(boxName)) {
        await box.delete(key);
        return [];
      }
      // Serialize reads of this exact snapshot, including the network portion.
      final lockKey = '$boxName:$key';
      final previous = _reads[lockKey] ?? Future<void>.value();
      final completer = Completer<List<Map<String, dynamic>>>();
      final work = previous.then((_) async {
        try {
          if (_uid != uid || !_allowed(boxName)) {
            await box.delete(key);
            completer.complete([]);
            return;
          }
          final old = box.get(key);
          final valid = old is Map &&
              old['protocol'] == 2 &&
              old['read_scope'] == readScope &&
              old['owner_uid'] == uid &&
              old['company_code'] == company;
          final mode = boxName == recordsBox ? 'records' : 'effects';
          final uri = boxName == effectsBox
              ? Uri.parse('$_base/effects/$company')
              : Uri.parse('$_base/changes/$mode/$company')
                  .replace(queryParameters: {
                  'cursor': valid ? (old['cursor'] ?? 0).toString() : '0',
                  'scope': valid ? (old['server_scope'] ?? '').toString() : '',
                });
          final response =
              await AuthHttp.get(uri).timeout(const Duration(seconds: 20));
          if (response.statusCode != 200) {
            if (response.statusCode == 403) await box.delete(key);
            throw StateError(
                'تعذر تحديث بيانات تحويلات الخزائن (${response.statusCode})');
          }
          final decoded = jsonDecode(response.body);
          if (_uid != uid || !_allowed(boxName)) {
            await box.delete(key);
            completer.complete([]);
            return;
          }
          if (epoch != ReadAuthorizationEpoch.value ||
              readScope != _readScope(boxName)) {
            throw const ReadAuthorizationChanged();
          }
          if (boxName == effectsBox) {
            if (decoded is! List)
              throw const FormatException('استجابة تحويلات غير صالحة');
            // Preserve the original server aggregate, row order and five-field
            // projection. No per-transfer client re-summing or new rounding.
            final records = _scoped(decoded, company)
                .map((row) => <String, dynamic>{
                      for (final field in [
                        'company_code',
                        'branch_code',
                        'date',
                        'treasury',
                        'signed_amount'
                      ])
                        field: row[field],
                    })
                .toList();
            await box.put(key, {
              'owner_uid': uid,
              'company_code': company,
              'records': records,
              'read_scope': readScope
            });
            completer.complete(records);
            return;
          }
          final records = await _applyRecordsResponse(
            decoded: decoded,
            old: old,
            valid: valid,
            box: box,
            key: key,
            uid: uid,
            company: company,
            readScope: readScope,
            boxName: boxName,
            mode: mode,
          );
          completer.complete(records);
        } catch (error, stack) {
          completer.completeError(error, stack);
        }
      });
      _reads[lockKey] = work;
      unawaited(work.whenComplete(() {
        if (identical(_reads[lockKey], work)) _reads.remove(lockKey);
      }));
      return completer.future;
    });
  }

  /// Set by StagedInbox so the worker learns the new treasury checkpoint after each applied
  /// response (live or staged). Failures never affect the refresh.
  static void Function(String company)? onCheckpointChanged;

  // يتحقق من استجابة السجلات ويطبقها
  /// Validates a /changes/records response against the stored envelope and writes the merged
  /// result. Used by the live refresh and (later) by staged responses, so both go through the same
  /// protocol, scope, cursor and per-ID revision rules. Moved out of _refresh unchanged.
  Future<List<Map<String, dynamic>>> _applyRecordsResponse({
    required dynamic decoded,
    required dynamic old,
    required bool valid,
    required dynamic box,
    required dynamic key,
    required String uid,
    required String company,
    required dynamic readScope,
    required String boxName,
    required String mode,
  }) async {
    if (decoded is! Map ||
        decoded['protocol'] != 2 ||
        decoded['mode'] != mode ||
        decoded['company_code'] != company ||
        decoded['cursor'] is! int ||
        decoded['scope'] is! String ||
        decoded['reset'] is! bool ||
        decoded['items'] is! List ||
        decoded['cursor'] < 0 ||
        (decoded['scope'] as String).isEmpty ||
        (valid &&
            decoded['reset'] != true &&
            (decoded['scope'] != old['server_scope'] ||
                decoded['cursor'] < old['cursor']))) {
      throw const FormatException('استجابة مزامنة تحويلات غير صالحة');
    }
    final current = box.get(key);
    // A socket may have updated rows during this HTTP request. Merge its
    // newer per-ID revisions, but never advance the contiguous HTTP cursor
    // from a socket event alone.
    final entries = <String, Map<String, dynamic>>{};
    if (decoded['reset'] != true && valid && current is Map) {
      for (final raw in (current['entries'] as List? ?? [])) {
        if (raw is Map)
          entries[raw['id'].toString()] = Map<String, dynamic>.from(raw);
      }
    }
    for (final raw in decoded['items'] as List) {
      if (raw is! Map ||
          raw['id'] is! String ||
          raw['revision'] is! int ||
          raw['company_code'] != company ||
          raw['branch_code'] is! String ||
          raw['is_deleted'] is! bool ||
          raw['revision'] <= 0 ||
          raw['revision'] > decoded['cursor'])
        throw const FormatException('Invalid treasury entry');
      if (!_permissions.canAccessBranch(raw['branch_code'])) continue;
      final row = _projectEntry(raw, boxName);
      final previous = entries[row['id']];
      if (previous == null ||
          (previous['revision'] as int) <= (row['revision'] as int)) {
        entries[row['id']] = row;
      }
    }
    if (current is Map &&
        current['protocol'] == 2 &&
        current['read_scope'] == readScope &&
        current['server_scope'] == decoded['scope']) {
      for (final raw in (current['entries'] as List? ?? [])) {
        if (raw is Map &&
            raw['revision'] is int &&
            raw['revision'] > decoded['cursor']) {
          // On server reset, preserve only an event that actually arrived
          // during this request, not old ahead-of-server restored data.
          final before = old is Map ? (old['entries'] as List? ?? []) : [];
          final wasPresent = before.whereType<Map>().any(
              (e) => e['id'] == raw['id'] && e['revision'] == raw['revision']);
          if (decoded['reset'] == true && wasPresent) continue;
          entries[raw['id'].toString()] = Map<String, dynamic>.from(raw);
        }
      }
    }
    final records = _records(entries.values.toList(), boxName, company);
    await box.put(key, {
      'protocol': 2,
      'owner_uid': uid,
      'company_code': company,
      'entries': entries.values.toList(),
      'records': records,
      'read_scope': readScope,
      'cursor': decoded['cursor'],
      'server_scope': decoded['scope']
    });
    try {
      onCheckpointChanged?.call(company);
    } catch (_) {}
    return records;
  }

  // يعيد نقطة تحقق المؤشر والنطاق
  /// Cursor and server scope of this owner's current valid records snapshot, for the worker to
  /// continue from. Null when there is no valid snapshot or read access is not held now.
  ({int cursor, String scope})? stagedCheckpoint(String company) {
    try {
      final uid = _uid;
      if (uid == null ||
          !_allowed(recordsBox) ||
          !CachePartitions.isBoxOpen(recordsBox)) return null;
      final old = CachePartitions.box(recordsBox).get(_key(uid, company));
      if (old is Map &&
          old['protocol'] == 2 &&
          old['read_scope'] == _readScope(recordsBox) &&
          old['owner_uid'] == uid &&
          old['company_code'] == company &&
          old['cursor'] is int &&
          (old['server_scope'] ?? '').toString().isNotEmpty) {
        return (
          cursor: old['cursor'] as int,
          scope: old['server_scope'].toString()
        );
      }
    } catch (_) {}
    return null;
  }

  // يطبق سجلات مرحلية من استجابة التغييرات
  /// Applies a /changes/records response that the service worker fetched while the app was
  /// closed. Same validation as the live refresh (_applyRecordsResponse), run against the CURRENT
  /// permission, owner and read scope, not the ones at staging time. The response is applied
  /// only when it continues exactly from the stored cursor and server scope (the cursor-in the
  /// worker used); otherwise it is dropped and the normal refresh covers the gap.
  /// Returns true when applied. Throws nothing for stale or unusable input.
  Future<bool> applyStagedRecords(String company, dynamic decoded,
      {required int fromCursor, required String fromScope}) async {
    try {
      return await CachePartitions.run(() async {
        final epoch = ReadAuthorizationEpoch.value;
        final readScope = _readScope(recordsBox);
        final uid = _uid;
        if (uid == null) return false;
        if (!_allowed(recordsBox)) {
          if (CachePartitions.isBoxOpen(recordsBox))
            await CachePartitions.box(recordsBox).delete(_key(uid, company));
          return false;
        }
        if (!CachePartitions.isBoxOpen(recordsBox))
          await CachePartitions.openBox(recordsBox);
        final box = CachePartitions.box(recordsBox);
        final key = _key(uid, company);
        final lockKey = '$recordsBox:$key';
        final previous = _reads[lockKey] ?? Future<void>.value();
        final completer = Completer<bool>();
        final work = previous.then((_) async {
          try {
            if (_uid != uid ||
                !_allowed(recordsBox) ||
                epoch != ReadAuthorizationEpoch.value ||
                readScope != _readScope(recordsBox)) {
              completer.complete(false);
              return;
            }
            final old = box.get(key);
            final valid = old is Map &&
                old['protocol'] == 2 &&
                old['read_scope'] == readScope &&
                old['owner_uid'] == uid &&
                old['company_code'] == company;
            final curCursor = valid ? (old['cursor'] as int? ?? 0) : 0;
            final curScope =
                valid ? (old['server_scope'] ?? '').toString() : '';
            if (curCursor != fromCursor || curScope != fromScope) {
              completer.complete(false);
              return;
            }
            await _applyRecordsResponse(
              decoded: decoded,
              old: old,
              valid: valid,
              box: box,
              key: key,
              uid: uid,
              company: company,
              readScope: readScope,
              boxName: recordsBox,
              mode: 'records',
            );
            completer.complete(true);
          } catch (_) {
            completer.complete(false);
          }
        });
        _reads[lockKey] = work;
        unawaited(work.whenComplete(() {
          if (identical(_reads[lockKey], work)) _reads.remove(lockKey);
        }));
        return completer.future;
      });
    } catch (_) {
      return false;
    }
  }

  // يحدّث السجلات من الخادم
  Future<List<Map<String, dynamic>>> refreshRecords(String company) =>
      _refresh(recordsBox, company);

  // يحدّث الأرصدة من الخادم
  Future<List<Map<String, dynamic>>> refreshEffects(String company) =>
      _refresh(effectsBox, company);

  // يزامن بيانات الخزائن للشركة
  Future<void> sync(String company) async {
    return CachePartitions.run(() async {
      await Future.wait([refreshRecords(company), refreshEffects(company)]);
    });
  }

  // يعيد ضبط بيانات الخزائن للشركة
  Future<void> reset(String company) async {
    return CachePartitions.run(() async {
      final uid = _uid;
      if (uid == null) throw StateError('يلزم تسجيل الدخول');
      // عمليات معلقة لم تُرفع بعد: إعادة الضبط تمحيها، وإلا رفعها الطابور
      // بعد إعادة البناء وأعاد إنشاء سجلات حُذفت للتو.
      if (CachePartitions.isBoxOpen(pendingBox)) {
        final pending = CachePartitions.box(pendingBox);
        final keys = pending.keys.where((key) {
          final op = pending.get(key);
          return op is Map &&
              op['company_code']?.toString() == company &&
              op['user_uid'] == uid;
        }).toList();
        if (keys.isNotEmpty) await pending.deleteAll(keys);
      }
      for (final name in [recordsBox, effectsBox]) {
        if (CachePartitions.isBoxOpen(name))
          await CachePartitions.box(name).delete(_key(uid, company));
      }
      if (_uid == uid) await sync(company);
    });
  }

  // يحفظ تحويل خزينة (متفائل: فوري محليًا + رفع في الخلفية)
  /// Returns immediately with the row the user should see. A permanent server
  /// rejection is flagged on the queued operation and surfaces in the rejection
  /// screen; a network failure simply stays queued.
  Future<Map<String, dynamic>> save(Map<String, dynamic> transfer) async {
    await requireOfflineWritePermission();
    return CachePartitions.run(() async {
      final uid = _uid;
      if (uid == null) throw StateError('يلزم تسجيل الدخول');
      final company = transfer['company_code']?.toString() ?? '';
      final id = transfer['id']?.toString() ?? '';
      final branch = transfer['branch_code']?.toString() ?? '';
      if (company.isEmpty || id.isEmpty)
        throw const FormatException('تحويل غير صالح');
      if (!_permissions.canAccessBranch(branch))
        throw const TreasuryTransferFailure(403);

      final submittedSerial = (transfer['serial'] as num?)?.toInt() ?? 0;
      final localRow = <String, dynamic>{
        ...Map<String, dynamic>.from(transfer),
        'serial': submittedSerial > 0
            ? submittedSerial
            : _nextLocalSerial(company, branch),
        'is_deleted': false,
        'sync_status': 'pending',
        'updated_at': transfer['updated_at'] ??
            DateTime.now().toUtc().toIso8601String(),
      };

      await OfflineWriteQueue.instance.enqueueSave(
        this,
        key: id,
        companyCode: company,
        data: localRow,
      );
      unawaited(OfflineWriteQueue.instance.syncPending(this, company));
      return {
        'status': 'success',
        'action': 'pending',
        'record': localRow,
        'refresh_pending': false,
      };
    });
  }

  // يحذف تحويل خزينة (متفائل: يختفي فورًا + الحذف يكسب)
  Future<Map<String, dynamic>> delete(Map<String, dynamic> transfer) async {
    await requireOfflineWritePermission();
    return CachePartitions.run(() async {
      final uid = _uid;
      if (uid == null) throw StateError('يلزم تسجيل الدخول');
      final company = transfer['company_code']?.toString() ?? '';
      final id = transfer['id']?.toString() ?? '';
      if (company.isEmpty || id.isEmpty)
        throw const FormatException('تحويل غير صالح');

      // حذف تحويل لم يصل الخادم بعد: إسقاط عملية الحفظ يحقق «الحذف يكسب»
      // بلا أثر بعيد ولا حاجة لإرسال حذف لسجل غير موجود.
      final held = CachePartitions.isBoxOpen(pendingBox)
          ? CachePartitions.box(pendingBox).get(id)
          : null;
      if (held is Map &&
          held['user_uid'] == uid &&
          held['company_code']?.toString() == company &&
          held['action'] == 'save') {
        await CachePartitions.box(pendingBox).delete(id);
        return {
          'status': 'success',
          'action': 'discarded_local',
          'record': {...Map<String, dynamic>.from(transfer), 'is_deleted': true},
          'refresh_pending': false,
        };
      }

      await OfflineWriteQueue.instance.enqueueDelete(
        this,
        key: id,
        companyCode: company,
        data: Map<String, dynamic>.from(transfer),
      );
      unawaited(OfflineWriteQueue.instance.syncPending(this, company));
      return {
        'status': 'success',
        'action': 'pending',
        'record': {...Map<String, dynamic>.from(transfer), 'is_deleted': true},
        'refresh_pending': false,
      };
    });
  }

  // ============================================================
  // طابور الكتابة: رفع عملية واحدة (حفظ أو حذف)
  // ============================================================

  @override
  Future<void> onRejected(String key, Map<String, dynamic> op) async {
    // رفض نهائي لحذف: السجل لسه موجود على الخادم، نرجّعه في اللقطة
    if (op['action'] != 'delete') return;
    final data = op['data'];
    if (data is! Map) return;
    final record = Map<String, dynamic>.from(data);
    final company = record['company_code']?.toString() ?? '';
    if (company.isEmpty) return;
    await _upsertLocalRecord(company, {...record, 'is_deleted': false});
  }

  @override
  Future<QueueUploadResult> upload(Map<String, dynamic> op) async {
    final data = op['data'] is Map
        ? Map<String, dynamic>.from(op['data'] as Map)
        : <String, dynamic>{};
    final company = op['company_code']?.toString() ?? '';
    final id = (data['id'] ?? data['doc_id'])?.toString() ?? '';
    if (company.isEmpty || id.isEmpty)
      return const QueueUploadResult.rejected('بيانات العملية غير صالحة');
    final branch = data['branch_code']?.toString() ?? '';
    if (branch.isNotEmpty && !_permissions.canAccessBranch(branch))
      return const QueueUploadResult.retry('لا صلاحية على هذا الفرع حاليًا');

    try {
      if (op['action'] == 'delete') {
        final base = data['updated_at']?.toString() ?? '';
        final uri = Uri.parse('$_base/delete/$company/$id').replace(
          queryParameters: {if (base.isNotEmpty) 'base_updated_at': base},
        );
        final response =
            await AuthHttp.post(uri).timeout(const Duration(seconds: 20));
        if (response.statusCode != 200)
          return _failure(response.statusCode, response.body);
        final decoded = _decode(response.body);
        if (decoded is! Map ||
            decoded['status'] != 'success' ||
            decoded['record'] is! Map ||
            decoded['record']['id'] != id ||
            decoded['record']['is_deleted'] != true)
          return const QueueUploadResult.retry('لم تصل نتيجة حذف صالحة');
        await _afterAck(company, Map<String, dynamic>.from(decoded['record']));
        return const QueueUploadResult.ok();
      }

      // الخادم يحتاج الحقول التي يفهمها فقط
      final payload = Map<String, dynamic>.from(data)
        ..remove('sync_status')
        ..remove('is_deleted')
        ..remove('updated_at')
        ..remove('revision')
        ..remove('provisional_serial');
      final ackScope = await ReadAuthorizationSnapshot.capture();
      final response = await AuthHttp.post(
        Uri.parse('$_base/save'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode(payload),
      ).timeout(const Duration(seconds: 20));
      if (response.statusCode != 200)
        return _failure(response.statusCode, response.body);
      final decoded = _decode(response.body);
      if (decoded is! Map ||
          decoded['status'] != 'success' ||
          decoded['record'] is! Map ||
          decoded['record']['id'] != id)
        return const QueueUploadResult.retry('لم تصل نتيجة حفظ صالحة');
      if (!ackScope.isCurrent)
        return const QueueUploadResult.retry(
            'تغيّر النطاق أثناء الرفع؛ العملية باقية للمحاولة التالية');
      // حارس المبلغ: رد الخادم بمبلغ مختلف عن المُرسل مش نجاح مؤكد.
      final sent = (payload['amount'] as num?)?.toDouble();
      final saved = (decoded['record']['amount'] as num?)?.toDouble();
      if (sent != null && saved != null && (sent - saved).abs() > 0.005)
        return const QueueUploadResult.rejected(
            'المبلغ المحفوظ على الخادم يختلف عن المبلغ المُرسل');
      await _afterAck(company, Map<String, dynamic>.from(decoded['record']));
      return const QueueUploadResult.ok();
    } catch (_) {
      return const QueueUploadResult.retry(
          'تعذّر الوصول للخادم. العملية محفوظة محليًا وستُرفع تلقائيًا.');
    }
  }

  // يبني نتيجة فشل من رمز الحالة (4xx نهائي، 5xx/408 مؤقت)
  QueueUploadResult _failure(int status, String body) {
    final message = _serverMessage(body) ?? TreasuryTransferFailure(status).toString();
    if (status == 408 || status >= 500) return QueueUploadResult.retry(message);
    return QueueUploadResult.rejected(message);
  }

  // يستخرج رسالة الخادم العربية إن وُجدت
  String? _serverMessage(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        final detail = decoded['detail'];
        if (detail is String && detail.trim().isNotEmpty) return detail.trim();
      }
    } catch (_) {}
    return null;
  }

  // يفك ترميز جسم الاستجابة بلا رمي
  dynamic _decode(String body) {
    try {
      return jsonDecode(body);
    } catch (_) {
      return null;
    }
  }

  // بعد تأكيد الخادم: ثبّت السجل محليًا (الرقم النهائي) ثم حدّث الأرصدة
  /// The ack row is written into the records snapshot first, so the transfer
  /// never disappears from the list if the refresh that follows fails.
  Future<void> _afterAck(String company, Map<String, dynamic> record) async {
    await _upsertLocalRecord(company, record);
    try {
      await sync(company);
    } catch (_) {}
  }

  // يثبّت سجلًا مؤكدًا من الخادم في لقطة السجلات
  Future<void> _upsertLocalRecord(
      String company, Map<String, dynamic> record) async {
    return CachePartitions.run(() async {
      final uid = _uid;
      final id = record['id']?.toString() ?? '';
      if (uid == null ||
          id.isEmpty ||
          !_allowed(recordsBox) ||
          !CachePartitions.isBoxOpen(recordsBox)) return;
      if (!_permissions.canAccessBranch(record['branch_code']?.toString() ?? ''))
        return;
      final box = CachePartitions.box(recordsBox);
      final key = _key(uid, company);
      final old = box.get(key);
      if (old is! Map ||
          old['protocol'] != 2 ||
          old['owner_uid'] != uid ||
          old['company_code'] != company ||
          old['read_scope'] != _readScope(recordsBox)) return;
      final entries = <String, Map<String, dynamic>>{
        for (final value in (old['entries'] as List? ?? []))
          if (value is Map)
            value['id'].toString(): Map<String, dynamic>.from(value)
      };
      final previous = entries[id];
      entries[id] = {
        ...record,
        // إعادة تحديث السجلات تستبدله بإصدار الخادم الحقيقي
        'revision': previous?['revision'] ?? 0,
      };
      await box.put(key, {
        ...Map<String, dynamic>.from(old),
        'entries': entries.values.toList(),
        'records': _records(entries.values.toList(), recordsBox, company),
      });
    });
  }

  // ============================================================
  // واجهة الطابور: العدّ، الدفع، الرفض
  // ============================================================

  // يدفع معلّقات الخزينة (يستدعيه التزامن المركزي)
  Future<void> syncPendingTransfers(String company) =>
      OfflineWriteQueue.instance.syncPending(this, company);

  // يعيد عدد التحويلات المعلقة
  int pendingTransfersCount(String company) =>
      OfflineWriteQueue.instance.pendingCount(this, company);

  // يعيد العمليات المرفوضة (شاشة الرفض)
  List<Map<String, dynamic>> rejectedTransfers(String company) =>
      OfflineWriteQueue.instance.rejectedOps(this, company);

  // يسقط عملية مرفوضة بقرار المستخدم
  /// يعيد محاولة عملية مرفوضة كما هي (بدون تعديل)
  Future<void> retryRejectedTransfer(String key) =>
      OfflineWriteQueue.instance.retryRejected(this, key);

  Future<void> discardRejectedTransfer(String key) =>
      OfflineWriteQueue.instance.discard(this, key);
}
