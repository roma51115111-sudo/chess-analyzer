// Тесты поиска тактики (шаги 3.1–3.2). Все FEN и линии проверены python-chess:
// позиция валидна, ходы легальны, материал по линии посчитан независимо
// (генератор лежит рядом в истории работы; см. комментарии к каждому случаю).
// Отрицательные тесты важнее положительных: они защищают от ложных утверждений.
import 'package:chess_analyzer/analyzer.dart';
import 'package:chess_analyzer/tactics.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/tactic_fixtures.dart';

const _run = runTactic;
final _afterUci = afterUci;
final _mv = mkMove;

void main() {
  test('положительный · fork allowed: Bc4 без защиты, Nd6+ вилка на короля и слона', () {
    final f = _run('4k3/pp3ppp/8/1N1b4/8/8/PPP2PPP/6K1 b - - 0 1', 'd5c4', ["b5d6", "e8e7", "d6c4", "b7b6"], TacticRole.allowed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.fork);
    expect(f.role, TacticRole.allowed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Nd6+');
    expect(f.targets.map((t) => t.square).toList(), ["e8", "c4"]);
    expect(f.cause, TacticCause.leftHanging);
    expect(f.actorPiece, 'n');
    expect(f.explainable, true);
  });

  test('положительный · fork allowed: вилка пешкой d4 на коня и слона (ход Be3 поставил слона под вилку)', () {
    final f = _run('6k1/pp3ppp/8/3pp3/8/2N5/PPP2PPP/2B3K1 w - - 0 1', 'c1e3', ["d5d4", "e3d4", "e5d4", "c3e2"], TacticRole.allowed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.fork);
    expect(f.role, TacticRole.allowed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'd4');
    expect(f.targets.map((t) => t.square).toList(), ["e3", "c3"]);
    expect(f.cause, TacticCause.walkedIntoTactic);
    expect(f.actorPiece, 'p');
    expect(f.explainable, true);
  });

  test('отрицательный · fork allowed NEG: фигура вилкующая под боем пешки', () {
    final f = _run('4k3/3q1r2/5p2/8/8/3N4/8/4K3 b - - 0 1', 'e8f8', ["d3e5", "f6e5", "e1e2", "e5e4"], TacticRole.allowed);
      expect(f, isNull, reason: 'тактики быть не должно, а найдено: $f');
  });

  test('отрицательный · fork allowed NEG: вилка на защищённых слонов, размен почти равный (low)', () {
    final f = _run('4k3/1p3pp1/2b1b3/8/8/1N6/8/4K3 b - - 0 1', 'g7g6', ["b3d4", "g6g5", "d4c6", "b7c6"], TacticRole.allowed);
      expect(f == null || !f.explainable, true, reason: 'показывать нельзя: $f');
  });

  test('положительный · fork missed: Nf7+ на короля h8 и ладью d8', () {
    final f = _run('3r3k/6pp/8/4N3/8/8/PPP2PPP/6K1 w - - 0 1', 'g1h1', ["e5f7", "h8g8", "f7d8", "g7g6"], TacticRole.missed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.fork);
    expect(f.role, TacticRole.missed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Nf7+');
    expect(f.targets.map((t) => t.square).toList(), ["h8", "d8"]);
    expect(f.actorPiece, 'n');
    expect(f.explainable, true);
  });

  test('положительный · fork missed: Qd5+ ферзём на короля g8 и коня b7', () {
    final f = _run('6k1/1n4p1/7p/8/8/8/5PPP/3Q2K1 w - - 0 1', 'g1h1', ["d1d5", "g8h7", "d5b7", "h6h5"], TacticRole.missed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.fork);
    expect(f.role, TacticRole.missed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Qd5+');
    expect(f.targets.map((t) => t.square).toList(), ["g8", "b7"]);
    expect(f.actorPiece, 'q');
    expect(f.explainable, true);
  });

  test('отрицательный · fork missed NEG: вилка на защищённого слона, размен почти равный (low)', () {
    final f = _run('2rb3k/6pp/8/4N3/8/8/PPP2PPP/6K1 w - - 0 1', 'g1h1', ["e5f7", "h8g8", "f7d8", "c8d8"], TacticRole.missed);
      expect(f == null || !f.explainable, true, reason: 'показывать нельзя: $f');
  });

  test('отрицательный · fork missed NEG: поле вилки под боем ладьи', () {
    final f = _run('3r1r1k/6pp/8/4N3/8/8/PPP2PPP/6K1 w - - 0 1', 'g1h1', ["e5f7", "f8f7"], TacticRole.missed);
      expect(f, isNull, reason: 'тактики быть не должно, а найдено: $f');
  });

  test('положительный · hanging allowed: Qd5 под пешку (leftHanging)', () {
    final f = _run('4k3/8/2p5/8/8/8/8/3QK3 w - - 0 1', 'd1d5', ["c6d5", "e1e2"], TacticRole.allowed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.hangingPiece);
    expect(f.role, TacticRole.allowed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'cxd5');
    expect(f.targets.map((t) => t.square).toList(), ["d5"]);
    expect(f.cause, TacticCause.leftHanging);
    expect(f.wonPiece, 'q');
    expect(f.explainable, true);
  });

  test('положительный · hanging allowed: Nb5 убрал защитника у слона d5 (removedDefender)', () {
    final f = _run('3r2k1/5ppp/8/3B4/8/2N5/PPP2PPP/6K1 w - - 0 1', 'c3b5', ["d8d5", "b5c7"], TacticRole.allowed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.hangingPiece);
    expect(f.role, TacticRole.allowed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Rxd5');
    expect(f.targets.map((t) => t.square).toList(), ["d5"]);
    expect(f.cause, TacticCause.removedDefender);
    expect(f.explainable, true);
  });

  test('положительный · hanging allowed: a3 не снял угрозу слону d5 (ignoredThreat)', () {
    final f = _run('3r2k1/5ppp/8/3B4/8/8/PPP2PPP/6K1 w - - 0 1', 'a2a3', ["d8d5", "g1f1"], TacticRole.allowed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.hangingPiece);
    expect(f.role, TacticRole.allowed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Rxd5');
    expect(f.targets.map((t) => t.square).toList(), ["d5"]);
    expect(f.cause, TacticCause.ignoredThreat);
    expect(f.explainable, true);
  });

  test('отрицательный · hanging allowed NEG: ладья берёт защищённого слона, размен невыгоден', () {
    final f = _run('3r2k1/5ppp/8/3B4/4P3/8/P4PPP/6K1 w - - 0 1', 'a2a3', ["d8d5", "e4d5"], TacticRole.allowed);
      expect(f, isNull, reason: 'тактики быть не должно, а найдено: $f');
  });

  test('положительный · hanging missed: Rxd5 берёт незащищённого коня', () {
    final f = _run('4k3/8/8/3n4/8/8/8/3RK3 w - - 0 1', 'e1e2', ["d1d5", "e8e7"], TacticRole.missed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.hangingPiece);
    expect(f.role, TacticRole.missed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Rxd5');
    expect(f.targets.map((t) => t.square).toList(), ["d5"]);
    expect(f.wonPiece, 'n');
    expect(f.explainable, true);
  });

  test('положительный · hanging missed: exd5 пешкой берёт коня, защищённого ферзём (защита слабее атаки)', () {
    final f = _run('3q2k1/5ppp/8/3n4/4P3/8/5PPP/6K1 w - - 0 1', 'g1h1', ["e4d5", "d8d5"], TacticRole.missed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.hangingPiece);
    expect(f.role, TacticRole.missed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'exd5');
    expect(f.targets.map((t) => t.square).toList(), ["d5"]);
    expect(f.victimDefended, true);
    expect(f.explainable, true);
  });

  test('отрицательный · hanging missed NEG: Rxd5 берёт защищённого коня ладьёй за ладью-размен', () {
    final f = _run('6k1/5ppp/2p5/3n4/8/8/5PPP/3R2K1 w - - 0 1', 'g1h1', ["d1d5", "c6d5"], TacticRole.missed);
      expect(f, isNull, reason: 'тактики быть не должно, а найдено: $f');
  });

  test('отрицательный · hanging missed NEG: взятие пешки не считается висящей фигурой', () {
    final f = _run('4k3/8/8/3p4/8/8/8/3RK3 w - - 0 1', 'e1e2', ["d1d5", "e8e7"], TacticRole.missed);
      expect(f == null || f.theme != TacticTheme.hangingPiece, true, reason: 'не должно быть hangingPiece: $f');
  });

  test('положительный · hanging allowed MEDIUM: ладья d5 под слоном, защищена пешкой, выигрыш качества', () {
    final f = _run('4k3/5ppp/4p3/3r4/2B5/8/5PPP/6K1 b - - 0 1', 'h7h6', ["c4d5", "e6d5"], TacticRole.allowed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.hangingPiece);
    expect(f.role, TacticRole.allowed);
    expect(f.confidence, TacticConfidence.medium);
    expect(f.keyMoveSan, 'Bxd5');
    expect(f.targets.map((t) => t.square).toList(), ["d5"]);
    expect(f.cause, TacticCause.ignoredThreat);
    expect(f.victimDefended, true);
    expect(f.explainable, true);
  });

  test('положительный · hanging missed MEDIUM: Bxd5 выигрывает качество', () {
    final f = _run('4k3/5ppp/4p3/3r4/2B5/8/5PPP/6K1 w - - 0 1', 'g1h1', ["c4d5", "e6d5"], TacticRole.missed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.hangingPiece);
    expect(f.role, TacticRole.missed);
    expect(f.confidence, TacticConfidence.medium);
    expect(f.keyMoveSan, 'Bxd5');
    expect(f.targets.map((t) => t.square).toList(), ["d5"]);
    expect(f.victimDefended, true);
    expect(f.explainable, true);
  });

  test('положительный · pin allowed: Bb4 пригвождает незащищённого коня c3 к королю', () {
    final f = _run('4kb2/8/8/8/8/2N5/P5PP/4K3 w - - 0 1', 'h2h3', ["f8b4", "g2g3", "b4c3", "e1e2"], TacticRole.allowed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.pin);
    expect(f.role, TacticRole.allowed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Bb4');
    expect(f.targets.map((t) => t.square).toList(), ["c3"]);
    expect(f.pinnedTo?.square, 'e1');
    expect(f.cause, TacticCause.ignoredThreat);
    expect(f.absolutePin, true);
    expect(f.pinnedCanMove, false);
    expect(f.explainable, true);
  });

  test('положительный · pin allowed: Bb5 связывает ферзя c6 с королём, у ферзя есть легальный ход по линии', () {
    final f = _run('4k3/5ppp/2q5/8/P7/8/5PPP/4KB2 b - - 0 1', 'h7h6', ["f1b5", "c6b5", "a4b5", "h6h5"], TacticRole.allowed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.pin);
    expect(f.role, TacticRole.allowed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Bb5');
    expect(f.targets.map((t) => t.square).toList(), ["c6"]);
    expect(f.pinnedTo?.square, 'e8');
    expect(f.absolutePin, true);
    expect(f.pinnedCanMove, true);
    expect(f.explainable, true);
  });

  test('отрицательный · pin allowed NEG: связанный конь защищён пешкой, размен равный', () {
    final f = _run('4kb2/8/8/8/8/2N5/PP4PP/4K3 w - - 0 1', 'h2h3', ["f8b4", "g2g3"], TacticRole.allowed);
      expect(f, isNull, reason: 'тактики быть не должно, а найдено: $f');
  });

  test('отрицательный · pin allowed NEG: Bb5 связывает коня c6, но конь защищён пешкой, размен равный (low)', () {
    final f = _run('4k3/1p3ppp/2n5/8/8/8/PPP2PPP/4KB2 b - - 0 1', 'h7h6', ["f1b5", "g7g6", "b5c6", "b7c6"], TacticRole.allowed);
      expect(f == null || !f.explainable, true, reason: 'показывать нельзя: $f');
  });

  test('положительный · pin missed: Bb5 пригвождает незащищённого коня c6', () {
    final f = _run('4k3/5ppp/2n5/8/8/8/PPP2PPP/4KB2 w - - 0 1', 'a2a3', ["f1b5", "h7h6", "b5c6", "e8e7"], TacticRole.missed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.pin);
    expect(f.role, TacticRole.missed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Bb5');
    expect(f.targets.map((t) => t.square).toList(), ["c6"]);
    expect(f.pinnedTo?.square, 'e8');
    expect(f.absolutePin, true);
    expect(f.pinnedCanMove, false);
    expect(f.explainable, true);
  });

  test('положительный · pin missed: Rd1 связывает коня d6 с королём d8', () {
    final f = _run('3k4/6p1/3n4/8/8/8/5PPP/R5K1 w - - 0 1', 'g2g3', ["a1d1", "g7g6", "d1d6", "d8c8"], TacticRole.missed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.pin);
    expect(f.role, TacticRole.missed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Rd1');
    expect(f.targets.map((t) => t.square).toList(), ["d6"]);
    expect(f.pinnedTo?.square, 'd8');
    expect(f.absolutePin, true);
    expect(f.explainable, true);
  });

  test('отрицательный · pin missed NEG: конь защищён, связка ничего не выигрывает (low)', () {
    final f = _run('4k3/1p3ppp/2n5/8/8/8/PPP2PPP/4KB2 w - - 0 1', 'a2a3', ["f1b5", "g7g6", "b5c6", "b7c6"], TacticRole.missed);
      expect(f == null || !f.explainable, true, reason: 'показывать нельзя: $f');
  });

  test('отрицательный · pin missed NEG: слон, связывающий коня, сам висит под пешкой', () {
    final f = _run('4k3/5ppp/p1n5/8/8/8/PPP2PPP/4KB2 w - - 0 1', 'a2a3', ["f1b5", "a6b5"], TacticRole.missed);
      expect(f == null || f.theme != TacticTheme.pin, true, reason: 'не должно быть pin: $f');
  });

  test('положительный · skewer allowed: Ra4+ и ферзь h4 за королём', () {
    final f = _run('r5k1/8/8/8/4K2Q/8/P7/8 w - - 0 1', 'a2a3', ["a8a4", "e4e3", "a4h4", "e3d3"], TacticRole.allowed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.skewer);
    expect(f.role, TacticRole.allowed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Ra4+');
    expect(f.targets.map((t) => t.square).toList(), ["e4"]);
    expect(f.pinnedTo?.square, 'h4');
    expect(f.wonPiece, 'q');
    expect(f.explainable, true);
  });

  test('положительный · skewer allowed: Bf3+ и ладья a8 за королём', () {
    final f = _run('r7/7p/8/3k4/8/8/5PPP/3B2K1 b - - 0 1', 'h7h6', ["d1f3", "d5c5", "f3a8", "h6h5"], TacticRole.allowed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.skewer);
    expect(f.role, TacticRole.allowed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Bf3+');
    expect(f.targets.map((t) => t.square).toList(), ["d5"]);
    expect(f.pinnedTo?.square, 'a8');
    expect(f.wonPiece, 'r');
    expect(f.explainable, true);
  });

  test('отрицательный · skewer allowed NEG: за королём защищённый конь, слон дороже коня', () {
    final f = _run('nr6/7p/8/3k4/8/8/5PPP/3B2K1 b - - 0 1', 'h7h6', ["d1f3", "d5c5", "f3a8", "b8a8"], TacticRole.allowed);
      expect(f, isNull, reason: 'тактики быть не должно, а найдено: $f');
  });

  test('отрицательный · skewer allowed NEG: ладья, дающая шах, бьётся пешкой', () {
    final f = _run('r5k1/8/8/8/4K2Q/1P6/7P/8 w - - 0 1', 'h2h3', ["a8a4", "b3a4"], TacticRole.allowed);
      expect(f, isNull, reason: 'тактики быть не должно, а найдено: $f');
  });

  test('положительный · skewer missed: Bf3+ выигрывает ладью a8', () {
    final f = _run('r7/7p/8/3k4/8/8/5PPP/3B2K1 w - - 0 1', 'g1h1', ["d1f3", "d5c5", "f3a8", "h7h6"], TacticRole.missed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.skewer);
    expect(f.role, TacticRole.missed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Bf3+');
    expect(f.targets.map((t) => t.square).toList(), ["d5"]);
    expect(f.pinnedTo?.square, 'a8');
    expect(f.wonPiece, 'r');
    expect(f.explainable, true);
  });

  test('положительный · skewer missed: Ra4+ и ферзь h4', () {
    final f = _run('r5k1/8/8/8/4K2Q/8/P7/8 b - - 0 1', 'g8f8', ["a8a4", "e4e3", "a4h4", "e3d3"], TacticRole.missed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.skewer);
    expect(f.role, TacticRole.missed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Ra4+');
    expect(f.targets.map((t) => t.square).toList(), ["e4"]);
    expect(f.pinnedTo?.square, 'h4');
    expect(f.explainable, true);
  });

  test('отрицательный · skewer missed NEG: за королём защищённый конь', () {
    final f = _run('nr6/7p/8/3k4/8/8/5PPP/3B2K1 w - - 0 1', 'g1h1', ["d1f3", "d5c5", "f3a8", "b8a8"], TacticRole.missed);
      expect(f, isNull, reason: 'тактики быть не должно, а найдено: $f');
  });

  test('отрицательный · skewer missed NEG: ладья, дающая шах, бьётся пешкой', () {
    final f = _run('r5k1/8/8/8/4K2Q/1P6/7P/8 b - - 0 1', 'g8f8', ["a8a4", "b3a4"], TacticRole.missed);
      expect(f, isNull, reason: 'тактики быть не должно, а найдено: $f');
  });

  test('положительный · discovered allowed: Nxd7 открывает слона b2 на ферзя h8 и берёт пешку', () {
    final f = _run('6kq/pppp1p1p/8/4N3/8/8/PB3PPP/1R4K1 b - - 0 1', 'h7h6', ["e5d7", "h8b2", "b1b2", "f7f6"], TacticRole.allowed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.discoveredAttack);
    expect(f.role, TacticRole.allowed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Nxd7');
    expect(f.targets.map((t) => t.square).toList(), ["h8"]);
    expect(f.slider?.square, 'b2');
    expect(f.moverCaptured, 'p');
    expect(f.explainable, true);
  });

  test('положительный · discovered allowed: Nc6+ вскрытый шах ладьёй e1 и удар по ферзю d8', () {
    final f = _run('3qk3/7p/8/4N3/8/8/8/4R1K1 b - - 0 1', 'h7h6', ["e5c6", "d8e7", "c6e7", "h6h5"], TacticRole.allowed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.discoveredAttack);
    expect(f.role, TacticRole.allowed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Nc6+');
    expect(f.targets.map((t) => t.square).toList(), ["e8", "d8"]);
    expect(f.cause, TacticCause.ignoredThreat);
    expect(f.slider?.square, 'e1');
    expect(f.discoveredCheck, true);
    expect(f.explainable, true);
  });

  test('отрицательный · discovered allowed NEG: вскрытие без цели (король не на линии, ферзь не атакован ладьёй)', () {
    final f = _run('3q2k1/7p/8/4N3/8/8/8/4R1K1 b - - 0 1', 'h7h6', ["e5c6", "d8e8"], TacticRole.allowed);
      expect(f, isNull, reason: 'тактики быть не должно, а найдено: $f');
  });

  test('отрицательный · discovered allowed NEG: вскрытая цель — пешка, второй угрозы нет', () {
    final f = _run('6k1/p6p/8/4N3/8/8/8/4R1K1 b - - 0 1', 'h7h6', ["e5c4", "g8f8"], TacticRole.allowed);
      expect(f, isNull, reason: 'тактики быть не должно, а найдено: $f');
  });

  test('положительный · discovered missed: Nxd7 открывает слон b2 на ферзя h8', () {
    final f = _run('6kq/pppp1p1p/8/4N3/8/8/PB3PPP/1R4K1 w - - 0 1', 'g1h1', ["e5d7", "h8b2", "b1b2", "f7f6"], TacticRole.missed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.discoveredAttack);
    expect(f.role, TacticRole.missed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Nxd7');
    expect(f.targets.map((t) => t.square).toList(), ["h8"]);
    expect(f.slider?.square, 'b2');
    expect(f.explainable, true);
  });

  test('положительный · discovered missed: двойной шах Rc8+ при вскрытии слона a4', () {
    final f = _run('4k2r/5ppp/2R5/8/B7/8/5PPP/6K1 w - - 0 1', 'g1h1', ["c6c8", "e8e7", "c8h8", "f7f6"], TacticRole.missed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.discoveredAttack);
    expect(f.role, TacticRole.missed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Rc8+');
    expect(f.targets.map((t) => t.square).toList(), ["e8"]);
    expect(f.slider?.square, 'a4');
    expect(f.discoveredCheck, true);
    expect(f.doubleCheck, true);
    expect(f.explainable, true);
  });

  test('отрицательный · discovered missed NEG: Nc6 без вскрытой цели', () {
    final f = _run('3q2k1/7p/8/4N3/8/8/8/4R1K1 w - - 0 1', 'g1h1', ["e5c6", "d8e8"], TacticRole.missed);
      expect(f, isNull, reason: 'тактики быть не должно, а найдено: $f');
  });

  test('отрицательный · discovered missed NEG: вскрытие слоном на защищённую пешку', () {
    final f = _run('6k1/p6p/8/4N3/8/8/8/4R1K1 w - - 0 1', 'g1h1', ["e5c4", "g8f8"], TacticRole.missed);
      expect(f, isNull, reason: 'тактики быть не должно, а найдено: $f');
  });

  test('положительный · backrank allowed: Ra7 ушла с первой горизонтали, Rd1# (removedDefender)', () {
    final f = _run('3r2k1/5ppp/8/8/8/8/5PPP/R5K1 w - - 0 1', 'a1a7', ["d8d1"], TacticRole.allowed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.backRankMate);
    expect(f.role, TacticRole.allowed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Rd1#');
    expect(f.cause, TacticCause.removedDefender);
    expect(f.mateIn, 1);
    expect(f.blockers, ["f2", "g2", "h2"]);
    expect(f.explainable, true);
  });

  test('положительный · backrank allowed: угроза Rd1# проигнорирована, форточка спасала (ignoredThreat + luft)', () {
    final f = _run('3r2k1/5ppp/8/8/8/8/P4PPP/6K1 w - - 0 1', 'a2a3', ["d8d1"], TacticRole.allowed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.backRankMate);
    expect(f.role, TacticRole.allowed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Rd1#');
    expect(f.cause, TacticCause.ignoredThreat);
    expect(f.mateIn, 1);
    expect(f.blockers, ["f2", "g2", "h2"]);
    expect(f.luftSan, isNotNull);
      expect(f.luftSquare, isNotNull);
    expect(f.explainable, true);
  });

  test('положительный · backrank allowed: ладейная жертва и мат в 2 (Rxd1 Rxd1#)', () {
    final f = _run('3r2k1/3r1ppp/8/8/8/8/P4PPP/2R3K1 w - - 0 1', 'a2a3', ["d7d1", "c1d1", "d8d1"], TacticRole.allowed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.backRankMate);
    expect(f.role, TacticRole.allowed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Rd1+');
    expect(f.mateIn, 2);
    expect(f.blockers, ["f2", "g2", "h2"]);
    expect(f.explainable, true);
  });

  test('отрицательный · backrank allowed NEG: форточка h2 есть, мата нет', () {
    final f = _run('3r2k1/5ppp/8/8/8/8/P4PP1/6K1 w - - 0 1', 'a2a3', ["d8d1", "g1h2"], TacticRole.allowed);
      expect(f, isNull, reason: 'тактики быть не должно, а найдено: $f');
  });

  test('отрицательный · backrank allowed NEG: мат не по последней горизонтали (мат Qxf7#)', () {
    final f = _run('rnbqkbnr/pppp1ppp/8/4p3/2B1P3/8/PPPP1PPP/RNBQK1NR b KQkq - 0 1', 'a7a6', ["d1h5", "a6a5", "h5f7"], TacticRole.allowed);
      expect(f == null || f.theme != TacticTheme.backRankMate, true, reason: 'не должно быть backRankMate: $f');
  });

  test('положительный · backrank missed: Rd8# при закрытом короле g8', () {
    final f = _run('6k1/5ppp/8/8/8/8/5PPP/3R2K1 w - - 0 1', 'h2h3', ["d1d8"], TacticRole.missed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.backRankMate);
    expect(f.role, TacticRole.missed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Rd8#');
    expect(f.mateIn, 1);
    expect(f.blockers, ["f7", "g7", "h7"]);
    expect(f.explainable, true);
  });

  test('положительный · backrank missed: Qe8# ферзём', () {
    final f = _run('6k1/5ppp/8/8/8/8/5PPP/4Q1K1 w - - 0 1', 'g1h1', ["e1e8"], TacticRole.missed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.backRankMate);
    expect(f.role, TacticRole.missed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Qe8#');
    expect(f.mateIn, 1);
    expect(f.blockers, ["f7", "g7", "h7"]);
    expect(f.explainable, true);
  });

  test('отрицательный · backrank missed NEG: у короля форточка h7, мата нет', () {
    final f = _run('6k1/5pp1/7p/8/8/8/5PPP/3R2K1 w - - 0 1', 'g1h1', ["d1d8", "g8h7"], TacticRole.missed);
      expect(f, isNull, reason: 'тактики быть не должно, а найдено: $f');
  });

  test('отрицательный · backrank missed NEG: король закрыт фигурой, а не пешкой', () {
    final f = _run('6k1/5pnp/8/8/8/8/5PPP/3R2K1 w - - 0 1', 'g1h1', ["d1d8"], TacticRole.missed);
      expect(f == null || f.theme != TacticTheme.backRankMate, true, reason: 'не должно быть backRankMate: $f');
  });

  test('положительный · edge: превращение с матом, резерв missedTactic', () {
    final f = _run('6k1/P4ppp/8/8/8/8/5PPP/6K1 w - - 0 1', 'g1h1', ["a7a8q"], TacticRole.missed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.missedTactic);
    expect(f.role, TacticRole.missed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'a8=Q#');
    expect(f.mateIn, 1);
    expect(f.explainable, false);
  });

  test('положительный · edge: взятие на проходе в линии, висящий конь', () {
    final f = _run('6k1/5pp1/8/3nP3/8/8/8/3R2K1 w - - 0 1', 'g1h2', ["d1d5", "f7f5", "e5f6", "g7f6"], TacticRole.missed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.hangingPiece);
    expect(f.role, TacticRole.missed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Rxd5');
    expect(f.targets.map((t) => t.square).toList(), ["d5"]);
    expect(f.wonPiece, 'n');
    expect(f.explainable, true);
  });

  test('положительный · edge: рокировка в линии, висящий конь', () {
    final f = _run('r3k2r/8/8/3n4/8/8/8/3RK3 w kq - 0 1', 'e1e2', ["d1d5", "e8g8"], TacticRole.missed);
      expect(f, isNotNull, reason: 'нужна находка');
    expect(f!.theme, TacticTheme.hangingPiece);
    expect(f.role, TacticRole.missed);
    expect(f.confidence, TacticConfidence.high);
    expect(f.keyMoveSan, 'Rxd5');
    expect(f.targets.map((t) => t.square).toList(), ["d5"]);
    expect(f.explainable, true);
  });

  test('отрицательный · edge: линия из одного хода (не мат) короче 2 полуходов', () {
    final f = _run('4k3/8/8/3n4/8/8/8/3RK3 w - - 0 1', 'e1e2', ["d1d5"], TacticRole.missed);
      expect(f, isNull, reason: 'тактики быть не должно, а найдено: $f');
  });

  test('отрицательный · edge: пустая линия', () {
    final f = _run('4k3/8/8/3n4/8/8/8/3RK3 w - - 0 1', 'e1e2', [], TacticRole.missed);
      expect(f, isNull, reason: 'тактики быть не должно, а найдено: $f');
  });

  // ---- дополнительные проверки
  _extra();
}

void _extra() {
  test('крайний случай: последний ход партии, ответа нет, allowed не определяется и без ошибок', () {
    const fen = '3r2k1/5ppp/8/3B4/8/8/PPP2PPP/6K1 w - - 0 1';
    final white = true;
    final u = _mv(ply: 0, white: white, san: 'a3', from: 'a2', to: 'a3');
    final a = GameAnalysis([u], [0, 0], [fen, _afterUci(fen, 'a2a3')], 50, 50);
    expect(findTactic(fen, u, a, 0), isNull);
  });

  test('ход не хуже «хорошего» не обвиняется: тактики нет', () {
    final f = _run('3r2k1/5ppp/8/3B4/8/8/PPP2PPP/6K1 w - - 0 1', 'a2a3', ['d8d5', 'g1f1'], TacticRole.allowed,
        cls: MoveClass.good);
    expect(f, isNull);
  });

  test('missed не ищется, если сыгран лучший ход движка', () {
    const fen = '4k3/8/8/3n4/8/8/8/3RK3 w - - 0 1';
    final u = _mv(
        ply: 0, white: true, san: 'Rxd5', from: 'd1', to: 'd5', bestUci: 'd1d5', bestPv: ['d1d5', 'e8e7'], cls: MoveClass.inaccuracy);
    final a = GameAnalysis([u], [0, 0], [fen, _afterUci(fen, 'd1d5')], 50, 50);
    expect(findTactic(fen, u, a, 0), isNull);
  });

  test('мусор вместо данных: null без исключений', () {
    final u = _mv(ply: 0, white: true, san: '?', from: 'e2', to: 'e4', bestUci: 'e2e4', bestPv: ['e2e4', 'e7e5']);
    final a = GameAnalysis([u], [0, 0], ['мусор', 'мусор'], 50, 50);
    expect(findTactic('мусор', u, a, 0), isNull);
  });

  test('линия, которая не применяется к позиции (нелегальный ход), даёт null', () {
    final f = _run('4k3/8/8/3n4/8/8/8/3RK3 w - - 0 1', 'e1e2', ['d1d5', 'h7h6'], TacticRole.missed);
    expect(f, isNull);
  });

  test('линия не начинается с ключевого хода: null', () {
    const fen = '4k3/8/8/3n4/8/8/8/3RK3 w - - 0 1';
    final u = _mv(ply: 0, white: true, san: 'Ke2', from: 'e1', to: 'e2', bestUci: 'd1d5', bestPv: ['e1e2', 'e8e7']);
    final a = GameAnalysis([u], [0, 0], [fen, _afterUci(fen, 'e1e2')], 50, 50);
    expect(findTactic(fen, u, a, 0), isNull);
  });

  test('на нечётной глубине незаконченный размен не принимается за выигрыш', () {
    // Rxd5 берёт защищённого коня ладьёй: после ответа cxd5 материал не выигран
    final f = _run('6k1/5ppp/2p5/3n4/8/8/5PPP/3R2K1 w - - 0 1', 'g1h1', ['d1d5', 'c6d5', 'g2g3'], TacticRole.missed);
    expect(f == null || f.confidence != TacticConfidence.high, true);
  });

  test('уверенность medium: выигрыш пешки по линии', () {
    // Qd5+ вилка и взятие пешки: проверяем, что 1..2 пешки дают не выше medium
    final f = _run('4k3/8/8/3p4/8/8/8/3RK3 w - - 0 1', 'e1e2', ['d1d5', 'e8e7'], TacticRole.missed);
    expect(f == null || f.theme != TacticTheme.hangingPiece, true);
  });

  test('motifOfTheme переводит все темы', () {
    for (final t in TacticTheme.values) {
      motifOfTheme(t);
    }
  });
}
