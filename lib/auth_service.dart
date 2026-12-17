import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:google_sign_in/google_sign_in.dart';

import 'api_error.dart';
import 'auth_backend.dart';

// ================= Аккаунт Dark Knight: вход только через Google, сервер api.zackzack-hilfe.de =================
//
// Ключи задаются при запуске (см. docs/auth_setup.md), секретов в коде нет:
//   flutter run --dart-define-from-file=env.json
//   AUTH_BASE_URL (по умолчанию https://api.zackzack-hilfe.de), GOOGLE_WEB_CLIENT_ID, GOOGLE_IOS_CLIENT_ID (для iOS).
// На Windows и без GOOGLE_WEB_CLIENT_ID вход выключен, приложение работает как раньше.

class AuthConfig {
  static const baseUrl = String.fromEnvironment('AUTH_BASE_URL', defaultValue: 'https://api.zackzack-hilfe.de');
  static const googleWebClientId = String.fromEnvironment('GOOGLE_WEB_CLIENT_ID');
  static const googleIosClientId = String.fromEnvironment('GOOGLE_IOS_CLIENT_ID');

  static bool get configured => baseUrl.isNotEmpty && googleWebClientId.isNotEmpty;

  /// Вход есть только на телефонах.
  static bool get platformSupported =>
      !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);
}

/// Неверная настройка сборки (например, http:// в релизе). Приложение с такой сборкой работать не должно.
class AuthConfigError extends Error {
  final String message;
  AuthConfigError(this.message);
  @override
  String toString() => message;
}

/// Ошибка входа. [message] можно показывать пользователю.
class AuthFailure implements Exception {
  final String message;
  const AuthFailure(this.message);
  @override
  String toString() => message;
}

// ================= Хранение сессии =================

/// То, что переживает перезапуск: refresh-токен и профиль. Access-токен на диск не пишем.
class StoredSession {
  final String refreshToken;
  final String userId;
  final String? email;
  const StoredSession({required this.refreshToken, required this.userId, this.email});

  StoredSession withRefresh(String t) => StoredSession(refreshToken: t, userId: userId, email: email);
}

abstract class SessionStore {
  Future<StoredSession?> read();
  Future<void> write(StoredSession s);
  Future<void> clear();
}

/// Защищённое хранилище системы (Android Keystore / iOS Keychain).
class SecureSessionStore implements SessionStore {
  SecureSessionStore([FlutterSecureStorage? storage]) : _s = storage ?? const FlutterSecureStorage();
  final FlutterSecureStorage _s;

  static const _kRefresh = 'dk_refresh_token';
  static const _kId = 'dk_user_id';
  static const _kEmail = 'dk_user_email';

  @override
  Future<StoredSession?> read() async {
    final r = await _s.read(key: _kRefresh);
    final id = await _s.read(key: _kId);
    if (r == null || r.isEmpty || id == null || id.isEmpty) return null;
    return StoredSession(refreshToken: r, userId: id, email: await _s.read(key: _kEmail));
  }

  @override
  Future<void> write(StoredSession s) async {
    await _s.write(key: _kRefresh, value: s.refreshToken);
    await _s.write(key: _kId, value: s.userId);
    if (s.email == null) {
      await _s.delete(key: _kEmail);
    } else {
      await _s.write(key: _kEmail, value: s.email);
    }
  }

  @override
  Future<void> clear() async {
    await _s.delete(key: _kRefresh);
    await _s.delete(key: _kId);
    await _s.delete(key: _kEmail);
  }
}

// ================= Google =================

/// Источник Google id_token. null = человек закрыл окно выбора аккаунта.
abstract class GoogleIdTokenSource {
  Future<String?> idToken();
  Future<void> signOut();
}

/// google_sign_in 7.x: GoogleSignIn.instance.initialize(...) один раз, затем authenticate().
class PluginGoogleIdTokenSource implements GoogleIdTokenSource {
  bool _ready = false;

  Future<void> _init() async {
    if (_ready) return;
    await GoogleSignIn.instance.initialize(
      clientId: AuthConfig.googleIosClientId.isEmpty ? null : AuthConfig.googleIosClientId,
      serverClientId: AuthConfig.googleWebClientId, // id_token выпускается для Web client ID
    );
    _ready = true;
  }

  @override
  Future<String?> idToken() async {
    await _init();
    try {
      final account = await GoogleSignIn.instance.authenticate();
      final t = account.authentication.idToken;
      if (t == null) throw const AuthFailure('Google не вернул данные для входа. Попробуйте ещё раз.');
      return t;
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled) return null;
      throw AuthFailure('Не удалось войти через Google (${e.code.name}). Проверьте настройки Google и попробуйте ещё раз.');
    }
  }

  @override
  Future<void> signOut() async {
    if (!_ready) return;
    await GoogleSignIn.instance.signOut();
  }
}

// ================= Сервис =================

class AuthService {
  AuthService._()
      : _backend = null,
        _store = SecureSessionStore(),
        _google = PluginGoogleIdTokenSource(),
        _now = DateTime.now,
        _enabled = AuthConfig.configured && AuthConfig.platformSupported;

  /// Для тестов: подмена сервера, хранилища и Google.
  AuthService.forTest({
    required AuthBackend backend,
    SessionStore? store,
    GoogleIdTokenSource? google,
    DateTime Function()? now,
    bool enabled = true,
  })  : _backend = backend,
        _store = store ?? MemorySessionStore(),
        _google = google ?? FakeGoogleIdTokenSource(),
        _now = now ?? DateTime.now,
        _enabled = enabled;

  static final AuthService instance = AuthService._();

  AuthBackend? _backend;
  final SessionStore _store;
  final GoogleIdTokenSource _google;
  final DateTime Function() _now;
  final bool _enabled;

  static const _refreshAhead = Duration(seconds: 60);

  bool _ready = false;
  StoredSession? _session;
  String? _access;
  DateTime? _accessExpiry;
  Future<String?>? _refreshing; // single-flight: один общий запрос обновления
  final _changes = StreamController<bool>.broadcast();

  /// Запускается при старте приложения. Бросает [AuthConfigError] при небезопасной настройке сборки.
  Future<void> init() async {
    if (_ready || !_enabled) return;
    if (_backend == null) {
      final url = AuthConfig.baseUrl;
      if (kReleaseMode && !url.toLowerCase().startsWith('https://')) {
        throw AuthConfigError('AUTH_BASE_URL должен начинаться с https:// в релизной сборке.');
      }
      _backend = ApiAuthBackend(baseUrl: url);
    }
    try {
      _session = await _store.read();
    } catch (_) {
      _session = null; // хранилище недоступно: считаем, что не вошли
    }
    _ready = true;
  }

  /// Вход включён: настроено, платформа поддерживается, сервис запущен.
  bool get available => _enabled && _ready;

  bool get googleAvailable => available;

  /// Вошедшим считаем, если сессия есть в хранилище, даже без сети.
  bool get isSignedIn => available && _session != null;

  String? get email => available ? _session?.email : null;
  String? get userId => available ? _session?.userId : null;

  /// true — вошёл, false — вышел (в том числе когда сервер отозвал сессию).
  Stream<bool> get signedInChanges => _changes.stream;

  // ---------- Токен для сервера ----------

  /// Действующий access-токен. Обновляется заранее, не позже чем за минуту до конца срока.
  /// Параллельные вызовы ждут один общий запрос: refresh-токен одноразовый, второй запрос
  /// с тем же токеном заставил бы сервер погасить всю сессию. null — не вошли или нет связи.
  Future<String?> accessToken() {
    if (!isSignedIn) return Future.value(null);
    if (_accessFresh) return Future.value(_access);
    return _refreshing ??= _refresh().whenComplete(() => _refreshing = null);
  }

  bool get _accessFresh =>
      _access != null && _accessExpiry != null && _now().isBefore(_accessExpiry!.subtract(_refreshAhead));

  bool get _accessAlive => _access != null && _accessExpiry != null && _now().isBefore(_accessExpiry!);

  /// Сервер не принял access-токен: следующий accessToken() обновит его.
  void invalidateAccessToken() {
    _accessExpiry = null;
  }

  /// Не бросает исключений.
  Future<String?> _refresh() async {
    final s = _session;
    final backend = _backend;
    if (s == null || backend == null) return null;
    try {
      final t = await backend.refresh(s.refreshToken);
      if (_session == null || _session!.userId != s.userId) return null; // за время запроса вышли
      await _adopt(t);
      return t.accessToken;
    } on ApiException catch (e) {
      if (e.isInvalidToken) {
        await _dropSession();
        return null;
      }
      return _accessAlive ? _access : null; // сервер временно недоступен: сессию не трогаем
    } catch (_) {
      return _accessAlive ? _access : null; // нет сети: сессия остаётся, повторим позже
    }
  }

  /// Новый refresh-токен сначала записывается в хранилище, и только потом им можно пользоваться.
  Future<void> _adopt(AuthTokens t) async {
    final next = StoredSession(refreshToken: t.refreshToken, userId: t.userId, email: t.email ?? _session?.email);
    try {
      await _store.write(next);
    } catch (_) {
      // диск недоступен: работаем до конца запуска с токеном в памяти
    }
    _session = next;
    _access = t.accessToken;
    _accessExpiry = _now().add(Duration(seconds: t.expiresInSec));
  }

  Future<void> _dropSession() async {
    final had = _session != null;
    _session = null;
    _access = null;
    _accessExpiry = null;
    try {
      await _store.clear();
    } catch (_) {}
    if (had) _changes.add(false);
  }

  // ---------- Вход, выход, удаление ----------

  /// false — человек закрыл окно выбора аккаунта (это не ошибка).
  Future<bool> signInWithGoogle() async {
    final backend = _requireBackend();
    final idToken = await _google.idToken();
    if (idToken == null) return false;
    try {
      final t = await backend.signInWithGoogle(idToken);
      final was = _session;
      await _adopt(t);
      if (was == null || was.userId != t.userId) _changes.add(true);
      return true;
    } catch (e) {
      throw _failure(e);
    }
  }

  /// Закрывает сессию на сервере (если есть связь) и на устройстве. Данные на устройстве тут не трогаются:
  /// их очищает вызывающий (см. AccountSection).
  Future<void> signOut() async {
    final s = _session;
    final backend = _backend;
    if (s != null && backend != null) {
      try {
        await backend.logout(s.refreshToken);
      } catch (_) {
        // нет связи: сессия на сервере истечёт сама, на устройстве выходим всё равно
      }
    }
    try {
      await _google.signOut();
    } catch (_) {}
    await _dropSession();
  }

  /// Повторный вход через Google (свежий id_token), затем удаление аккаунта на сервере.
  /// false — человек закрыл окно Google, ничего не удалено.
  Future<bool> deleteAccount() async {
    final backend = _requireBackend();
    final access = await accessToken();
    if (access == null) throw const AuthFailure('Нет связи с сервером. Проверьте интернет и попробуйте ещё раз.');
    final idToken = await _google.idToken();
    if (idToken == null) return false;
    try {
      await backend.deleteAccount(access, idToken);
    } catch (e) {
      throw _failure(e);
    }
    try {
      await _google.signOut();
    } catch (_) {}
    await _dropSession();
    return true;
  }

  AuthBackend _requireBackend() {
    final b = _backend;
    if (!available || b == null) throw const AuthFailure('Вход в аккаунт сейчас недоступен.');
    return b;
  }

  AuthFailure _failure(Object e) {
    if (e is AuthFailure) return e;
    if (e is ApiNetworkException) {
      return AuthFailure(e.timeout
          ? 'Сервер долго не отвечает. Попробуйте ещё раз чуть позже.'
          : 'Нет связи с сервером. Проверьте интернет и попробуйте ещё раз.');
    }
    if (e is ApiException) {
      if (e.status == 429) {
        final n = e.retryAfterSec;
        return AuthFailure(n == null ? 'Слишком много попыток. Подождите немного.' : 'Слишком много попыток. Повторите через $n с.');
      }
      if (e.message.isNotEmpty) return AuthFailure(e.message);
      if (e.code == 'google_failed') return const AuthFailure('Google не подтвердил вход. Попробуйте ещё раз.');
      return AuthFailure('Сервер ответил ошибкой (${e.status}). Попробуйте позже.');
    }
    return const AuthFailure('Не удалось выполнить действие. Попробуйте ещё раз.');
  }
}

// ================= Подмены для тестов (без сети, диска и Google) =================

class MemorySessionStore implements SessionStore {
  StoredSession? value;
  final List<String> writes = []; // порядок записей refresh-токенов
  @override
  Future<StoredSession?> read() async => value;
  @override
  Future<void> write(StoredSession s) async {
    value = s;
    writes.add(s.refreshToken);
  }

  @override
  Future<void> clear() async => value = null;
}

class FakeGoogleIdTokenSource implements GoogleIdTokenSource {
  String? token = 'google-id-token';
  int calls = 0;
  @override
  Future<String?> idToken() async {
    calls++;
    return token;
  }

  @override
  Future<void> signOut() async {}
}
