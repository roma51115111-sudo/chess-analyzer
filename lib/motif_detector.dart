import 'analyzer.dart';
import 'mistake_event.dart';
import 'tactics.dart';

// =============================================================================
// Тонкая обёртка: тема из tactics.dart -> MistakeMotif.
//
// Вся логика поиска тактики лежит в tactics.dart (findTactic). Здесь только перевод темы в
// мотив для статистики слабостей.
//
// Запасной путь: если findTactic ничего не вернул или вернул находку с уверенностью low
// (например, у хода нет главной линии bestPv: старые разборы и тесты, где задан только
// один ответ движка), берётся прежняя эвристика legacyDetectMotif (перенесена в tactics.dart
// без изменений). Поэтому результаты прежних тестов не меняются.
//
// Что НЕ ловится — см. шапку tactics.dart.
// =============================================================================

/// Определяет мотив ошибки пользователя.
///
/// [fenBefore] — позиция до хода пользователя, [m] — разбор этого хода (m.white — цвет
/// пользователя), [a] — разбор всей партии, [idx] — индекс хода в a.moves (== m.ply).
/// Никогда не бросает исключений: при любой проблеме с данными возвращает unknown.
MistakeMotif detectMotif(String fenBefore, MoveAnalysis m, GameAnalysis a, int idx) {
  try {
    final f = findTactic(fenBefore, m, a, idx);
    if (f != null && f.confidence != TacticConfidence.low) return motifOfTheme(f.theme);
  } catch (_) {
    // падение нового поиска не должно ломать статистику: идём по старому пути
  }
  return legacyDetectMotif(fenBefore, m, a, idx);
}
