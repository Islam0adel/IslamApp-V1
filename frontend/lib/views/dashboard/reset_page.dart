// frontend/lib/views/dashboard/reset_page.dart
import '../../services/cache_partitions.dart';
import 'package:flutter/material.dart';
import '../../views/widgets/glass_card.dart';
import '../../core/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../services/reset_data_service.dart';
import '../widgets/page_refresh_button.dart';

// صفحة إعادة ضبط البيانات
class ResetPage extends StatefulWidget {
  const ResetPage({super.key});

  // ينشئ كائن الحالة المرتبط بهذا العنصر
  @override
  State<ResetPage> createState() => _ResetPageState();
}

// حالة الويدجت ResetPage: تدير بيانات الشاشة وتفاعلاتها
class _ResetPageState extends State<ResetPage> {
  bool _isLoading = false;
  String _companyCode = '';
  final ResetDataService _resetService = ResetDataService();

  // يهيّئ حالة الشاشة عند إنشائها
  @override
  void initState() {
    super.initState();
    _loadCompanyCode();
  }

  // يحمّل رمز الشركة
  Future<void> _loadCompanyCode() async {
    return CachePartitions.run(() async {
      final prefs = await SharedPreferences.getInstance();
      setState(() {
        _companyCode = prefs.getString('company_code') ?? '';
      });
    });
  }

  // ينفّذ إعادة الضبط بعد التأكيد
  Future<void> _resetWithConfirmation(
    String title,
    Future<void> Function() resetAction,
  ) async {
    return CachePartitions.run(() async {
      if (_companyCode.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'لم يتم العثور على كود الشركة',
              style: TextStyle(fontFamily: 'Cairo'),
            ),
            backgroundColor: AppTheme.warningOrangeFor(context),
          ),
        );
        return;
      }

      final confirm = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(
            title,
            style: const TextStyle(fontFamily: 'Cairo'),
          ),
          content: const Text(
            'سيتم حذف جميع البيانات المحلية وإعادة تحميلها من الخادم. هل أنت متأكد؟',
            style: TextStyle(fontFamily: 'Cairo'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text(
                'إلغاء',
                style: TextStyle(fontFamily: 'Cairo'),
              ),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.dangerStrongFor(context),
              ),
              onPressed: () => Navigator.pop(context, true),
              child: Text(
                'تأكيد',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onPrimary,
                  fontFamily: 'Cairo',
                ),
              ),
            ),
          ],
        ),
      );

      if (confirm != true) return;

      setState(() => _isLoading = true);
      try {
        await resetAction();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'تم إعادة التعيين بنجاح',
                style: TextStyle(fontFamily: 'Cairo'),
              ),
              backgroundColor: AppTheme.successStrongFor(context),
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'فشل إعادة التعيين: $e',
                style: TextStyle(fontFamily: 'Cairo'),
              ),
              backgroundColor: AppTheme.dangerStrongFor(context),
            ),
          );
        }
      } finally {
        if (mounted) setState(() => _isLoading = false);
      }
    });
  }

  // يبني واجهة العنصر ويعيد شجرة العناصر
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        actions: [
          PageRefreshButton(
            companyCode: _companyCode,
            localOnly: true,
            onRefreshed: () async { if (mounted) setState(() {}); },
          ),
        ],
        title: Text(
          'إعادة تعيين البيانات',
          style: TextStyle(
            color: AppTheme.textMainFor(context),
            fontFamily: 'Cairo',
          ),
        ),
        backgroundColor: AppTheme.appBarBg,
        elevation: 0,
      ),
      extendBodyBehindAppBar: true,
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: AppTheme.dashGradientIndigo(context),
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: SafeArea(
          child: _isLoading
              ? Center(
                  child: CircularProgressIndicator(
                    color: AppTheme.textMainFor(context),
                  ),
                )
              : Padding(
                  padding: const EdgeInsets.all(20.0),
                  child: Column(
                    children: [
                      const SizedBox(height: 20),
                      _buildResetButton(
                        icon: Icons.account_balance_wallet,
                        label: 'إعادة تعيين اليوميات والخزائن',
                        color: AppTheme.accentAltFor(context),
                        onPressed: () => _resetWithConfirmation(
                          'إعادة تعيين اليوميات',
                          () => _resetService.resetDailyTransactions(
                            _companyCode,
                          ),
                        ),
                      ),
                      const SizedBox(height: 15),
                      _buildResetButton(
                        icon: Icons.code,
                        label: 'إعادة تعيين التكويد',
                        color: AppTheme.accentAltFor(context),
                        onPressed: () => _resetWithConfirmation(
                          'إعادة تعيين التكويد',
                          () => _resetService.resetCoding(_companyCode),
                        ),
                      ),
                      const SizedBox(height: 15),
                      _buildResetButton(
                        icon: Icons.inventory_2,
                        label: 'إعادة تعيين الجرد والمخازن',
                        color: AppTheme.accentAltFor(context),
                        onPressed: () => _resetWithConfirmation(
                          'إعادة تعيين الجرد',
                          () => _resetService.resetInventory(_companyCode),
                        ),
                      ),
                      const SizedBox(height: 15),
                      _buildResetButton(
                        icon: Icons.people,
                        label: 'إعادة تعيين الموردين',
                        color: AppTheme.accentAltFor(context),
                        onPressed: () => _resetWithConfirmation(
                          'إعادة تعيين الموردين',
                          () => _resetService.resetSupplier(_companyCode),
                        ),
                      ),
                      const SizedBox(height: 15),

                      // ⭐ إعادة تعيين الموارد البشرية
                      _buildResetButton(
                        icon: Icons.badge_rounded,
                        label: 'إعادة تعيين الموارد البشرية',
                        color: AppTheme.accentAltFor(context),
                        onPressed: () => _resetWithConfirmation(
                          'إعادة تعيين الموارد البشرية',
                          () => _resetService.resetHR(_companyCode),
                        ),
                      ),
                      const SizedBox(height: 25),
                      Divider(color: GlassStyle.line24For(context)),
                      const SizedBox(height: 25),
                      _buildResetButton(
                        icon: Icons.delete_forever,
                        label: 'إعادة تعيين الكل (جميع البيانات)',
                        color: AppTheme.dangerStrongFor(context),
                        onPressed: () => _resetWithConfirmation(
                          'إعادة تعيين جميع البيانات',
                          () => _resetService.resetAll(_companyCode),
                        ),
                      ),
                    ],
                  ),
                ),
        ),
      ),
    );
  }

  // يبني زر إعادة الضبط
  Widget _buildResetButton({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onPressed,
  }) {
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton.icon(
        style: ElevatedButton.styleFrom(
          backgroundColor: color.withValues(alpha: 0.2),
          foregroundColor: Theme.of(context).colorScheme.onPrimary,
          padding: const EdgeInsets.symmetric(vertical: 16),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          side: BorderSide(color: color, width: 1),
        ),
        onPressed: onPressed,
        icon: Icon(icon, color: color),
        label: Text(
          label,
          style: const TextStyle(
            fontSize: 16,
            fontFamily: 'Cairo',
          ),
        ),
      ),
    );
  }
}
