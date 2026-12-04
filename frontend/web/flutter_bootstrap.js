// frontend/web/flutter_bootstrap.js
// نقطة إقلاع فلاتر المخصصة: تحمّل محرك canvaskit من نسخة محلية داخل التطبيق
// بدل CDN خارجي، حتى يعمل التطبيق بدون إنترنت بعد أول تحميل.
{{flutter_js}}
{{flutter_build_config}}

_flutter.loader.load({
  config: {
    // محرك العرض من مجلد محلي داخل التطبيق (web/canvaskit) وليس من gstatic
    canvasKitBaseUrl: "canvaskit/",
  },
});
