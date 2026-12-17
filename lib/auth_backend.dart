import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_error.dart';

/// Пара токенов и пользователь из ответа сервера.
class AuthTokens {
  final String accessToken;
  final String refreshToken;
  final int expiresInSec;
  final String userId;
  final String? email;
  const AuthTokens({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresInSec,
    required this.userId,
    this.email,
  });

  factory AuthTokens.fromJson(Map<String, dynamic> j) {
    final u = j['user'];
    if (u is! Map || j['access_token'] is! String || j['refresh_token'] is! String || u['id'] == null) {
      throw const FormatException('неполный ответ с токенами');
    }
    return AuthTokens(
      accessToken: j['access_token'] as String,
      refreshToken: j['refresh_token'] as String,
      expiresInSec: (j['expires_in'] as num?)?.toInt() ?? 900,
      userId: u['id'].toString(),
      email: u['email'] as String?,
    );
  }
}

/// Клиент к нашему серверу аккаунтов. Бросает [ApiException] (ответ сервера)
/// или [ApiNetworkException] (нет связи).
abstract class AuthBackend {
  Future<AuthTokens> signInWithGoogle(String idToken);

  /// Refresh ротируется: после успеха старый refresh-токен недействителен.
  Future<AuthTokens> refresh(String refreshToken);

  Future<void> logout(String refreshToken);

  /// Удаляет аккаунт; нужен свежий Google id_token.
  Future<void> deleteAccount(String accessToken, String idToken);
}

class ApiAuthBackend implements AuthBackend {
  ApiAuthBackend({required String baseUrl, http.Client? client, this.timeout = const Duration(seconds: 15)})
      : _base = baseUrl.replaceAll(RegExp(r'/+$'), ''),
        _client = client ?? http.Client();

  final String _base;
  final http.Client _client;
  final Duration timeout;

  Uri _uri(String path) => Uri.parse('$_base$path');

  Map<String, String> _headers([String? bearer]) => {
        'content-type': 'application/json; charset=utf-8',
        if (bearer != null) 'authorization': 'Bearer $bearer',
      };

  Future<http.Response> _post(String path, Map<String, dynamic> body, {String? bearer}) =>
      guardedRequest(() => _client.post(_uri(path), headers: _headers(bearer), body: jsonEncode(body)), timeout: timeout);

  AuthTokens _tokens(http.Response r) {
    if (r.statusCode != 200) throw apiErrorFrom(r);
    try {
      return AuthTokens.fromJson(jsonObject(r));
    } on FormatException {
      throw ApiException(502, 'bad_response', 'Сервер вернул непонятный ответ. Попробуйте позже.');
    }
  }

  @override
  Future<AuthTokens> signInWithGoogle(String idToken) async => _tokens(await _post('/v1/auth/google', {'id_token': idToken}));

  @override
  Future<AuthTokens> refresh(String refreshToken) async =>
      _tokens(await _post('/v1/auth/refresh', {'refresh_token': refreshToken}));

  @override
  Future<void> logout(String refreshToken) async {
    final r = await _post('/v1/auth/logout', {'refresh_token': refreshToken});
    if (r.statusCode != 204 && r.statusCode != 200) throw apiErrorFrom(r);
  }

  @override
  Future<void> deleteAccount(String accessToken, String idToken) async {
    final r = await _post('/v1/auth/account/delete', {'id_token': idToken}, bearer: accessToken);
    if (r.statusCode != 204 && r.statusCode != 200) throw apiErrorFrom(r);
  }
}
