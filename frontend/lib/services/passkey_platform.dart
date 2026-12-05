// frontend/lib/services/passkey_platform.dart
//
// Conditional export:
// - Web → passkey_platform_web.dart (JS interop)
// - Non-web → passkey_platform_stub.dart (غير مدعوم)

export 'passkey_platform_stub.dart'
    if (dart.library.js_interop) 'passkey_platform_web.dart';
