import 'package:chess_analyzer/api_error.dart';
import 'package:chess_analyzer/auth_backend.dart';

/// Сервер аккаунтов в памяти. Повторяет главное правило настоящего: refresh-токен одноразовый,
/// второе предъявление старого токена даёт 401 invalid_token.
class FakeAuthBackend implements AuthBackend {
  FakeAuthBackend({this.userId = 'u1', this.email = 'user@example.com'});

  String userId;
  String email;
  int _n = 0;
  String? validRefresh;

  int googleCalls = 0;
  int refreshCalls = 0;
  int logoutCalls = 0;
  int deleteCalls = 0;
  String? lastLogoutToken;
  String? lastDeleteAccess;
  String? lastDeleteIdToken;

  Duration refreshDelay = Duration.zero;
  int expiresIn = 900;

  /// Что бросить при следующем вызове (одноразово) / всегда.
  Object? nextRefreshError;
  Object? nextGoogleError;
  Object? logoutError;
  Object? deleteError;

  AuthTokens _issue() {
    _n++;
    validRefresh = 'refresh-$_n';
    return AuthTokens(
      accessToken: 'access-$_n',
      refreshToken: 'refresh-$_n',
      expiresInSec: expiresIn,
      userId: userId,
      email: email,
    );
  }

  @override
  Future<AuthTokens> signInWithGoogle(String idToken) async {
    googleCalls++;
    final e = nextGoogleError;
    if (e != null) {
      nextGoogleError = null;
      throw e;
    }
    return _issue();
  }

  @override
  Future<AuthTokens> refresh(String refreshToken) async {
    refreshCalls++;
    if (refreshDelay > Duration.zero) await Future<void>.delayed(refreshDelay);
    final e = nextRefreshError;
    if (e != null) {
      nextRefreshError = null;
      throw e;
    }
    if (refreshToken != validRefresh) {
      throw const ApiException(401, 'invalid_token', 'Сессия недействительна.');
    }
    return _issue();
  }

  @override
  Future<void> logout(String refreshToken) async {
    logoutCalls++;
    lastLogoutToken = refreshToken;
    if (logoutError != null) throw logoutError!;
  }

  @override
  Future<void> deleteAccount(String accessToken, String idToken) async {
    deleteCalls++;
    lastDeleteAccess = accessToken;
    lastDeleteIdToken = idToken;
    if (deleteError != null) throw deleteError!;
  }
}
