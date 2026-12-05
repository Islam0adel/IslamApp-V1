// frontend/lib/services/connectivity_state.dart
// حالة الاتصال الفعلية كما رأتها آخر محاولة حقيقية، مش كما يقول المتصفح.
// السبب: navigator.onLine بيقول "متصل" على واي فاي بلا إنترنت، فالبوابة كانت
// بتسمح بالكتابة أوفلاين لمستخدم مش مصرّح له.
//
// القاعدة: دليل "مفيش اتصال" قوي ومباشر، ودليل "فيه اتصال" لازم يكون من
// محاولة فعلية نجحت (أو حدث online من المتصفح كإشارة فقط، مش دليل).
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:universal_html/html.dart' as html;

import '../core/constants.dart';
import 'auth_http.dart';

// حالات الاتصال
enum Connectivity { unknown, online, offline }

class ConnectivityState {
  static Connectivity _status = Connectivity.unknown;
  static DateTime? _lastChecked;
  static bool _hooked = false;

  // مدة صلاحية نتيجة "متصل" قبل إعادة الفحص
  static const _onlineFreshness = Duration(seconds: 60);
  // سقف زمني لفحص الوصول (نفس سقف فحص تحديث الصفحة)
  static const _probeTimeout = Duration(seconds: 3);

  static Connectivity get status => _status;

  // هل آخر دليل يقول إن مفيش اتصال فعلي؟
  static bool get looksOffline => _status == Connectivity.offline;

  // يربط أحداث المتصفح كإشارة فقط
  static void hookBrowser() {
    if (!kIsWeb || _hooked) return;
    _hooked = true;
    try {
      html.window.onOffline.listen((_) => markOffline());
      html.window.onOnline.listen((_) => markUnknown());
    } catch (_) {}
  }

  static void markOnline() {
    _status = Connectivity.online;
    _lastChecked = DateTime.now();
  }

  static void markOffline() {
    _status = Connectivity.offline;
    _lastChecked = DateTime.now();
  }

  static void markUnknown() {
    _status = Connectivity.unknown;
    _lastChecked = null;
  }

  // هل السيرفر قابل للوصول فعليًا؟ نتيجة "متصل" بتتخزن 60 ثانية، والفشل فوري.
  static Future<bool> reachable() async {
    hookBrowser();
    final checked = _lastChecked;
    if (_status == Connectivity.online &&
        checked != null &&
        DateTime.now().difference(checked) < _onlineFreshness) {
      return true;
    }
    if (_status == Connectivity.offline &&
        checked != null &&
        DateTime.now().difference(checked) < const Duration(seconds: 5)) {
      return false;
    }
    try {
      final res = await AuthHttp.get(Uri.parse('${ApiConstants.baseUrl}/'))
          .timeout(_probeTimeout);
      if (res.statusCode > 0) {
        markOnline();
        return true;
      }
    } catch (_) {}
    markOffline();
    return false;
  }
}
