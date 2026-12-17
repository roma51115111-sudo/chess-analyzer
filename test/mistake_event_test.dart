import 'package:chess_analyzer/analyzer.dart';
import 'package:chess_analyzer/chesscom_api.dart';
import 'package:chess_analyzer/mistake_builder.dart';
import 'package:chess_analyzer/mistake_event.dart';
import 'package:chess_analyzer/stats.dart';
import 'package:flutter_test/flutter_test.dart';

const _start = 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1';

MoveAnalysis _mv(int ply, MoveClass cls, {int before = 0, int after = 0}) => MoveAnalysis(
      ply: ply,
      san: '?',
      white: ply.isEven,
      loss: isCriticalClass(cls) ? 20 : 0,
      cls: cls,
      bestUci: '',
      bestSan: '',
      playedFrom: '',
      playedTo: '',
      evalBeforeCp: before,
      evalAfterCp: after,
      bestLine: '',
      explanation: '',
      capturedPiece: null,
      movedPiece: null,
      givesCheck: false,
    );

GameInfo _game({required bool white}) => GameInfo(
      pgn: '[TimeControl "180+2"]\n\n1. e4 e5 *',
      url: 'https://chess.com/game/1',
      timeClass: 'blitz',
      date: DateTime(2026),
      userIsWhite: white,
      opponent: 'x',
      userRating: 1500,
      opponentRating: 1500,
      outcome: 'loss',
      baseSeconds: 180,
      incrementSeconds: 2,
    );

void main() {
  group('isTimeTrouble', () {
    test('блиц 3+2: порог min(15% = 27 с, 30 с) = 27 с', () {
      bool tt(int s) => isTimeTrouble(clockLeftSec: s, baseSeconds: 180, timeClass: 'blitz');
      expect(tt(26), isTrue);
      expect(tt(27), isFalse);
    });
    test('рапид 10+0: 15% = 90 с, поэтому действует потолок 30 с', () {
      bool tt(int s) => isTimeTrouble(clockLeftSec: s, baseSeconds: 600, timeClass: 'rapid');
      expect(tt(29), isTrue);
      expect(tt(30), isFalse);
    });
    test('пуля 1+0: 15% = 9 с; пуля 2+1: потолок 10 с', () {
      expect(isTimeTrouble(clockLeftSec: 8, baseSeconds: 60, timeClass: 'bullet'), isTrue);
      expect(isTimeTrouble(clockLeftSec: 9, baseSeconds: 60, timeClass: 'bullet'), isFalse);
      expect(isTimeTrouble(clockLeftSec: 9, baseSeconds: 120, timeClass: 'bullet'), isTrue);
      expect(isTimeTrouble(clockLeftSec: 10, baseSeconds: 120, timeClass: 'bullet'), isFalse);
    });
    test('нет часов -> не цейтнот; нет базового времени -> только потолок', () {
      expect(isTimeTrouble(clockLeftSec: null, baseSeconds: 180, timeClass: 'blitz'), isFalse);
      expect(isTimeTrouble(clockLeftSec: 29, baseSeconds: null, timeClass: 'blitz'), isTrue);
    });
  });

  test('MistakeEvent: JSON туда-обратно, null-поля не пишутся, URL можно не хранить', () {
    final e = MistakeEvent(
      gameUrl: 'u',
      ply: 24,
      moveNo: 13,
      phase: 1,
      cls: MoveClass.blunder.index,
      loss: 18.256,
      winPctBefore: 72.1,
      winPctAfter: 53.9,
      timeTrouble: false,
      motif: MistakeMotif.fork,
      missedWin: true,
      timeClass: 'blitz',
      userIsWhite: true,
    );
    final j = e.toJson();
    expect(j.containsKey('cl'), isFalse);
    expect(j.containsKey('of'), isFalse);
    final back = MistakeEvent.fromJson(j);
    expect(back.motif, MistakeMotif.fork);
    expect(back.loss, 18.26);
    expect(back.missedWin, isTrue);
    expect(back.clockLeftSec, isNull);
    final noUrl = e.toJson(withUrl: false);
    expect(noUrl.containsKey('g'), isFalse);
    expect(MistakeEvent.fromJson(noUrl, gameUrl: 'z').gameUrl, 'z');
    expect(MistakeEvent.fromJson({'mo': 'такого-нет'}).motif, MistakeMotif.unknown);
  });

  test('missedWin: было >= 70, стало < 55', () {
    expect(MistakeEvent.computeMissedWin(72, 54.9), isTrue);
    expect(MistakeEvent.computeMissedWin(72, 55), isFalse);
    expect(MistakeEvent.computeMissedWin(69.9, 20), isFalse);
  });

  test('buildMistakeEvents: win% с точки зрения чёрных, время на ход и цейтнот', () {
    // чёрные = пользователь; ошибки на полуходах 1 и 3
    final moves = [
      _mv(0, MoveClass.best),
      _mv(1, MoveClass.blunder, before: -400, after: 300), // для чёрных было хорошо, стало плохо
      _mv(2, MoveClass.good),
      _mv(3, MoveClass.mistake, before: 0, after: 150),
    ];
    final a = GameAnalysis(moves, [0, -400, 300, 0, 150], List.filled(5, _start), 90, 70);
    final clocks = <int?>[178, 175, 170, 20];
    final ev = buildMistakeEvents(_game(white: false), a, clocks: clocks);

    expect(ev.length, 2);
    final first = ev[0];
    expect(first.ply, 1);
    expect(first.moveNo, 1);
    expect(first.phase, 0);
    expect(first.winPctBefore, greaterThan(70)); // -400 для белых = хорошо для чёрных
    expect(first.winPctAfter, lessThan(30));
    expect(first.missedWin, isTrue);
    expect(first.clockLeftSec, 175);
    expect(first.spentSec, 180 + 2 - 175); // первый ход пользователя: отсчёт от базового времени
    expect(first.clockFraction, closeTo(175 / 180, 1e-9));
    expect(first.timeTrouble, isFalse);

    final second = ev[1];
    expect(second.clockLeftSec, 20);
    expect(second.spentSec, 175 + 2 - 20); // часы после предыдущего хода пользователя (ply 1)
    expect(second.timeTrouble, isTrue); // 20 < 27
  });

  test('buildMistakeEvents без часов: события есть, времени нет', () {
    final moves = [_mv(0, MoveClass.blunder, before: 0, after: -500), _mv(1, MoveClass.best)];
    final a = GameAnalysis(moves, [0, -500, -500], List.filled(3, _start), 40, 90);
    final ev = buildMistakeEvents(_game(white: true), a);
    expect(ev.length, 1);
    expect(ev.single.clockLeftSec, isNull);
    expect(ev.single.spentSec, isNull);
    expect(ev.single.timeTrouble, isFalse);
  });

  group('GameSummary.fromAnalysis: поля шага 2.0', () {
    test('ходы в цейтноте считаются по ВСЕМ ходам пользователя, а не только по ошибкам', () {
      // чёрные = пользователь, его ходы: ply 1 и 3; блиц 180+2 -> порог 27 с
      final moves = [
        _mv(0, MoveClass.best),
        _mv(1, MoveClass.good), // не ошибка, но в цейтноте
        _mv(2, MoveClass.good),
        _mv(3, MoveClass.blunder, before: 0, after: 400),
      ];
      final a = GameAnalysis(moves, [0, 0, 0, 0, 400], List.filled(5, _start), 90, 70);
      final s = GameSummary.fromAnalysis(_game(white: false), a, clocks: <int?>[178, 26, 170, 20]);
      expect(s.hasClocks, isTrue);
      expect(s.timeTroubleMoves, 2); // 26 < 27 и 20 < 27
      expect(s.events.length, 1);
      expect(s.events.single.timeTrouble, isTrue);
      expect(s.endgameStartWinPct, isNull);
      expect(s.endgameReached, isFalse);
    });

    test('граница порога: ровно 27 с — ещё не цейтнот', () {
      final a = GameAnalysis([_mv(0, MoveClass.best), _mv(1, MoveClass.good)], [0, 0, 0], List.filled(3, _start), 90, 70);
      final s = GameSummary.fromAnalysis(_game(white: false), a, clocks: <int?>[178, 27]);
      expect(s.timeTroubleMoves, 0);
      expect(s.hasClocks, isTrue);
    });

    test('без часов: hasClocks = false, tm = 0', () {
      final a = GameAnalysis([_mv(0, MoveClass.blunder, before: 0, after: -500), _mv(1, MoveClass.best)], [0, -500, -500],
          List.filled(3, _start), 40, 90);
      final s = GameSummary.fromAnalysis(_game(white: true), a);
      expect(s.hasClocks, isFalse);
      expect(s.timeTroubleMoves, 0);
    });

    test('win% перед первым ходом эндшпиля берётся из позиции после 60-го полухода', () {
      final moves = [for (var p = 0; p < 62; p++) _mv(p, MoveClass.best)];
      final evals = List<int>.filled(63, 0);
      evals[60] = 300; // для белых
      final a = GameAnalysis(moves, evals, List.filled(63, _start), 80, 80);
      final white = GameSummary.fromAnalysis(_game(white: true), a);
      expect(white.endgameReached, isTrue);
      expect(white.endgameStartWinPct, closeTo(winPct(300), 1e-9));
      final black = GameSummary.fromAnalysis(_game(white: false), a);
      expect(black.endgameStartWinPct, closeTo(100 - winPct(300), 1e-9));
    });

    test('партия из 60 полуходов (30 ходов) до эндшпиля не дошла', () {
      final moves = [for (var p = 0; p < 60; p++) _mv(p, MoveClass.best)];
      final a = GameAnalysis(moves, List.filled(61, 0), List.filled(61, _start), 80, 80);
      final s = GameSummary.fromAnalysis(_game(white: true), a);
      expect(s.endgameReached, isFalse);
      expect(s.endgameStartWinPct, isNull);
    });
  });
}
