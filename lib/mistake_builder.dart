import 'dart:math' as math;

import 'analyzer.dart';
import 'chesscom_api.dart';
import 'mistake_event.dart';
import 'motif_detector.dart';
import 'openings.dart';

/// Строит события-ошибки пользователя (неточность / ошибка / грубая ошибка) по разбору партии.
///
/// [clocks] — результат pgnToClocks (остаток на часах после каждого полухода) или null,
/// если часов нет; тогда поля со временем останутся null, а timeTrouble = false.
List<MistakeEvent> buildMistakeEvents(GameInfo g, GameAnalysis a, {List<int?>? clocks}) {
  final family = parseOpening(g.pgn)?.family;
  final base = g.baseSeconds;
  final inc = g.incrementSeconds ?? 0;
  final events = <MistakeEvent>[];

  double mine(double whiteWinPct) => g.userIsWhite ? whiteWinPct : 100 - whiteWinPct;

  for (var i = 0; i < a.moves.length; i++) {
    final mv = a.moves[i];
    if (mv.white != g.userIsWhite || !isCriticalClass(mv.cls)) continue;

    final before = mine(winPct(mv.evalBeforeCp));
    final after = mine(winPct(mv.evalAfterCp));

    int? left;
    int? spent;
    double? fraction;
    if (clocks != null && mv.ply < clocks.length) {
      left = clocks[mv.ply];
      if (left != null) {
        // часы до этого хода: после предыдущего хода пользователя (два полухода назад),
        // а перед его первым ходом — полное базовое время
        final prev = mv.ply >= 2 ? clocks[mv.ply - 2] : base;
        if (prev != null) spent = math.max(0, prev + inc - left);
        if (base != null && base > 0) fraction = left / base;
      }
    }

    events.add(MistakeEvent(
      gameUrl: g.url,
      ply: mv.ply,
      moveNo: mv.ply ~/ 2 + 1,
      phase: phaseOfPly(mv.ply),
      cls: mv.cls.index,
      loss: mv.loss,
      winPctBefore: before,
      winPctAfter: after,
      clockLeftSec: left,
      clockFraction: fraction,
      spentSec: spent,
      timeTrouble: isTimeTrouble(clockLeftSec: left, baseSeconds: base, timeClass: g.timeClass),
      motif: detectMotif(a.fens[mv.ply], mv, a, i),
      missedWin: MistakeEvent.computeMissedWin(before, after),
      timeClass: g.timeClass,
      userIsWhite: g.userIsWhite,
      openingFamily: family,
    ));
  }
  return events;
}
