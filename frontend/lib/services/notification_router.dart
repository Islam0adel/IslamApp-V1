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

  // ─── نصوص الرسائل (ثابتة، وبتتعرض في SnackBar في منتصف الشاشة) ───
  static const String _msgSectionDenied = 'ليس لديك صلاحية الوصول لهذا القسم';
  static const String _msgBranchDenied = 'ليس لديك صلاحية الوصول لهذا الفرع';
  static const String _msgItemGone = 'هذا العنصر لم يعد متاحاً';
  static const String _msgItemLoading = 'جاري تحميل العنصر';
  static const String _msgNoCompany = 'افتح التطبيق وسجّل الدخول';

  // يفتح الشاشة المناسبة للإشعار
  static Future<void> openNotification(
    Map<String, dynamic> notification,
  ) async {
    final navigator = appNavigatorKey.currentState;
    if (navigator == null) return;

    final context = navigator.context;
    // ⭐ قسم بمسافة كان ما يطابقش أي صفحة: نقصّه هنا زي رقم العنصر والفرع
    final section = (notification['section'] ?? '').toString().trim();
    if (section.isEmpty) return;

    // ─── فحص الصلاحية ───
    if (!_canAccessSection(section)) {
      _goHome(navigator, _msgSectionDenied);
      return;
    }

    // ─── بيانات الشركة/المستخدم ───
    final prefs = await CachePartitions.preferences();
    final companyCode = prefs.getString('company_code') ?? '';
    final userName = prefs.getString('user_name') ?? '';

    // company_code بيتقرأ من نفس التفضيلات اللي فيها الفرع المختار.
    // لو مش موجود (حساب مش مسجّل دخول على الجهاز) نقول للمستخدم بدل الصمت.
    if (companyCode.isEmpty) {
      _goHome(navigator, _msgNoCompany);
      return;
    }

    // ⭐ الفرع: من الإشعار أولاً، وإلا الفرع النشط الحالي
    final notifBranch = (notification['branch_code'] ?? '').toString().trim();
    final selectedBranchCode = notifBranch.isNotEmpty
        ? notifBranch
        : (prefs.getString('selected_branch_code') ?? 'all');

    // ⭐ فحص فرع الإشعار للأقسام اللي بتفتح صفحة سجل بفرع الإشعار مباشرة.
    // باقي الأقسام إما بتدعم التركيز (فبتتفحص على فرع السجل نفسه تحت)،
    // أو بتتجاهل فرع الإشعار أصلاً (التكويد والموارد البشرية).
    if (_branchFromNotification.contains(section) &&
        notifBranch.isNotEmpty &&
        !_branchAllowed(notifBranch)) {
      _goHome(navigator, _msgBranchDenied);
      return;
    }

    // ─── هدف الإشعار (العنصر نفسه) ───
    // بيانات الإشعار القادم من الـpush لا تحمل إلا event_id في الإشعارات القديمة:
    // نكمل رقم العنصر والفرع من نسخة الإشعار المحفوظة محلياً.
    final enriched = _enrich(notification);
    NotificationFocus? focus = NotificationFocus.fromMap(enriched);
    String branchForPage = selectedBranchCode;
    if (focus != null && NotificationFocus.supports(section)) {
      // المحذوف: لا نفتح شيئاً ونعود للرئيسية
      if (focus.action == 'delete') {
        _goHome(navigator, _msgItemGone);
        return;
      }
      Map<String, dynamic>? rec = NotificationFocus.findRecord(
          section, focus.entityId, companyCode);
      // قد يتأخر وصول السجل لـHive لحظات بعد فتح التطبيق: 5 محاولات × 200ms = ثانية
      for (var i = 0; rec == null && i < 5; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        rec = NotificationFocus.findRecord(section, focus.entityId, companyCode);
      }
      if (rec == null) {
        // مش محذوف، يعني لسه بيتحمّل: رسالة مختلفة عن رسالة الحذف
        _goHome(navigator, _msgItemLoading);
        return;
      }
      final recBranch = (rec['branch_code'] ?? '').toString().trim();
      if (recBranch.isNotEmpty && !_branchAllowed(recBranch)) {
        _goHome(navigator, _msgBranchDenied);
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

  // الأقسام اللي بتفتح صفحة سجل بفرع الإشعار مباشرة بدون فحص فرع داخلها
  static const Set<String> _branchFromNotification = {
    'sales',
    'sales_returns',
    'customer_payments',
    'stock_transfers',
  };

  // هل الفرع مسموح للمستخدم؟ نفس شرط فحص فرع السجل المستخدم في الأقسام الأربعة.
  // fail-closed: قائمة فروع مش محسوبة (null) = مفيش صلاحية فرع.
  // الصلاحيات المحمّلة بتحط الفروع دايماً (_doLoadPermissions بتحط ['all'] كحد أدنى)،
  // فالحالة دي معناها إن الفحص بيحصل قبل تحميل الصلاحيات، والرفض هو الصح.
  static bool _branchAllowed(String branchCode) {
    final allowed = PermissionsService().allowedBranches;
    if (allowed == null) return false;
    return allowed.contains('all') || allowed.contains(branchCode);
  }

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
      // ⭐ طلبات الانضمام — نفس شرط الصفحة (canReviewUserRequests): سوبر أدمن،
      //    أو مدير عنده "الموافقة على طلب" أو "رفض طلب"
      case 'registration_requests':
        return ps.canReviewUserRequests;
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
