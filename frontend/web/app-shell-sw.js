// frontend/web/app-shell-sw.js
// عامل خدمة هيكل التطبيق: يخزّن ملفات التطبيق في المتصفح ليفتح بدون إنترنت
// بعد أول تحميل ناجح، ويحدّث الكاش تلقائيًا من الشبكة عند توفرها.
//
// السياسة: الكاش أولًا لملفات التطبيق (cache-first)، والشبكة أولًا لـ index.html و version.json.
// - تحديث النسخة: بوابة في index.html تقارن بصمة البناء من الشبكة وتمسح هذا الكاش
//   قبل تحميل أي ملف إذا اختلفت (فلا تُقدَّم نسخة قديمة).
// - بدون إنترنت: يقدّم آخر نسخة مخزنة.
// لا يلمس إطلاقًا: طلبات API الخاصة بالباك إند، أو أي موقع خارج نطاق التطبيق —
// تلك تمر للشبكة مباشرة دون أي تخزين.

// اسم وإصدار الكاش (يُرفع يدويًا فقط عند تغيير منطق هذا العامل نفسه)
const AS_CACHE = "islam-app-shell-v4";

// ملفات الإقلاع الحرجة: تُخزّن عند التثبيت حتى يفتح التطبيق أوفلاين من أول مرة
// (الخطوط وملف الأصول جزء منها: بدونهما يقف التطبيق على شاشة التحميل أوفلاين
// بعد أول فتح أونلاين واحد — ثبت بالتجربة في 3 ديسمبر)
const AS_CORE = [
  "./",
  "index.html",
  "flutter_bootstrap.js",
  "main.dart.js",
  "manifest.json",
  "favicon.png",
  "icons/Icon-192.png",
  "icons/Icon-512.png",
  "canvaskit/canvaskit.js",
  "canvaskit/canvaskit.wasm",
  "canvaskit/chromium/canvaskit.js",
  "canvaskit/chromium/canvaskit.wasm",
  "assets/FontManifest.json",
  "assets/AssetManifest.bin.json",
  "assets/fonts/MaterialIcons-Regular.otf",
  // سكربت صفحة المزامنة المرحلية: بدونه التطبيق مايفتحش أوفلاين بكاش بارد
  "staged-sync-page.js",
  // ⭐ Firebase JS SDK محليًا (كان من CDN) — لازم يتخزن عشان الفتح أوفلاين
  "firebasejs/11.9.1/firebase-app.js",
  "firebasejs/11.9.1/firebase-auth.js",
  "firebasejs/11.9.1/firebase-firestore.js",
  "firebasejs/11.9.1/firebase-database.js",
  "firebasejs/11.9.1/firebase-messaging.js",
];

// ملف يحتوي مسارات كل الأصول: يُقرأ عند التثبيت لتخزين الخطوط والصور
const AS_ASSET_MANIFEST = "assets/AssetManifest.bin.json";

// ملفات فايربيز تُحمَّل من CDN وقت التشغيل — تُخزَّن أيضًا ليعمل الفتح أوفلاين
// حتى لو مُسح كاش المتصفح العادي.
const AS_FIREBASE_CDN = "https://www.gstatic.com/firebasejs/";

// يقرأ مسارات الأصول من ملف الأصول (نص المسارات موجود داخل الملف) ويخزّنها
async function asWarmAssets(cache) {
  try {
    const res = await fetch(new Request(AS_ASSET_MANIFEST, { cache: "reload" }));
    if (!res || !res.ok) return;
    const bytes = new Uint8Array(await res.clone().arrayBuffer());
    await asPut(cache, new Request(AS_ASSET_MANIFEST), res);
    // مسارات الأصول داخل هذا الملف مُرمَّزة base64 — نفكّ الكتل ونستخرج المسارات
    const text = new TextDecoder("latin1").decode(bytes);
    const chunks = [text];
    const tokenRe = /[A-Za-z0-9+/]{16,}={0,2}/g;
    let tok;
    while ((tok = tokenRe.exec(text)) !== null) {
      try {
        const plain = atob(tok[0]);
        if (plain.indexOf("assets/") !== -1 || plain.indexOf("packages/") !== -1) {
          chunks.push(plain);
        }
      } catch (_) {}
    }
    const paths = new Set();
    const re = /(?:assets|packages)\/[A-Za-z0-9._\-\/]+\.(?:ttf|otf|woff2?|png|jpe?g|webp|svg|json|frag|bin)/g;
    for (const chunk of chunks) {
      let match;
      while ((match = re.exec(chunk)) !== null) paths.add(match[0]);
    }
    // مسارات الملف داخل أصول فلاتر تُخدم تحت البادئة assets/ (تأكد بالتجربة)
    await Promise.all(
      [...paths].map((path) =>
        cache.add(new Request("assets/" + path, { cache: "reload" })).catch(() => {})
      )
    );
  } catch (_) {}
}

// يفتح كاش الإصدار الحالي
async function asOpenCache() {
  return caches.open(AS_CACHE);
}

// يخزّن نسخة من الاستجابة في الكاش (أفضل جهد، بدون إيقاف الطلب)
function asPut(cache, request, response) {
  if (
    response &&
    response.ok &&
    !response.redirected &&
    (response.type === "basic" || response.type === "cors")
  ) {
    return cache.put(request, response.clone()).catch(() => {});
  }
  return Promise.resolve();
}

// تخزين ملفات الإقلاع الحرجة (يُستدعى عند التثبيت وبعد مسح الكاش بطلب من الصفحة)
async function asPrecache() {
  const cache = await asOpenCache();
  // كل ملف على حدة حتى لا يمنع فشل ملف واحد باقي التخزين
  await Promise.all(
    AS_CORE.map((path) =>
      cache.add(new Request(path, { cache: "reload" })).catch(() => {})
    )
  );
  // الخطوط والصور: من ملف الأصول، وإلا يقف التطبيق أوفلاين
  await asWarmAssets(cache);
}

// تثبيت العامل: تخزين ملفات الإقلاع الحرجة
self.addEventListener("install", (event) => {
  event.waitUntil(
    (async () => {
      await asPrecache();
      // تفعيل فوري بدل انتظار إغلاق كل التبويبات
      await self.skipWaiting();
    })()
  );
});

// الصفحة تطلب إعادة التخزين بعد مسح الكاش بسبب نسخة جديدة
self.addEventListener("message", (event) => {
  if (event.data === "precache") event.waitUntil(asPrecache());
});

// تفعيل العامل: حذف كاشات الإصدارات القديمة ثم السيطرة على الصفحات المفتوحة
self.addEventListener("activate", (event) => {
  event.waitUntil(
    (async () => {
      const names = await caches.keys();
      await Promise.all(
        names
          .filter((n) => n.startsWith("islam-app-shell-") && n !== AS_CACHE)
          .map((n) => caches.delete(n))
      );
      await self.clients.claim();
    })()
  );
});

// اعتراض الطلبات: كاش أولًا لملفات التطبيق، وشبكة أولًا لصفحة التطبيق وملف النسخة
self.addEventListener("fetch", (event) => {
  const req = event.request;

  // GET فقط، ونفس نطاق التطبيق + ملفات فايربيز من CDN — أي طلب آخر يمر كما هو
  if (req.method !== "GET") return;
  const url = new URL(req.url);
  const isFirebaseCdn = req.url.startsWith(AS_FIREBASE_CDN);
  if (url.origin !== self.location.origin && !isFirebaseCdn) return;

  // لا تخزين لملفي عاملي الخدمة الآخرين (إشعارات FCM) حتى لا يعلق بإصدار قديم
  // عامل الخدمة نفسه مايتخزنش أبدًا (وإلا يعلق بإصدار قديم).
  // staged-sync-page.js سكربت صفحة عادي: يُخزَّن زي باقي ملفات التطبيق،
  // وبدونه التطبيق مايفتحش أوفلاين.
  if (url.pathname.endsWith("firebase-messaging-sw.js") ||
      url.pathname.endsWith("staged-sync-sw.js")) {
    return;
  }

  event.respondWith(
    (async () => {
      const path = url.pathname;
      // ملف النسخة: شبكة فقط، لا يُخزَّن ولا يُقدَّم من الكاش أبدًا (فشله = "لا أعرف النسخة")
      if (path.endsWith("/version.json")) {
        try {
          return await fetch(req, { cache: "no-store" });
        } catch (_) {
          return Response.error();
        }
      }
      const cache = await asOpenCache();
      // الشبكة أولًا: صفحة التطبيق (بوابة النسخة بداخلها)
      const networkFirst =
        req.mode === "navigate" ||
        path.endsWith("/") ||
        path.endsWith("/index.html");
      if (!networkFirst) {
        const hit = await cache.match(req, { ignoreSearch: true });
        if (hit) return hit;
      }
      try {
        // no-cache: يتأكد من الخادم (304 لو ما اتغيرش) فلا يرجع نسخة قديمة من كاش المتصفح
        const fresh = await fetch(req, { cache: "no-cache" });
        await asPut(cache, req, fresh);
        return fresh;
      } catch (_) {
        // بدون شبكة: الرجوع لآخر نسخة مخزنة
        const cached = await cache.match(req, { ignoreSearch: true });
        if (cached) return cached;
        // طلبات التنقل (فتح الصفحة) ترجع لصفحة التطبيق المخزنة
        if (req.mode === "navigate") {
          const index = (await cache.match("./")) || (await cache.match("index.html"));
          if (index) return index;
        }
        // لا نسخة مخزنة: إعادة الخطأ كما كان سيحدث بدون العامل
        return Response.error();
      }
    })()
  );
});
