import 'package:chess_analyzer/analyzer.dart';
import 'package:chess_analyzer/batch_analyzer.dart';
import 'package:chess_analyzer/chesscom_api.dart';
import 'package:chess_analyzer/stats.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Движок-заглушка: всегда «равно», лучшего хода нет. Stockfish не нужен.
class _FakeEngine extends EngineService {
  int calls = 0;

  @override
  Future<void> ensureInit() async {}

  @override
  Future<(int, String, String)> evaluate(String fen, bool whiteToMove, {int movetimeMs = 150}) async {
    calls++;
    return (0, '', '');
  }
}

GameInfo _game(String id) => GameInfo(
      pgn: '[TimeControl "180+2"]\n\n1. e4 {[%clk 0:03:00]} e5 {[%clk 0:03:00]} 2. Nf3 {[%clk 0:02:58]} Nc6 {[%clk 0:02:58]} *',
      url: 'https://chess.com/game/$id',
      timeClass: 'blitz',
      date: DateTime(2026),
      userIsWhite: true,
      opponent: 'x',
      userRating: 1500,
      opponentRating: 1500,
      outcome: 'win',
      baseSeconds: 180,
      incrementSeconds: 2,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('прервали после первой партии, второй запуск продолжает с пропуском готовых', () async {
    SharedPreferences.setMockInitialValues({});
    final store = AnalysisStore.forTest();
    final engine = _FakeEngine();
    final games = [_game('b1'), _game('b2'), _game('b3')];

    var stop = false;
    final lines = <String>[];
    final batch = BatchAnalyzer(engine, store: store, log: (l) {
      lines.add(l);
      stop = true; // просим остановиться сразу после первой готовой партии
    });
    final r1 = await batch.run(games, cancelled: () => stop);
    expect(r1.analyzed, 1);
    expect(r1.cancelled, isTrue);
    expect(store.count, 1); // результат сохранён сразу после партии

    final batch2 = BatchAnalyzer(engine, store: store, log: (_) {});
    final r2 = await batch2.run(games);
    expect(r2.analyzed, 2);
    expect(r2.skipped, 1);
    expect(r2.cancelled, isFalse);
    expect(store.count, 3);
    expect(store.isAnalyzedV2('https://chess.com/game/b2'), isTrue);

    final r3 = await batch2.run(games);
    expect(r3.analyzed, 0);
    expect(r3.skipped, 3);
    expect(r2.report(), contains('Итого'));
  });
}
