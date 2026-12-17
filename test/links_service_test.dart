import 'package:chess_analyzer/api_error.dart';
import 'package:chess_analyzer/entitlement.dart';
import 'package:chess_analyzer/game_source.dart';
import 'package:chess_analyzer/lichess_oauth.dart' show LinkFailure;
import 'package:chess_analyzer/links_backend.dart';
import 'package:chess_analyzer/links_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_links_backend.dart';

const _magnus = ChessLink(GameSource.lichess, 'magnus');
const _hikaru = ChessLink(GameSource.chesscom, 'hikaru');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeLinksBackend backend;
  var invalidated = 0;
  String? token;

  LinksService make() => LinksService(
        backend: backend,
        accessToken: () async => token,
        invalidateAccessToken: () => invalidated++,
      );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    backend = FakeLinksBackend();
    invalidated = 0;
    token = 'access-1';
  });

  group('загрузка /me', () {
    test('пусто: не готов, аккаунтов нет, активного нет', () async {
      final s = make();
      await s.refresh();
      expect(s.phase, LinksPhase.loaded);
      expect(s.isReady, isFalse);
      expect(s.accounts, isEmpty);
      expect(s.active, isNull);
      expect(backend.bearers, ['access-1']);
    });

    test('одна привязка: готов, она же активная', () async {
      backend.links = [_hikaru];
      final s = make();
      await s.refresh();
      expect(s.isReady, isTrue);
      expect(s.active?.stored, 'hikaru');
      expect(s.active?.source, GameSource.chesscom);
    });

    test('две привязки: активный по умолчанию первый, выбор запоминается и переживает новый запуск', () async {
      backend.links = [_hikaru, _magnus];
      final s = make();
      await s.refresh();
      expect(s.accounts.map((a) => a.stored), ['hikaru', 'lichess:magnus']);
      expect(s.active?.stored, 'hikaru');

      await s.setActive(const Account(GameSource.lichess, 'magnus'));
      expect(s.active?.stored, 'lichess:magnus');

      final again = make();
      await again.refresh();
      expect(again.active?.stored, 'lichess:magnus');
    });

    test('сохранённый активный, которого больше нет в привязках, заменяется на привязанный', () async {
      SharedPreferences.setMockInitialValues({'active_chess_account': 'lichess:gone'});
      backend.links = [_hikaru];
      final s = make();
      await s.refresh();
      expect(s.active?.stored, 'hikaru');
    });

    test('setActive принимает только привязанный аккаунт', () async {
      backend.links = [_hikaru];
      final s = make();
      await s.refresh();
      await s.setActive(const Account(GameSource.chesscom, 'stranger'));
      expect(s.active?.stored, 'hikaru');
    });

    test('старый ник из SharedPreferences (chesscom_username) игнорируется и не переносится', () async {
      SharedPreferences.setMockInitialValues({'chesscom_username': 'olduser'});
      final s = make();
      await s.refresh();
      expect(s.accounts, isEmpty);
      expect(s.active, isNull);
      expect(s.isReady, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('active_chess_account'), isNull);
    });

    test('plan из /me уходит в onPlan и включает ServerProAccess только для "pro"', () async {
      final access = ServerProAccess();
      final s = make()..onPlan = access.applyPlan;
      backend.links = [_hikaru];
      await s.refresh();
      expect(access.isPro, isFalse);

      backend.plan = 'pro';
      final events = <bool>[];
      access.changes.listen(events.add);
      await s.refresh();
      expect(access.isPro, isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(events, [true]);
    });

    test('сеть недоступна: failed без данных; после успеха данные есть; позже сбой данные не стирает', () async {
      backend.meErrors.add(const ApiNetworkException());
      final s = make();
      await s.refresh();
      expect(s.phase, LinksPhase.failed);
      expect(s.me, isNull);
      expect(s.error, isA<ApiNetworkException>());

      backend.links = [_hikaru];
      await s.refresh();
      expect(s.phase, LinksPhase.loaded);
      expect(s.isReady, isTrue);

      backend.meErrors.add(const ApiNetworkException());
      await s.refresh();
      expect(s.phase, LinksPhase.loaded, reason: 'старые данные остаются');
      expect(s.isReady, isTrue);
    });

    test('401 unauthorized: токен обновляется, запрос повторяется один раз', () async {
      backend.meErrors.add(const ApiException(401, 'unauthorized', ''));
      backend.links = [_hikaru];
      final s = make();
      await s.refresh();
      expect(invalidated, 1);
      expect(backend.meCalls, 2);
      expect(s.isReady, isTrue);
    });

    test('повторный 401 не зацикливается', () async {
      backend.meErrors
        ..add(const ApiException(401, 'unauthorized', ''))
        ..add(const ApiException(401, 'unauthorized', ''));
      final s = make();
      await s.refresh();
      expect(backend.meCalls, 2);
      expect(s.phase, LinksPhase.failed);
    });

    test('выход (токена нет): запрос не уходит, состояние failed', () async {
      token = null;
      final s = make();
      await s.refresh();
      expect(backend.meCalls, 0);
      expect(s.phase, LinksPhase.failed);
    });

    test('смена пользователя сбрасывает данные, а запоздавший ответ прежнего пользователя отбрасывается', () async {
      backend.links = [_hikaru];
      backend.meDelay = const Duration(milliseconds: 20);
      final s = make()..bindUser('u1');
      final pending = s.refresh();
      s.bindUser('u2'); // пока шёл запрос, вошёл другой человек
      await pending;
      expect(s.me, isNull);
      expect(s.active, isNull);
      expect(s.phase, LinksPhase.idle);
    });
  });

  group('привязка и отвязка', () {
    test('Lichess: токен уходит на сервер один раз, потом читается /me и аккаунт готов', () async {
      final s = make();
      await s.refresh();
      await s.linkLichess('tok-abc');
      expect(backend.receivedLichessTokens, ['tok-abc']);
      expect(s.isReady, isTrue);
      expect(s.active?.stored, 'lichess:magnus');
    });

    test('chess.com: challenge, затем verify; ник без verify не привязывается', () async {
      final s = make();
      await s.refresh();
      final c = await s.startChesscom('  Hikaru ');
      expect(c.code, 'CODE-123');
      expect(s.isReady, isFalse, reason: 'пока нет verify, привязки нет');

      backend.codeInProfile = false;
      await expectLater(s.verifyChesscom('Hikaru'), throwsA(isA<ApiException>().having((e) => e.code, 'code', 'code_not_found')));
      expect(s.isReady, isFalse);

      backend.codeInProfile = true;
      await s.verifyChesscom('Hikaru');
      expect(s.isReady, isTrue);
      expect(s.active?.stored, 'Hikaru');
    });

    test('отвязка единственного аккаунта: снова не готов', () async {
      backend.links = [_hikaru];
      final s = make();
      await s.refresh();
      await s.unlink(GameSource.chesscom);
      expect(s.isReady, isFalse);
      expect(s.active, isNull);
    });

    test('отвязка одного из двух: второй становится активным', () async {
      backend.links = [_hikaru, _magnus];
      final s = make();
      await s.refresh();
      await s.unlink(GameSource.chesscom);
      expect(s.isReady, isTrue);
      expect(s.active?.stored, 'lichess:magnus');
    });

    test('ошибка отвязки (link_locked) пробрасывается, привязка остаётся', () async {
      backend.links = [_hikaru];
      backend.unlinkError = const ApiException(423, 'link_locked', '', retryAfterSec: 3 * 86400);
      final s = make();
      await s.refresh();
      await expectLater(s.unlink(GameSource.chesscom), throwsA(isA<ApiException>()));
      expect(s.isReady, isTrue);
    });

    test('после привязки /me не прочитался: состояние failed, ready не угадывается', () async {
      final s = make();
      await s.refresh();
      backend.meErrors.add(const ApiNetworkException());
      await s.linkLichess('tok');
      expect(s.phase, LinksPhase.failed);
      expect(s.isReady, isFalse);
      await s.refresh();
      expect(s.isReady, isTrue);
    });
  });

  group('токен Lichess не утекает', () {
    const secret = 'lichess-secret-token-9f3a';

    test('ни в SharedPreferences, ни в debugPrint, ни в тексте ошибок', () async {
      final printed = <String>[];
      final old = debugPrint;
      debugPrint = (String? m, {int? wrapWidth}) => printed.add(m ?? '');
      addTearDown(() => debugPrint = old);

      final s = make();
      await s.refresh();
      await s.linkLichess(secret);
      expect(backend.receivedLichessTokens, [secret]);

      // ошибка сервера при повторной привязке
      final s2 = make();
      await s2.refresh();
      Object? caught;
      try {
        await s2.linkLichess(secret);
      } catch (e) {
        caught = e;
      }
      expect(caught, isA<ApiException>());
      expect(caught.toString(), isNot(contains(secret)));
      expect(linkErrorMessage(caught!, provider: GameSource.lichess), isNot(contains(secret)));

      final prefs = await SharedPreferences.getInstance();
      for (final k in prefs.getKeys()) {
        expect('$k=${prefs.get(k)}', isNot(contains(secret)));
      }
      expect(printed.join('\n'), isNot(contains(secret)));
      expect(s.toString(), isNot(contains(secret)));
      expect(s.me.toString(), isNot(contains(secret)));
    });
  });

  group('тексты ошибок', () {
    String m(Object e, {GameSource? p}) => linkErrorMessage(e, provider: p);

    test('link_conflict', () {
      expect(m(const ApiException(409, 'link_conflict', '')), 'Этот аккаунт уже привязан к другому пользователю.');
    });

    test('provider_already_linked', () {
      expect(m(const ApiException(409, 'provider_already_linked', '')), contains('Сначала отвяжите'));
    });

    test('code_not_found: про минуту, не фатальна', () {
      const e = ApiException(422, 'code_not_found', '');
      expect(m(e), contains('через минуту'));
      expect(isSoftLinkError(e), isTrue);
      expect(isSoftLinkError(const ApiException(404, 'player_not_found', '')), isFalse);
    });

    test('player_not_found называет платформу', () {
      const e = ApiException(404, 'player_not_found', '');
      expect(m(e, p: GameSource.chesscom), contains('chess.com'));
      expect(m(e, p: GameSource.lichess), contains('Lichess'));
    });

    test('link_locked: retry_after в секундах показывается в днях', () {
      ApiException e(int sec) => ApiException(423, 'link_locked', '', retryAfterSec: sec);
      expect(m(e(30 * 86400)), contains('через 30 дней'));
      expect(m(e(86400 + 1)), contains('через 2 дня'));
      expect(m(e(21 * 86400)), contains('через 21 день'));
      expect(m(e(5 * 86400)), contains('через 5 дней'));
      expect(m(e(3600)), contains('через 1 день'));
      expect(m(const ApiException(423, 'link_locked', '')), contains('раза в 30 дней'));
    });

    test('rate_limited, upstream_unavailable, сеть, таймаут, LinkFailure, неизвестный код', () {
      expect(m(const ApiException(429, 'rate_limited', '', retryAfterSec: 7)), contains('7 сек'));
      expect(m(const ApiException(429, 'rate_limited', '')), contains('Слишком много'));
      expect(m(const ApiException(502, 'upstream_unavailable', ''), p: GameSource.lichess), contains('Lichess'));
      expect(m(const ApiNetworkException()), contains('Нет связи'));
      expect(m(const ApiNetworkException(timeout: true)), contains('долго'));
      expect(m(const LinkFailure('Свой текст')), 'Свой текст');
      expect(m(const ApiException(500, 'weird', 'Текст сервера')), 'Текст сервера');
      expect(m(const ApiException(500, 'weird', '')), contains('Не удалось'));
    });
  });

  group('разбор ответов сервера', () {
    test('MeInfo: ready обязателен, неизвестные платформы пропускаются', () {
      final me = MeInfo.fromJson({
        'id': 'u',
        'ready': true,
        'required': 'any',
        'plan': 'free',
        'links': [
          {'provider': 'lichess', 'username': 'magnus'},
          {'provider': 'chesscom', 'username': 'hikaru'},
          {'provider': 'unknown', 'username': 'x'},
        ],
      });
      expect(me.links, [_magnus, _hikaru]);
      expect(() => MeInfo.fromJson({'links': []}), throwsFormatException);
    });

    test('expires_at: строка ISO и число секунд', () {
      expect(ChesscomChallenge.fromJson({'code': 'A', 'expires_at': '2026-12-17T12:00:00Z'}).expiresAt, DateTime.utc(2026, 12, 17, 12));
      expect(ChesscomChallenge.fromJson({'code': 'A', 'expires_at': 1781697600}).expiresAt, isNotNull);
      expect(() => ChesscomChallenge.fromJson({'expires_at': 1}), throwsFormatException);
    });
  });
}
