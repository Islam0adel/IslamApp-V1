// frontend/lib/services/auth_http.dart
import 'work_pool.dart';
import 'cache_partitions.dart';
import 'local_session.dart';
import 'read_authorization_snapshot.dart';
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;

// عميل HTTP موحد يرفق رمز Firebase تلقائيًا بكل طلب
/// عميل HTTP موحد يرفق Firebase ID token تلقائيًا بكل طلب API.
/// يستخدم التوكن الحالي، ويترك Firebase يجدده عند الحاجة بدل فرض التجديد مع كل طلب.
class AuthHttp {
  static final _requests = WorkPool(5);

  // يجدول تنفيذ العمل بعد التحقق من المستخدم الحالي
  static Future<T> _scheduled<T>(Future<T> Function() work,
      {bool interactive = false}) async {
    final user = FirebaseAuth.instance.currentUser;
    final epoch = ReadAuthorizationEpoch.value;
    final generation = CachePartitions.generation;
    return _requests.run(() async {
      final current = FirebaseAuth.instance.currentUser;
      if (current?.uid != user?.uid ||
          current?.email != user?.email ||
          epoch != ReadAuthorizationEpoch.value ||
          generation != CachePartitions.generation) {
        throw const ReadAuthorizationChanged();
      }
      CachePartitions.checkBoundWork();
      return work();
    }, interactive: interactive);
  }

  // يبني ترويسات الطلب ومنها رمز المصادقة
  static Future<Map<String, String>> _headers(
      Map<String, String>? headers) async {
    CachePartitions.checkBoundWork();
    final result = <String, String>{...?headers};
    final epoch = ReadAuthorizationEpoch.value;
    final user = FirebaseAuth.instance.currentUser;
    if (user != null) {
      final token = await user.getIdToken();
      if (token != null && token.isNotEmpty)
        result['Authorization'] = 'Bearer $token';
    }
    CachePartitions.checkBoundWork();
    final current = FirebaseAuth.instance.currentUser;
    if (current?.uid != user?.uid || current?.email != user?.email) {
      throw StateError('Account changed before the request was sent');
    }
    if (epoch != ReadAuthorizationEpoch.value)
      throw const ReadAuthorizationChanged();
    return result;
  }

  // ينفذ طلب HTTP بالطريقة والعنوان المحددين
  /// السقف الزمني الافتراضي: 15 ثانية للطلبات التفاعلية و60 ثانية لغيرها
  /// (التقارير والمزامنة). الطلبات التي تضبط سقفها بنفسها لا يتغير سقفها.
  static Future<http.Response> _request(String method, Uri url,
      {Map<String, String>? headers,
      Object? body,
      Encoding? encoding,
      bool interactive = false}) async {
    // ⭐ مفيش أي طلب سيرفر بجلسة محلية غير مؤكدة (فتح أوفلاين)
    LocalSession.requireServerAccess(url);
    return _scheduled(() async {
      CachePartitions.checkBoundWork();
      final authorized = await _headers(headers);
      Future<http.Response> send() {
        switch (method) {
          case 'GET':
            return http.get(url, headers: authorized);
          case 'POST':
            return http.post(url,
                headers: authorized, body: body, encoding: encoding);
          case 'PUT':
            return http.put(url,
                headers: authorized, body: body, encoding: encoding);
          default:
            return http.delete(url,
                headers: authorized, body: body, encoding: encoding);
        }
      }

      final response = await send().timeout(
          interactive
              ? const Duration(seconds: 15)
              : const Duration(seconds: 60),
          onTimeout: () =>
              throw 'تعذّر الوصول للخادم. تأكد من النتيجة قبل إعادة المحاولة.');
      if (method == 'GET') CachePartitions.checkBoundWork();
      return response;
    }, interactive: interactive);
  }

  // ينفذ طلب GET
  static Future<http.Response> get(Uri url,
          {Map<String, String>? headers, bool interactive = false}) =>
      _request('GET', url, headers: headers, interactive: interactive);

  // ينفذ طلب POST
  static Future<http.Response> post(Uri url,
          {Map<String, String>? headers,
          Object? body,
          Encoding? encoding,
          bool interactive = false}) =>
      _request('POST', url,
          headers: headers, body: body, encoding: encoding,
          interactive: interactive);

  // ينفذ طلب PUT
  static Future<http.Response> put(Uri url,
          {Map<String, String>? headers,
          Object? body,
          Encoding? encoding,
          bool interactive = false}) =>
      _request('PUT', url,
          headers: headers, body: body, encoding: encoding,
          interactive: interactive);

  // ينفذ طلب DELETE
  static Future<http.Response> delete(Uri url,
          {Map<String, String>? headers,
          Object? body,
          Encoding? encoding,
          bool interactive = false}) =>
      _request('DELETE', url,
          headers: headers, body: body, encoding: encoding,
          interactive: interactive);
}
