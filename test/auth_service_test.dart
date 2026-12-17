import 'dart:async';

import 'package:chess_analyzer/api_error.dart';
import 'package:chess_analyzer/auth_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_auth_backend.dart';

void main() {
  late FakeAuthBackend backend;
  late MemorySessionStore store;
  late FakeGoogleIdTokenSource google;
  late DateTime clock;

  Future<AuthService> make({MemorySessionStore? withStore}) async {
    final a = AuthService.forTest(
      backend: backend,
      store: withStore ?? store,
      google: google,
      now: () => clock,
    );
    await a.init();
    return a;
  }

  setUp(() {
    backend = FakeAuthBackend();
    store = MemorySessionStore();
    google = FakeGoogleIdTokenSource();
    clock = DateTime.utc(2026, 1, 1, 12);
  });

  test('вход через Google: сессия в хранилище, событие, почта и id', () async {
    final a = await make();
    expect(a.isSignedIn, isFalse);
    final events = <bool>[];
    a.signedInChanges.listen(events.add);

    expect(await a.signInWithGoogle(), isTrue);
    await Future<void>.delayed(Duration.zero);

    expect(a.isSignedIn, isTrue);
    expect(a.email, 'user@example.com');
    expect(a.userId, 'u1');
    expect(store.value?.refreshToken, 'refresh-1');
    expect(events, [true]);
    expect(await a.accessToken(), 'access-1');
    expect(backend.refreshCalls, 0, reason: 'свежий токен повторно не запрашивают');
  });

  test('закрыл окно Google: не ошибка, не вошли', () async {
    final a = await make();
    google.token = null;
    expect(await a.signInWithGoogle(), isFalse);
    expect(a.isSignedIn, isFalse);
    expect(backend.googleCalls, 0);
  });

  test('ошибка входа: понятный текст сервера', () async {
    final a = await make();
    backend.nextGoogleError = const ApiException(401, 'google_failed', 'Google не подтвердил вход.');
    await expectLater(a.signInWithGoogle(), throwsA(isA<AuthFailure>().having((e) => e.message, 'message', 'Google не подтвердил вход.')));
    expect(a.isSignedIn, isFalse);
  });

  test('429: в тексте число секунд', () async {
    final a = await make();
    backend.nextGoogleError = const ApiException(429, 'rate_limited', 'Слишком часто', retryAfterSec: 12);
    await expectLater(a.signInWithGoogle(), throwsA(isA<AuthFailure>().having((e) => e.message, 'message', contains('12'))));
  });

  test('нет сети и таймаут: свои тексты', () async {
    final a = await make();
    backend.nextGoogleError = const ApiNetworkException();
    await expectLater(a.signInWithGoogle(), throwsA(isA<AuthFailure>().having((e) => e.message, 'message', contains('Нет связи'))));
    backend.nextGoogleError = const ApiNetworkException(timeout: true);
    await expectLater(a.signInWithGoogle(), throwsA(isA<AuthFailure>().having((e) => e.message, 'message', contains('долго'))));
  });

  test('выход: logout на сервере с refresh-токеном, хранилище очищено, событие false', () async {
    final a = await make();
    await a.signInWithGoogle();
    final events = <bool>[];
    a.signedInChanges.listen(events.add);

    await a.signOut();
    await Future<void>.delayed(Duration.zero);

    expect(backend.logoutCalls, 1);
    expect(backend.lastLogoutToken, 'refresh-1');
    expect(store.value, isNull);
    expect(a.isSignedIn, isFalse);
    expect(await a.accessToken(), isNull);
    expect(events, [false]);
  });

  test('выход без сети: на устройстве всё равно вышли', () async {
    final a = await make();
    await a.signInWithGoogle();
    backend.logoutError = const ApiNetworkException();
    await a.signOut();
    expect(a.isSignedIn, isFalse);
    expect(store.value, isNull);
  });

  test('удаление аккаунта: свежий id_token, токен доступа, затем выход', () async {
    final a = await make();
    await a.signInWithGoogle();
    google.token = 'fresh-id-token';
    expect(await a.deleteAccount(), isTrue);
    expect(backend.deleteCalls, 1);
    expect(backend.lastDeleteIdToken, 'fresh-id-token');
    expect(backend.lastDeleteAccess, 'access-1');
    expect(a.isSignedIn, isFalse);
    expect(store.value, isNull);
  });

  test('удаление: окно Google закрыто, ничего не удалено', () async {
    final a = await make();
    await a.signInWithGoogle();
    google.token = null;
    expect(await a.deleteAccount(), isFalse);
    expect(backend.deleteCalls, 0);
    expect(a.isSignedIn, isTrue);
  });

  test('удаление: ошибка сервера, остаёмся в аккаунте', () async {
    final a = await make();
    await a.signInWithGoogle();
    backend.deleteError = const ApiException(401, 'google_failed', 'Это другой аккаунт Google.');
    await expectLater(a.deleteAccount(), throwsA(isA<AuthFailure>()));
    expect(a.isSignedIn, isTrue);
  });

  test('single-flight: 10 параллельных accessToken() дают один запрос обновления', () async {
    final a = await make();
    await a.signInWithGoogle();
    clock = clock.add(const Duration(seconds: 850)); // до конца 50 с: пора обновлять (запас 60 с)
    backend.refreshDelay = const Duration(milliseconds: 30);

    final tokens = await Future.wait([for (var i = 0; i < 10; i++) a.accessToken()]);

    expect(backend.refreshCalls, 1);
    expect(tokens.toSet(), {'access-2'});
    expect(a.isSignedIn, isTrue, reason: 'второй запрос с использованным токеном погасил бы сессию');
  });

  test('токен обновляется заранее: за минуту до конца срока', () async {
    final a = await make();
    await a.signInWithGoogle();
    clock = clock.add(const Duration(seconds: 800)); // осталось 100 с: ещё свежий
    await a.accessToken();
    expect(backend.refreshCalls, 0);
    clock = clock.add(const Duration(seconds: 50)); // осталось 50 с: обновляем
    expect(await a.accessToken(), 'access-2');
    expect(backend.refreshCalls, 1);
  });

  test('новый refresh-токен записан в хранилище', () async {
    final a = await make();
    await a.signInWithGoogle();
    clock = clock.add(const Duration(seconds: 890));
    await a.accessToken();
    expect(store.writes, ['refresh-1', 'refresh-2']);
    clock = clock.add(const Duration(seconds: 890));
    await a.accessToken(); // использует refresh-2; сервер принял бы только его
    expect(store.value?.refreshToken, 'refresh-3');
  });

  test('сетевая ошибка при обновлении: сессия остаётся, позже обновление повторяется', () async {
    final a = await make();
    await a.signInWithGoogle();
    final events = <bool>[];
    a.signedInChanges.listen(events.add);
    clock = clock.add(const Duration(seconds: 950));

    backend.nextRefreshError = const ApiNetworkException();
    expect(await a.accessToken(), isNull);
    expect(a.isSignedIn, isTrue);
    expect(store.value?.refreshToken, 'refresh-1');

    expect(await a.accessToken(), 'access-2'); // сеть вернулась
    expect(events, isEmpty);
  });

  test('ошибка сервера (500) при обновлении: сессия остаётся', () async {
    final a = await make();
    await a.signInWithGoogle();
    clock = clock.add(const Duration(seconds: 950));
    backend.nextRefreshError = const ApiException(500, 'internal', '');
    expect(await a.accessToken(), isNull);
    expect(a.isSignedIn, isTrue);
  });

  test('401 invalid_token при обновлении: выход, хранилище очищено', () async {
    final a = await make();
    await a.signInWithGoogle();
    final events = <bool>[];
    a.signedInChanges.listen(events.add);
    clock = clock.add(const Duration(seconds: 890));

    backend.nextRefreshError = const ApiException(401, 'invalid_token', 'Войдите снова.');
    expect(await a.accessToken(), isNull);
    await Future<void>.delayed(Duration.zero);

    expect(a.isSignedIn, isFalse);
    expect(store.value, isNull);
    expect(events, [false]);
  });

  test('перезапуск: сессия из хранилища, вошли без сети, токен берётся обновлением', () async {
    final first = await make();
    await first.signInWithGoogle();

    backend.nextRefreshError = const ApiNetworkException();
    final second = await make(); // «новый запуск» с тем же хранилищем
    expect(second.isSignedIn, isTrue);
    expect(second.email, 'user@example.com');
    expect(await second.accessToken(), isNull); // сети нет, но вход не потерян
    expect(second.isSignedIn, isTrue);

    expect(await second.accessToken(), 'access-2');
  });

  test('сервис выключен (Windows или нет ключей): не вошли, токена нет', () async {
    final a = AuthService.forTest(backend: backend, enabled: false);
    await a.init();
    expect(a.available, isFalse);
    expect(a.isSignedIn, isFalse);
    expect(await a.accessToken(), isNull);
    await expectLater(a.signInWithGoogle(), throwsA(isA<AuthFailure>()));
  });

  test('в тестовой сборке без ключей настоящий сервис выключен', () {
    expect(AuthService.instance.available, isFalse);
  });
}
