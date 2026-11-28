// frontend/lib/services/browser_bar_inset_web.dart

import 'dart:js_interop';

@JS('browserBarBottomInset')
external JSNumber? _jsBrowserBarBottomInset();

/// ارتفاع شريط المتصفح السفلي في تبويب Safari (صفر في الشاشة الرئيسية).
/// تُرجع صفرًا عند تعذّر القراءة حتى لا يتأثر التخطيط.
double browserBarBottomInset() {
  try {
    return _jsBrowserBarBottomInset()?.toDartDouble ?? 0;
  } catch (_) {
    return 0;
  }
}
