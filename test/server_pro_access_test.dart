import 'package:chess_analyzer/entitlement.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_summaries.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('ServerProAccess: по умолчанию free; "pro" из /me включает Pro и шлёт событие один раз', () async {
    final a = ServerProAccess();
    expect(a.isPro, isFalse);
    final events = <bool>[];
    a.changes.listen(events.add);

    a.applyPlan('free'); // без изменений
    a.applyPlan('pro');
    a.applyPlan('pro');
    a.applyPlan('free');
    await Future<void>.delayed(Duration.zero);

    expect(events, [true, false]);
    expect(a.isPro, isFalse);
  });

  test('неизвестный тариф считается бесплатным', () {
    expect(ServerProAccess('enterprise').isPro, isFalse);
    expect(ServerProAccess('pro').isPro, isTrue);
  });

  test('лимиты не изменились и работают с ServerProAccess (free = 20)', () async {
    expect(kFreeAnalysisLimit, 20);
    expect(kProAnalysisLimit, 100);
    final games = fakeSummaries(25);
    final store = await storeWith(const []);
    final r = applyAnalysisQuota([for (final g in games) g.info],
        store: store, needsAnalysis: (g) => !store.isAnalyzedV2(g.url), access: ServerProAccess());
    expect(r.limit, 20);
    expect(r.allowed.length, 20);
  });
}
