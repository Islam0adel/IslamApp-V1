// frontend/lib/views/auth/offline_unlock_screen.dart
import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../services/cache_partitions.dart';
import '../../services/local_session.dart';
import '../../services/passkey_platform_types.dart';
import '../../services/passkey_service.dart';
import '../../services/permissions_service.dart';
import '../dashboard/home_page.dart';

// ============================================================
// فتح أوفلاين بالبصمة (جلسة محلية بعد تسجيل الخروج)
// ============================================================
// التحقق محلي بالكامل (تحدي على الجهاز + تحقق بالمفتاح العام المخزّن) — صفر شبكة.
// بعد الفتح: التطبيق بيفتح على الكاش المحفوظ، وأي طلب سيرفر بيتقفل لحد ما
// الجلسة تتأكد مع السيرفر.

class OfflineUnlockScreen extends StatefulWidget {
  final OfflineOpenCheck check;

  const OfflineUnlockScreen({super.key, required this.check});

  @override
  State<OfflineUnlockScreen> createState() => _OfflineUnlockScreenState();
}

class _OfflineUnlockScreenState extends State<OfflineUnlockScreen> {
  final _service = PasskeyService();

  bool _busy = false;
  bool _opening = false;
  bool _lockedOut = false;
  String? _hint;

  @override
  void initState() {
    super.initState();
    // محاولة تلقائية واحدة (زي بوابة البصمة)
    WidgetsBinding.instance.addPostFrameCallback((_) => _attempt());
  }

  // ============================================================
  // التحقق المحلي وفتح الجلسة
  // ============================================================

  // يطلب البصمة ويتحقق محليًا
  Future<void> _attempt() async {
    if (_busy || _opening) return;
    setState(() {
      _busy = true;
      _hint = null;
    });

    final result = await _service.unlockLocally();
    if (!mounted) return;

    switch (result.status) {
      case LocalUnlockStatus.unlocked:
        setState(() {
          _busy = false;
          _opening = true;
        });
        await _openLocalSession();
        return;
      case LocalUnlockStatus.cancelled:
        setState(() {
          _busy = false;
          _hint = 'اضغط "ادخل بالبصمة" للمحاولة تاني';
        });
        return;
      case LocalUnlockStatus.tooManyFailures:
        setState(() {
          _busy = false;
          _lockedOut = true;
          _hint = 'تم استنفاد المحاولات. سجّل الدخول بكلمة المرور وأنت متصل.';
        });
        return;
      case LocalUnlockStatus.noKey:
        setState(() {
          _busy = false;
          _hint = 'مفيش مفتاح محفوظ على الجهاز. سجّل الدخول وأنت متصل.';
        });
        return;
      case LocalUnlockStatus.unsupported:
        setState(() {
          _busy = false;
          _hint = 'المتصفح ده مش بيدعم البصمة. سجّل الدخول بكلمة المرور.';
        });
        return;
      case LocalUnlockStatus.wrongKey:
        setState(() {
          _busy = false;
          _hint = 'البصمة مش متطابقة. حاول تاني.';
        });
        return;
      case LocalUnlockStatus.error:
        setState(() {
          _busy = false;
          _hint = 'تعذر التحقق. حاول تاني.';
        });
        return;
    }
  }

  // يبدأ الجلسة المحلية ويفتح الرئيسية على الكاش (بدون أي نداء شبكة)
  Future<void> _openLocalSession() async {
    final record = widget.check.record;
    if (record == null) {
      setState(() {
        _opening = false;
        _hint = 'مفيش جلسة محفوظة على الجهاز.';
      });
      return;
    }
    try {
      await LocalSession.start(record);
      await CachePartitions.activate(record.uid, record.companyCode);
      PermissionsService().resetForCachePartition();
      // offlineHint: إحنا عارفين إننا أوفلاين، حتى لو المتصفح بيقول متصل
      await PermissionsService()
          .loadPermissions(deferListener: true, offlineHint: true);
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => HomePage(
            userName: record.userName,
            companyName: record.companyName,
            companyCode: record.companyCode,
          ),
        ),
      );
    } catch (e) {
      // الفشل هنا معناه إن الكاش مش اتفتح، مش إن الهوية غلط.
      // سجل الجلسة المحلية والمفتاح لازم يفضلوا عشان المحاولة التانية تشتغل.
      await LocalSession.end(clearRecord: false);
      if (!mounted) return;
      setState(() {
        _opening = false;
        _hint = 'تعذر فتح البيانات المحفوظة. سجّل الدخول وأنت متصل.';
      });
    }
  }

  // يرجع لشاشة الدخول العادية
  void _goLogin() {
    Navigator.of(context).pushReplacementNamed('/login');
  }

  // ============================================================
  // الواجهة
  // ============================================================

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: AppTheme.authGradient(context),
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Image.asset(
                  'assets/images/app_icon.png',
                  width: 90,
                  height: 90,
                  cacheWidth: 240,
                  cacheHeight: 240,
                ),
                const SizedBox(height: 18),
                Text(
                  'فتح أوفلاين',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: AppTheme.textMainFor(context),
                    fontFamily: 'Cairo',
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'مفيش إنترنت. افتح بالبصمة المسجّلة على الجهاز وهتشوف البيانات المحفوظة.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: AppTheme.textSoftFor(context),
                    fontFamily: 'Cairo',
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 30),
                if (_busy || _opening)
                  const SizedBox(
                    width: 34,
                    height: 34,
                    child: CircularProgressIndicator(strokeWidth: 3),
                  )
                else
                  SizedBox(
                    width: 220,
                    height: 50,
                    child: ElevatedButton(
                      onPressed: _lockedOut ? null : _attempt,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.authActionBackground(context),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      child: Text(
                        'ادخل بالبصمة',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onPrimary,
                          fontFamily: 'Cairo',
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                if (_opening) ...[
                  const SizedBox(height: 14),
                  Text(
                    'جارٍ فتح البيانات المحفوظة...',
                    style: TextStyle(
                      color: AppTheme.textSoftFor(context),
                      fontFamily: 'Cairo',
                      fontSize: 13,
                    ),
                  ),
                ],
                if (_hint != null) ...[
                  const SizedBox(height: 18),
                  Text(
                    _hint!,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: AppTheme.warningOrangeFor(context),
                      fontFamily: 'Cairo',
                      fontSize: 13,
                    ),
                  ),
                ],
                const SizedBox(height: 26),
                TextButton(
                  onPressed: _goLogin,
                  child: Text(
                    'دخول بكلمة المرور',
                    style: TextStyle(
                      color: AppTheme.textSoftFor(context),
                      fontFamily: 'Cairo',
                      fontSize: 13,
                      decoration: TextDecoration.underline,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
