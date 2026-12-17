import 'package:chess_analyzer/chesscom_api.dart';
import 'package:chess_analyzer/time_analysis.dart';
import 'package:flutter_test/flutter_test.dart';

/// 3+2, играем белыми. Ходы 6, 8, 9 и 10 белых сделаны за 1 с при большом запасе (торопливые),
/// 7-й ход (Bb3) занял 60 с (долгое раздумье). Рокировка на 5-м ходу не считается.
const _pgn = '''[Event "Live Chess"]
[TimeControl "180+2"]
[Termination "Test won on time"]

1. e4 {[%clk 0:03:02.0]} e5 {[%clk 0:03:01.0]} 2. Nf3 {[%clk 0:03:03.0]} Nc6 {[%clk 0:02:58.0]} 3. Bb5 {[%clk 0:03:05.0]} a6 {[%clk 0:02:50.0]} 4. Ba4 {[%clk 0:03:06.0]} Nf6 {[%clk 0:02:40.0]} 5. O-O {[%clk 0:03:07.0]} Be7 {[%clk 0:02:35.0]} 6. Re1 {[%clk 0:03:08.0]} b5 {[%clk 0:01:40.0]} 7. Bb3 {[%clk 0:02:10.0]} d6 {[%clk 0:01:38.0]} 8. c3 {[%clk 0:02:11.0]} O-O {[%clk 0:01:30.0]} 9. h3 {[%clk 0:02:12.0]} Nb8 {[%clk 0:01:25.0]} 10. d4 {[%clk 0:02:13.0]} Nbd7 {[%clk 0:01:20.0]} 1-0''';

GameInfo _game(
  String pgn, {
  String timeClass = 'blitz',
  int? base = 180,
  int? inc = 2,
  bool white = true,
  String outcome = 'win',
}) =>
    GameInfo(
      pgn: pgn,
      url: 'u',
      timeClass: timeClass,
      date: DateTime(2026),
      userIsWhite: white,
      opponent: 'x',
      userRating: 1500,
      opponentRating: 1500,
      outcome: outcome,
      baseSeconds: base,
      incrementSeconds: inc,
    );

void main() {
  test('pgnToClocksExact сохраняет десятые доли секунды', () {
    const p = '1. e4 {[%clk 0:02:59.9]} e5 {[%clk 0:00:10.4]} 2. Nf3 {без часов} *';
    final c = pgnToClocksExact(p);
    expect(c.length, 3);
    expect(c[0], closeTo(179.9, 1e-9));
    expect(c[1], closeTo(10.4, 1e-9));
    expect(c[2], isNull);
  });

  test('fmtDur: доли секунды, секунды, минуты', () {
    expect(fmtDur(0.8), '0,8 с');
    expect(fmtDur(14.2), '14 с');
    expect(fmtDur(72), '1:12');
  });

  test('GameTime: время на ход, торопливые ходы и долгие раздумья', () {
    final gt = GameTime.build(_game(_pgn))!;
    expect(gt.mine.length, 10);
    expect(gt.totalMine, closeTo(67, 0.01));
    expect(gt.hurriedCount, 4);
    expect(gt.thoughtCount, 1);
    expect(gt.troubleFromMove, isNull);
    expect(gt.mine.firstWhere((m) => m.thought).san, 'Bb3');
    expect(gt.mine.where((m) => m.hurried).map((m) => m.san), ['Re1', 'c3', 'h3', 'd4']);
    expect(gt.analyzed, isFalse);
  });

  test('GameTime: выводы по партии без разбора', () {
    final f = GameTime.build(_game(_pgn))!.findings();
    expect(f.map((e) => e.kind), containsAll([TimeFindingKind.ok, TimeFindingKind.think, TimeFindingKind.hurry]));
    expect(f.first.kind, TimeFindingKind.flag); // Termination: won on time
  });

  test('цейтнот: начало и порог', () {
    const p = '[TimeControl "60"]\n\n1. e4 {[%clk 0:00:59.0]} e5 {[%clk 0:00:58.0]} 2. Nf3 {[%clk 0:00:08.4]} Nc6 {[%clk 0:00:50.0]} *';
    final gt = GameTime.build(_game(p, timeClass: 'bullet', base: 60, inc: 0))!;
    expect(gt.troubleFromMove, 2);
    expect(gt.finalLeftMine, 8.4);
    expect(troubleLimitSec(60, 'bullet'), 9);
  });

  test('партия по переписке и партия без часов: null', () {
    expect(GameTime.build(_game(_pgn, timeClass: 'daily')), isNull);
    expect(GameTime.build(_game('[TimeControl "600"]\n\n1. e4 e5 *', base: 600, inc: 0)), isNull);
  });

  test('TimeProfile: мало партий -> выводов нет, достаточно -> есть', () {
    final one = TimeProfile.build([GameTime.build(_game(_pgn))!], totalGames: 1);
    expect(one.enough, isFalse);
    expect(one.findings, isEmpty);

    final five = TimeProfile.build([for (var i = 0; i < 5; i++) GameTime.build(_game(_pgn))!], totalGames: 6);
    expect(five.enough, isTrue);
    expect(five.withClocks, 5);
    expect(five.hurriedMoves, 20);
    expect(five.thoughtMoves, 5);
    expect(five.findings.any((e) => e.kind == TimeFindingKind.think), isTrue);
  });

  test('RateCompare: доли и достаточность данных', () {
    const r = RateCompare(20, 10, 100, 10);
    expect(r.aRate, 0.5);
    expect(r.bRate, 0.1);
    expect(r.ratio, closeTo(5, 1e-9));
    expect(r.enough(), isTrue);
    expect(const RateCompare(3, 3, 100, 10).enough(), isFalse);
  });
}
