import 'dart:convert';

import 'package:chess_analyzer/stats.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_cloud.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('записи нет локально: принимается, один persist и одно уведомление', () async {
    final s = AnalysisStore.forTest();
    var notified = 0;
    s.addListener(() => notified++);

    final n = await s.mergeRemote({
      'g1': testSummary(accuracy: 81).toJson(),
      'g2': testSummary(accuracy: 62).toJson(),
    });

    expect(n, 2);
    expect(s.of('g1')!.accuracy, 81);
    expect(s.isAnalyzedV2('g2'), isTrue);
    expect(notified, 1);
    final raw = (await SharedPreferences.getInstance()).getString('analysis_summaries_v2')!;
    expect((jsonDecode(raw) as Map).keys, containsAll(['g1', 'g2']));
  });

  test('локальная запись требует повторного разбора: заменяется облачной', () async {
    final s = AnalysisStore.forTest();
    await s.put('g1', testSummary(accuracy: 10, needsReanalysis: true));
    expect(s.isAnalyzedV2('g1'), isFalse);

    final n = await s.mergeRemote({'g1': testSummary(accuracy: 90).toJson()});

    expect(n, 1);
    expect(s.of('g1')!.accuracy, 90);
    expect(s.isAnalyzedV2('g1'), isTrue);
  });

  test('локальная v2-запись не перезаписывается', () async {
    final s = AnalysisStore.forTest();
    await s.put('g1', testSummary(accuracy: 55));
    var notified = 0;
    s.addListener(() => notified++);

    final n = await s.mergeRemote({'g1': testSummary(accuracy: 99).toJson()});

    expect(n, 0);
    expect(s.of('g1')!.accuracy, 55);
    expect(notified, 0, reason: 'ничего не изменилось: подписчиков не беспокоим');
  });

  test('битая запись из облака пропускается, остальные принимаются', () async {
    final s = AnalysisStore.forTest();
    final n = await s.mergeRemote({
      'bad': {'p': 'не список', 'ev': 'не список'},
      'ok': testSummary().toJson(),
    });
    expect(n, 1);
    expect(s.of('ok'), isNotNull);
    expect(s.of('bad'), isNull);
  });

  test('exportRecord: ключ и toJson, после слияния читается обратно', () async {
    final s = AnalysisStore.forTest();
    await s.put('g1', testSummary(accuracy: 73));
    final rec = s.exportRecord('g1')!;
    expect(rec.key, 'g1');
    expect(rec.payload['a'], 73);
    expect(s.exportRecord('нет'), isNull);

    final other = AnalysisStore.forTest();
    await other.mergeRemote({rec.key: rec.payload});
    expect(other.of('g1')!.accuracy, 73);
  });

  test('clearAll: память и shared_preferences пусты, в том числе ключ v1', () async {
    SharedPreferences.setMockInitialValues({
      'analysis_summaries_v1': jsonEncode({'old': {'i': 1, 'm': 0, 'b': 0, 'n': 10, 'a': 70.0, 'p': [0, 0, 0]}}),
    });
    final s = AnalysisStore.forTest();
    await s.put('g1', testSummary());
    expect(s.count, 2);

    await s.clearAll();

    expect(s.count, 0);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('analysis_summaries_v2'), isNull);
    expect(prefs.getString('analysis_summaries_v1'), isNull);
  });
}
