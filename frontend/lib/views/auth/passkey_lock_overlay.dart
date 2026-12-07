// frontend/lib/views/auth/passkey_lock_overlay.dart
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../core/navigator_key.dart';
import '../../services/passkey_platform_types.dart';
import '../../services/passkey_service.dart';
import '../../services/local_session.dart';

// ============================================================
// بوابة البصمة: تظهر فوق التطبيق في كل فتحة وقبل أي بيانات
// التحقق محلي بالكامل (تحدي على الجهاز + تحقق بالمفتاح العام المخزّن)
// نفس الكود أونلاين وأوفلاين — والسيرفر يأكد بعد فتح البوابة لو فيه نت
// ============================================================

class PasskeyLockOverlay extends StatefulWidget {
  final Widget child;

  const PasskeyLockOverlay({super.key, required this.child});

  @override
  State<PasskeyLockOverlay> createState() => _PasskeyLockOverlayState();
}

class _PasskeyLockOverlayState extends State<PasskeyLockOverlay>
    with WidgetsBindingObserver {
  // فترة السماح بعد الرجوع من الخلفية قبل ما نقفل تاني
  static const Duration _grace = Duration(seconds: 60);

  final _service = PasskeyService();

  bool _locked = false;
  bool _busy = false;
  bool _lockedOut = false;
  String? _hint;
  DateTime? _backgroundAt;
  LocalPasskeyKey? _key;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _init();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // ============================================================
  // الجلسة والمفتاح المحلي
  // ============================================================

  // uid الجلسة الحالية (يستعيد الجلسة المحفوظة محليًا لو لسه بترجع)
  Future<String> _sessionUid() async {
    var user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      try {
        user = await FirebaseAuth.instance
            .authStateChanges()
            .first
            .timeout(const Duration(seconds: 2));
      } catch (_) {}
    }
    final uid = user?.uid ?? '';
    if (uid.isNotEmpty) return uid;
    // ⭐ جلسة محلية (فتح أوفلاين بالبصمة): الهوية من الجلسة المحلية
    return LocalSession.activeUid ?? '';
  }

  // هل البوابة تنطبق: مفتاح محلي + جلسة لنفس صاحب المفتاح
  Future<LocalPasskeyKey?> _applicableKey() async {
    final rec = await _service.loadLocalKey();
    if (rec == null) return null;
    final uid = await _sessionUid();
    if (uid.isEmpty) return null;
    if (rec.uid.isNotEmpty && rec.uid != uid) return null;
    return rec;
  }

  // أول تشغيل: نقفل لو فيه مفتاح محلي وجلسة
  Future<void> _init() async {
    // ⭐ فتحنا البصمة للتو في نفس الفتحة (فتح أوفلاين) — مش نسأل مرتين
    if (LocalSession.consumeFreshUnlock()) return;
    final rec = await _applicableKey();
    if (!mounted || rec == null) return;
    setState(() {
      _key = rec;
      _locked = true;
    });
    await _attempt();
  }

  // يقفل البوابة من جديد (بعد الرجوع من الخلفية)
  Future<void> _lockAgain() async {
    final rec = await _applicableKey();
    if (!mounted || rec == null) return;
    setState(() {
      _key = rec;
      _locked = true;
      _busy = false;
      _lockedOut = false;
      _hint = null;
    });
    await _attempt();
  }

  // ============================================================
  // دورة حياة التطبيق: قفل بعد فترة السماح
  // ============================================================

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.inactive) {
      _backgroundAt ??= DateTime.now();
      return;
    }
    if (state == AppLifecycleState.resumed) {
      final at = _backgroundAt;
      _backgroundAt = null;
      if (at == null) return;
      if (DateTime.now().difference(at) >= _grace) {
        _lockAgain();
      }
    }
  }

  // ============================================================
  // التحقق المحلي
  // ============================================================

  Future<void> _attempt() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _hint = null;
    });

    final result = await _service.unlockLocally();
    if (!mounted) return;

    switch (result.status) {
      case LocalUnlockStatus.unlocked:
        setState(() {
          _locked = false;
          _busy = false;
          _hint = null;
        });
        _confirmWithServer();
        return;
      case LocalUnlockStatus.cancelled:
        // المستخدم قفل النافذة — يقدر يعيد المحاولة بالزر
        setState(() {
          _busy = false;
          _hint = 'اضغط "ادخل بالبصمة" للمحاولة تاني';
        });
        return;
      case LocalUnlockStatus.tooManyFailures:
        setState(() {
          _busy = false;
          _lockedOut = true;
          _hint = 'تم استنفاد المحاولات. ادخل بكلمة المرور من الإنترنت.';
        });
        return;
      case LocalUnlockStatus.noKey:
      case LocalUnlockStatus.unsupported:
        // مفيش بوابة ممكنة على الجهاز ده
        setState(() {
          _locked = false;
          _busy = false;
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

  // تأكيد السيرفر بعد فتح البوابة (لو فيه نت). الرفض = قفل ودخول كامل
  Future<void> _confirmWithServer() async {
    final rec = _key;
    if (rec == null) return;
    final ok = await _service.confirmWithServer(rec);
    if (ok || !mounted) return;
    await _service.clearLocalKey();
    if (!mounted) return;
    setState(() {
      _locked = false;
      _busy = false;
    });
    _goFullLogin();
  }

  // يفتح شاشة الدخول الكاملة
  void _goFullLogin() {
    if (mounted) {
      setState(() {
        _locked = false;
        _busy = false;
      });
    }
    appNavigatorKey.currentState
        ?.pushNamedAndRemoveUntil('/login', (_) => false);
  }

  // ============================================================
  // الواجهة
  // ============================================================

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        widget.child,
        if (_locked) Positioned.fill(child: _buildLockScreen(context)),
      ],
    );
  }

  Widget _buildLockScreen(BuildContext context) {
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
                const Icon(Icons.fingerprint,
                    size: 96, color: Colors.white),
                const SizedBox(height: 24),
                const Text(
                  'الدخول بالبصمة',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white,
                    fontFamily: 'Cairo',
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 10),
                const Text(
                  'افتح التطبيق بالبصمة أو قفل الشاشة المسجّل على الجهاز',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white70,
                    fontFamily: 'Cairo',
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 32),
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
                    width: 220,
                    height: 50,
                    child: ElevatedButton(
                      onPressed: _lockedOut ? null : _attempt,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.white,
                        disabledBackgroundColor: Colors.white24,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      child: Text(
                        'ادخل بالبصمة',
                        style: TextStyle(
                          color: _lockedOut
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
                  onPressed: _goFullLogin,
                  child: const Text(
                    'دخول بكلمة المرور',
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
