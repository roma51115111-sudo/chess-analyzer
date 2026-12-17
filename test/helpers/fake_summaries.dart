import 'package:chess_analyzer/demo_data.dart';
import 'package:chess_analyzer/stats.dart';

export 'package:chess_analyzer/demo_data.dart' show FakeGame, fakeSummaries;

/// Кладёт партии в настоящий AnalysisStore.forTest (с мок-shared_preferences в тестах).
Future<AnalysisStore> storeWith(Iterable<FakeGame> games) async {
  final store = AnalysisStore.forTest();
  for (final g in games) {
    await store.put(g.info.url, g.summary);
  }
  return store;
}
