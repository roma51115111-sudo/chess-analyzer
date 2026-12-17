import 'package:chess_analyzer/chesscom_api.dart';
import 'package:chess_analyzer/mistake_event.dart';
import 'package:chess_analyzer/stats.dart';
import 'package:chess_analyzer/weakness_profile.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_summaries.dart';

// ---------- конструкторы для ручных сценариев ----------

String _url(int i) => 'https://www.chess.com/game/live/t$i';

MistakeEvent _ev(
  int i, {
  int ply = 20,
  int cls = 5,
  double loss = 10,
  MistakeMotif motif = MistakeMotif.hangingPiece,
  bool tt = false,
  bool missedWin = false,
  String tc = 'blitz',
  bool white = true,
}) =>
    MistakeEvent(
      gameUrl: _url(i),
      ply: ply,
      moveNo: ply ~/ 2 + 1,
      phase: phaseOfPly(ply),
      cls: cls,
      loss: loss,
      winPctBefore: 50,
      winPctAfter: 50 - loss,
      timeTrouble: tt,
      motif: motif,
      missedWin: missedWin,
      timeClass: tc,
      userIsWhite: white,
    );

FakeGame _g(
  int i, {
  List<MistakeEvent> events = const [],
  int moves = 40,
  bool white = true,
  String tc = 'blitz',
  String outcome = 'win',
  String fam = 'Italian-Game-Giuoco-Piano',
  bool hasClocks = true,
  int tm = 0,
  bool winning = false,
  bool converted = false,
  double? es,
  double acc = 80,
}) {
  final info = GameInfo(
    pgn: '[ECOUrl "https://www.chess.com/openings/$fam"]\n\n1. e4 e5 *',
    url: _url(i),
    timeClass: tc,
    date: DateTime(2026, 1, 1).add(Duration(hours: i)),
    userIsWhite: white,
    opponent: 'x',
    userRating: 1500,
    opponentRating: 1500,
    outcome: outcome,
    baseSeconds: 180,
    incrementSeconds: 0,
  );
  final summary = GameSummary(
    inaccuracies: events.where((e) => e.cls == 4).length,
    mistakes: events.where((e) => e.cls == 5).length,
    blunders: events.where((e) => e.cls == 6).length,
    brilliants: 0,
    moves: moves,
    accuracy: acc,
    phaseErrors: [for (var p = 0; p < 3; p++) events.where((e) => e.phase == p).length],
    events: events,
    wasWinning: winning,
    resultConverted: converted,
    endgameReached: es != null,
    timeTroubleMoves: tm,
    hasClocks: hasClocks,
    endgameStartWinPct: es,
  );
  return FakeGame(info, summary);
}

Future<WeaknessProfile> _profile(List<FakeGame> games, {String? timeClass}) async {
  final store = await storeWith(games);
  return WeaknessProfile.build([for (final g in games) g.info], store, timeClass: timeClass);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('покрытие и пороги', () {
    test('0 партий: все инсайты needMoreData, топа нет', () async {
      final p = await _profile(fakeSummaries(0).toList());
      expect(p.coverage.selected, 0);
      expect(p.coverage.analyzed, 0);
      expect(p.coverage.needMore, kMinAnalyzedGames);
      expect(p.all.length, 8);
      expect(p.all.every((i) => i.status == InsightStatus.needMoreData), isTrue);
      expect(p.top, isEmpty);
      expect(p.main, isNull);
    });

    test('5 партий: needMoreData, нужно ещё 10', () async {
      final p = await _profile(fakeSummaries(5));
      expect(p.coverage.analyzed, 5);
      expect(p.coverage.needMore, 10);
      expect(p.all.every((i) => i.status == InsightStatus.needMoreData), isTrue);
      expect(p.byKind(InsightKind.phases)!.missingGames, greaterThanOrEqualTo(10));
    });

    test('14 партий — мало, 15 — достаточно (ровно на границе)', () async {
      List<FakeGame> mk(int n) => [
            for (var i = 0; i < n; i++) _g(i, events: [_ev(i, ply: 20), _ev(i, ply: 22)]),
          ];
      final p14 = await _profile(mk(14));
      expect(p14.byKind(InsightKind.phases)!.status, InsightStatus.needMoreData);
      final p15 = await _profile(mk(15));
      expect(p15.byKind(InsightKind.phases)!.status, InsightStatus.ok);
      expect(p15.coverage.needMore, 0);
    });

    test('7 событий — мало, 8 — достаточно', () async {
      List<FakeGame> mk(int errors) => [
            for (var i = 0; i < 15; i++) _g(i, events: i < errors ? [_ev(i)] : const []),
          ];
      expect((await _profile(mk(7))).byKind(InsightKind.phases)!.status, InsightStatus.needMoreData);
      expect((await _profile(mk(8))).byKind(InsightKind.phases)!.status, InsightStatus.ok);
    });

    test('неточности (cls 4) в инсайты не входят', () async {
      final games = [
        for (var i = 0; i < 15; i++) _g(i, events: [_ev(i, cls: 4), if (i < 7) _ev(i)]),
      ];
      final p = await _profile(games);
      expect(p.coverage.errors, 7);
      expect(p.byKind(InsightKind.phases)!.status, InsightStatus.needMoreData);
    });

    test('партии без разбора v2 и старые записи не учитываются', () async {
      final games = [for (var i = 0; i < 15; i++) _g(i, events: [_ev(i), _ev(i, ply: 22)])];
      final store = await storeWith(games.take(10));
      final extra = _g(99); // нет в хранилище
      final p = WeaknessProfile.build([for (final g in games) g.info, extra.info], store);
      expect(p.coverage.selected, 16);
      expect(p.coverage.analyzed, 10);
      expect(p.coverage.needMore, 5);
    });
  });

  group('1. цейтнот', () {
    // 15 партий по 40 ходов (600 ходов), по 2 ошибки (30), из них ttErrors в цейтноте
    Future<Insight> run(int ttErrors, int tmTotal, {bool clocks = true}) async {
      var left = tmTotal;
      final games = <FakeGame>[];
      for (var i = 0; i < 15; i++) {
        final tm = left.clamp(0, 40).toInt();
        left -= tm;
        games.add(_g(i,
            hasClocks: clocks,
            tm: clocks ? tm : 0,
            events: [_ev(i, tt: clocks && i < ttErrors), _ev(i, ply: 22)]));
      }
      return (await _profile(games)).byKind(InsightKind.timeTrouble)!;
    }

    test('5 из 30 ошибок при 66 из 600 ходов в цейтноте: 0,1667 >= 1,5 × 0,11 — слабость', () async {
      final i = await run(5, 66);
      expect(i.status, InsightStatus.ok);
      expect(i.numerator, 5);
      expect(i.denominator, 30);
      expect(i.valueRu, '5 из 30');
      expect(i.baseline, closeTo(66 / 600, 1e-12));
      expect(i.impactPerGame, closeTo(5 * 10 / 15, 1e-12));
      expect(i.trainingFilter!.timeTrouble, isTrue);
      expect(i.textRu, contains('11%'));
    });

    test('при 67 из 600: 0,1667 < 1,5 × 0,11167 — не слабость', () async {
      final i = await run(5, 67);
      expect(i.status, InsightStatus.unavailable);
      expect(i.numerator, 5);
      expect(i.denominator, 30);
    });

    test('4 ошибки в цейтноте — ниже порога 5', () async {
      expect((await run(4, 0)).status, InsightStatus.unavailable);
    });

    test('нет часов у большинства партий: инсайт не строится, видно в coverage', () async {
      final games = [
        for (var i = 0; i < 20; i++) _g(i, hasClocks: i < 9, events: [_ev(i), _ev(i, ply: 22)]),
      ];
      final p = await _profile(games);
      expect(p.coverage.withoutClocks, 11);
      final t = p.byKind(InsightKind.timeTrouble)!;
      expect(t.status, InsightStatus.unavailable);
      expect(t.textRu, contains('11 из 20'));
    });

    test('ровно половина без часов — ещё строится, считаются только партии с часами', () async {
      final games = [
        for (var i = 0; i < 16; i++)
          _g(i, hasClocks: i < 8, tm: i < 8 ? 10 : 0, events: [_ev(i, tt: i < 5), _ev(i, ply: 22)]),
      ];
      final t = (await _profile(games)).byKind(InsightKind.timeTrouble)!;
      expect(t.denominator, 16); // 8 партий × 2 ошибки
      expect(t.numerator, 5);
      expect(t.baseline, closeTo(80 / 320, 1e-12));
    });

    test('fakeSummaries без часов', () async {
      final p = await _profile(fakeSummaries(30, withClocks: false));
      expect(p.coverage.withoutClocks, 30);
      expect(p.byKind(InsightKind.timeTrouble)!.status, InsightStatus.unavailable);
    });
  });

  group('2. мотивы', () {
    List<FakeGame> mk(List<MistakeMotif> motifs) => [
          for (var i = 0; i < 15; i++) _g(i, events: i < motifs.length ? [_ev(i, motif: motifs[i])] : const []),
        ];
    const h = MistakeMotif.hangingPiece, f = MistakeMotif.fork, pn = MistakeMotif.pin, u = MistakeMotif.unknown;

    test('ручной подсчёт: 6 зевков, 3 вилки, 2 связки, 1 неизвестно — 6 из 12', () async {
      final p = await _profile(mk([h, h, h, h, h, h, f, f, f, pn, pn, u]));
      final m = p.byKind(InsightKind.motifs)!;
      expect(m.status, InsightStatus.ok);
      expect(m.numerator, 6);
      expect(m.denominator, 12);
      expect(m.valueRu, '6 из 12');
      expect(m.bars.length, 3);
      expect(m.bars.map((b) => b.valueRu).toList(), ['6 из 12', '3 из 12', '2 из 12']);
      expect(m.impactPerGame, closeTo(6 * 10 / 15, 1e-12)); // только главный мотив
      expect(m.trainingFilter!.motif, h);
      expect(p.coverage.motifsUnreliable, isFalse);
    });

    test('unknown ровно 50% — мотивы ещё показываются, 7 из 12 — нет', () async {
      final half = await _profile(mk([h, h, h, h, h, h, u, u, u, u, u, u]));
      expect(half.coverage.motifsUnreliable, isFalse);
      expect(half.byKind(InsightKind.motifs)!.status, InsightStatus.ok);

      final bad = await _profile(mk([h, h, h, h, h, u, u, u, u, u, u, u]));
      expect(bad.coverage.motifsUnreliable, isTrue);
      final m = bad.byKind(InsightKind.motifs)!;
      expect(m.status, InsightStatus.unavailable);
      expect(m.valueRu, isEmpty);
      expect(m.textRu, contains('7 из 12'));
    });

    test('kingSafety не показывается, но остаётся в знаменателе', () async {
      final p = await _profile(mk([MistakeMotif.kingSafety, MistakeMotif.kingSafety, h, h, h, f, f, pn, pn, pn]));
      final m = p.byKind(InsightKind.motifs)!;
      expect(m.denominator, 10);
      expect(m.bars.map((b) => b.label).any((l) => l.toLowerCase().contains('king')), isFalse);
      expect(m.bars.length, 3);
    });

    test('fakeSummaries с unknown > 50%', () async {
      final games = fakeSummaries(30, unknownShare: 0.8);
      final all = games.expand((g) => g.summary.events).where((e) => e.cls >= 5).toList();
      final unknown = all.where((e) => e.motif == MistakeMotif.unknown).length;
      expect(unknown / all.length, greaterThan(0.5)); // предусловие теста
      final p = await _profile(games);
      expect(p.coverage.motifsUnreliable, isTrue);
      expect(p.byKind(InsightKind.motifs)!.status, InsightStatus.unavailable);
    });
  });

  group('3. фазы', () {
    test('ручной подсчёт: 3 / 6 / 6 ошибок на 150 / 300 / 150 ходов -> эндшпиль 4,0', () async {
      final plies = [4, 4, 4, ...List.filled(6, 20), ...List.filled(6, 62)];
      final games = [for (var i = 0; i < 15; i++) _g(i, events: [_ev(i, ply: plies[i])])];
      final i = (await _profile(games)).byKind(InsightKind.phases)!;
      expect(phaseMoves(40), [10, 20, 10]);
      expect(i.status, InsightStatus.ok);
      expect(i.numerator, 6);
      expect(i.denominator, 150);
      expect(i.valueRu, '4,0 на 100 ходов');
      expect(i.baseline, closeTo(2.5, 1e-12));
      expect(i.impactPerGame, closeTo(4.0, 1e-12));
      expect(i.severity, InsightSeverity.strong); // ровно 4,0 п.п. — граница
      expect(i.trainingFilter!.phase, 2);
    });

    test('phaseMoves: короткая и длинная партия', () {
      expect(phaseMoves(8), [8, 0, 0]);
      expect(phaseMoves(25), [10, 15, 0]);
      expect(phaseMoves(50), [10, 20, 20]);
    });

    test('фаза с менее чем 50 ходами не участвует в сравнении', () async {
      // партии по 32 хода: эндшпиль = 2 хода × 15 = 30 < 50, хотя ошибок в нём больше всего
      final games = [
        for (var i = 0; i < 15; i++) _g(i, moves: 32, events: [_ev(i, ply: 62), _ev(i, ply: 20, cls: 5)]),
      ];
      final i = (await _profile(games)).byKind(InsightKind.phases)!;
      expect(i.status, InsightStatus.ok);
      expect(i.trainingFilter!.phase, 1);
    });
  });

  group('4. конверсия', () {
    test('ручной подсчёт: 6 из 11, эндшпиль 6 из 8, упущено 2 победы', () async {
      final games = [
        for (var i = 0; i < 15; i++)
          _g(i,
              winning: i < 11,
              converted: i < 6,
              outcome: i < 6 ? 'win' : 'loss',
              es: i < 8 ? 80 : null,
              events: [if (i == 6 || i == 7) _ev(i, cls: 6, loss: 40, missedWin: true)]),
      ];
      final i = (await _profile(games)).byKind(InsightKind.conversion)!;
      expect(i.status, InsightStatus.ok);
      expect(i.valueRu, '6 из 11');
      expect(i.numerator, 6);
      expect(i.denominator, 11);
      expect(i.impactPerGame, closeTo(80 / 15, 1e-12));
      expect(i.bars.last.valueRu, '6 из 8');
      expect(i.textRu, contains('миттельшпиль 2'));
    });

    test('меньше 8 партий с выигранной позицией — needMoreData', () async {
      final games = [for (var i = 0; i < 15; i++) _g(i, winning: i < 7, events: [_ev(i)])];
      expect((await _profile(games)).byKind(InsightKind.conversion)!.status, InsightStatus.needMoreData);
    });

    test('es ровно 70 входит в «преимущество в эндшпиле», 69,9 — нет', () async {
      final games = [
        for (var i = 0; i < 15; i++)
          _g(i, winning: i < 8, converted: true, es: i == 0 ? 70 : (i == 1 ? 69.9 : null), events: const []),
      ];
      final i = (await _profile(games)).byKind(InsightKind.conversion)!;
      expect(i.bars.length, 2);
      expect(i.bars.last.valueRu, '1 из 1');
    });
  });

  group('5. цвет', () {
    // 10 белых и 10 чёрных партий по 40 ходов (по 400 ходов на цвет)
    Future<Insight> run(int w, int b, {int whiteGames = 10}) async {
      final games = <FakeGame>[];
      for (var i = 0; i < whiteGames + 10; i++) {
        final white = i < whiteGames;
        final n = white ? w : b;
        final first = white ? i == 0 : i == whiteGames;
        games.add(_g(i, white: white, events: [if (first) for (var k = 0; k < n; k++) _ev(i, ply: 2 * k)]));
      }
      return (await _profile(games)).byKind(InsightKind.color)!;
    }

    test('13 и 10 ошибок: отношение ровно 1,3 — показываем', () async {
      final i = await run(13, 10);
      expect(i.status, InsightStatus.ok);
      expect(i.numerator, 13);
      expect(i.denominator, 400);
      expect(i.baseline, closeTo(2.5, 1e-12));
      expect(i.titleRu, contains('белых'));
      expect(i.impactPerGame, closeTo(130 / 20, 1e-12));
    });

    test('12 и 10 ошибок: отношение 1,2 — не показываем', () async {
      expect((await run(12, 10)).status, InsightStatus.unavailable);
    });

    test('9 партий белыми — needMoreData', () async {
      final i = await run(13, 10, whiteGames: 9);
      expect(i.status, InsightStatus.needMoreData);
      expect(i.missingGames, 1);
    });
  });

  group('6. дебют', () {
    test('семейство с максимумом ошибок дебюта на партию, минимум 4 партии', () async {
      final games = <FakeGame>[];
      var i = 0;
      void add(int count, String fam, int errs) {
        for (var k = 0; k < count; k++, i++) {
          games.add(_g(i, fam: fam, events: [for (var e = 0; e < errs; e++) _ev(i, ply: 4)]));
        }
      }

      add(4, 'Sicilian-Defense-Najdorf-Variation', 2); // 8 ошибок на 4 партии = 2,0
      add(5, 'Italian-Game-Giuoco-Piano', 1); // 5 на 5 = 1,0
      add(3, 'French-Defense-Advance-Variation', 3); // 9 на 3 = 3,0, но партий меньше 4
      add(3, 'Queens-Gambit-Declined', 0);
      final o = (await _profile(games)).byKind(InsightKind.opening)!;
      expect(o.status, InsightStatus.ok);
      expect(o.numerator, 8);
      expect(o.denominator, 4);
      expect(o.textRu, contains('Сицилианская защита'));
      expect(o.baseline, closeTo(22 / 15, 1e-12));
      expect(o.impactPerGame, closeTo(80 / 15, 1e-12));
    });

    test('ни один дебют не сыгран 4 раза — needMoreData', () async {
      final fams = ['Sicilian-Defense', 'Italian-Game', 'French-Defense', 'Caro-Kann-Defense', 'Scandinavian-Defense'];
      final games = [for (var i = 0; i < 15; i++) _g(i, fam: fams[i % 5], events: [_ev(i, ply: 4), _ev(i, ply: 6)])];
      expect((await _profile(games)).byKind(InsightKind.opening)!.status, InsightStatus.needMoreData);
    });
  });

  group('7. контроль времени', () {
    test('блиц 12 ошибок на 320 ходов хуже рапида 4 на 320', () async {
      final games = [
        for (var i = 0; i < 16; i++)
          _g(i, tc: i < 8 ? 'blitz' : 'rapid', events: [
            if (i == 0) for (var k = 0; k < 12; k++) _ev(i, ply: 2 * k),
            if (i == 8) for (var k = 0; k < 4; k++) _ev(i, ply: 2 * k),
          ]),
      ];
      final t = (await _profile(games)).byKind(InsightKind.timeControl)!;
      expect(t.status, InsightStatus.ok);
      expect(t.numerator, 12);
      expect(t.denominator, 320);
      expect(t.baseline, closeTo(16 * 100 / 640, 1e-12));
      expect(t.titleRu.toLowerCase(), contains('блиц'));
      expect(t.impactPerGame, closeTo(120 / 16, 1e-12));
    });

    test('7 партий рапида — needMoreData; один контроль — unavailable; daily не считается', () async {
      List<FakeGame> mk(int blitz, int rapid, {int daily = 0}) => [
            for (var i = 0; i < blitz + rapid + daily; i++)
              _g(i, tc: i < blitz ? 'blitz' : (i < blitz + rapid ? 'rapid' : 'daily'), events: [_ev(i), _ev(i, ply: 22)]),
          ];
      expect((await _profile(mk(8, 7))).byKind(InsightKind.timeControl)!.status, InsightStatus.needMoreData);
      expect((await _profile(mk(16, 0))).byKind(InsightKind.timeControl)!.status, InsightStatus.unavailable);
      expect((await _profile(mk(16, 0, daily: 5))).byKind(InsightKind.timeControl)!.status, InsightStatus.unavailable);
    });

    test('фильтр timeClass оставляет только выбранный контроль', () async {
      final games = fakeSummaries(40);
      final blitz = games.where((g) => g.info.timeClass == 'blitz').length;
      final p = await _profile(games, timeClass: 'blitz');
      expect(p.coverage.selected, blitz);
      expect(p.coverage.analyzed, blitz);
      expect(p.byKind(InsightKind.timeControl)!.status, InsightStatus.unavailable);
    });
  });

  group('8. динамика', () {
    test('29 партий — мало, 30 — достаточно', () async {
      expect((await _profile(fakeSummaries(29))).byKind(InsightKind.trend)!.status, InsightStatus.needMoreData);
      expect((await _profile(fakeSummaries(30))).byKind(InsightKind.trend)!.status, InsightStatus.ok);
    });

    test('60 партий: последние 20 против предыдущих 30; порядок входного списка не важен', () async {
      final games = fakeSummaries(60);
      final store = await storeWith(games);
      final p = WeaknessProfile.build([for (final g in games.reversed) g.info], store);
      int errs(Iterable<FakeGame> gs) => gs.fold(0, (a, g) => a + g.summary.events.where((e) => e.cls >= 5).length);
      int mv(Iterable<FakeGame> gs) => gs.fold(0, (a, g) => a + g.summary.moves);
      final recent = games.sublist(40);
      final prev = games.sublist(10, 40);
      final t = p.byKind(InsightKind.trend)!;
      expect(t.numerator, errs(recent));
      expect(t.denominator, mv(recent));
      expect(t.baseline, closeTo(errs(prev) * 100 / mv(prev), 1e-9));
      expect(t.impactPerGame, 0);
    });
  });

  group('рейтинг и топ-5', () {
    test('60 партий: топ-5 по убыванию impactPerGame, динамика в топ не входит', () async {
      final p = await _profile(fakeSummaries(60));
      expect(p.all.length, 8);
      expect(p.top.length, lessThanOrEqualTo(5));
      for (var i = 1; i < p.top.length; i++) {
        expect(p.top[i - 1].impactPerGame, greaterThanOrEqualTo(p.top[i].impactPerGame));
      }
      expect(p.top.any((i) => i.kind == InsightKind.trend), isFalse);
      expect(p.main, same(p.top.first));
      // у готовых «M из N» всегда на месте
      for (final i in p.all.where((i) => i.isOk)) {
        expect(i.denominator, greaterThan(0));
        // у дебюта это «ошибок на N партий», там числитель может быть больше знаменателя
        if (i.kind != InsightKind.opening) expect(i.numerator, lessThanOrEqualTo(i.denominator));
        expect(i.valueRu, isNotEmpty);
      }
      // все ok идут раньше не-ok
      final firstNotOk = p.all.indexWhere((i) => !i.isOk);
      if (firstNotOk >= 0) expect(p.all.skip(firstNotOk).every((i) => !i.isOk), isTrue);
    });

    test('20 партий: тренд просит ещё 10, остальные считаются', () async {
      final p = await _profile(fakeSummaries(20));
      final t = p.byKind(InsightKind.trend)!;
      expect(t.status, InsightStatus.needMoreData);
      expect(t.missingGames, 10);
      expect(p.byKind(InsightKind.phases)!.status, InsightStatus.ok);
      expect(p.coverage.errors, p.byKind(InsightKind.motifs)!.denominator);
    });

    test('формулировки без психологии', () async {
      final p = await _profile(fakeSummaries(60));
      const banned = ['нервнича', 'волну', 'эмоци', 'паник', 'невнимательн', 'лень', 'ленив'];
      for (final i in p.all) {
        for (final w in banned) {
          expect(i.textRu.toLowerCase().contains(w), isFalse, reason: '${i.id}: «$w»');
        }
      }
    });
  });
}
