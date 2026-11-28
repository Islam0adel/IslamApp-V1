// frontend/lib/services/browser_bar_inset.dart
//
// تصدير مشروط:
// - الويب → browser_bar_inset_web.dart (قراءة ارتفاع شريط المتصفح السفلي من الصفحة)
// - غير الويب → browser_bar_inset_stub.dart (صفر)

export 'browser_bar_inset_stub.dart'
    if (dart.library.js_interop) 'browser_bar_inset_web.dart';
