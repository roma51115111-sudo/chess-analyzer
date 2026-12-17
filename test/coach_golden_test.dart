// Эталон текста coachComment при tactics: off. Зафиксирован ДО изменений coach.dart (шаг 3.4).
// Партия сыграна по правилам (python-chess), оценки и классы ходов заданы вручную.
import 'package:chess_analyzer/analyzer.dart';
import 'package:chess_analyzer/coach.dart';
import 'package:chess_analyzer/tactic_text.dart';
import 'package:flutter_test/flutter_test.dart';

const _sans = ["e4", "e5", "Nf3", "Nc6", "Bc4", "Bc5", "c3", "Nf6", "d4", "exd4", "cxd4", "Bb4+", "Nc3", "Nxe4", "O-O", "Bxc3", "bxc3", "d5", "Ba3", "dxc4", "Re1", "Be6", "Rxe4", "Qd5", "Qe2", "O-O-O", "Bxf8", "Rhxf8", "Nd2", "Qd7"];
const _fens = ["rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1", "rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq - 0 1", "rnbqkbnr/pppp1ppp/8/4p3/4P3/8/PPPP1PPP/RNBQKBNR w KQkq - 0 2", "rnbqkbnr/pppp1ppp/8/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R b KQkq - 1 2", "r1bqkbnr/pppp1ppp/2n5/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R w KQkq - 2 3", "r1bqkbnr/pppp1ppp/2n5/4p3/2B1P3/5N2/PPPP1PPP/RNBQK2R b KQkq - 3 3", "r1bqk1nr/pppp1ppp/2n5/2b1p3/2B1P3/5N2/PPPP1PPP/RNBQK2R w KQkq - 4 4", "r1bqk1nr/pppp1ppp/2n5/2b1p3/2B1P3/2P2N2/PP1P1PPP/RNBQK2R b KQkq - 0 4", "r1bqk2r/pppp1ppp/2n2n2/2b1p3/2B1P3/2P2N2/PP1P1PPP/RNBQK2R w KQkq - 1 5", "r1bqk2r/pppp1ppp/2n2n2/2b1p3/2BPP3/2P2N2/PP3PPP/RNBQK2R b KQkq - 0 5", "r1bqk2r/pppp1ppp/2n2n2/2b5/2BpP3/2P2N2/PP3PPP/RNBQK2R w KQkq - 0 6", "r1bqk2r/pppp1ppp/2n2n2/2b5/2BPP3/5N2/PP3PPP/RNBQK2R b KQkq - 0 6", "r1bqk2r/pppp1ppp/2n2n2/8/1bBPP3/5N2/PP3PPP/RNBQK2R w KQkq - 1 7", "r1bqk2r/pppp1ppp/2n2n2/8/1bBPP3/2N2N2/PP3PPP/R1BQK2R b KQkq - 2 7", "r1bqk2r/pppp1ppp/2n5/8/1bBPn3/2N2N2/PP3PPP/R1BQK2R w KQkq - 0 8", "r1bqk2r/pppp1ppp/2n5/8/1bBPn3/2N2N2/PP3PPP/R1BQ1RK1 b kq - 1 8", "r1bqk2r/pppp1ppp/2n5/8/2BPn3/2b2N2/PP3PPP/R1BQ1RK1 w kq - 0 9", "r1bqk2r/pppp1ppp/2n5/8/2BPn3/2P2N2/P4PPP/R1BQ1RK1 b kq - 0 9", "r1bqk2r/ppp2ppp/2n5/3p4/2BPn3/2P2N2/P4PPP/R1BQ1RK1 w kq - 0 10", "r1bqk2r/ppp2ppp/2n5/3p4/2BPn3/B1P2N2/P4PPP/R2Q1RK1 b kq - 1 10", "r1bqk2r/ppp2ppp/2n5/8/2pPn3/B1P2N2/P4PPP/R2Q1RK1 w kq - 0 11", "r1bqk2r/ppp2ppp/2n5/8/2pPn3/B1P2N2/P4PPP/R2QR1K1 b kq - 1 11", "r2qk2r/ppp2ppp/2n1b3/8/2pPn3/B1P2N2/P4PPP/R2QR1K1 w kq - 2 12", "r2qk2r/ppp2ppp/2n1b3/8/2pPR3/B1P2N2/P4PPP/R2Q2K1 b kq - 0 12", "r3k2r/ppp2ppp/2n1b3/3q4/2pPR3/B1P2N2/P4PPP/R2Q2K1 w kq - 1 13", "r3k2r/ppp2ppp/2n1b3/3q4/2pPR3/B1P2N2/P3QPPP/R5K1 b kq - 2 13", "2kr3r/ppp2ppp/2n1b3/3q4/2pPR3/B1P2N2/P3QPPP/R5K1 w - - 3 14", "2kr1B1r/ppp2ppp/2n1b3/3q4/2pPR3/2P2N2/P3QPPP/R5K1 b - - 4 14", "2kr1r2/ppp2ppp/2n1b3/3q4/2pPR3/2P2N2/P3QPPP/R5K1 w - - 0 15", "2kr1r2/ppp2ppp/2n1b3/3q4/2pPR3/2P5/P2NQPPP/R5K1 b - - 1 15", "2kr1r2/pppq1ppp/2n1b3/8/2pPR3/2P5/P2NQPPP/R5K1 w - - 2 16"];
const _moveRows = [
  (0, "e4", "e2", "e4", null, "p", false),
  (1, "e5", "e7", "e5", null, "p", false),
  (2, "Nf3", "g1", "f3", null, "n", false),
  (3, "Nc6", "b8", "c6", null, "n", false),
  (4, "Bc4", "f1", "c4", null, "b", false),
  (5, "Bc5", "f8", "c5", null, "b", false),
  (6, "c3", "c2", "c3", null, "p", false),
  (7, "Nf6", "g8", "f6", null, "n", false),
  (8, "d4", "d2", "d4", null, "p", false),
  (9, "exd4", "e5", "d4", "p", "p", false),
  (10, "cxd4", "c3", "d4", "p", "p", false),
  (11, "Bb4+", "c5", "b4", null, "b", true),
  (12, "Nc3", "b1", "c3", null, "n", false),
  (13, "Nxe4", "f6", "e4", "p", "n", false),
  (14, "O-O", "e1", "g1", null, "k", false),
  (15, "Bxc3", "b4", "c3", "n", "b", false),
  (16, "bxc3", "b2", "c3", "b", "p", false),
  (17, "d5", "d7", "d5", null, "p", false),
  (18, "Ba3", "c1", "a3", null, "b", false),
  (19, "dxc4", "d5", "c4", "b", "p", false),
  (20, "Re1", "f1", "e1", null, "r", false),
  (21, "Be6", "c8", "e6", null, "b", false),
  (22, "Rxe4", "e1", "e4", "n", "r", false),
  (23, "Qd5", "d8", "d5", null, "q", false),
  (24, "Qe2", "d1", "e2", null, "q", false),
  (25, "O-O-O", "e8", "c8", null, "k", false),
  (26, "Bxf8", "a3", "f8", null, "b", false),
  (27, "Rhxf8", "h8", "f8", "b", "r", false),
  (28, "Nd2", "f3", "d2", null, "n", false),
  (29, "Qd7", "d5", "d7", null, "q", false),
];

// (ply, класс, потеря, оценка до, оценка после, лучший ход SAN, пользователь за белых, seed)
const _cases = [
  (0, MoveClass.best, 0.0, 20, 25, "e4", true, "g1"),
  (1, MoveClass.good, 2.0, 25, 10, "e5", true, "g1"),
  (2, MoveClass.excellent, 0.8, 10, 15, "Nf3", true, "g2"),
  (3, MoveClass.inaccuracy, 6.0, 15, -60, "Nc6", true, "g2"),
  (4, MoveClass.mistake, 11.0, -60, -250, "Bc4", true, "g3"),
  (5, MoveClass.blunder, 18.0, -250, -700, "Bc5", true, "g3"),
  (6, MoveClass.best, 0.0, -700, -690, "c3", false, "g4"),
  (7, MoveClass.brilliant, 0.5, -690, -680, "Nf6", false, "g4"),
  (8, MoveClass.good, 2.5, -680, -700, "d4", true, "g5"),
  (9, MoveClass.mistake, 12.0, -700, -950, "exd4", true, "g5"),
  (10, MoveClass.blunder, 20.0, 100, -400, "cxd4", true, "g6"),
  (11, MoveClass.inaccuracy, 7.0, 300, 100, "Bb4+", true, "g6"),
  (12, MoveClass.excellent, 1.0, 300, 290, "Nc3", false, "g7"),
  (13, MoveClass.blunder, 25.0, 400, -500, "Nxe4", true, "g7"),
  (14, MoveClass.best, 0.0, -500, -500, "O-O", false, "g8"),
  (15, MoveClass.mistake, 14.0, 9500, 200, "Bxc3", true, "g8"),
  (16, MoveClass.good, 2.0, 200, 200, "bxc3", false, "g9"),
  (17, MoveClass.blunder, 30.0, 100, 9700, "d5", true, "g9"),
  (18, MoveClass.inaccuracy, 5.5, -9700, -9500, "Ba3", false, "g10"),
  (19, MoveClass.mistake, 10.5, -300, -600, "dxc4", true, "g10"),
];

const _expected = [
  'Лучший ход по версии Stockfish. Так держать! Первым ходом выбрано e4.',
  'Нормальный ход, но у соперника были варианты точнее. Соперник борется за центр в дебюте.',
  'Сильно и разумно, так держать.',
  'Соперник мог сыграть точнее, но это не критично. Сильнее всего у соперника было Nc6.',
  'Ход не выдерживает проверки движком. Лучше было Bc4. Прежде чем двигать фигуру, убедись, что остальные остаются под защитой.',
  'Соперник серьёзно ошибся, держи инициативу. Соперник не использует твою ошибку, тебе повезло. Сильнее всего у соперника было Bc5.',
  'Движок согласен с соперником: ход сильнейший.',
  'Вот это находка! Такой ход легко пропустить, а он сильнее всего.',
  'Достойный ход без лишних рисков.',
  'Соперник недооценил ситуацию и ослабил позицию. Соперник берёт пешку. Следом ты берёшь пешку.',
  'Резкий провал оценки. Такие моменты и стоит разбирать в первую очередь. Размен на d4: баланс сохраняется. Соперник дал шанс, но использовать его не вышло. Спасало cxd4 — ходом пешкой со взятием. Это стоило примерно 20% шансов на победу. Пешки не ходят назад: каждый пешечный ход необратим, взвешивай его.',
  'Ход соперника чуть слабее лучшего. Соперник не использует твою ошибку, тебе повезло. Сильнее всего у соперника было Bb4+.',
  'Сильный ответ соперника, почти без потерь.',
  'Грубая ошибка соперника, вот это подарок.',
  'Сильнейший ход в позиции, придётся считать дальше. Соперник наказывает твою неточность точным ходом.',
  'Соперник недооценил ситуацию и ослабил позицию. Соперник забирает коня. Следом ты берёшь слона. Сильнее всего у соперника было Bxc3.',
  'Достойный ответ, хотя можно было сильнее. Размен на c3, соперник восстанавливает баланс.',
  'Соперник серьёзно ошибся, держи инициативу. Соперник попал под форсированный мат в 300, считай точно.',
  'Лёгкий недочёт соперника, держи его в уме.',
  'Неудачный ход соперника, появляются реальные шансы. Ход берёт слона, материальный баланс меняется.',
];

List<MoveAnalysis> _buildMoves() {
  final byPly = {for (final c in _cases) c.$1: c};
  final out = <MoveAnalysis>[];
  for (final r in _moveRows) {
    final c = byPly[r.$1];
    out.add(MoveAnalysis(
      ply: r.$1,
      san: r.$2,
      white: r.$1 % 2 == 0,
      loss: c?.$3 ?? 0.5,
      cls: c?.$2 ?? MoveClass.good,
      bestUci: '',
      bestSan: c?.$6 ?? '',
      playedFrom: r.$3,
      playedTo: r.$4,
      evalBeforeCp: c?.$4 ?? 20,
      evalAfterCp: c?.$5 ?? 20,
      bestLine: '',
      explanation: '',
      capturedPiece: r.$5,
      movedPiece: r.$6,
      givesCheck: r.$7,
    ));
  }
  return out;
}

List<String> _actual({bool explicitOff = false}) {
  final moves = _buildMoves();
  return [
    for (final c in _cases)
      explicitOff
          ? coachComment(moves[c.$1],
              moves: moves, fens: _fens, userIsWhite: c.$7, seedText: c.$8, tactics: TacticMode.off)
          : coachComment(moves[c.$1],
              moves: moves, fens: _fens, userIsWhite: c.$7, seedText: c.$8),
  ];
}

void main() {
  test('эталон: те же 20 комментариев при tactics: TacticMode.off совпадают ни на символ', () {
    final a = _actual(explicitOff: true);
    for (var i = 0; i < a.length; i++) {
      expect(a[i], _expected[i], reason: 'случай $i');
    }
  });

  test('эталон: 20 комментариев coachComment (без параметра tactics) не изменились', () {
    final a = _actual();
    expect(a.length, _expected.length);
    for (var i = 0; i < a.length; i++) {
      expect(a[i], _expected[i], reason: 'случай $i');
    }
  });
}
