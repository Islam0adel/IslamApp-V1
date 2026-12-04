// frontend/lib/services/page_refresh_service.dart
// خدمة التحديث اليدوي الموحّدة.
//
// الهدف: زر "تحديث" في أعلى الصفحة يجيب أحدث نسخة من السيرفر للقسم المطلوب
// فقط، ثم الصفحة تعيد الرسم من التخزين المحلي.
//
// الضمان الأساسي: هذا التحديث **لا يمسح أي عملية لم تُرفع بعد**. كل دوال
// الجلب هنا تُستدعى بالوضع الافتراضي (replace: false / merge)، وكل مسارات
// الدمج عندها قاعدة واحدة: الصفوف المعلّقة (pending/error/conflict) والصفوف
// الموجودة في طابور الكتابة لا تُحذف ولا تُستبدل بنسخة السيرفر.
//
// ملاحظة: التحديث لا يدفع الطوابير — الدفع مسؤولية المزامنة المركزية في
// main.dart، حتى لا يتزاحم تحديث الصفحة مع رفع جارٍ.
import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/constants.dart';
import 'auth_http.dart';
import 'connectivity_state.dart';

import 'commercial_service.dart';
import 'inventory_service.dart';
import 'supplier_service.dart';
import 'supplier_settlement_service.dart';
import 'treasury_transfer_service.dart';

// نتيجة محاولة التحديث
enum RefreshStatus { done, offline, unsupported }

// نتيجة التحديث: الحالة + وقت آخر تحديث ناجح (لو حصل)
class RefreshResult {
  final RefreshStatus status;
  final DateTime? at;
  final String? error;

  const RefreshResult(this.status, {this.at, this.error});

  bool get ok => status == RefreshStatus.done;

  // نص مختصر يظهر للمستخدم
  String get message {
    switch (status) {
      case RefreshStatus.done:
        return 'تم التحديث';
      case RefreshStatus.offline:
        return 'لا يوجد اتصال — البيانات المعروضة محفوظة على الجهاز';
      case RefreshStatus.unsupported:
        return 'هذه الصفحة لا تعتمد على السيرفر';
    }
  }
}

class PageRefreshService {
  // أقسام التحديث المتاحة (اسم القسم = نفس اسم القسم في المزامنة المركزية)
  static const Set<String> supportedSections = {
    'sales',
    'returns',
    'customer-payments',
    'transfers',
    'purchases',
    'inventory',
    'settlements',
    'treasury',
  };

  // فحص سريع لتوفر السيرفر (بدون لمس البيانات)
  static Future<bool> _reachable() async {
    try {
      final res = await AuthHttp.get(Uri.parse('${ApiConstants.baseUrl}/'))
          .timeout(const Duration(seconds: 3));
      if (res.statusCode > 0) {
        ConnectivityState.markOnline();
        return true;
      }
    } catch (_) {}
    ConnectivityState.markOffline();
    return false;
  }

  // يحدّث قسمًا واحدًا فقط. لا يلمس صناديق الطوابير.
  static Future<RefreshResult> refresh({
    required String companyCode,
    required String section,
  }) async {
    if (companyCode.isEmpty || !supportedSections.contains(section)) {
      return const RefreshResult(RefreshStatus.unsupported);
    }
    // لا نقول "تم التحديث" إلا إذا كان السيرفر قابلًا للوصول فعلًا.
    if (!await _reachable()) {
      return const RefreshResult(RefreshStatus.offline);
    }
    try {
      switch (section) {
        case 'sales':
        case 'returns':
        case 'customer-payments':
        case 'transfers':
          // forceRefresh: true = جلب من السيرفر ثم دمج (الدمج يحمي المعلّقات)
          await CommercialService()
              .fetch(section, companyCode, forceRefresh: true);
          break;
        case 'purchases':
          // replace: false افتراضيًا = دمج داخل القوائم المحلية
          await SupplierService().fetchAllSupplier(companyCode);
          break;
        case 'inventory':
          await InventoryService().fetchAllInventory(companyCode);
          break;
        case 'settlements':
          await SupplierSettlementService().fetchAllSettlements(companyCode);
          break;
        case 'treasury':
          final service = TreasuryTransferService();
          await service.refreshRecords(companyCode);
          await service.refreshEffects(companyCode);
          break;
      }
      return RefreshResult(RefreshStatus.done, at: DateTime.now());
    } catch (error) {
      // فشل الشبكة لا يغيّر شيئًا محليًا: الصفحة تظل تعرض آخر نسخة مخزنة
      debugPrint('page refresh failed [$section]: $error');
      return RefreshResult(RefreshStatus.offline, error: error.toString());
    }
  }
}
