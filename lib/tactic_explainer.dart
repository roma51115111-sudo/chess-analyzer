// lib/tactic_explainer.dart
//
// Кеш объяснений тактики для открытого разбора партии (чистый Dart, без Flutter).
// Объяснение считается лениво при показе карточки и запоминается по номеру хода (ply);
// ключ партии (url) задаёт владелец объекта: один объект = одна партия.
//
// Проверка движком глубже (шаг 3.5): только для high/medium, не более [maxVerifications] на
// партию, в порядке убывания loss. Пока проверка не завершена, показывается уверенность по
// основной линии. Если движка нет или он упал, high понижается до medium.

import 'analyzer.dart';
import 'tactic_text.dart';
import 'tactics.dart';

/// Функция вызова движка (в приложении это engine.evaluate), подменяется в тестах.
typedef EvalFn = Future<(int, String, String)> Function(String fen, bool whiteToMove, {int movetimeMs});

class TacticExplainer {
  final GameAnalysis analysis;
  final bool userIsWhite;
  final String seedText;
  final EvalFn? eval;
  final int movetimeMs;
  final int maxVerifications;

  final Map<int, TacticExplanation?> _cache = {};
  final Set<int> _verified = {};
  final Set<int> _verifyPlanned = {};

  TacticExplainer({
    required this.analysis,
    required this.userIsWhite,
    this.seedText = '',
    this.eval,
    this.movetimeMs = 600,
    this.maxVerifications = 12,
  });

  /// Объяснение для хода [ply] (только ходы пользователя). Без движка, результат кешируется.
  TacticExplanation? explain(int ply) {
    if (_cache.containsKey(ply)) return _cache[ply];
    TacticExplanation? e;
    final moves = analysis.moves;
    if (ply >= 0 && ply < moves.length && moves[ply].white == userIsWhite) {
      e = explainTactic(moves[ply], moves, analysis.fens, seedText: seedText, userIsWhite: userIsWhite);
      if (e != null && !e.finding.explainable) e = null;
    }
    _cache[ply] = e;
    return e;
  }

  /// Нужна ли ходу [ply] проверка движком (есть находка, ещё не проверялась, лимит не выбран).
  bool needsVerification(int ply) {
    final e = explain(ply);
    return e != null && !_verified.contains(ply) && _allowedByBudget(ply);
  }

  /// Ходы партии с находками high/medium в порядке убывания loss; первые [maxVerifications].
  List<int> _budget() {
    final plies = <int>[];
    for (var i = 0; i < analysis.moves.length; i++) {
      if (explain(i) != null) plies.add(i);
    }
    plies.sort((a, b) => analysis.moves[b].loss.compareTo(analysis.moves[a].loss));
    return plies.take(maxVerifications).toList();
  }

  bool _allowedByBudget(int ply) => _budget().contains(ply);

  /// Проверяет ход [ply] движком и обновляет кеш. Возвращает итоговое объяснение (или null,
  /// если уверенность упала до low). Повторный вызов не запускает движок.
  Future<TacticExplanation?> ensureVerified(int ply) async {
    final e = explain(ply);
    if (e == null || _verified.contains(ply) || !_allowedByBudget(ply)) return e;
    if (!_verifyPlanned.add(ply)) return e;
    final f = e.finding;
    final fens = analysis.fens;
    // позиция, в которой ходит сторона-исполнитель ключевого хода
    final idx = f.role == TacticRole.missed ? ply : ply + 1;
    TacticFinding? out;
    if (idx >= fens.length || eval == null) {
      out = _downgradeHigh(f);
    } else {
      final fen = fens[idx];
      final mover = fen.split(' ').length > 1 && fen.split(' ')[1] == 'w';
      try {
        final (_, best, pv) = await eval!(fen, mover, movetimeMs: movetimeMs);
        final key = f.keyMoveUci;
        final same = best.length >= 4 && key.length >= 4 && best.substring(0, 4) == key.substring(0, 4);
        if (same) {
          out = f;
        } else {
          final pvList = pv.trim().isEmpty ? <String>[] : pv.trim().split(RegExp(r'\s+'));
          final sw = lineSwing(fen, pvList, mover);
          out = (sw != null && sw >= f.materialSwing - 0.5) ? f : f.withConfidence(TacticConfidence.low);
        }
      } catch (_) {
        out = _downgradeHigh(f);
      }
    }
    _verified.add(ply);
    _cache[ply] = out.confidence == TacticConfidence.low
        ? null
        : tacticText(out, seed: '$seedText#$ply', userIsWhite: userIsWhite);
    return _cache[ply];
  }

  TacticFinding _downgradeHigh(TacticFinding f) =>
      f.confidence == TacticConfidence.high ? f.withConfidence(TacticConfidence.medium) : f;
}
