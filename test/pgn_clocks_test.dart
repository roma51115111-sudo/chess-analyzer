import 'package:chess_analyzer/chesscom_api.dart';
import 'package:flutter_test/flutter_test.dart';

const _pgn = '''[Event "Live Chess"]
[TimeControl "180+2"]
[Result "1-0"]

1. e4 {[%clk 0:03:00]} 1... e5 {[%clk 0:02:59.9]} 2. Nf3 {[%clk 0:02:58.5]} 2... Nc6 {[%clk 0:02:57]} 3. Bb5 {[%clk 0:02:50]} 1-0''';

GameInfo _game(String pgn, {String timeClass = 'blitz'}) => GameInfo(
      pgn: pgn,
      url: 'u',
      timeClass: timeClass,
      date: DateTime(2026),
      userIsWhite: true,
      opponent: 'x',
      userRating: 1500,
      opponentRating: 1500,
      outcome: 'win',
    );

void main() {
  test('pgnToClocks: секунды после каждого полухода, совпадает по длине с pgnToSans', () {
    expect(pgnToSans(_pgn), ['e4', 'e5', 'Nf3', 'Nc6', 'Bb5']);
    expect(pgnToClocks(_pgn), [180, 180, 179, 177, 170]);
  });

  test('pgnToClocks: комментарии без часов, вариации и часы только у части ходов', () {
    const p = '1. e4 {хороший ход} e5 {[%clk 0:00:10.4]} 2. Nf3 (2. f4 {[%clk 0:00:09]}) Nc6 {[%clk 1:00:00]} *';
    expect(pgnToSans(p), ['e4', 'e5', 'Nf3', 'Nc6']);
    expect(pgnToClocks(p), [null, 10, null, 3600]);
  });

  test('без часов в PGN: список из null, а GameInfo.clocks == null', () {
    const p = '[TimeControl "600"]\n\n1. e4 e5 2. Nf3 *';
    expect(pgnToClocks(p), [null, null, null]);
    expect(_game(p).clocks, isNull);
  });

  test('дневные партии: clocks == null даже если часы есть', () {
    expect(_game(_pgn, timeClass: 'daily').clocks, isNull);
    expect(_game(_pgn).clocks, [180, 180, 179, 177, 170]);
  });

  test('parseTimeControl и pgnHeader', () {
    expect(parseTimeControl('180+2'), (180, 2));
    expect(parseTimeControl('600'), (600, 0));
    expect(parseTimeControl('1/86400'), (null, null));
    expect(parseTimeControl('-'), (null, null));
    expect(parseTimeControl(null), (null, null));
    expect(pgnHeader(_pgn, 'TimeControl'), '180+2');
    expect(pgnHeader(_pgn, 'Nope'), isNull);
  });
}
