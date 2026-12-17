// Общие помощники тестов тактики. Все FEN и линии в тестах проверены python-chess:
// позиция валидна, ходы легальны, материал по линии посчитан независимо.
// Отрицательные тесты важнее положительных: они защищают от ложных утверждений.
import 'package:chess/chess.dart' as ch;
import 'package:chess_analyzer/analyzer.dart';
import 'package:chess_analyzer/tactics.dart';
import 'package:flutter_test/flutter_test.dart';

String afterUci(String fen, String uci) {
  final c = ch.Chess.fromFEN(fen);
  for (final raw in c.moves({'verbose': true})) {
    final mv = raw as Map;
    if (mv['from'].toString() + mv['to'].toString() == uci.substring(0, 4)) {
      c.move(mv['san'].toString());
      return c.fen;
    }
  }
  throw StateError('нет хода $uci в $fen');
}

String sanOf(String fen, String uci) {
  final c = ch.Chess.fromFEN(fen);
  for (final raw in c.moves({'verbose': true})) {
    final mv = raw as Map;
    if (mv['from'].toString() + mv['to'].toString() == uci.substring(0, 4)) return mv['san'].toString();
  }
  throw StateError('нет хода $uci в $fen');
}

MoveAnalysis mkMove({
  required int ply,
  required bool white,
  required String san,
  String from = '',
  String to = '',
  String bestUci = '',
  List<String> bestPv = const [],
  MoveClass cls = MoveClass.blunder,
  String? captured,
}) =>
    MoveAnalysis(
      ply: ply,
      san: san,
      white: white,
      loss: 20,
      cls: cls,
      bestUci: bestUci,
      bestSan: '',
      playedFrom: from,
      playedTo: to,
      evalBeforeCp: 0,
      evalAfterCp: -300,
      bestLine: '',
      bestPv: bestPv,
      explanation: '',
      capturedPiece: captured,
      movedPiece: null,
      givesCheck: false,
    );

/// allowed: [pv] — линия соперника после хода [user]; missed: [pv] — линия пользователя вместо [user].
TacticFinding? runTactic(String fen, String user, List<String> pv, TacticRole role, {MoveClass cls = MoveClass.blunder}) {
  final white = fen.split(' ')[1] == 'w';
  final fenAfter = afterUci(fen, user);
  final userMove = mkMove(
    ply: 0,
    white: white,
    san: sanOf(fen, user),
    from: user.substring(0, 2),
    to: user.substring(2, 4),
    bestUci: role == TacticRole.missed && pv.isNotEmpty ? pv.first : '',
    bestPv: role == TacticRole.missed ? pv : const [],
    cls: cls,
  );
  if (role == TacticRole.missed) {
    final a = GameAnalysis([userMove], [0, 0], [fen, fenAfter], 50, 50);
    return findTactic(fen, userMove, a, 0);
  }
  final opp = mkMove(
    ply: 1,
    white: !white,
    san: '?',
    bestUci: pv.isEmpty ? '' : pv.first,
    bestPv: pv,
    cls: MoveClass.best,
  );
  final a = GameAnalysis([userMove, opp], [0, 0, 0], [fen, fenAfter, fenAfter], 50, 50);
  return findTactic(fen, userMove, a, 0);
}
