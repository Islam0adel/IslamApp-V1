// frontend/lib/services/notification_router.dart
import 'cache_partitions.dart';
//
// يفتح الشاشة المناسبة بناءً على إشعار.
// يستخدم في:
//   - NotificationsPage (tap)
//   - HomePage preview dialog (tap)
//   - DeepLinkService (SW push click - بعد المزامنة)
//
// ⭐ يستخدم "History Pages" بدل صفحات الإضافة عشان المستخدم يشوف
//    الحدث في سياقه (بدل ما يفتحله نموذج إضافة جديد).

import 'package:flutter/material.dart';

import 'permissions_service.dart';
import 'notification_focus.dart';

import '../views/dashboard/company_users_page.dart';
import '../core/navigator_key.dart';

// ─── History pages ───
import '../views/dashboard/daily_history_page.dart';
import '../views/dashboard/supplier_history_page.dart';
import '../views/dashboard/supplier_settlement_history_page.dart';
import '../views/dashboard/inventory_history_page.dart';

// ─── Pages without history (fall back to main page) ───
import '../views/dashboard/coding_page.dart';

// ─── Commercial / transfers pages ───
import '../views/dashboard/commercial/sales_history_page.dart';
import '../views/dashboard/commercial/commercial_history_page.dart';
import '../views/dashboard/transfers/transfers_history_page.dart';
import '../views/dashboard/treasury_transfers_page.dart';

// ─── HR pages ───
import '../pages/hr/attendance_page.dart';
import '../pages/hr/vacations_page.dart';
import '../pages/hr/employees/employees_list_page.dart';

// موجّه الإشعارات إلى الشاشات المناسبة
class NotificationRouter {
  NotificationRouter._();

  // يفتح الشاشة المناسبة للإشعار
  static Future<void> openNotification(
    Map<String, dynamic> notification,
  ) async {
    final navigator = appNavigatorKey.currentState;
    if (navigator == null) return;

    final context = navigator.context;
    final section = (notification['section'] ?? '').toString();
    if (section.isEmpty) return;

    // ─── فحص الصلاحية ───
    if (!_canAccessSection(section)) {
      _goHome(navigator, 'ليس لديك صلاحية الوصول لهذا القسم');
      return;
    }

    // ─── بيانات الشركة/المستخدم ───
    final prefs = await CachePartitions.preferences();
    final companyCode = prefs.getString('company_code') ?? '';
    final userName = prefs.getString('user_name') ?? '';

    if (companyCode.isEmpty) return;

    // ⭐ الفرع: من الإشعار أولاً، وإلا الفرع النشط الحالي
    final notifBranch = (notification['branch_code'] ?? '').toString().trim();
    final selectedBranchCode = notifBranch.isNotEmpty
        ? notifBranch
        : (prefs.getString('selected_branch_code') ?? 'all');

    // ─── هدف الإشعار (العنصر نفسه) ───
    // بيانات الإشعار القادم من الـpush لا تحمل إلا event_id في الإشعارات القديمة:
    // نكمل رقم العنصر والفرع من نسخة الإشعار المحفوظة محلياً.
    final enriched = _enrich(notification);
    NotificationFocus? focus = NotificationFocus.fromMap(enriched);
    String branchForPage = selectedBranchCode;
    if (focus != null && NotificationFocus.supports(section)) {
      // المحذوف: لا نفتح شيئاً ونعود للرئيسية
      if (focus.action == 'delete') {
        _goHome(navigator, 'هذا العنصر لم يعد متاحاً');
        return;
      }
      Map<String, dynamic>? rec = NotificationFocus.findRecord(
          section, focus.entityId, companyCode);
      // قد يتأخر وصول السجل لـHive لحظات بعد فتح التطبيق: ننتظر قليلاً قبل الحكم
      for (var i = 0; rec == null && i < 10; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        rec = NotificationFocus.findRecord(section, focus.entityId, companyCode);
      }
      if (rec == null) {
        _goHome(navigator, 'هذا العنصر لم يعد متاحاً');
        return;
      }
      final recBranch = (rec['branch_code'] ?? '').toString().trim();
      final allowed = PermissionsService().allowedBranches;
      if (recBranch.isNotEmpty &&
          allowed != null &&
          !allowed.contains('all') &&
          !allowed.contains(recBranch)) {
        _goHome(navigator, 'ليس لديك صلاحية الوصول لهذا الفرع');
        return;
      }
      focus = focus.withRecord(rec);
      if (recBranch.isNotEmpty) branchForPage = recBranch;
    } else {
      focus = null;
    }

    // ─── اختيار الصفحة ───
    Widget? page;
    switch (section) {
      case 'daily':
        page = DailyHistoryPage(
          companyCode: companyCode,
          selectedBranchCode: branchForPage,
          userName: userName,
          focus: focus,
        );
        break;

      case 'purchases':
        page = SupplierHistoryPage(
          companyCode: companyCode,
          selectedBranchCode: branchForPage,
          userName: userName,
          focus: focus,
        );
        break;

      case 'settlements':
        page = SupplierSettlementHistoryPage(
          companyCode: companyCode,
          selectedBranchCode: branchForPage,
          focus: focus,
        );
        break;

      case 'coding':
        // مفيش صفحة "history" للتكويد — نفتح صفحة التكويد الرئيسية
        page = CodingPage(companyCode: companyCode);
        break;

      case 'inventory':
        page = InventoryHistoryPage(
          companyCode: companyCode,
          selectedBranchCode: branchForPage,
          focus: focus,
        );
        break;

      // ─── المبيعات والتحويلات: تفتح صفحة السجل (بدون تحديد عنصر) ───
      case 'sales':
        page = SalesHistoryPage(
          companyCode: companyCode,
          branchCode: selectedBranchCode,
          userName: userName,
        );
        break;

      case 'sales_returns':
        page = CommercialHistoryPage(
          companyCode: companyCode,
          kind: 'returns',
          title: 'معاينة المرتجعات',
          branchCode: selectedBranchCode,
        );
        break;

      case 'customer_payments':
        page = CommercialHistoryPage(
          companyCode: companyCode,
          kind: 'customer-payments',
          title: 'تحصيلات العملاء',
          branchCode: selectedBranchCode,
        );
        break;

      case 'stock_transfers':
        page = TransfersHistoryPage(
          companyCode: companyCode,
          branchCode: selectedBranchCode,
          userName: userName,
        );
        break;

      case 'treasury_transfers':
        page = TreasuryTransfersPage(
          companyCode: companyCode,
          branchCode: selectedBranchCode,
          userName: userName,
        );
        break;

      case 'hr_attendance':
        page = const AttendancePage();
        break;

      case 'hr_vacations':
      case 'hr_adjustments':
        // التسويات في تاب داخل صفحة الإجازات
        page = const VacationsPage();
        break;

      case 'hr_employees':
        page = const EmployeesListPage();
        break;

      // ⭐ طلبات الانضمام — super_admin فقط → يفتح CompanyUsersPage
      case 'registration_requests':
        page = const _RegistrationRequestsRedirect();
        break;
    }

    if (page == null) return;

    // مهلة صغيرة عشان أي dialog مفتوح يقفل
    await Future<void>.delayed(const Duration(milliseconds: 50));
    if (!context.mounted) return;

    await navigator.push(MaterialPageRoute(builder: (_) => page!));
  }
  // (يتم إضافة _RegistrationRequestsRedirect بعد الفئة)

  // يكمل بيانات الإشعار (رقم العنصر والفرع) من النسخة المحفوظة محلياً عند غيابها
  static Map<String, dynamic> _enrich(Map<String, dynamic> n) {
    final out = Map<String, dynamic>.from(n);
    if ((out['entity_id'] ?? '').toString().isNotEmpty) return out;
    final eventId = (out['event_id'] ?? out['id'] ?? '').toString();
    if (eventId.isEmpty) return out;
    try {
      final stored = CachePartitions.box('notifications_box').get(eventId);
      if (stored is Map) {
        for (final k in const ['entity_id', 'branch_code', 'date', 'action']) {
          if ((out[k] ?? '').toString().isEmpty && stored[k] != null) {
            out[k] = stored[k];
          }
        }
      }
    } catch (_) {}
    return out;
  }

  // يعود للشاشة الرئيسية دون فتح أي صفحة، مع رسالة قصيرة
  static void _goHome(NavigatorState navigator, String message) {
    navigator.popUntil((r) => r.isFirst);
    final ctx = navigator.context;
    if (!ctx.mounted) return;
    ScaffoldMessenger.of(ctx).showSnackBar(
      SnackBar(
        content: Text(
          message,
          textAlign: TextAlign.center,
          style: const TextStyle(fontFamily: 'Cairo'),
        ),
      ),
    );
  }

  // ⭐ نفس منطق NotificationsService._canAccessSection
  // يحدد هل يحق للمستخدم الوصول للقسم
  static bool _canAccessSection(String section) {
    final ps = PermissionsService();
    if (!ps.isLoaded) return false;

    switch (section) {
      case 'daily':
        return ps.canShowTreasury;
      case 'purchases':
        return ps.canShowSuppliers;
      case 'settlements':
        return ps.canShowSupplierSettlements;
      case 'coding':
        return ps.canShowCoding;
      case 'inventory':
        return ps.canShowInventory;
      case 'hr_attendance':
        return ps.canOpenAttendancePage || ps.canAddAttendance;
      case 'hr_vacations':
        return ps.canOpenVacationsPage || ps.canAddVacation;
      case 'hr_adjustments':
        return ps.canViewAdjustments;
      case 'hr_employees':
        return ps.canViewEmployees || ps.canViewOwnHRData;
      case 'sales':
        return ps.canViewSales;
      case 'sales_returns':
        return ps.canViewSaleReturns;
      case 'customer_payments':
        return ps.canViewCustomerPayments;
      case 'stock_transfers':
        return ps.canViewStockTransfers;
      case 'treasury_transfers':
        return ps.canAddTreasuryTransfer || ps.canViewTreasuryTransfers;
      default:
        return false;
    }
  }
}

// ============================================================
// Wrapper بسيط يفتح CompanyUsersPage للسوبر أدمن
// ============================================================
// ويدجت يعيد توجيه المستخدم إلى طلبات التسجيل
class _RegistrationRequestsRedirect extends StatelessWidget {
  const _RegistrationRequestsRedirect();

  // يبني واجهة العنصر ويعيد شجرة العناصر
  @override
  Widget build(BuildContext context) {
    // نستخدم FutureBuilder عشان نجيب بيانات الشركة
    return FutureBuilder<Map<String, dynamic>>(
      future: _resolveCompanyInfo(),
      builder: (context, snapshot) {
        if (!snapshot.hasData) {
          return Scaffold(
            appBar: AppBar(title: const Text('طلبات الانضمام')),
            body: const Center(child: CircularProgressIndicator()),
          );
        }
        final info = snapshot.data!;
        return CompanyUsersPage(
          companyCode: info['company_code'] as String? ?? '',
          companyName: info['company_name'] as String? ?? 'كل الشركات',
        );
      },
    );
  }

// يجلب معلومات الشركة
  Future<Map<String, dynamic>> _resolveCompanyInfo() {
    return Future.value({
      'company_code': '',
      'company_name': 'كل الشركات',
    });
  }
}
