// frontend/lib/views/auth/local_session_guard.dart
import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/navigator_key.dart';
import '../../main.dart';
import '../../services/cache_partitions.dart';
import '../../services/connectivity_state.dart';
import '../../services/local_session.dart';
import '../../services/passkey_platform_types.dart';
import '../../services/passkey_service.dart';
import '../../services/permissions_service.dart';
import '../dashboard/home_page.dart';

// رسالة لمرة واحدة تظهر على شاشة الدخول (بعد رفض المفتاح مثلًا)
class LoginNotice {
  static String? pending;

  static String? take() {
    final value = pending;
    pending = null;
    return value;
  }
}

// ============================================================
// حارس الجلسة المحلية: مفيش شغل بسيرفر قبل تأكيد الهوية
// ============================================================
// في جلسة محلية (فتح أوفلاين بالبصمة) التطبيق بيقرأ من الكاش فقط. أول ما
// الاتصال يرجع لازم تأكيد سيرفر كامل. سلوك التأكيد نفسه متحكم فيه من
// LocalSession.confirmMode (نقطة واحدة)، وأي طلب سيرفر قبل التأكيد محجوب في
// AuthHttp.

class LocalSessionGuard extends StatefulWidget {
  final Widget child;

  const LocalSessionGuard({super.key, required this.child});

  // خطافات اختبار فقط — لا تُضبط في الإنتاج
  static Duration debugProbeEvery = const Duration(seconds: 15);
  static Future<bool> Function()? debugReachable;
  static Future<Map<String, dynamic>> Function()? debugConfirmLogin;

  @override
  State<LocalSessionGuard> createState() => _LocalSessionGuardState();
}

class _LocalSessionGuardState extends State<LocalSessionGuard>
    with WidgetsBindingObserver {
  final _service = PasskeyService();

  Timer? _probe;
  DateTime? _onlineSince;
  bool _confirming = false;
  bool _busy = false;
  bool _rejected = false;
  String? _hint;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (!LocalSession.isActive) return;
    // أي محاولة عملية سيرفر بجلسة غير مؤكدة ترفع شاشة التأكيد
    LocalSession.onServerAccessBlocked = _showConfirm;
    _probe = Timer.periodic(LocalSessionGuard.debugProbeEvery, (_) => _checkConnection());
    _checkConnection();
  }

  @override
  void dispose() {
    _probe?.cancel();
    if (LocalSession.onServerAccessBlocked == _showConfirm) {
      LocalSession.onServerAccessBlocked = null;
    }
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkConnection();
  }

  // ============================================================
  // قرار التأكيد (نقطة واحدة)
  // ============================================================

  // يفحص الاتصال ويقرر هل نطلب التأكيد الآن
  Future<void> _checkConnection() async {
    if (!mounted || !LocalSession.isActive || _confirming) return;
    final probe = LocalSessionGuard.debugReachable ?? ConnectivityState.reachable;
    final reachable = await probe();
    if (!reachable || !mounted || !LocalSession.isActive) {
      _onlineSince = null;
      return;
    }
    final now = DateTime.now();
    _onlineSince ??= now;
    // بعد مهلة من رجوع الاتصال (أو أول عملية سيرفر، أيهما أسبق)
    if (LocalSession.shouldConfirmOnProbe(
        reachable: true, onlineSince: _onlineSince, now: now)) {
      _showConfirm();
    }
  }

  // يرفع شاشة التأكيد
  void _showConfirm() {
    if (!mounted || _confirming || !LocalSession.isActive) return;
    setState(() {
      _confirming = true;
      _hint = null;
    });
  }

  // ============================================================
  // التأكيد مع السيرفر
  // ============================================================

  // تأكيد الهوية: دخول بمفتاح المرور على السيرفر (challenge + verify)
  Future<void> _confirm() async {
    if (_busy || _rejected) return;
    setState(() {
      _busy = true;
      _hint = null;
    });
    try {
      final confirm = LocalSessionGuard.debugConfirmLogin ?? _service.login;
      final result = await confirm();
      LocalSession.markConfirmed();
      await _applyOnlineSession(result);
    } on PasskeyAuthException catch (e) {
      if (e.rejected) {
        await _rejectSession();
      } else {
        if (mounted) setState(() => _hint = 'تعذر التأكيد. جرب تاني.');
      }
    } on PasskeyPlatformException catch (e) {
      if (mounted) {
        setState(() => _hint = e.isCancelOrGesture
            ? 'اضغط "تأكيد الهوية" وحاول تاني'
            : 'تعذر استخدام المفتاح على الجهاز ده.');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _hint = 'تعذر التأكيد مع السيرفر. جرب تاني.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // يطبّق الجلسة الأونلاين بعد نجاح التأكيد (نفس خطوات الدخول)
  Future<void> _applyOnlineSession(Map<String, dynamic> result) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('user_name', result['name'] ?? '');
    await prefs.setString('company_name', result['company_name'] ?? '');
    await prefs.setString('company_code', result['company_code'] ?? '');
    await prefs.setString('job_code', result['job_code'] ?? '1');
    await prefs.setString('job_title', result['job_title'] ?? '');
    await prefs.setString('role', result['role'] ?? 'employee');
    await prefs.setString('user_email', result['email'] ?? '');
    if ((result['branch_code'] ?? '').toString().isNotEmpty) {
      await prefs.setString('selected_branch_code', result['branch_code']);
    }

    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    final company = result['company_code']?.toString() ?? '';

    // الجلسة المحلية خلصت: بقى فيه جلسة Firebase مؤكدة
    await LocalSession.end(clearRecord: false);
    await LocalSession.captureFromCurrentLogin(uid: uid);

    await CachePartitions.activate(uid, company);
    PermissionsService().resetForCachePartition();
    PermissionsService().setRole(result['role']?.toString());
    final allowedBranches = result['allowed_branches'];
    if (allowedBranches is List) {
      PermissionsService().setAllowedBranches(
        allowedBranches.map((e) => e.toString()).toList(),
      );
    }
    await PermissionsService().loadPermissions();
    initializeGlobalListener(company);

    _probe?.cancel();
    if (!mounted) return;
    setState(() {
      _confirming = false;
      _busy = false;
    });
    // شاشة جديدة بالهوية المؤكدة
    appNavigatorKey.currentState?.pushAndRemoveUntil(
      MaterialPageRoute(
        builder: (_) => HomePage(
          userName: result['name']?.toString() ?? '',
          companyName: result['company_name']?.toString() ?? '',
          companyCode: company,
        ),
      ),
      (_) => false,
    );
  }

  // السيرفر رفض المفتاح: خروج فوري ومسح الجلسة المحلية والمفتاح
  Future<void> _rejectSession() async {
    setState(() {
      _rejected = true;
      _busy = false;
      _hint = 'المفتاح مش مقبول من السيرفر. سجّل الدخول من جديد.';
    });
    _probe?.cancel();
    await LocalSession.end();
    try {
      await _service.clearLocalKey();
      await _service.setLocalPasskey(false);
    } catch (_) {}
    try {
      await FirebaseAuth.instance.signOut();
    } catch (_) {}
    CachePartitions.suspend();
    LoginNotice.pending = 'المفتاح مش مقبول من السيرفر. سجّل الدخول من جديد.';
    appNavigatorKey.currentState?.pushNamedAndRemoveUntil('/login', (_) => false);
  }

  // ============================================================
  // الواجهة
  // ============================================================

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        widget.child,
        if (_confirming) Positioned.fill(child: _buildConfirmScreen(context)),
      ],
    );
  }

  Widget _buildConfirmScreen(BuildContext context) {
    return Material(
      color: const Color(0xFF020617),
      child: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topRight,
            end: Alignment.bottomLeft,
            colors: [Color(0xFF020617), Color(0xFF2F36BE), Color(0xFF020617)],
          ),
        ),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.verified_user_rounded,
                    size: 90, color: Colors.white),
                const SizedBox(height: 22),
                const Text(
                  'رجع الإنترنت — تأكيد الهوية مطلوب',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white,
                    fontFamily: 'Cairo',
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 10),
                const Text(
                  'كنت شغال أوفلاين على البيانات المحفوظة. أكد الهوية بالبصمة عشان تكمل على السيرفر.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white70,
                    fontFamily: 'Cairo',
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 30),
                if (_busy)
                  const SizedBox(
                    width: 34,
                    height: 34,
                    child: CircularProgressIndicator(
                      strokeWidth: 3,
                      valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                    ),
                  )
                else
                  SizedBox(
                    width: 230,
                    height: 50,
                    child: ElevatedButton(
                      onPressed: _rejected ? null : _confirm,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.white,
                        disabledBackgroundColor: Colors.white24,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      child: Text(
                        'تأكيد الهوية',
                        style: TextStyle(
                          color: _rejected
                              ? Colors.white54
                              : const Color(0xFF1E2A78),
                          fontFamily: 'Cairo',
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                if (_hint != null) ...[
                  const SizedBox(height: 18),
                  Text(
                    _hint!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.orangeAccent,
                      fontFamily: 'Cairo',
                      fontSize: 13,
                    ),
                  ),
                ],
                const SizedBox(height: 26),
                TextButton(
                  onPressed: _busy ? null : _rejectSession,
                  child: const Text(
                    'مش هقدر أأكد دلوقتي — اخرج',
                    style: TextStyle(
                      color: Colors.white70,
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
