import 'package:flutter/foundation.dart';
import 'package:flutter_appauth/flutter_appauth.dart';

// ================= Вход через Lichess (OAuth2, PKCE) =================
//
// Нужен только чтобы доказать, что ник принадлежит человеку: scope пустой, токен ничего не разрешает.
// Токен возвращается вызывающему ровно один раз и сразу уходит на наш сервер (POST /v1/auth/links/lichess).
// Мы его нигде не храним, не пишем в лог и не кладём в поля классов или в тексты ошибок.
//
// Android: в android/app/build.gradle.kts задан manifestPlaceholders["appAuthRedirectScheme"] =
// "de.zackzack.chess_analyzer", поэтому redirect de.zackzack.chess_analyzer:/oauth возвращает в приложение.

const kLichessClientId = 'de.zackzack.chess_analyzer';
const kLichessRedirectUri = 'de.zackzack.chess_analyzer:/oauth';
const kLichessAuthEndpoint = 'https://lichess.org/oauth';
const kLichessTokenEndpoint = 'https://lichess.org/api/token';

/// Не удалось пройти вход (не отмена). [message] можно показывать пользователю.
class LinkFailure implements Exception {
  final String message;
  const LinkFailure(this.message);
  @override
  String toString() => 'LinkFailure';
}

abstract class LichessOAuth {
  /// Открывает вход Lichess в браузере. Возвращает access-токен или null, если человек закрыл окно.
  /// Бросает [LinkFailure].
  Future<String?> authorize();
}

class AppAuthLichessOAuth implements LichessOAuth {
  const AppAuthLichessOAuth();

  @override
  Future<String?> authorize() async {
    try {
      final AuthorizationTokenResponse? r = await FlutterAppAuth().authorizeAndExchangeCode(
        AuthorizationTokenRequest(
          kLichessClientId,
          kLichessRedirectUri,
          serviceConfiguration: AuthorizationServiceConfiguration(
            authorizationEndpoint: kLichessAuthEndpoint,
            tokenEndpoint: kLichessTokenEndpoint,
          ),
        ),
      );
      final t = r?.accessToken;
      if (t == null || t.isEmpty) throw const LinkFailure('Lichess не вернул подтверждение. Попробуйте ещё раз.');
      return t;
    } on FlutterAppAuthUserCancelledException {
      return null;
    } on LinkFailure {
      rethrow;
    } catch (e) {
      // только тип: в тексте платформенной ошибки могут быть параметры запроса
      if (kDebugMode) debugPrint('lichess oauth: ${e.runtimeType}');
      throw const LinkFailure('Не удалось войти через Lichess. Проверьте интернет и попробуйте ещё раз.');
    }
  }
}
