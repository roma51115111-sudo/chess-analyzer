import 'package:chess_analyzer/api_error.dart';
import 'package:chess_analyzer/auth_screen.dart';
import 'package:chess_analyzer/auth_service.dart';
import 'package:chess_analyzer/start.dart' show buildAppTheme;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_auth_backend.dart';

Widget _app(Widget home) => MaterialApp(theme: buildAppTheme(), home: home);

Future<AuthService> _service({bool enabled = true, StoredSession? session, FakeAuthBackend? backend}) async {
  final store = MemorySessionStore()..value = session;
  final a = AuthService.forTest(backend: backend ?? FakeAuthBackend(), store: store, enabled: enabled);
  await a.init();
  return a;
}

void main() {
  testWidgets('без сессии показывает экран входа, приложение закрыто', (t) async {
    final a = await _service();
    await t.pumpWidget(_app(AuthGate(auth: a, child: const Text('ПРИЛОЖЕНИЕ'))));
    expect(find.byType(AuthScreen), findsOneWidget);
    expect(find.text('Войти через Google'), findsOneWidget);
    expect(find.text('ПРИЛОЖЕНИЕ'), findsNothing);
  });

  testWidgets('с сохранённой сессией сразу показывает приложение', (t) async {
    final a = await _service(session: const StoredSession(refreshToken: 'r', userId: 'u1', email: 'a@b.de'));
    await t.pumpWidget(_app(AuthGate(auth: a, child: const Text('ПРИЛОЖЕНИЕ'))));
    expect(find.text('ПРИЛОЖЕНИЕ'), findsOneWidget);
    expect(find.byType(AuthScreen), findsNothing);
  });

  testWidgets('на Windows и без ключей (вход выключен) вход не требуется', (t) async {
    final a = await _service(enabled: false);
    await t.pumpWidget(_app(AuthGate(auth: a, child: const Text('ПРИЛОЖЕНИЕ'))));
    expect(find.text('ПРИЛОЖЕНИЕ'), findsOneWidget);
    expect(find.byType(AuthScreen), findsNothing);
  });

  testWidgets('настоящий сервис в тестовой сборке выключен: шлюз пропускает', (t) async {
    await t.pumpWidget(_app(const AuthGate(child: Text('ПРИЛОЖЕНИЕ'))));
    expect(find.text('ПРИЛОЖЕНИЕ'), findsOneWidget);
  });

  testWidgets('вход через Google открывает приложение, выход возвращает экран входа', (t) async {
    final a = await _service();
    await t.pumpWidget(_app(AuthGate(auth: a, child: const Text('ПРИЛОЖЕНИЕ'))));

    await t.tap(find.byKey(const ValueKey('google-sign-in')));
    await t.pumpAndSettle();
    expect(find.text('ПРИЛОЖЕНИЕ'), findsOneWidget);

    await a.signOut();
    await t.pumpAndSettle();
    expect(find.byType(AuthScreen), findsOneWidget);
    expect(find.text('ПРИЛОЖЕНИЕ'), findsNothing);
  });

  testWidgets('ошибка входа показывается текстом сервера, кнопка снова доступна', (t) async {
    final backend = FakeAuthBackend()..nextGoogleError = const ApiException(401, 'google_failed', 'Google не подтвердил вход.');
    final a = await _service(backend: backend);
    await t.pumpWidget(_app(AuthGate(auth: a, child: const Text('ПРИЛОЖЕНИЕ'))));

    await t.tap(find.byKey(const ValueKey('google-sign-in')));
    await t.pumpAndSettle();

    expect(find.text('Google не подтвердил вход.'), findsOneWidget);
    expect(find.text('ПРИЛОЖЕНИЕ'), findsNothing);
    final button = t.widget<OutlinedButton>(find.byKey(const ValueKey('google-sign-in')));
    expect(button.onPressed, isNotNull);
  });

  testWidgets('сервер отозвал сессию: приложение закрывается экраном входа', (t) async {
    final backend = FakeAuthBackend();
    final a = await _service(backend: backend);
    await a.signInWithGoogle();
    await t.pumpWidget(_app(AuthGate(auth: a, child: const Text('ПРИЛОЖЕНИЕ'))));
    expect(find.text('ПРИЛОЖЕНИЕ'), findsOneWidget);

    backend.nextRefreshError = const ApiException(401, 'invalid_token', '');
    a.invalidateAccessToken();
    await a.accessToken();
    await t.pumpAndSettle();

    expect(find.byType(AuthScreen), findsOneWidget);
  });
}
