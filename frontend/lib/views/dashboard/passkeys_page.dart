// frontend/lib/views/dashboard/passkeys_page.dart
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/theme.dart';
import '../../services/passkey_platform_types.dart';
import '../../services/passkey_service.dart';
import '../../views/widgets/glass_card.dart';

// صفحة إدارة مفاتيح الدخول (البصمة): عرض وإضافة وحذف — كل العمليات عبر الباك إند
class PasskeysPage extends StatefulWidget {
  const PasskeysPage({super.key});

  // ينشئ كائن الحالة المرتبط بهذا العنصر
  @override
  State<PasskeysPage> createState() => _PasskeysPageState();
}

// حالة الويدجت PasskeysPage: تدير قائمة المفاتيح وعملياتها
class _PasskeysPageState extends State<PasskeysPage> {
  final _service = PasskeyService();
  List<PasskeyInfo> _keys = [];
  bool _loading = true;
  bool _busy = false;
  String? _error;

  // يهيّئ حالة الشاشة عند إنشائها
  @override
  void initState() {
    super.initState();
    _reload();
  }

  // يجلب المفاتيح من الباك إند
  Future<void> _reload() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final keys = await _service.list();
      if (!mounted) return;
      setState(() {
        _keys = keys;
        _loading = false;
      });
      // لو القائمة فضيت تمامًا يبقى مفيش مفتاح للجهاز ده
      if (keys.isEmpty) {
        await _service.setLocalPasskey(false);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  // يضيف مفتاحًا جديدًا على الجهاز ده
  Future<void> _addKey() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _service.register();
      if (!mounted) return;
      _snack('تمت إضافة مفتاح الدخول للجهاز ده',
          AppTheme.successStrongFor(context));
      await _reload();
    } on PasskeyPlatformException catch (e) {
      if (!mounted) return;
      if (e.isUnsupported) {
        _snack('المتصفح ده مش بيدعم مفاتيح الدخول هنا',
            AppTheme.warningOrangeFor(context));
      } else if (!e.isCancelOrGesture) {
        _snack('تعذر إضافة المفتاح (${e.name})', AppTheme.dangerFor(context));
      }
    } catch (e) {
      if (mounted) _snack(e.toString(), AppTheme.dangerFor(context));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // يحذف مفتاحًا بعد تأكيد المستخدم (الباك إند يمنع حذف آخر مفتاح)
  Future<void> _deleteKey(PasskeyInfo key) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.dialogBackground(ctx),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
        title: Text(
          'حذف مفتاح الدخول؟',
          textAlign: TextAlign.center,
          style: TextStyle(
              color: AppTheme.textMainFor(ctx),
              fontFamily: 'Cairo',
              fontSize: 16,
              fontWeight: FontWeight.bold),
        ),
        content: Text(
          'الجهاز "${key.deviceLabel}" مش هيعرف يدخل بالبصمة بعد الحذف.',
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
            child: Text('إلغاء',
                style: TextStyle(
                    color: AppTheme.textSoftFor(ctx), fontFamily: 'Cairo')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('حذف',
                style: TextStyle(
                    color: AppTheme.dangerStrongFor(ctx),
                    fontFamily: 'Cairo',
                    fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;

    setState(() => _busy = true);
    try {
      await _service.delete(key.id);
      // ⭐ لو المفتاح المحلي هو اللي اتحذف، نمسح الربط المحلي (البوابة)
      await _service.refreshLocalBinding();
      if (!mounted) return;
      _snack('تم حذف المفتاح', AppTheme.successStrongFor(context));
      await _reload();
    } catch (e) {
      if (mounted) _snack(e.toString(), AppTheme.dangerFor(context));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // يعرض رسالة سريعة بالنص واللون المحددين
  void _snack(String msg, Color color) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
          content: Text(msg, textAlign: TextAlign.center),
          backgroundColor: color),
    );
  }

  // ينسّق التاريخ للعرض
  String _fmt(DateTime? value) {
    if (value == null) return '—';
    return DateFormat('yyyy/MM/dd • HH:mm').format(value);
  }

  // يبني واجهة العنصر ويعيد شجرة العناصر
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        title: Text('مفاتيح الدخول',
            style: TextStyle(
                fontFamily: 'Cairo',
                fontWeight: FontWeight.bold,
                color: AppTheme.textMainFor(context))),
        centerTitle: true,
        backgroundColor: AppTheme.appBarBgGlass,
        elevation: 0,
        iconTheme: IconThemeData(color: AppTheme.textMainFor(context)),
      ),
      body: Stack(
        children: [
          Positioned.fill(
            child: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: AppTheme.settingsGradient(context),
                ),
              ),
            ),
          ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 20),
              child: Column(
                children: [
                  Expanded(child: _buildBody(context)),
                  const SizedBox(height: 15),
                  if (_service.isSupported)
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor:
                              AppTheme.authActionBackground(context),
                          padding: const EdgeInsets.symmetric(vertical: 15),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(15)),
                          side: BorderSide(
                              color: AppTheme.inputBorder(context)),
                        ),
                        onPressed: _busy ? null : _addKey,
                        icon: _busy
                            ? SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onPrimary),
                              )
                            : Icon(Icons.fingerprint_rounded,
                                color:
                                    Theme.of(context).colorScheme.onPrimary),
                        label: Text(
                          'إضافة مفتاح لهذا الجهاز',
                          style: TextStyle(
                              fontSize: 16,
                              fontFamily: 'Cairo',
                              color: Theme.of(context).colorScheme.onPrimary,
                              fontWeight: FontWeight.bold),
                        ),
                      ),
                    )
                  else
                    Text(
                      'المتصفح ده مش بيدعم مفاتيح الدخول',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          color: AppTheme.textMutedFor(context),
                          fontFamily: 'Cairo',
                          fontSize: 13),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // يبني جسم الصفحة: تحميل أو خطأ أو قائمة المفاتيح
  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return Center(
        child: CircularProgressIndicator(color: AppTheme.accentFor(context)),
      );
    }
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              'تعذر جلب المفاتيح',
              style: TextStyle(
                  color: AppTheme.textMainFor(context),
                  fontFamily: 'Cairo',
                  fontSize: 16,
                  fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(
              _error!,
              textAlign: TextAlign.center,
              style: TextStyle(
                  color: AppTheme.textMutedFor(context),
                  fontFamily: 'Cairo',
                  fontSize: 12),
            ),
            const SizedBox(height: 16),
            TextButton(
              onPressed: _reload,
              child: Text('إعادة المحاولة',
                  style: TextStyle(
                      color: AppTheme.accentFor(context),
                      fontFamily: 'Cairo',
                      fontWeight: FontWeight.bold)),
            ),
          ],
        ),
      );
    }
    if (_keys.isEmpty) {
      return Center(
        child: Text(
          'لا توجد مفاتيح مسجلة بعد.\nأضف مفتاحًا للجهاز ده عشان تدخل بالبصمة.',
          textAlign: TextAlign.center,
          style: TextStyle(
              color: AppTheme.textMutedFor(context),
              fontFamily: 'Cairo',
              fontSize: 14,
              height: 1.6),
        ),
      );
    }
    return ListView.separated(
      itemCount: _keys.length,
      separatorBuilder: (_, __) => const SizedBox(height: 12),
      itemBuilder: (context, index) => _buildKeyCard(context, _keys[index]),
    );
  }

  // يبني كارت مفتاح واحد: الجهاز وآخر استخدام وتاريخ الإضافة وزر الحذف
  Widget _buildKeyCard(BuildContext context, PasskeyInfo key) {
    return GlassCard(
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: GlassStyle.fill10For(context),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.fingerprint_rounded,
                color: AppTheme.accentFor(context), size: 28),
          ),
          const SizedBox(width: 15),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  key.deviceLabel,
                  style: TextStyle(
                      color: AppTheme.textMainFor(context),
                      fontSize: 15,
                      fontFamily: 'Cairo',
                      fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 4),
                Text(
                  'آخر استخدام: ${_fmt(key.lastUsedAt)}',
                  style: TextStyle(
                      color: AppTheme.textMutedFor(context),
                      fontSize: 12,
                      fontFamily: 'Cairo'),
                ),
                Text(
                  'أُضيف: ${_fmt(key.createdAt)}',
                  style: TextStyle(
                      color: AppTheme.textMutedFor(context),
                      fontSize: 12,
                      fontFamily: 'Cairo'),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: _busy ? null : () => _deleteKey(key),
            icon: Icon(Icons.delete_outline_rounded,
                color: AppTheme.dangerFor(context), size: 22),
            tooltip: 'حذف المفتاح',
          ),
        ],
      ),
    );
  }
}
