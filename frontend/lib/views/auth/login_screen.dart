// frontend/lib/views/auth/login_screen.dart
import '../../services/cache_partitions.dart';
import '../../core/theme.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../views/widgets/glass_card.dart';
import '../../services/api_service.dart';
import '../../services/permissions_service.dart';
import '../../services/passkey_service.dart';
import '../../services/passkey_platform_types.dart';
import '../dashboard/home_page.dart';
import 'local_session_guard.dart';
import 'offline_unlock_screen.dart';
import 'verify_email_screen.dart';
import '../../main.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../../services/connectivity_state.dart';
import '../../services/local_session.dart';
import '../../services/web_loading_helper.dart';
import '../widgets/app_loading_screen.dart';

// شاشة تسجيل الدخول
class LoginScreen extends StatefulWidget {
  // سبب اختياري يظهر للمستخدم (مثلًا: الفتح الأوفلاين محتاج تسجيل بصمة أول مرة)
  final String? offlineNotice;

  const LoginScreen({super.key, this.offlineNotice});

  // ينشئ كائن الحالة المرتبط بهذا العنصر
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

// حالة الويدجت LoginScreen: تدير بيانات الشاشة وتفاعلاتها
class _LoginScreenState extends State<LoginScreen>
    with TickerProviderStateMixin {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();

  // Nodes للتنقل بزر انتر
  final FocusNode _emailNode = FocusNode();
  final FocusNode _passNode = FocusNode();

  late AnimationController _animController;
  final _apiService = ApiService();
  final _passkeyService = PasskeyService();
  bool _isLoading = false;
  bool _isSyncing = false;

  // ⭐ مفاتيح الدخول
  bool _passkeySupported = false; // المتصفح يدعم WebAuthn أصلًا
  bool _passkeyMode = false; // وضع البصمة الأساسي (جهاز عليه مفتاح مسجل)
  bool _passkeyBusy = false;
  bool _conditionalActive = false; // طلب conditional UI شغال

  // ⭐ الفتح الأوفلاين بالبصمة (جلسة محلية)
  OfflineOpenCheck? _offlineCheck;
  bool _offlineOpenAvailable = false;
  String? _notice;

  // يهيّئ حالة الشاشة عند إنشائها
  @override
  void initState() {
    super.initState();
    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    )..forward();

    // ⭐ إخفاء شاشة التحميل بعد أول frame من LoginScreen
    WidgetsBinding.instance.addPostFrameCallback((_) {
      hideWebLoadingScreen();
    });

    // ⭐ تهيئة مفاتيح الدخول (صامتة تمامًا لو المتصفح غير داعم)
    _initPasskeys();

    // ⭐ ملاحظة الفتح الأوفلاين + فحص إمكانيته
    _notice = widget.offlineNotice ?? LoginNotice.take();
    _initOfflineOpen();
  }

  // ============================================================
  // الفتح الأوفلاين بالبصمة
  // ============================================================

  // يفحص إمكانية الفتح الأوفلاين ويعرض الزر لو إحنا أوفلاين فعلًا
  Future<void> _initOfflineOpen() async {
    try {
      final check = await evaluateOfflineOpen();
      if (!mounted) return;
      if (!check.allowed) {
        // سبب المنع يظهر مرة واحدة فوق الكارت (مش رسالة خطأ حمراء)
        if (_notice == null && check.status != OfflineOpenStatus.noKey) {
          setState(() => _notice = check.message);
        }
        return;
      }
      _offlineCheck = check;
      final online = await ConnectivityState.reachable();
      if (!mounted) return;
      if (!online) setState(() => _offlineOpenAvailable = true);
    } catch (_) {}
  }

  // يفتح شاشة الفتح الأوفلاين
  void _openOffline() {
    final check = _offlineCheck;
    if (check == null) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => OfflineUnlockScreen(check: check)),
    );
  }

  // هل الخطأ فشل اتصال (مش رفض من السيرفر)
  bool _looksLikeNetworkError(Object e) {
    final s = e.toString().toLowerCase();
    return s.contains('socketexception') ||
        s.contains('failed host lookup') ||
        s.contains('clientexception') ||
        s.contains('xmlhttprequest error') ||
        s.contains('failed to fetch') ||
        s.contains('network') ||
        s.contains('timeout') ||
        s.contains('connection');
  }

  // يحرّر الموارد المستخدمة عند إغلاق الشاشة
  @override
  void dispose() {
    _passkeyService.abortConditional();
    _emailNode.dispose();
    _passNode.dispose();
    _animController.dispose();
    super.dispose();
  }

  // ============================================================
  // الدخول بمفتاح المرور (بصمة الجهاز أو جهاز آخر عبر QR)
  // ============================================================

  // يفحص الدعم ويقرر الوضع الافتتاحي — بدون أي رسائل خطأ للمستخدم
  Future<void> _initPasskeys() async {
    try {
      if (!_passkeyService.isSupported) return;
      if (!mounted) return;
      setState(() => _passkeySupported = true);

      final has = await _passkeyService.hasLocalPasskey();
      if (!mounted) return;
      if (has) {
        // جهاز عليه مفتاح: وضع البصمة + محاولة تلقائية
        // (سفاري يسمح بمحاولة واحدة بدون إيماءة؛ عند الرفض يبقى زر "ادخل بالبصمة" ظاهرًا)
        setState(() => _passkeyMode = true);
        await _attemptPasskeyLogin();
      } else {
        // جهاز بدون مفتاح: conditional UI على خانة المعرّف لو مدعوم
        _startConditionalLogin();
      }
    } catch (_) {
      // لا نعطّل شاشة الدخول بسبب فحص المفاتيح
    }
  }

  // يشغّل conditional UI: المفتاح يظهر في الإكمال التلقائي لخانة المعرّف
  void _startConditionalLogin() {
    if (_conditionalActive || !_passkeySupported) return;
    _conditionalActive = true;
    () async {
      try {
        final available = await _passkeyService.conditionalMediationAvailable();
        if (!available || !mounted) return;
        final options = await _passkeyService.beginLogin();
        if (!mounted || !_passkeySupported) return;
        final assertion = await _passkeyService.getConditional(options);
        if (!mounted) return;
        // المستخدم اختار مفتاحًا من قائمة الإكمال التلقائي
        final result = await _passkeyService.finishLogin(assertion);
        if (!mounted) return;
        await _completeLogin(result);
      } on PasskeyPlatformException {
        // إلغاء أو إيقاف الـconditional — صامت دائمًا
      } catch (_) {
        // أي فشل في conditional صامت (ممنوع رسائل مخيفة)
      } finally {
        _conditionalActive = false;
      }
    }();
  }

  // ينفذ الدخول بالمفتاح: المتصفح يطلب البصمة (أو QR لجهاز آخر) ثم يستلم جلسة من الباك إند
  Future<void> _attemptPasskeyLogin() async {
    if (_passkeyBusy) return;
    setState(() => _passkeyBusy = true);
    try {
      final result = await _passkeyService.login();
      if (!mounted) return;
      await _completeLogin(result);
    } on PasskeyPlatformException catch (e) {
      if (!mounted) return;
      if (e.isUnsupported) {
        // المتصفح/النطاق لا يدعم المفتاح هنا → رجوع هادئ لكلمة المرور
        setState(() => _passkeyMode = false);
        _showSnackBar('البصمة غير متاحة على هذا المتصفح، ادخل بكلمة المرور',
            AppTheme.warningOrangeFor(context));
      }
      // إلغاء المستخدم أو رفض بدون إيماءة → نبقى كما نحن والأزرار ظاهرة
    } catch (e) {
      if (mounted) _showSnackBar(e.toString(), AppTheme.dangerFor(context));
      // ⭐ فشل اتصال ومعانا مفتاح محلي: نعرض فتح أوفلاين بالبصمة
      if (_offlineCheck?.allowed == true && _looksLikeNetworkError(e)) {
        if (mounted) setState(() => _offlineOpenAvailable = true);
      }
    } finally {
      if (mounted) setState(() => _passkeyBusy = false);
    }
  }

  // يعرض اقتراح إضافة مفتاح دخول للجهاز بعد أي دخول ناجح على جهاز مفيهوش مفتاح
  Future<void> _maybeOfferPasskey() async {
    try {
      if (!_passkeyService.isSupported) return;
      if (await _passkeyService.hasLocalPasskey()) return;
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool('passkey_offer_dismissed') ?? false) return;
      // جهاز من غير مستوثق منصة (بصمة/قفل) → يدخل بكلمة المرور عادي بدون إزعاج
      if (!await _passkeyService.platformAuthenticatorAvailable()) return;
      if (!mounted) return;

      final add = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: AppTheme.dialogBackground(ctx),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
          title: Text(
            'تحب تضيف مفتاح للجهاز ده؟',
            textAlign: TextAlign.center,
            style: TextStyle(
                color: AppTheme.textMainFor(ctx),
                fontFamily: 'Cairo',
                fontSize: 16,
                fontWeight: FontWeight.bold),
          ),
          content: Text(
            'تقدر تدخل بالبصمة من غير كلمة مرور المرة الجاية.',
            textAlign: TextAlign.center,
            style: TextStyle(
                color: AppTheme.textSoftFor(ctx),
                fontFamily: 'Cairo',
                fontSize: 14),
          ),
          actionsAlignment: MainAxisAlignment.center,
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text('لاحقًا',
                  style: TextStyle(
                      color: AppTheme.textSoftFor(ctx), fontFamily: 'Cairo')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('إضافة',
                  style: TextStyle(
                      color: AppTheme.accentFor(ctx),
                      fontFamily: 'Cairo',
                      fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      );
      if (add != true) {
        // لا نكرر الإزعاج على نفس الجهاز؛ الإضافة متاحة دائمًا من الإعدادات
        await prefs.setBool('passkey_offer_dismissed', true);
        return;
      }
      await _passkeyService.register();
      if (!mounted) return;
      _showSnackBar('تمت إضافة مفتاح الدخول للجهاز ده',
          AppTheme.successStrongFor(context));
    } on PasskeyPlatformException catch (e) {
      if (!e.isCancelOrGesture && mounted) {
        _showSnackBar('تعذر إضافة المفتاح (${e.name})',
            AppTheme.warningOrangeFor(context));
      }
    } catch (e) {
      if (mounted) {
        _showSnackBar(
            'تعذر إضافة المفتاح: $e', AppTheme.warningOrangeFor(context));
      }
    }
  }

  // ============================================================
  // الدخول بكلمة المرور (بريد / موبايل / اسم مستخدم)
  // ============================================================

  // ينفذ تسجيل الدخول
  void _handleLogin() async {
    if (_emailController.text.isEmpty || _passwordController.text.isEmpty) {
      _showSnackBar('برجاء ملء البيانات', AppTheme.warningOrangeFor(context));
      return;
    }

    setState(() => _isLoading = true);
    try {
      final result = await _apiService.login(
        _emailController.text.trim(),
        _passwordController.text,
      );
      if (!mounted) return;
      await _completeLogin(result);
    } catch (e) {
      _showSnackBar(e.toString(), AppTheme.dangerFor(context));
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _isSyncing = false;
        });
      }
    }
  }

  // ============================================================
  // خطوات مشتركة بعد أي دخول ناجح (باسورد أو مفتاح)
  // ============================================================

  // يكمل ما بعد الدخول الناجح: فحوصات الحساب، حفظ البيانات، المزامنة، الانتقال
  Future<void> _completeLogin(Map<String, dynamic> result) async {
    // ⭐ فحص حالة الحساب
    final userStatus =
        (result['user_status'] ?? 'active').toString().toLowerCase();
    if (userStatus == 'pending') {
      _showSnackBar(
        'حسابك قيد المراجعة. اضغط "إنشاء حساب" لإكمال التسجيل.',
        AppTheme.warningOrangeFor(context),
      );
      await FirebaseAuth.instance.signOut();
      return;
    }
    if (userStatus == 'suspended') {
      _showSnackBar(
        'تم إيقاف حسابك. يرجى التواصل مع الإدارة.',
        AppTheme.dangerStrongFor(context),
      );
      await FirebaseAuth.instance.signOut();
      return;
    }

    // ⭐ فحص التحقق من الإيميل
    final requiresVerification = result['requires_email_verification'] == true;
    final emailVerified = result['email_verified'] == true;
    if (requiresVerification && !emailVerified) {
      final email = (result['email'] ?? '').toString();
      if (!mounted) return;
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(
          builder: (_) => VerifyEmailScreen(email: email),
        ),
      );
      return;
    }

    // ⭐ تصفير عدّاد محاولات البوابة المحلية بعد أي دخول ناجح
    await _passkeyService.resetLocalFailures();

    // ⭐ حفظ البيانات
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('user_name', result['name'] ?? '');
    await prefs.setString('company_name', result['company_name'] ?? '');
    await prefs.setString('company_code', result['company_code'] ?? '');
    await prefs.setString('job_code', result['job_code'] ?? '1');
    await prefs.setString('job_title', result['job_title'] ?? '');
    await prefs.setString('role', result['role'] ?? 'employee');
    await prefs.setString(
        'user_email', result['email'] ?? _emailController.text.trim());
    // ⭐ branch_code (لمشكلة الفرع)
    if ((result['branch_code'] ?? '').toString().isNotEmpty) {
      await prefs.setString('selected_branch_code', result['branch_code']);
    }

    await CachePartitions.activate(
        FirebaseAuth.instance.currentUser!.uid, result['company_code'] ?? '');
    PermissionsService().resetForCachePartition();

    // ⭐ يسجّل آخر جلسة ناجحة (وقت آخر تحقق سيرفر) للفتح الأوفلاين بعد خروج
    await LocalSession.captureFromCurrentLogin(
        uid: FirebaseAuth.instance.currentUser!.uid);

    // ⭐ حدّث الدور في PermissionsService فوراً
    PermissionsService().setRole(result['role']?.toString());

    // ⭐ حدّث الفروع المسموحة فوراً (قبل Firestore listener)
    final allowedBranches = result['allowed_branches'];
    if (allowedBranches is List) {
      PermissionsService().setAllowedBranches(
        allowedBranches.map((e) => e.toString()).toList(),
      );
    }

    initializeGlobalListener(result['company_code'] ?? '');

    // ⭐ انتظر المزامنة الأولى (بحد أقصى 15s) قبل الانتقال لـ HomePage
    if (mounted) setState(() => _isSyncing = true);

    // ⭐ وقت بداية عرض الـ Overlay (عشان نضمن حد أدنى للأنيميشن)
    final overlayStartTime = DateTime.now();

    await waitForSyncToComplete(
      timeout: const Duration(seconds: 10),
    );

    // ⭐ ضمان عرض الأنيميشن لمدة كافية (1500ms) حتى لو sync خلصت بسرعة
    const minDisplayTime = Duration(milliseconds: 1500);
    final elapsed = DateTime.now().difference(overlayStartTime);
    if (elapsed < minDisplayTime) {
      await Future.delayed(minDisplayTime - elapsed);
    }

    if (!mounted) return;
    setState(() => _isSyncing = false);

    // ⭐ بعد أي دخول ناجح على جهاز مفيهوش مفتاح: اقتراح إضافة مفتاح
    await _maybeOfferPasskey();
    if (!mounted) return;

    Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => HomePage(
          userName: result['name'] ?? '',
          companyName: result['company_name'] ?? '',
          companyCode: result['company_code'] ?? '',
        ),
      ),
    );
  }

  // يعرض رسالة سريعة بالنص واللون المحددين
  void _showSnackBar(String msg, Color color) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
          content: Text(msg, textAlign: TextAlign.center),
          backgroundColor: color),
    );
  }

  // يبني واجهة العنصر ويعيد شجرة العناصر
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          // ⭐ المحتوى الأصلي في Container
          Container(
            height: double.infinity,
            width: double.infinity,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: AppTheme.authGradient(context),
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 25),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    // أنميشن الشعار
                    FadeTransition(
                      opacity: _animController,
                      child: Column(
                        children: [
                          // ⭐ اللوجو الجديد بدلاً من أيقونة القفل
                          Image.asset(
                            'assets/images/app_icon.png',
                            width: 100,
                            height: 100,
                            cacheWidth: 260,
                            cacheHeight: 260,
                          ),
                          const SizedBox(height: 0),
                          // ⭐ النص الجديد
                          Text(
                            'Islam App',
                            style: TextStyle(
                              color: AppTheme.textMainFor(context),
                              fontSize: 24,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 1.2,
                            ),
                          ),
                          const SizedBox(height: 5),
                          // النص الفرعي (تسجيل الدخول)
                          Text(
                            'تسجيل الدخول',
                            style: TextStyle(
                              color: AppTheme.textSoftFor(context),
                              fontSize: 16,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 40),

                    // ⭐ ملاحظة الفتح الأوفلاين (سبب المنع أو رسالة من الحارس)
                    if (_notice != null && _notice!.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.only(bottom: 14),
                        child: Text(
                          _notice!,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: AppTheme.warningOrangeFor(context),
                            fontFamily: 'Cairo',
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ],

                    // ⭐ فتح أوفلاين بالبصمة (جلسة محلية) — يظهر فقط لو إحنا أوفلاين
                    if (_offlineOpenAvailable) ...[
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: _openOffline,
                          icon: Icon(Icons.fingerprint_rounded,
                              color: AppTheme.textMainFor(context)),
                          label: Text(
                            'فتح أوفلاين بالبصمة',
                            style: TextStyle(
                              color: AppTheme.textMainFor(context),
                              fontFamily: 'Cairo',
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            side: BorderSide(
                                color: AppTheme.inputBorder(context)),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(15)),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],

                    // الكارت الزجاجي
                    GlassCard(
                      child: _passkeyMode
                          ? _buildPasskeyContent(context)
                          : _buildPasswordContent(context),
                    ),

                    const SizedBox(height: 30),

                    // رابط إنشاء حساب
                    FadeTransition(
                      opacity: _animController,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text('ليس لديك حساب؟',
                              style: TextStyle(
                                  color: AppTheme.textSoftFor(context))),
                          TextButton(
                            onPressed: () =>
                                Navigator.pushNamed(context, '/register'),
                            child: Text(
                              'إنشاء حساب جديد',
                              style: TextStyle(
                                  color:
                                      Theme.of(context).colorScheme.onPrimary,
                                  fontWeight: FontWeight.bold),
                            ),
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 40),
                    Text(
                      'executed by Islam Adel',
                      style: TextStyle(
                          color: AppTheme.textMutedFor(context),
                          fontSize: 12,
                          fontStyle: FontStyle.italic),
                    ),
                  ],
                ),
              ),
            ),
          ),

          // ⭐⭐ شاشة تحميل المزامنة (نفس شكل HTML) ⭐⭐
          if (_isSyncing)
            const Positioned.fill(
              child: AppLoadingScreen(),
            ),
        ],
      ),
    );
  }

  // يبني محتوى وضع كلمة المرور: نفس خانة (البريد/الموبايل/اسم المستخدم) + كلمة المرور
  // وزرار "دخول بمفتاح المرور" (يشتغل بالبصمة أو بجهاز آخر عبر QR)
  Widget _buildPasswordContent(BuildContext context) {
    return Column(
      children: [
        _buildAnimatedField(
          index: 1,
          icon: Icons.person_search_rounded,
          label: 'البريد / الموبايل / اسم المستخدم',
          controller: _emailController,
          node: _emailNode,
          nextNode: _passNode,
          // ⭐ conditional UI: يخلي المفتاح يظهر في الإكمال التلقائي للخانة
          autofillHints: _passkeySupported
              ? const ['username', 'webauthn']
              : const ['username'],
        ),
        const SizedBox(height: 20),
        _buildAnimatedField(
          index: 2,
          icon: Icons.lock_outline,
          label: 'كلمة المرور',
          controller: _passwordController,
          node: _passNode,
          isPass: true,
          isLast: true,
        ),

        const SizedBox(height: 10),

        // نسيت كلمة المرور
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () {
              Navigator.pushNamed(context, '/forgot-password');
            },
            child: Text('نسيت كلمة السر؟',
                style: TextStyle(
                    color: AppTheme.textSoftFor(context), fontSize: 13)),
          ),
        ),

        const SizedBox(height: 25),

        // زر الدخول
        SizedBox(
          width: double.infinity,
          child: _isLoading
              ? Center(
                  child: CircularProgressIndicator(
                      color: Theme.of(context).colorScheme.onPrimary))
              : ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.authActionBackground(context),
                    padding: const EdgeInsets.symmetric(vertical: 15),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(15)),
                    side: BorderSide(color: AppTheme.inputBorder(context)),
                  ),
                  onPressed: _handleLogin,
                  child: Text(
                    'دخول',
                    style: TextStyle(
                        fontSize: 20,
                        color: Theme.of(context).colorScheme.onPrimary,
                        fontWeight: FontWeight.bold),
                  ),
                ),
        ),

        // ⭐ زرار الدخول بمفتاح المرور: يظهر دايمًا لو المتصفح يدعم
        // (حتى لو الجهاز مفيهوش مفتاح — المتصفح يعرض QR لجهاز آخر)
        if (_passkeySupported) ...[
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: _passkeyBusy
                ? Center(
                    child: CircularProgressIndicator(
                        color: Theme.of(context).colorScheme.onPrimary))
                : OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(15)),
                      side: BorderSide(color: AppTheme.inputBorder(context)),
                    ),
                    onPressed: _attemptPasskeyLogin,
                    icon: Icon(Icons.fingerprint_rounded,
                        color: AppTheme.textMainFor(context)),
                    label: Text(
                      'دخول بمفتاح المرور',
                      style: TextStyle(
                          fontSize: 16,
                          color: AppTheme.textMainFor(context),
                          fontWeight: FontWeight.bold,
                          fontFamily: 'Cairo'),
                    ),
                  ),
          ),
        ],
      ],
    );
  }

  // يبني محتوى وضع البصمة: زر الدخول بالمفتاح + زر الرجوع لكلمة المرور
  Widget _buildPasskeyContent(BuildContext context) {
    return Column(
      children: [
        Icon(
          Icons.fingerprint_rounded,
          size: 64,
          color: AppTheme.textMainFor(context),
        ),
        const SizedBox(height: 12),
        Text(
          'الدخول بالبصمة',
          style: TextStyle(
            color: AppTheme.textMainFor(context),
            fontSize: 18,
            fontWeight: FontWeight.bold,
            fontFamily: 'Cairo',
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'استخدم البصمة أو مفتاح الدخول المسجل على الجهاز ده',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: AppTheme.textSoftFor(context),
            fontSize: 13,
            fontFamily: 'Cairo',
          ),
        ),
        const SizedBox(height: 25),

        // زر الدخول بالبصمة
        SizedBox(
          width: double.infinity,
          child: _passkeyBusy
              ? Center(
                  child: CircularProgressIndicator(
                      color: Theme.of(context).colorScheme.onPrimary))
              : ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.authActionBackground(context),
                    padding: const EdgeInsets.symmetric(vertical: 15),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(15)),
                    side: BorderSide(color: AppTheme.inputBorder(context)),
                  ),
                  onPressed: _attemptPasskeyLogin,
                  icon: Icon(Icons.fingerprint_rounded,
                      color: Theme.of(context).colorScheme.onPrimary),
                  label: Text(
                    'ادخل بالبصمة',
                    style: TextStyle(
                        fontSize: 18,
                        color: Theme.of(context).colorScheme.onPrimary,
                        fontWeight: FontWeight.bold),
                  ),
                ),
        ),

        const SizedBox(height: 8),

        // ⭐ الرجوع لنفس خانة (البريد/الموبايل/اسم المستخدم) + كلمة المرور
        TextButton(
          onPressed: () {
            setState(() => _passkeyMode = false);
            // conditional UI يتاح تاني على الخانة في وضع الباسورد
            _startConditionalLogin();
          },
          child: Text('دخول بطريقة تانية',
              style: TextStyle(
                  color: AppTheme.textSoftFor(context), fontSize: 13)),
        ),
      ],
    );
  }

  // دالة بناء الخانات بالأنميشن والتنقل بزر Enter
  // يبني حقل إدخال متحرك
  Widget _buildAnimatedField({
    required int index,
    required IconData icon,
    required String label,
    required TextEditingController controller,
    required FocusNode node,
    FocusNode? nextNode,
    bool isPass = false,
    bool isLast = false,
    List<String>? autofillHints,
  }) {
    return AnimatedBuilder(
      animation: _animController,
      builder: (context, child) {
        final slide =
            Tween<Offset>(begin: const Offset(0, 0.3), end: Offset.zero)
                .animate(CurvedAnimation(
          parent: _animController,
          curve: Interval(0.4 + (index * 0.1), 1.0, curve: Curves.easeOut),
        ));

        return SlideTransition(
          position: slide,
          child: TextField(
            controller: controller,
            focusNode: node,
            obscureText: isPass,
            autofillHints: autofillHints,
            style: TextStyle(color: AppTheme.textMainFor(context)),
            textInputAction:
                isLast ? TextInputAction.done : TextInputAction.next,
            onSubmitted: (_) {
              if (isLast) {
                _handleLogin();
              } else {
                FocusScope.of(context).requestFocus(nextNode);
              }
            },
            decoration: InputDecoration(
              prefixIcon: Icon(icon, color: AppTheme.textSoftFor(context)),
              labelText: label,
              labelStyle: TextStyle(color: AppTheme.textSoftFor(context)),
              filled: true,
              fillColor: AppTheme.inputFill(context),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(15),
                borderSide: BorderSide(color: AppTheme.inputBorder(context)),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(15),
                borderSide: BorderSide(color: AppTheme.inputFocus(context)),
              ),
            ),
          ),
        );
      },
    );
  }
}
