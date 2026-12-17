import 'package:chess_analyzer/analyzer.dart';
import 'package:chess_analyzer/chesscom_api.dart';
import 'package:chess_analyzer/mistake_event.dart';
import 'package:chess_analyzer/stats.dart';
import 'package:chess_analyzer/training.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _start = 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1';
const _url = 'https://chess.com/game/filter1';

MoveAnalysis _mv(int ply, MoveClass cls) => MoveAnalysis(
      ply: ply,
      san: 'e4',
      white: ply.isEven,
      loss: 20,
      cls: cls,
      bestUci: 'e2e4',
      bestSan: 'e4',
      playedFrom: 'a2',
      playedTo: 'a3',
      evalBeforeCp: 0,
      evalAfterCp: -300,
      bestLine: '',
      explanation: '',
      capturedPiece: null,
      movedPiece: null,
      givesCheck: false,
    );

MistakeEvent _ev(int ply, MistakeMotif motif, {bool tt = false}) => MistakeEvent(
      gameUrl: _url,
      ply: ply,
      moveNo: ply ~/ 2 + 1,
      phase: phaseOfPly(ply),
      cls: 6,
      loss: 20,
      winPctBefore: 50,
      winPctAfter: 30,
      timeTrouble: tt,
      motif: motif,
      missedWin: false,
      timeClass: 'blitz',
      userIsWhite: true,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('PuzzleFilter: задачи отбираются по событиям AnalysisStore', () async {
    SharedPreferences.setMockInitialValues({});
    final store = AnalysisStore.forTest();
    final training = TrainingStore.instance;
    await training.load();

    // 4 хода белых-пользователя: ply 0, 2, 4, 62 (эндшпиль)
    final plies = [0, 2, 4, 62];
    final moves = [for (var p = 0; p < 63; p++) _mv(p, plies.contains(p) ? MoveClass.blunder : MoveClass.best)];
    final analysis = GameAnalysis(moves, List.filled(64, 0), List.filled(64, _start), 80, 80);
    final game = GameInfo(
      pgn: '',
      url: _url,
      timeClass: 'blitz',
      date: DateTime(2026),
      userIsWhite: true,
      opponent: 'x',
      userRating: 1500,
      opponentRating: 1500,
      outcome: 'loss',
    );
    expect(await training.addFromAnalysis(game, analysis), 4);

    await store.put(
      _url,
      GameSummary(
        inaccuracies: 0,
        mistakes: 0,
        blunders: 4,
        brilliants: 0,
        moves: 32,
        accuracy: 70,
        phaseErrors: const [3, 0, 1],
        events: [
          _ev(0, MistakeMotif.fork, tt: false),
          _ev(2, MistakeMotif.hangingPiece, tt: false),
          _ev(4, MistakeMotif.hangingPiece, tt: true),
          _ev(62, MistakeMotif.endgameTechnique, tt: true),
        ],
      ),
    );

    List<String> ids(PuzzleFilter? f) => training
        .buildSession(size: 100, any: true, filter: f, events: store)
        .map((p) => p.id)
        .toList()
      ..sort();

    expect(ids(null).length, 4);
    expect(ids(const PuzzleFilter()).length, 4); // пустой фильтр = без фильтра
    expect(ids(const PuzzleFilter(motif: MistakeMotif.hangingPiece)), ['$_url#2', '$_url#4']);
    expect(ids(const PuzzleFilter(phase: 2)), ['$_url#62']);
    expect(ids(const PuzzleFilter(timeTrouble: true)), ['$_url#4', '$_url#62']);
    expect(ids(const PuzzleFilter(motif: MistakeMotif.hangingPiece, timeTrouble: true)), ['$_url#4']);
    expect(ids(const PuzzleFilter(motif: MistakeMotif.pin)), isEmpty);
    expect(training.countMatching(const PuzzleFilter(phase: 0), events: store), 3);
    expect(training.countMatching(const PuzzleFilter(phase: 0), events: store), greaterThanOrEqualTo(kMinFilteredPuzzles));
    expect(training.countMatching(const PuzzleFilter(phase: 2), events: store), lessThan(kMinFilteredPuzzles));
  });
}
