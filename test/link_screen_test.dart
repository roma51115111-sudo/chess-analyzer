import 'package:chess_analyzer/api_error.dart';
import 'package:chess_analyzer/auth_service.dart';
import 'package:chess_analyzer/game_source.dart';
import 'package:chess_analyzer/lichess_oauth.dart' show LinkFailure;
import 'package:chess_analyzer/link_screen.dart';
import 'package:chess_analyzer/links_backend.dart';
import 'package:chess_analyzer/links_service.dart';
import 'package:chess_analyzer/start.dart' show AppRoot, WelcomeScreen, buildAppTheme;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_auth_backend.dart';
import 'helpers/fake_links_backend.dart';

const _magnus = ChessLink(GameSource.lichess, 'magnus');
const _hikaru = ChessLink(GameSource.chesscom, 'hikaru');
const _secret = 'lichess-secret-token-9f3a';

Widget _app(Widget home, {GlobalKey<NavigatorState>? navKey}) =>
    MaterialApp(navigatorKey: navKey, theme: buildAppTheme(), home: home);

Future<AuthService> _auth({bool enabled = true}) async {
  final store = MemorySessionStore()..value = const StoredSession(refreshToken: 'r', userId: 'u1', email: 'a@b.de');
  final a = AuthService.forTest(backend: FakeAuthBackend(), store: store, enabled: enabled);
  await a.init();
  return a;
}

LinksService _service(FakeLinksBackend b) => LinksService(
      backend: b,
      accessToken: () async => 'access-1',
      invalidateAccessToken: () {},
    );

Finder _inCard(String id, Finder f) => find.descendant(of: find.byKey(ValueKey('link-card-$id')), matching: f);
Finder _status(String id) => find.byKey(ValueKey('link-status-$id'));

String _statusText(WidgetTester t, String id) => t.widget<Text>(_status(id)).data!;

/// testWidgets с высоким экраном: длинные карточки целиком помещаются, кнопки доступны для tap.
void _tw(String name, Future<void> Function(WidgetTester t) body) => testWidgets(name, (t) async {
      t.view.physicalSize = const Size(800, 2000);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      await body(t);
    });

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('ворота по ready', () {
    _tw('ready == false: только экран привязки, приложение закрыто', (t) async {
      final b = FakeLinksBackend();
      await t.pumpWidget(_app(LinkGate(auth: await _auth(), links: _service(b), oauth: FakeLichessOAuth(), child: const Text('ПРИЛОЖЕНИЕ'))));
      await t.pumpAndSettle();
      expect(find.byType(LinkScreen), findsOneWidget);
      expect(find.text('ПРИЛОЖЕНИЕ'), findsNothing);
      expect(b.meCalls, 1);
    });

    _tw('ready == true: показывается приложение', (t) async {
      final b = FakeLinksBackend(links: [_hikaru]);
      await t.pumpWidget(_app(LinkGate(auth: await _auth(), links: _service(b), oauth: FakeLichessOAuth(), child: const Text('ПРИЛОЖЕНИЕ'))));
      await t.pumpAndSettle();
      expect(find.text('ПРИЛОЖЕНИЕ'), findsOneWidget);
      expect(find.byType(LinkScreen), findsNothing);
    });

    _tw('пока /me грузится, нет ни приложения, ни экрана привязки (без «мигания»)', (t) async {
      final b = FakeLinksBackend(links: [_hikaru])..meDelay = const Duration(milliseconds: 500);
      await t.pumpWidget(_app(LinkGate(auth: await _auth(), links: _service(b), oauth: FakeLichessOAuth(), child: const Text('ПРИЛОЖЕНИЕ'))));
      expect(find.text('ПРИЛОЖЕНИЕ'), findsNothing);
      expect(find.byType(LinkScreen), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      await t.pump(const Duration(milliseconds: 200));
      expect(find.text('ПРИЛОЖЕНИЕ'), findsNothing);
      expect(find.byType(LinkScreen), findsNothing);

      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      expect(find.text('ПРИЛОЖЕНИЕ'), findsOneWidget);
    });

    _tw('не готовый пользователь не видит приложение ни на кадр: экран привязки сразу после загрузки', (t) async {
      final b = FakeLinksBackend()..meDelay = const Duration(milliseconds: 300);
      await t.pumpWidget(_app(LinkGate(auth: await _auth(), links: _service(b), oauth: FakeLichessOAuth(), child: const Text('ПРИЛОЖЕНИЕ'))));
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 100));
        expect(find.text('ПРИЛОЖЕНИЕ'), findsNothing, reason: 'кадр $i');
      }
      await t.pumpAndSettle();
      expect(find.byType(LinkScreen), findsOneWidget);
    });

    _tw('ошибка загрузки /me: кнопка «Повторить», приложение закрыто; после успеха открывается', (t) async {
      final b = FakeLinksBackend(links: [_hikaru])..meErrors.add(const ApiNetworkException());
      await t.pumpWidget(_app(LinkGate(auth: await _auth(), links: _service(b), oauth: FakeLichessOAuth(), child: const Text('ПРИЛОЖЕНИЕ'))));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('link-retry')), findsOneWidget);
      expect(find.text('Нет связи с сервером. Проверьте интернет.'), findsOneWidget);
      expect(find.text('ПРИЛОЖЕНИЕ'), findsNothing);

      await t.tap(find.byKey(const ValueKey('link-retry')));
      await t.pumpAndSettle();
      expect(find.text('ПРИЛОЖЕНИЕ'), findsOneWidget);
    });

    _tw('вход выключен (Windows или сборка без ключей): ворота не показываются, /me не вызывается', (t) async {
      final b = FakeLinksBackend();
      await t.pumpWidget(_app(LinkGate(auth: await _auth(enabled: false), links: _service(b), oauth: FakeLichessOAuth(), child: const Text('ПРИЛОЖЕНИЕ'))));
      await t.pumpAndSettle();
      expect(find.text('ПРИЛОЖЕНИЕ'), findsOneWidget);
      expect(find.byType(LinkScreen), findsNothing);
      expect(b.meCalls, 0);
    });

    _tw('привязка Lichess в воротах открывает приложение', (t) async {
      final b = FakeLinksBackend();
      final oauth = FakeLichessOAuth();
      await t.pumpWidget(_app(LinkGate(auth: await _auth(), links: _service(b), oauth: oauth, child: const Text('ПРИЛОЖЕНИЕ'))));
      await t.pumpAndSettle();

      await t.tap(find.byKey(const ValueKey('lichess-sign-in')));
      await t.pumpAndSettle();
      expect(oauth.calls, 1);
      expect(b.receivedLichessTokens, [_secret]);
      expect(find.text('ПРИЛОЖЕНИЕ'), findsOneWidget);
    });

    _tw('пока человек привязывает аккаунт, приложение остаётся закрытым', (t) async {
      final b = FakeLinksBackend();
      await t.pumpWidget(_app(LinkGate(auth: await _auth(), links: _service(b), oauth: FakeLichessOAuth(), child: const Text('ПРИЛОЖЕНИЕ'))));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const ValueKey('chesscom-username')), 'hikaru');
      await t.tap(find.byKey(const ValueKey('chesscom-get-code')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('chesscom-code')), findsOneWidget);
      expect(find.text('ПРИЛОЖЕНИЕ'), findsNothing, reason: 'ник без подтверждения не принимается');
    });
  });

  group('состояния экрана привязки', () {
    Future<void> show(WidgetTester t, FakeLinksBackend b, {FakeLichessOAuth? oauth}) async {
      final s = _service(b);
      await s.refresh();
      await t.pumpWidget(_app(LinkScreen(links: s, oauth: oauth ?? FakeLichessOAuth())));
      await t.pumpAndSettle();
    }

    _tw('пусто: две карточки «не привязан», подсказка про хотя бы один аккаунт из required', (t) async {
      await show(t, FakeLinksBackend());
      expect(_statusText(t, 'lichess'), 'не привязан');
      expect(_statusText(t, 'chesscom'), 'не привязан');
      expect(find.byKey(const ValueKey('lichess-sign-in')), findsOneWidget);
      expect(find.byKey(const ValueKey('chesscom-username')), findsOneWidget);
      expect(find.textContaining('хотя бы один аккаунт'), findsOneWidget);
    });

    _tw('подсказка зависит от required', (t) async {
      await show(t, FakeLinksBackend(required: 'all'));
      expect(find.textContaining('хотя бы один аккаунт'), findsNothing);
      expect(find.text('Привяжите шахматный аккаунт, чтобы продолжить.'), findsOneWidget);
    });

    _tw('одна привязка (Lichess): «привязан (ник)», у chess.com «не привязан»', (t) async {
      await show(t, FakeLinksBackend(links: [_magnus]));
      expect(_statusText(t, 'lichess'), 'привязан (magnus)');
      expect(_statusText(t, 'chesscom'), 'не привязан');
      expect(find.byKey(const ValueKey('unlink-lichess')), findsOneWidget);
      expect(find.byKey(const ValueKey('lichess-sign-in')), findsNothing);
      expect(find.byKey(const ValueKey('chesscom-get-code')), findsOneWidget);
    });

    _tw('одна привязка (chess.com)', (t) async {
      await show(t, FakeLinksBackend(links: [_hikaru]));
      expect(_statusText(t, 'chesscom'), 'привязан (hikaru)');
      expect(_statusText(t, 'lichess'), 'не привязан');
      expect(find.byKey(const ValueKey('unlink-chesscom')), findsOneWidget);
      expect(find.byKey(const ValueKey('chesscom-username')), findsNothing);
    });

    _tw('две привязки: обе карточки «привязан», обе кнопки отвязки', (t) async {
      await show(t, FakeLinksBackend(links: [_hikaru, _magnus]));
      expect(_statusText(t, 'lichess'), 'привязан (magnus)');
      expect(_statusText(t, 'chesscom'), 'привязан (hikaru)');
      expect(find.byKey(const ValueKey('unlink-lichess')), findsOneWidget);
      expect(find.byKey(const ValueKey('unlink-chesscom')), findsOneWidget);
    });

    _tw('Lichess: окно закрыли, не ошибка и сервер не вызывается', (t) async {
      final b = FakeLinksBackend();
      final oauth = FakeLichessOAuth()..token = null;
      await show(t, b, oauth: oauth);
      await t.tap(find.byKey(const ValueKey('lichess-sign-in')));
      await t.pumpAndSettle();
      expect(oauth.calls, 1);
      expect(b.receivedLichessTokens, isEmpty);
      expect(find.byKey(const ValueKey('lichess-error')), findsNothing);
      expect(_statusText(t, 'lichess'), 'не привязан');
    });

    _tw('Lichess: сбой входа показывает текст, кнопка снова доступна', (t) async {
      final oauth = FakeLichessOAuth()..error = const LinkFailure('Не удалось войти через Lichess.');
      await show(t, FakeLinksBackend(), oauth: oauth);
      await t.tap(find.byKey(const ValueKey('lichess-sign-in')));
      await t.pumpAndSettle();
      expect(find.text('Не удалось войти через Lichess.'), findsOneWidget);
      expect(t.widget<FilledButton>(find.byKey(const ValueKey('lichess-sign-in'))).onPressed, isNotNull);
    });

    _tw('chess.com: ник → код с кнопкой копирования и инструкцией про Location', (t) async {
      String? copied;
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
        return null;
      });
      addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

      final b = FakeLinksBackend();
      await show(t, b);
      await t.enterText(find.byKey(const ValueKey('chesscom-username')), 'hikaru');
      await t.tap(find.byKey(const ValueKey('chesscom-get-code')));
      await t.pumpAndSettle();

      expect(b.challengeCalls, 1);
      expect(find.byKey(const ValueKey('chesscom-code')), findsOneWidget);
      expect(find.text('CODE-123'), findsOneWidget);
      expect(find.textContaining('поле Location'), findsOneWidget);
      expect(find.byKey(const ValueKey('chesscom-verify')), findsOneWidget);

      await t.tap(find.byKey(const ValueKey('chesscom-copy')));
      await t.pump();
      expect(copied, 'CODE-123');
      await t.pumpAndSettle(const Duration(seconds: 3));
    });

    _tw('chess.com: пустой ник не отправляется', (t) async {
      final b = FakeLinksBackend();
      await show(t, b);
      await t.tap(find.byKey(const ValueKey('chesscom-get-code')));
      await t.pumpAndSettle();
      expect(b.challengeCalls, 0);
      expect(find.text('Введите ник на chess.com.'), findsOneWidget);
    });

    _tw('chess.com: code_not_found не фатален, код остаётся, повтор через минуту проходит', (t) async {
      final b = FakeLinksBackend()..codeInProfile = false;
      await show(t, b);
      await t.enterText(find.byKey(const ValueKey('chesscom-username')), 'hikaru');
      await t.tap(find.byKey(const ValueKey('chesscom-get-code')));
      await t.pumpAndSettle();

      await t.tap(find.byKey(const ValueKey('chesscom-verify')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('chesscom-error')), findsOneWidget);
      expect(find.textContaining('через минуту'), findsOneWidget);
      expect(find.text('CODE-123'), findsOneWidget, reason: 'код не пропал');
      expect(t.widget<FilledButton>(find.byKey(const ValueKey('chesscom-verify'))).onPressed, isNotNull);
      expect(_statusText(t, 'chesscom'), 'не привязан');

      b.codeInProfile = true;
      await t.tap(find.byKey(const ValueKey('chesscom-verify')));
      await t.pumpAndSettle();
      expect(_statusText(t, 'chesscom'), 'привязан (hikaru)');
      expect(find.byKey(const ValueKey('chesscom-reminder')), findsOneWidget);
      expect(find.textContaining('можно удалить'), findsWidgets);
      await t.pumpAndSettle(const Duration(seconds: 10));
    });

    _tw('chess.com: смена ника после выдачи кода сбрасывает код', (t) async {
      await show(t, FakeLinksBackend());
      await t.enterText(find.byKey(const ValueKey('chesscom-username')), 'hikaru');
      await t.tap(find.byKey(const ValueKey('chesscom-get-code')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('chesscom-code')), findsOneWidget);
      await t.enterText(find.byKey(const ValueKey('chesscom-username')), 'other');
      await t.pump();
      expect(find.byKey(const ValueKey('chesscom-code')), findsNothing);
      expect(find.byKey(const ValueKey('chesscom-get-code')), findsOneWidget);
    });

    final cases = <String, (Object, String)>{
      'link_conflict': (const ApiException(409, 'link_conflict', ''), 'уже привязан к другому пользователю'),
      'provider_already_linked': (const ApiException(409, 'provider_already_linked', ''), 'отвяжите его'),
      'player_not_found': (const ApiException(404, 'player_not_found', ''), 'Игрока с таким ником на chess.com нет'),
      'link_locked': (const ApiException(423, 'link_locked', '', retryAfterSec: 2 * 86400), 'через 2 дня'),
      'rate_limited': (const ApiException(429, 'rate_limited', '', retryAfterSec: 9), 'через 9 сек'),
      'upstream_unavailable': (const ApiException(502, 'upstream_unavailable', ''), 'chess.com сейчас не отвечает'),
      'network': (const ApiNetworkException(), 'Нет связи с сервером'),
      'timeout': (const ApiNetworkException(timeout: true), 'слишком долго'),
    };
    for (final e in cases.entries) {
      _tw('ошибка при выдаче кода: ${e.key}', (t) async {
        final b = FakeLinksBackend()..challengeError = e.value.$1;
        await show(t, b);
        await t.enterText(find.byKey(const ValueKey('chesscom-username')), 'hikaru');
        await t.tap(find.byKey(const ValueKey('chesscom-get-code')));
        await t.pumpAndSettle();
        expect(find.byKey(const ValueKey('chesscom-error')), findsOneWidget);
        expect(find.textContaining(e.value.$2, findRichText: true), findsOneWidget);
        expect(find.byKey(const ValueKey('chesscom-code')), findsNothing);
        expect(t.widget<FilledButton>(find.byKey(const ValueKey('chesscom-get-code'))).onPressed, isNotNull);
      });
    }

    _tw('ошибки Lichess: link_conflict и provider_already_linked', (t) async {
      final b = FakeLinksBackend()..lichessError = const ApiException(409, 'link_conflict', '');
      await show(t, b);
      await t.tap(find.byKey(const ValueKey('lichess-sign-in')));
      await t.pumpAndSettle();
      expect(find.textContaining('уже привязан к другому пользователю'), findsOneWidget);

      b.lichessError = const ApiException(409, 'provider_already_linked', '');
      await t.tap(find.byKey(const ValueKey('lichess-sign-in')));
      await t.pumpAndSettle();
      expect(find.textContaining('отвяжите его'), findsOneWidget);
    });
  });

  group('отвязка', () {
    late GlobalKey<NavigatorState> nav;
    setUp(() => nav = GlobalKey<NavigatorState>());

    Future<void> open(WidgetTester t, FakeLinksBackend b) async {
      final s = _service(b);
      await s.refresh();
      await t.pumpWidget(_app(const Text('ПРОФИЛЬ'), navKey: nav));
      nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => LinkScreen(links: s, oauth: FakeLichessOAuth(), managing: true)));
      await t.pumpAndSettle();
    }

    _tw('подтверждение с текстом про раз в 30 дней; отмена ничего не делает', (t) async {
      final b = FakeLinksBackend(links: [_hikaru, _magnus]);
      await open(t, b);
      await t.tap(find.byKey(const ValueKey('unlink-chesscom')));
      await t.pumpAndSettle();
      expect(find.textContaining('раза в 30 дней'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('unlink-cancel')));
      await t.pumpAndSettle();
      expect(b.unlinkCalls, 0);
      expect(_statusText(t, 'chesscom'), 'привязан (hikaru)');
    });

    _tw('отвязка одного из двух: экран остаётся, карточка «не привязан»', (t) async {
      final b = FakeLinksBackend(links: [_hikaru, _magnus]);
      await open(t, b);
      await t.tap(find.byKey(const ValueKey('unlink-chesscom')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('unlink-confirm')));
      await t.pumpAndSettle();
      expect(b.unlinkCalls, 1);
      expect(find.byType(LinkScreen), findsOneWidget);
      expect(_statusText(t, 'chesscom'), 'не привязан');
      expect(_statusText(t, 'lichess'), 'привязан (magnus)');
    });

    _tw('отвязка единственного: предупреждение, экран закрывается (ворота снова закрыты)', (t) async {
      final b = FakeLinksBackend(links: [_hikaru]);
      await open(t, b);
      await t.tap(find.byKey(const ValueKey('unlink-chesscom')));
      await t.pumpAndSettle();
      expect(find.textContaining('единственный аккаунт'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('unlink-confirm')));
      await t.pumpAndSettle();
      expect(find.byType(LinkScreen), findsNothing);
      expect(find.text('ПРОФИЛЬ'), findsOneWidget);
    });

    _tw('link_locked при отвязке: текст с днями, привязка остаётся', (t) async {
      final b = FakeLinksBackend(links: [_hikaru, _magnus])
        ..unlinkError = const ApiException(423, 'link_locked', '', retryAfterSec: 12 * 86400);
      await open(t, b);
      await t.tap(find.byKey(const ValueKey('unlink-lichess')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('unlink-confirm')));
      await t.pumpAndSettle();
      expect(find.textContaining('через 12 дней'), findsOneWidget);
      expect(_statusText(t, 'lichess'), 'привязан (magnus)');
    });
  });

  group('токен Lichess не утекает через интерфейс', () {
    _tw('успех и ошибка: токена нет ни в тексте экрана, ни в SharedPreferences', (t) async {
      final b = FakeLinksBackend();
      final s = _service(b);
      await s.refresh();
      final oauth = FakeLichessOAuth();
      await t.pumpWidget(_app(LinkScreen(links: s, oauth: oauth)));
      await t.pumpAndSettle();

      b.lichessError = const ApiException(502, 'upstream_unavailable', '');
      await t.tap(find.byKey(const ValueKey('lichess-sign-in')));
      await t.pumpAndSettle();
      expect(find.textContaining(_secret, findRichText: true), findsNothing);

      b.lichessError = null;
      await t.tap(find.byKey(const ValueKey('lichess-sign-in')));
      await t.pumpAndSettle();
      expect(b.receivedLichessTokens, [_secret, _secret]);
      expect(find.textContaining(_secret, findRichText: true), findsNothing);

      final prefs = await SharedPreferences.getInstance();
      for (final k in prefs.getKeys()) {
        expect('$k=${prefs.get(k)}', isNot(contains(_secret)));
      }
    });
  });

  group('профиль: активный аккаунт', () {
    _tw('при двух привязках есть переключатель, выбор меняет активный', (t) async {
      final s = _service(FakeLinksBackend(links: [_hikaru, _magnus]));
      await s.refresh();
      await t.pumpWidget(_app(Scaffold(body: LinkedAccountsBlock(links: s))));
      await t.pumpAndSettle();
      expect(s.active?.stored, 'hikaru');
      await t.tap(find.byKey(const ValueKey('active-chip-lichess')));
      await t.pumpAndSettle();
      expect(s.active?.stored, 'lichess:magnus');
    });

    _tw('при одной привязке переключателя нет', (t) async {
      final s = _service(FakeLinksBackend(links: [_hikaru]));
      await s.refresh();
      await t.pumpWidget(_app(Scaffold(body: LinkedAccountsBlock(links: s))));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('active-chip-chesscom')), findsNothing);
      expect(find.text('@hikaru на chess.com'), findsOneWidget);
    });
  });

  group('AppRoot: ники только из привязок', () {
    _tw('старый chesscom_username игнорируется, берётся привязанный аккаунт', (t) async {
      SharedPreferences.setMockInitialValues({'chesscom_username': 'olduser'});
      final s = _service(FakeLinksBackend(links: [_magnus]));
      await s.refresh();
      await t.pumpWidget(_app(AppRoot(auth: await _auth(), links: s, shellBuilder: (a) => Text('ОБОЛОЧКА ${a.stored}'))));
      await t.pumpAndSettle();
      expect(find.text('ОБОЛОЧКА lichess:magnus'), findsOneWidget);
      expect(find.textContaining('olduser'), findsNothing);
      expect(find.byType(WelcomeScreen), findsNothing);
    });

    _tw('смена активного аккаунта пересобирает оболочку для другого ника', (t) async {
      final s = _service(FakeLinksBackend(links: [_hikaru, _magnus]));
      await s.refresh();
      await t.pumpWidget(_app(AppRoot(auth: await _auth(), links: s, shellBuilder: (a) => Text('ОБОЛОЧКА ${a.stored}'))));
      await t.pumpAndSettle();
      expect(find.text('ОБОЛОЧКА hikaru'), findsOneWidget);
      await s.setActive(const Account(GameSource.lichess, 'magnus'));
      await t.pumpAndSettle();
      expect(find.text('ОБОЛОЧКА lichess:magnus'), findsOneWidget);
    });

    _tw('вход выключен: поведение прежнее, ручной ввод ника (WelcomeScreen), привязки не трогаются', (t) async {
      final b = FakeLinksBackend();
      await t.pumpWidget(_app(AppRoot(auth: await _auth(enabled: false), links: _service(b))));
      await t.pumpAndSettle();
      expect(find.byType(WelcomeScreen), findsOneWidget);
      expect(b.meCalls, 0);
    });
  });
}
