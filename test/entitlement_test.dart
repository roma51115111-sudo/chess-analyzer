import 'package:chess_analyzer/entitlement.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_summaries.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('бесплатно: в очередь попадает не больше 20 партий', () async {
    final games = fakeSummaries(25);
    final store = await storeWith(const []);
    final r = applyAnalysisQuota([for (final g in games) g.info],
        store: store, needsAnalysis: (g) => !store.isAnalyzedV2(g.url), access: DebugProAccess(false));
    expect(r.limit, 20);
    expect(r.allowed.length, 20);
    expect(r.blocked, 5);
    expect(r.limitReached, isTrue);
  });

  test('Pro: до 100 партий', () async {
    final games = fakeSummaries(120);
    final store = await storeWith(const []);
    final r = applyAnalysisQuota([for (final g in games) g.info],
        store: store, needsAnalysis: (g) => !store.isAnalyzedV2(g.url), access: DebugProAccess(true));
    expect(r.allowed.length, 100);
    expect(r.blocked, 20);
  });

  test('уже разобранные учитываются в лимите; партии без задач, но с разбором, проходят всегда', () async {
    final games = fakeSummaries(26);
    final store = await storeWith(games.take(8));
    final r = applyAnalysisQuota([for (final g in games) g.info],
        store: store,
        // имитация: у разобранных ещё не собраны задачи, неразобранные тоже в очереди
        needsAnalysis: (g) => true,
        access: DebugProAccess(false));
    expect(r.alreadyAnalyzed, 8);
    expect(r.remaining, 12);
    expect(r.allowed.length, 8 + 12);
    expect(r.blocked, 6);
  });

  test('смена статуса приходит в поток changes', () async {
    final a = DebugProAccess(false);
    final seen = <bool>[];
    final sub = a.changes.listen(seen.add);
    a.set(true);
    a.set(true); // без изменений — события нет
    a.set(false);
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();
    expect(seen, [true, false]);
  });
}
