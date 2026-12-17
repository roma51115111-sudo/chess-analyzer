import 'package:chess/chess.dart' as ch;
import 'package:chess_analyzer/analyzer.dart';
import 'package:chess_analyzer/mistake_event.dart';
import 'package:chess_analyzer/motif_detector.dart';
import 'package:flutter_test/flutter_test.dart';

// Тесты проверяют ЭВРИСТИКУ на конкретных позициях (см. оговорки в motif_detector.dart).
// Сценарий: пользователь делает ход [played] (ошибка), движок считает лучшим ответом
// соперника [reply]. Позиции проверены независимым движком правил (python-chess).

String _after(String fen, String uci) {
  final c = ch.Chess.fromFEN(fen);
  for (final raw in c.moves({'verbose': true})) {
    final mv = raw as Map;
    if (mv['from'].toString() + mv['to'].toString() == uci) {
      c.move(mv['san'].toString());
      return c.fen;
    }
  }
  throw StateError('нет хода $uci в позиции $fen');
}

MoveAnalysis _mv({
  required int ply,
  required bool white,
  String bestUci = '',
  String bestLine = '',
  int evalBefore = 0,
  int evalAfter = -300,
  String from = '',
  String to = '',
}) =>
    MoveAnalysis(
      ply: ply,
      san: '?',
      white: white,
      loss: 20,
      cls: MoveClass.blunder,
      bestUci: bestUci,
      bestSan: '',
      playedFrom: from,
      playedTo: to,
      evalBeforeCp: evalBefore,
      evalAfterCp: evalAfter,
      bestLine: bestLine,
      explanation: '',
      capturedPiece: null,
      movedPiece: null,
      givesCheck: false,
    );

MistakeMotif _run(
  String fenBefore,
  String played,
  String reply, {
  int? ply,
  String bestLine = '',
  int evalBefore = 0,
}) {
  final white = fenBefore.split(' ')[1] == 'w';
  final p = ply ?? (white ? 0 : 1);
  final fenAfter = _after(fenBefore, played);
  final user = _mv(
    ply: p,
    white: white,
    bestLine: bestLine,
    evalBefore: evalBefore,
    from: played.substring(0, 2),
    to: played.substring(2, 4),
  );
  final opp = _mv(ply: p + 1, white: !white, bestUci: reply);
  final a = GameAnalysis([user, opp], [0, 0, 0], [fenBefore, fenAfter, fenAfter], 50, 50);
  return detectMotif(fenBefore, user, a, 0);
}

void main() {
  test('вилка конём: Nc7+ на короля и ладью', () {
    expect(
      _run('r3k3/7p/8/1N6/8/8/7P/4K3 b - - 0 1', 'h7h6', 'b5c7'),
      MistakeMotif.fork,
    );
  });

  test('зевок ферзя под пешку', () {
    expect(
      _run('4k3/8/2p5/8/8/8/8/3QK3 w - - 0 1', 'd1d5', 'c6d5'),
      MistakeMotif.hangingPiece,
    );
  });

  test('зевок коня: защищён, но берёт пешка (3 за 1)', () {
    expect(
      _run('4k3/8/3p4/8/3P4/5N2/8/4K3 w - - 0 1', 'f3e5', 'd6e5'),
      MistakeMotif.hangingPiece,
    );
  });

  test('пропущенный мат в 1 (Rd8#)', () {
    expect(
      _run('6k1/5ppp/8/8/8/8/5PPP/3R2K1 w - - 0 1', 'h2h3', 'h7h6',
          bestLine: 'Rd8#', evalBefore: 9999),
      MistakeMotif.missedTactic,
    );
  });

  test('мат по последней горизонтали: ладья ушла, Rd1#', () {
    expect(
      _run('3r2k1/5ppp/8/8/8/8/4RPPP/6K1 w - - 0 1', 'e2a2', 'd8d1'),
      MistakeMotif.backRank,
    );
  });

  test('связка слоном: Bb4 пригвождает коня c3 к королю', () {
    expect(
      _run('4kb2/8/8/8/8/2N5/7P/4K3 w - - 0 1', 'h2h3', 'f8b4'),
      MistakeMotif.pin,
    );
  });

  test('линейный удар: Ra4+ и ферзь за королём', () {
    expect(
      _run('r5k1/8/8/8/4K2Q/8/P7/8 w - - 0 1', 'a2a3', 'a8a4'),
      MistakeMotif.skewer,
    );
  });

  test('пропущенная тактика: движок выигрывал ладью (Nxd5)', () {
    expect(
      _run('4k3/8/8/3r4/8/2N5/8/4K3 w - - 0 1', 'e1f2', 'd5a5',
          bestLine: 'Nxd5 Kd7', evalBefore: 500),
      MistakeMotif.missedTactic,
    );
  });

  test('эндшпиль без ферзей на 31-м ходу и без тактики', () {
    expect(
      _run('8/8/8/4k3/8/4K3/4P3/8 w - - 0 60', 'e3d3', 'e5d5', ply: 60),
      MistakeMotif.endgameTechnique,
    );
  });

  test('конь «вилкой» на клетку под боем слона вилкой не считается', () {
    expect(
      _run('r3k3/8/3b3p/1N6/8/8/8/4K3 b - - 0 1', 'h6h5', 'b5c7'),
      MistakeMotif.unknown,
    );
  });

  test('нет ответа соперника и нет данных: unknown, без исключений', () {
    final user = _mv(ply: 0, white: true, from: 'e2', to: 'e4');
    final a = GameAnalysis([user], [0, 0], ['мусор', 'мусор'], 50, 50);
    expect(detectMotif('мусор', user, a, 0), MistakeMotif.unknown);
  });
}
