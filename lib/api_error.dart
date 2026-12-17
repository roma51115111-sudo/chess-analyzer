import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException, HandshakeException;

import 'package:http/http.dart' as http;

// ================= Ошибки нашего сервера (api.zackzack-hilfe.de) =================
//
// Контракт: HTTP-статус и тело {"error":{"code","message"}}; для 429 заголовок Retry-After и error.retry_after,
// для 422 error.field. Тела запросов и токены никуда не пишем, в ошибках их тоже нет.

/// Сервер ответил ошибкой.
class ApiException implements Exception {
  final int status;
  final String code;

  /// Текст по-русски, его можно показывать пользователю (может быть пустым).
  final String message;
  final int? retryAfterSec;
  final String? field;

  const ApiException(this.status, this.code, this.message, {this.retryAfterSec, this.field});

  /// Refresh-токен недействителен: сессию нужно закрыть, нужен новый вход.
  bool get isInvalidToken => status == 401 && code == 'invalid_token';

  /// Access-токен не принят (устарел): можно обновить токен и повторить.
  bool get isUnauthorized => status == 401 && code == 'unauthorized';

  /// Эту запись сервер не примет и повторять бесполезно (слишком большая или неверная).
  bool get isPermanentForItem => status == 413 || status == 422;

  @override
  String toString() => 'ApiException($status, $code)'; // без message: вдруг там что-то лишнее
}

/// Нет связи с сервером: сеть, DNS, TLS или таймаут. Повтор позже имеет смысл.
class ApiNetworkException implements Exception {
  final bool timeout;
  const ApiNetworkException({this.timeout = false});
  @override
  String toString() => timeout ? 'ApiNetworkException(timeout)' : 'ApiNetworkException';
}

/// Выполняет запрос и переводит сетевые сбои в [ApiNetworkException].
Future<http.Response> guardedRequest(Future<http.Response> Function() send, {Duration timeout = const Duration(seconds: 15)}) async {
  try {
    return await send().timeout(timeout);
  } on TimeoutException {
    throw const ApiNetworkException(timeout: true);
  } on SocketException {
    throw const ApiNetworkException();
  } on HandshakeException {
    throw const ApiNetworkException();
  } on http.ClientException {
    throw const ApiNetworkException();
  }
}

/// Разбор тела ошибки. Устойчив к пустому и неожиданному ответу (прокси, 502 от nginx).
ApiException apiErrorFrom(http.Response r) {
  var code = 'http_${r.statusCode}';
  var message = '';
  int? retry = int.tryParse(r.headers['retry-after'] ?? '');
  String? field;
  try {
    final d = jsonDecode(utf8.decode(r.bodyBytes));
    final e = d is Map ? d['error'] : null;
    if (e is Map) {
      if (e['code'] is String) code = e['code'] as String;
      if (e['message'] is String) message = e['message'] as String;
      if (e['retry_after'] is num) retry = (e['retry_after'] as num).toInt();
      if (e['field'] is String) field = e['field'] as String;
    }
  } catch (_) {}
  return ApiException(r.statusCode, code, message, retryAfterSec: retry, field: field);
}

/// Тело успешного ответа как JSON-объект.
Map<String, dynamic> jsonObject(http.Response r) {
  final d = jsonDecode(utf8.decode(r.bodyBytes));
  if (d is Map<String, dynamic>) return d;
  throw const FormatException('ответ сервера не объект');
}
