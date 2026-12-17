// Тесты кеша объяснений и проверки движком глубже (шаг 3.5) на подменном движке.
import 'package:chess_analyzer/analyzer.dart';
import 'package:chess_analyzer/tactic_explainer.dart';
import 'package:chess_analyzer/tactics.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/tactic_fixtures.dart';

const _fen = '3r3k/6pp/8/4N3/8/8/PPP2PPP/6K1 w - - 0 1'; // missed-вилка: Nf7+ (high)
const _pv = ['e5f7', 'h8g8', 'f7d8', 'g7g6'];

GameAnalysis _game() {
  final m = mkMove(
    ply: 0,
    white: true,
    san: sanOf(_fen, 'g1h1'),
    from: 'g1',
    to: 'h1',
    bestUci: 'e5f7',
    bestPv: _pv,
  );
  return GameAnalysis([m], const [], [_fen], 0, 0);
}

TacticExplainer _mk(EvalFn? eval, {int max = 12}) => TacticExplainer(
      analysis: _game(), userIsWhite: true, seedText: 'u', eval: eval, maxVerifications: max);

void main() {
  test('без проверки движком: high по основной линии, результат кешируется', () {
    final x = _mk(null);
    final a = x.explain(0);
    expect(a, isNotNull);
    expect(a!.confidence, TacticConfidence.high);
    expect(identical(x.explain(0), a), true);
    expect(x.explain(5), isNull); // нет такого хода
    expect(x.explain(-1), isNull);
  });

  test('движок согласен с ключевым ходом: уверенность сохраняется, повторно движок не зовётся', () async {
    var calls = 0;
    final x = _mk((fen, w, {int movetimeMs = 150}) async {
      calls++;
      expect(movetimeMs >= 500 && movetimeMs <= 800, true);
      return (300, 'e5f7', 'e5f7 h8g8');
    });
    final e = await x.ensureVerified(0);
    expect(e!.confidence, TacticConfidence.high);
    await x.ensureVerified(0);
    expect(calls, 1);
  });

  test('движок предлагает другое и без такого же выигрыша: объяснение скрывается (low)', () async {
    final x = _mk((fen, w, {int movetimeMs = 150}) async => (0, 'a2a3', 'a2a3 h8g8'));
    expect(await x.ensureVerified(0), isNull);
    expect(x.explain(0), isNull);
  });

  test('движок предлагает другой ход с тем же материальным итогом: остаётся', () async {
    // Nd7 тоже выигрывает ладью в этой позиции? проверяем через ту же линию, другой первый ход
    final x = _mk((fen, w, {int movetimeMs = 150}) async => (300, 'e5d7', 'e5f7 h8g8 f7d8 g7g6'));
    // pv начинается с e5f7: lineSwing считает по pv, а не по best
    expect((await x.ensureVerified(0)), isNotNull);
  });

  test('движок упал или не задан: high понижается до medium', () async {
    final x = _mk((fen, w, {int movetimeMs = 150}) async => throw Exception('нет движка'));
    expect((await x.ensureVerified(0))!.confidence, TacticConfidence.medium);
    final y = _mk(null);
    expect((await y.ensureVerified(0))!.confidence, TacticConfidence.medium);
  });

  test('лимит проверок: при max=0 движок не вызывается', () async {
    var calls = 0;
    final x = _mk((fen, w, {int movetimeMs = 150}) async {
      calls++;
      return (0, 'e5f7', '');
    }, max: 0);
    expect(x.needsVerification(0), false);
    await x.ensureVerified(0);
    expect(calls, 0);
  });

  test('ход соперника не объясняется', () {
    final x = TacticExplainer(analysis: _game(), userIsWhite: false);
    expect(x.explain(0), isNull);
  });
}
