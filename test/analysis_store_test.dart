import 'dart:convert';
import 'dart:io';

import 'package:chess_analyzer/mistake_event.dart';
import 'package:chess_analyzer/stats.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _v1 = {
  'i': 2,
  'm': 1,
  'b': 1,
  'br': 0,
  'n': 30,
  'a': 81.5,
  'p': [1, 2, 1],
};

GameSummary _v2Summary(int events) => GameSummary(
      inaccuracies: 1,
      mistakes: 1,
      blunders: 1,
      brilliants: 0,
      moves: 40,
      accuracy: 77,
      phaseErrors: const [1, 1, 1],
      events: [
        for (var i = 0; i < events; i++)
          MistakeEvent(
            gameUrl: 'u',
            ply: 20 + i,
            moveNo: 11 + i ~/ 2,
            phase: 1,
            cls: 5,
            loss: 12.34,
            winPctBefore: 64.2,
            winPctAfter: 51.9,
            clockLeftSec: 95,
            clockFraction: 0.53,
            spentSec: 7,
            timeTrouble: false,
            motif: MistakeMotif.values[i % MistakeMotif.values.length],
            missedWin: false,
            timeClass: 'blitz',
            userIsWhite: true,
            openingFamily: "Queen's Gambit Declined",
          ),
      ],
      wasWinning: true,
      resultConverted: false,
      endgameReached: true,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('v1 читается как запасной вариант: needsReanalysis, данные не теряются', () async {
    SharedPreferences.setMockInitialValues({
      'analysis_summaries_v1': jsonEncode({'https://chess.com/game/old': _v1}),
    });
    final store = AnalysisStore.forTest();
    await store.load();

    final s = store.of('https://chess.com/game/old')!;
    expect(s.needsReanalysis, isTrue);
    expect(s.events, isEmpty);
    expect(s.accuracy, 81.5);
    expect(s.errors, 4);
    expect(store.isAnalyzedV2('https://chess.com/game/old'), isFalse);

    // новая запись пишется в v2, v1 остаётся нетронутым
    await store.put('https://chess.com/game/new', _v2Summary(3));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('analysis_summaries_v2'), isNotNull);
    expect(prefs.getString('analysis_summaries_v1'), isNotNull);

    final again = AnalysisStore.forTest();
    await again.load();
    expect(again.count, 2);
    expect(again.isAnalyzedV2('https://chess.com/game/new'), isTrue);
    expect(again.of('https://chess.com/game/new')!.events.length, 3);
    expect(again.of('https://chess.com/game/new')!.events.first.gameUrl, 'https://chess.com/game/new');
    expect(again.of('https://chess.com/game/old')!.needsReanalysis, isTrue); // флаг переживает запись
  });

  test('повторный разбор старой партии заменяет запись v1 записью v2', () async {
    SharedPreferences.setMockInitialValues({
      'analysis_summaries_v1': jsonEncode({'g1': _v1}),
    });
    final store = AnalysisStore.forTest();
    await store.put('g1', _v2Summary(2));
    final again = AnalysisStore.forTest();
    await again.load();
    expect(again.isAnalyzedV2('g1'), isTrue);
    expect(again.of('g1')!.events.length, 2);
  });

  test('битые данные не роняют запуск', () async {
    SharedPreferences.setMockInitialValues({
      'analysis_summaries_v2': '{не json',
      'analysis_summaries_v1': jsonEncode({'ok': _v1, 'bad': 'строка вместо объекта'}),
    });
    final store = AnalysisStore.forTest();
    await store.load();
    expect(store.of('ok'), isNotNull);
    expect(store.of('bad'), isNull);
  });

  test('при превышении порога данные переезжают в файл, API тот же', () async {
    SharedPreferences.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('analysis_store_test');
    addTearDown(() => dir.deleteSync(recursive: true));

    final store = AnalysisStore.forTest(dirProvider: () async => dir, maxPrefsBytes: 500);
    await store.put('g1', _v2Summary(10));

    final file = File('${dir.path}${Platform.pathSeparator}${AnalysisStore.fileName}');
    expect(file.existsSync(), isTrue);
    expect((await SharedPreferences.getInstance()).getString('analysis_summaries_v2'), isNull);

    final again = AnalysisStore.forTest(dirProvider: () async => dir, maxPrefsBytes: 500);
    await again.load();
    expect(again.of('g1')!.events.length, 10);
  });

  test('объём: 100 партий x 10 событий укладываются в shared_preferences с запасом', () {
    final map = {for (var i = 0; i < 100; i++) 'https://www.chess.com/game/live/12345678$i': _v2Summary(10).toJson()};
    final bytes = utf8.encode(jsonEncode(map)).length;
    // ignore: avoid_print
    print('100 партий x 10 событий = $bytes байт');
    expect(bytes, lessThan(kAnalysisPrefsMaxBytes));
  });

  test('шаг 2.0: новые поля tm / hc / es сохраняются и читаются', () async {
    SharedPreferences.setMockInitialValues({});
    final store = AnalysisStore.forTest();
    await store.put(
      'g-new',
      const GameSummary(
        inaccuracies: 0,
        mistakes: 1,
        blunders: 0,
        brilliants: 0,
        moves: 40,
        accuracy: 80,
        phaseErrors: [0, 1, 0],
        timeTroubleMoves: 7,
        hasClocks: true,
        endgameStartWinPct: 63.456,
      ),
    );
    final again = AnalysisStore.forTest();
    await again.load();
    final s = again.of('g-new')!;
    expect(s.timeTroubleMoves, 7);
    expect(s.hasClocks, isTrue);
    expect(s.endgameStartWinPct, 63.46);
    expect(s.needsReanalysis, isFalse);

    final j = s.toJson();
    expect(j['tm'], 7);
    expect(j['hc'], true);
    expect(j['es'], 63.46);

    // партия, не дошедшая до эндшпиля: ключ 'es' есть, значение null, повторный разбор не нужен
    const noEg = GameSummary(
        inaccuracies: 0, mistakes: 0, blunders: 0, brilliants: 0, moves: 20, accuracy: 90, phaseErrors: [0, 0, 0]);
    final back = GameSummary.fromJson(noEg.toJson());
    expect(back.toJson().containsKey('es'), isTrue);
    expect(back.endgameStartWinPct, isNull);
    expect(back.needsReanalysis, isFalse);
  });

  test('шаг 2.0: запись v2 без tm / hc / es читается как needsReanalysis', () async {
    final old = {
      'i': 1,
      'm': 1,
      'b': 0,
      'br': 0,
      'n': 30,
      'a': 80.0,
      'p': [0, 1, 0],
      'ev': <dynamic>[],
      'ww': true,
      'rc': false,
      'eg': true,
    };
    SharedPreferences.setMockInitialValues({
      'analysis_summaries_v2': jsonEncode({
        'old-v2': old,
        'half': {...old, 'tm': 3, 'hc': true}, // нет 'es'
        'full': {...old, 'tm': 3, 'hc': true, 'es': null},
      }),
    });
    final store = AnalysisStore.forTest();
    await store.load();
    expect(store.isAnalyzedV2('old-v2'), isFalse);
    expect(store.of('old-v2')!.needsReanalysis, isTrue);
    expect(store.of('old-v2')!.errors, 2); // данные записи не теряются
    expect(store.isAnalyzedV2('half'), isFalse);
    expect(store.isAnalyzedV2('full'), isTrue);
  });
}
