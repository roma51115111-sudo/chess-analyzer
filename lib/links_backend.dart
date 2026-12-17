import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_error.dart';
import 'game_source.dart';

// ================= Привязка шахматных аккаунтов: клиент к нашему серверу =================
//
// Контракт (все запросы с Bearer access-токеном):
//   GET  /v1/auth/me                            -> {id, email, providers, links, required, ready, plan}
//   POST /v1/auth/links/lichess                 {access_token} -> {provider, username}
//   POST /v1/auth/links/chesscom/challenge      {username}     -> {code, expires_at}
//   POST /v1/auth/links/chesscom/verify         {username}     -> {provider, username}
//   POST /v1/auth/links/unlink                  {provider}     -> 204
// Ошибки: {"error":{code,message,field,retry_after}}, см. [ApiException].
// Токен Lichess уходит только в тело одного запроса; в ошибки, логи и хранилище он не попадает.

const _kLichess = 'lichess';
const _kChesscom = 'chesscom';

/// Имя платформы в API.
String providerWire(GameSource s) => s == GameSource.lichess ? _kLichess : _kChesscom;

GameSource? _providerFrom(Object? v) {
  switch (v) {
    case _kLichess:
      return GameSource.lichess;
    case _kChesscom:
    case 'chess.com':
      return GameSource.chesscom;
  }
  return null;
}

/// Одна подтверждённая привязка.
class ChessLink {
  final GameSource provider;
  final String username;
  const ChessLink(this.provider, this.username);

  Account get account => Account(provider, username);

  /// null, если платформа неизвестна этой версии приложения (такую запись пропускаем).
  static ChessLink? tryParse(Object? j) {
    if (j is! Map) return null;
    final p = _providerFrom(j['provider']);
    final u = j['username'];
    if (p == null || u is! String || u.trim().isEmpty) return null;
    return ChessLink(p, u.trim());
  }

  @override
  bool operator ==(Object other) => other is ChessLink && other.provider == provider && other.username == username;

  @override
  int get hashCode => Object.hash(provider, username);

  @override
  String toString() => 'ChessLink(${providerWire(provider)}, $username)';
}

/// Ответ GET /v1/auth/me в части, нужной приложению.
class MeInfo {
  final List<ChessLink> links;

  /// Сколько привязок нужно: сейчас только "any" (хотя бы одна).
  final String required;
  final bool ready;
  final String plan;
  const MeInfo({required this.links, required this.required, required this.ready, required this.plan});

  factory MeInfo.fromJson(Map<String, dynamic> j) {
    if (j['ready'] is! bool) throw const FormatException('в ответе нет ready');
    final raw = j['links'];
    return MeInfo(
      links: [
        if (raw is List)
          for (final e in raw)
            if (ChessLink.tryParse(e) != null) ChessLink.tryParse(e)!,
      ],
      required: j['required'] is String ? j['required'] as String : 'any',
      ready: j['ready'] as bool,
      plan: j['plan'] is String ? j['plan'] as String : 'free',
    );
  }
}

/// Код для подтверждения владения ником chess.com.
class ChesscomChallenge {
  final String code;
  final DateTime? expiresAt;
  const ChesscomChallenge(this.code, this.expiresAt);

  factory ChesscomChallenge.fromJson(Map<String, dynamic> j) {
    final c = j['code'];
    if (c is! String || c.isEmpty) throw const FormatException('в ответе нет code');
    final e = j['expires_at'];
    DateTime? at;
    if (e is String) {
      at = DateTime.tryParse(e);
    } else if (e is num) {
      at = DateTime.fromMillisecondsSinceEpoch(e.toInt() * 1000, isUtc: true);
    }
    return ChesscomChallenge(c, at);
  }
}

/// Бросает [ApiException] (ответ сервера) или [ApiNetworkException] (нет связи).
abstract class LinksBackend {
  Future<MeInfo> me(String accessToken);
  Future<ChessLink> linkLichess(String accessToken, String lichessToken);
  Future<ChesscomChallenge> chesscomChallenge(String accessToken, String username);
  Future<ChessLink> chesscomVerify(String accessToken, String username);
  Future<void> unlink(String accessToken, GameSource provider);
}

class ApiLinksBackend implements LinksBackend {
  ApiLinksBackend({required String baseUrl, http.Client? client, this.timeout = const Duration(seconds: 20)})
      : _base = baseUrl.replaceAll(RegExp(r'/+$'), ''),
        _client = client ?? http.Client();

  final String _base;
  final http.Client _client;
  final Duration timeout;

  Uri _uri(String path) => Uri.parse('$_base$path');

  Map<String, String> _headers(String bearer) => {
        'content-type': 'application/json; charset=utf-8',
        'authorization': 'Bearer $bearer',
      };

  Future<http.Response> _get(String path, String bearer) =>
      guardedRequest(() => _client.get(_uri(path), headers: _headers(bearer)), timeout: timeout);

  Future<http.Response> _post(String path, Map<String, dynamic> body, String bearer) =>
      guardedRequest(() => _client.post(_uri(path), headers: _headers(bearer), body: jsonEncode(body)), timeout: timeout);

  T _parse<T>(http.Response r, T Function(Map<String, dynamic>) f) {
    if (r.statusCode != 200 && r.statusCode != 201) throw apiErrorFrom(r);
    try {
      return f(jsonObject(r));
    } on FormatException {
      throw const ApiException(502, 'bad_response', 'Сервер вернул непонятный ответ. Попробуйте позже.');
    }
  }

  ChessLink _link(Map<String, dynamic> j) {
    final l = ChessLink.tryParse(j);
    if (l == null) throw const FormatException('в ответе нет привязки');
    return l;
  }

  @override
  Future<MeInfo> me(String accessToken) async => _parse(await _get('/v1/auth/me', accessToken), MeInfo.fromJson);

  @override
  Future<ChessLink> linkLichess(String accessToken, String lichessToken) async =>
      _parse(await _post('/v1/auth/links/lichess', {'access_token': lichessToken}, accessToken), _link);

  @override
  Future<ChesscomChallenge> chesscomChallenge(String accessToken, String username) async =>
      _parse(await _post('/v1/auth/links/chesscom/challenge', {'username': username}, accessToken), ChesscomChallenge.fromJson);

  @override
  Future<ChessLink> chesscomVerify(String accessToken, String username) async =>
      _parse(await _post('/v1/auth/links/chesscom/verify', {'username': username}, accessToken), _link);

  @override
  Future<void> unlink(String accessToken, GameSource provider) async {
    final r = await _post('/v1/auth/links/unlink', {'provider': providerWire(provider)}, accessToken);
    if (r.statusCode != 204 && r.statusCode != 200) throw apiErrorFrom(r);
  }
}
