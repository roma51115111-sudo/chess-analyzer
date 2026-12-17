import 'package:chess_analyzer/chesscom_api.dart';
import 'package:chess_analyzer/demo_data.dart' show FakeGame, InMemoryAnalysisStore;
import 'package:chess_analyzer/entitlement.dart';
import 'package:chess_analyzer/scout.dart';
import 'package:chess_analyzer/stats.dart';
import 'package:flutter_test/flutter_test.dart';

var _n = 0;

/// Партия изучаемого игрока: [white] — его цвет, [outcome] — его результат.
GameInfo _g(String moves, {required bool white, required String outcome, String tc = 'blitz', int rating = 1500}) =>
    GameInfo(
      pgn: '[TimeControl "180"]\n\n$moves *',
      url: 'g${_n++}',
      timeClass: tc,
      date: DateTime(2026, 1, 1).add(Duration(days: _n)),
      userIsWhite: white,
      opponent: 'x',
      userRating: rating,
      opponentRating: 1500,
      outcome: outcome,
    );

List<GameInfo> _whiteGames() => [
      _g('1. e4 e5 2. Nf3 Nc6', white: true, outcome: 'win'),
      _g('1. e4 e5 2. Nf3 Nc6', white: true, outcome: 'loss'),
      _g('1. e4 c5 2. Nf3 d6', white: true, outcome: 'win'),
      _g('1. d4 d5', white: true, outcome: 'draw'),
      _g('1. e4 e5 2. Bc4 Nf6', white: true, outcome: 'win'),
      _g('1. e4 c5 2. Nc3 Nc6', white: true, outcome: 'loss'),
      _g('1. e4 e5', white: false, outcome: 'win'), // другим цветом: в дерево за белых не входит
    ];

List<GameInfo> _blackGames() => [
      _g('1. e4 e5 2. Nf3 Nc6', white: false, outcome: 'loss'),
      _g('1. e4 c5', white: false, outcome: 'loss'),
      _g('1. d4 d5 2. c4 e6', white: false, outcome: 'win'),
      _g('1. d4 d5 2. Nf3 Nf6', white: false, outcome: 'win'),
      _g('1. e4 e5 2. Nf3 Nf6', white: false, outcome: 'draw'),
    ];

GameSummary _summary({required bool winning, required bool converted}) => GameSummary(
      inaccuracies: 0,
      mistakes: 0,
      blunders: 2,
      brilliants: 0,
      moves: 40,
      accuracy: 80,
      phaseErrors: const [1, 3, 6],
      wasWinning: winning,
      resultConverted: converted,
    );

void main() {
  test('дерево линий: считает только партии нужного цвета и результаты изучаемого игрока', () {
    final t = buildLineTree(_whiteGames(), hisWhite: true);
    expect(t.games, 6);
    final kids = t.sortedKids;
    expect(kids.map((k) => k.san), ['e4', 'd4']);
    expect(kids.first.games, 5);
    expect(kids.first.score, closeTo(0.6, 1e-9));
    expect(kids.first.label, '1.e4');
    expect(kids.first.sortedKids.first.label, '1...e5');
  });

  test('рекомендации за белых у него: его частый ход, мои ходы по тому, что работало против него', () {
    final prep = buildPrep(buildLineTree(_whiteGames(), hisWhite: true), hisWhite: true);
    expect(prep.length, 1); // d4 сыгран один раз: линией не считается
    expect(prep.first.text, '1.e4 c5'); // против 1.e4 лучше всего сработало ...c5 (очки соперника 50% против 67% у ...e5)
    expect(prep.first.games, 2);
    expect(prep.first.hisScore, closeTo(0.5, 1e-9));
  });

  test('рекомендации, когда он чёрными: первый ход выбирается по результатам против него', () {
    final prep = buildPrep(buildLineTree(_blackGames(), hisWhite: false), hisWhite: false);
    expect(prep.map((p) => p.text), ['1.e4 e5 2.Nf3', '1.d4 d5']);
    expect(prep.first.games, 2);
    expect(prep.first.hisScore, closeTo(0.25, 1e-9));
  });

  test('мало партий: линий нет', () {
    expect(buildPrep(buildLineTree([_g('1. e4 e5', white: true, outcome: 'win')], hisWhite: true), hisWhite: true), isEmpty);
    expect(buildPrep(buildLineTree(const [], hisWhite: true), hisWhite: true), isEmpty);
  });

  test('ScoutReport: итоги, очки по цветам, план', () {
    final store = InMemoryAnalysisStore(const <FakeGame>[]);
    final games = [..._whiteGames(), ..._blackGames()];
    final r = ScoutReport.build(games, iPlayWhite: false, store: store); // я чёрными, значит он белыми
    expect(r.hisWhite, isTrue);
    expect(r.games, games.length);
    expect(r.wins + r.draws + r.losses, games.length);
    expect(r.gamesWhite, 6);
    expect(r.gamesBlack, 6);
    expect(r.ratings['blitz'], 1500);
    expect(r.prep, isNotEmpty);
    expect(r.plan.first, startsWith('Дебют:'));
    expect(r.analyzedGames, 0);
  });

  test('ошибки по разбору: нужно минимум 5 партий, затем находит зевки, фазу и упущенные выигрыши', () {
    final g = _g('1. e4 e5', white: true, outcome: 'win');
    final few = [for (var i = 0; i < 4; i++) (g, _summary(winning: true, converted: false))];
    expect(scoutEngineInsights(few), isEmpty);

    final rows = [for (var i = 0; i < 6; i++) (g, _summary(winning: true, converted: i < 2))];
    final titles = scoutEngineInsights(rows).map((e) => e.title).toList();
    expect(titles, contains('Часто зевает'));
    expect(titles, contains('Упускает выигранные позиции'));
    expect(titles, contains('Больше всего ошибается в эндшпиле'));
    expect(scoutEngineInsights(rows).every((e) => e.fromEngine), isTrue);
  });

  test('Free/Pro: бесплатно виден первый пункт, разбор движком только в Pro', () {
    expect(scoutItemVisible(0, isPro: false), isTrue);
    expect(scoutItemVisible(1, isPro: false), isFalse);
    expect(scoutItemVisible(3, isPro: true), isTrue);
    expect(scoutEngineAllowed(isPro: false), isFalse);
    expect(scoutEngineAllowed(isPro: true), isTrue);
  });
}
