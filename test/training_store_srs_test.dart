import 'dart:convert';
import 'dart:math';

import 'package:chess_analyzer/analyzer.dart';
import 'package:chess_analyzer/chesscom_api.dart';
import 'package:chess_analyzer/entitlement.dart';
import 'package:chess_analyzer/mistake_event.dart';
import 'package:chess_analyzer/srs.dart';
import 'package:chess_analyzer/stats.dart';
import 'package:chess_analyzer/training.dart';
import 'package:chess_analyzer/training_policy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _start = 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1';

// ---------- Вспомогательное ----------

/// Свои часы и тариф: тесты не зависят от реального времени.
class _Env {
  DateTime now;
  final DebugProAccess access;
  late final TrainingStore store;

  _Env(this.now, {bool pro = false}) : access = DebugProAccess(pro) {
    store = TrainingStore.forTest(clock: () => now, access: access, random: Random(3));
  }

  void advanceDays(int n, {int hour = 9}) => now = DateTime(now.year, now.month, now.day + n, hour);
  int get nowMs => now.millisecondsSinceEpoch;
  int ms({int days = 0, int hours = 0}) => nowMs + days * kDayMs + hours * 3600000;
}

Future<_Env> _env({bool pro = false, DateTime? now}) async {
  SharedPreferences.setMockInitialValues({});
  final e = _Env(now ?? DateTime(2026, 12, 11, 9), pro: pro);
  await e.store.load();
  return e;
}

GameInfo _game(String url, {DateTime? date}) => GameInfo(
      pgn: '',
      url: url,
      timeClass: 'blitz',
      date: date ?? DateTime(2026),
      userIsWhite: true,
      opponent: 'x',
      userRating: 1500,
      opponentRating: 1500,
      outcome: 'loss',
    );

MoveAnalysis _mv(int ply, bool blunder, double loss) => MoveAnalysis(
      ply: ply,
      san: 'a3',
      white: ply.isEven,
      loss: loss,
      cls: blunder ? MoveClass.blunder : MoveClass.best,
      bestUci: 'e2e4',
      bestSan: 'e4',
      playedFrom: 'a2',
      playedTo: 'a3',
      evalBeforeCp: 0,
      evalAfterCp: -300,
      bestLine: '',
      explanation: '',
      capturedPiece: null,
      movedPiece: null,
      givesCheck: false,
    );

/// Добавляет в хранилище [count] новых задач из партии [url]; id = '$url#${2 * i}'.
Future<List<String>> _seed(TrainingStore s, String url, int count, {double Function(int i)? loss, DateTime? date}) async {
  final n = 2 * count + 2;
  final moves = [for (var p = 0; p < n; p++) _mv(p, p.isEven && p < 2 * count, p.isEven && p < 2 * count ? (loss?.call(p ~/ 2) ?? 20) : 20)];
  final a = GameAnalysis(moves, List.filled(n + 1, 0), List.filled(n + 1, _start), 80, 80);
  await s.addFromAnalysis(_game(url, date: date), a);
  return [for (var i = 0; i < count; i++) '$url#${2 * i}'];
}

TrainingPuzzle _p(TrainingStore s, String id) => s.all.firstWhere((p) => p.id == id);

/// Делает задачу повторением: уже отвечали, интервал и срок заданы.
void _review(TrainingPuzzle p, {required double interval, required int dueMs, int reps = 2, int lapses = 0}) {
  p.attempts = 3;
  p.solved = 3;
  p.intervalDays = interval;
  p.dueMs = dueMs;
  p.reps = reps;
  p.lapses = lapses;
}

Future<void> _answer(TrainingStore s, TrainingPuzzle p, {bool ok = true, bool first = true, int spent = 20000}) =>
    s.record(p, firstTry: ok && first, failed: !ok, spentMs: spent);

Map<String, dynamic> _legacy(String id, {int box = 0, int due = 0, int at = 0, int sv = 0}) => {
      'id': id,
      'fen': _start,
      'w': true,
      'ps': 'a3',
      'pu': 'a2a3',
      'bu': 'e2e4',
      'bs': 'e4',
      'bl': '',
      'c': 6,
      'l': 20.0,
      'ply': 0,
      'e': 0,
      'o': 'x',
      'd': 1700000000000,
      'box': box,
      'due': due,
      'at': at,
      'sv': sv,
    };

/// Читалка старой версии: только поля, которые знал прежний код.
Map<String, int> _oldReader(Map<String, dynamic> j) {
  expect(j['id'] is String, isTrue);
  expect(j['fen'] is String, isTrue);
  return {
    'box': (j['box'] as num?)?.toInt() ?? 0,
    'due': (j['due'] as num?)?.toInt() ?? 0,
    'at': (j['at'] as num?)?.toInt() ?? 0,
    'sv': (j['sv'] as num?)?.toInt() ?? 0,
  };
}

MistakeEvent _ev(String url, int ply, MistakeMotif motif) => MistakeEvent(
      gameUrl: url,
      ply: ply,
      moveNo: ply ~/ 2 + 1,
      phase: phaseOfPly(ply),
      cls: 6,
      loss: 20,
      winPctBefore: 50,
      winPctAfter: 30,
      timeTrouble: false,
      motif: motif,
      missedWin: false,
      timeClass: 'blitz',
      userIsWhite: true,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('миграция старого формата', () {
    final now = DateTime(2026, 12, 11, 9).millisecondsSinceEpoch;

    test('старый JSON читается, ничего не теряется, масштаб интервалов как в шаге 4.0', () async {
      final legacy = [
        _legacy('g#0'), // новая, попыток не было
        _legacy('g#2', box: 0, due: now - 1000, at: 2, sv: 1), // не решена
        _legacy('g#4', box: 2, due: now + 3 * kDayMs, at: 3, sv: 3),
        _legacy('g#6', box: 4, due: now + 14 * kDayMs, at: 5, sv: 5),
        _legacy('g#8', box: 5, due: now + 30 * kDayMs, at: 6, sv: 6),
      ];
      final raw = jsonEncode(legacy);
      SharedPreferences.setMockInitialValues({
        'training_puzzles_v1': raw,
        'training_processed_v1': ['u1', 'u2'],
      });
      final e = _Env(DateTime(2026, 12, 11, 9));
      await e.store.load();

      expect(e.store.total, 5); // ни одна не потеряна
      expect(e.store.isProcessed('u1'), isTrue);
      final fresh = _p(e.store, 'g#0');
      expect(fresh.isNew, isTrue);
      expect(fresh.attempts, 0);

      final failed = _p(e.store, 'g#2');
      expect((failed.intervalDays, failed.reps, failed.ease, failed.lapses, failed.relearn), (1.0, 0, 2.3, 0, false));
      expect(failed.dueMs, now - 1000); // срок сохраняется
      expect((failed.attempts, failed.solved), (2, 1));

      final b2 = _p(e.store, 'g#4');
      expect((b2.intervalDays, b2.reps), (3.0, 2));
      final b4 = _p(e.store, 'g#6');
      expect((b4.intervalDays, b4.reps), (14.0, 4));
      expect(b4.mastered, isFalse); // 14 < 21 дней: по новому правилу ещё не освоена
      final b5 = _p(e.store, 'g#8');
      expect((b5.intervalDays, b5.reps), (30.0, 5));
      expect(b5.mastered, isTrue);
      expect(e.store.masteredCount, 1);
      expect((b5.attempts, b5.solved), (6, 6));
    });

    test('копия старых данных откладывается один раз, новый формат пишется поверх', () async {
      final raw = jsonEncode([_legacy('g#0', box: 3, due: now + 7 * kDayMs, at: 4, sv: 4)]);
      SharedPreferences.setMockInitialValues({'training_puzzles_v1': raw});
      final e = _Env(DateTime(2026, 12, 11, 9));
      await e.store.load();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('training_puzzles_v1_before_srs'), raw);
      final written = (jsonDecode(prefs.getString('training_puzzles_v1')!) as List).first as Map<String, dynamic>;
      expect(written['iv'], 7.0);
      expect(written['rp'], 3);
    });

    test('запись нового формата читается старым кодом по обязательным и прежним полям', () async {
      final e = await _env();
      await _seed(e.store, 'u', 2);
      final p = _p(e.store, 'u#0');
      await _answer(e.store, p); // good: интервал 1 день, box 1
      final prefs = await SharedPreferences.getInstance();
      final list = (jsonDecode(prefs.getString('training_puzzles_v1')!) as List).cast<Map<String, dynamic>>();
      final old = _oldReader(list.firstWhere((j) => j['id'] == 'u#0'));
      expect(old['at'], 1);
      expect(old['sv'], 1);
      expect(old['box'], 1);
      expect(old['due'], p.dueMs);
      final untouched = _oldReader(list.firstWhere((j) => j['id'] == 'u#2'));
      expect(untouched['at'], 0);
      expect(untouched['box'], 0);
    });

    test('новый формат читается обратно без потерь', () async {
      final e = await _env();
      await _seed(e.store, 'u', 1);
      final p = _p(e.store, 'u#0');
      await _answer(e.store, p, ok: false); // again: lapses 1, relearn
      final back = TrainingPuzzle.fromJson(jsonDecode(jsonEncode(p.toJson())) as Map<String, dynamic>);
      expect(back.srs, p.srs);
      expect((back.attempts, back.solved), (p.attempts, p.solved));
      expect(back.relearn, isTrue);
    });
  });

  group('порядок в подходе', () {
    test('повторения: по убыванию overdueRatio; затем новые по убыванию потери', () async {
      final e = await _env();
      final ids = await _seed(e.store, 'u', 6, loss: (i) => [10.0, 50.0, 30.0, 20.0, 40.0, 60.0][i]);
      // A: ratio 2.0, C: 1.5, B: 0.5
      _review(_p(e.store, ids[0]), interval: 1, dueMs: e.ms(days: -2));
      _review(_p(e.store, ids[1]), interval: 10, dueMs: e.ms(days: -5));
      _review(_p(e.store, ids[2]), interval: 3, dueMs: e.nowMs - (4.5 * kDayMs).round()); // просрочка 4.5 / 3 = 1.5
      final s = e.store.buildSession();
      expect(s.take(3).map((p) => p.id).toList(), [ids[0], ids[2], ids[1]]);
      // дальше новые: потери 60, 40, 20 (ids 5, 4, 3 в порядке убывания)
      expect(s.skip(3).map((p) => p.id).toList(), [ids[5], ids[4], ids[3]]);
    });

    test('при равенстве срочности трудные раньше', () async {
      final e = await _env();
      final ids = await _seed(e.store, 'u', 3);
      for (final id in ids) {
        _review(_p(e.store, id), interval: 2, dueMs: e.ms(days: -2), lapses: id == ids[2] ? 3 : 0);
      }
      final s = e.store.buildSession();
      expect(s.first.id, ids[2]);
      expect(s.first.leech, isTrue);
    });

    test('доступность по календарным суткам: срок позже сегодня доступен, завтра нет', () async {
      final e = await _env();
      final ids = await _seed(e.store, 'u', 3);
      _review(_p(e.store, ids[0]), interval: 1, dueMs: e.ms(hours: 10)); // сегодня в 19:00
      _review(_p(e.store, ids[1]), interval: 1, dueMs: e.ms(days: 1)); // завтра в 9:00
      _review(_p(e.store, ids[2]), interval: 1, dueMs: e.ms(days: 1));
      expect(e.store.dueReviewCount, 1);
      expect(e.store.buildSession().map((p) => p.id).toList(), [ids[0]]);
      e.advanceDays(1, hour: 0); // завтра в 00:00, срока 9:00 ещё нет, но сутки уже завтрашние
      expect(e.store.dueReviewCount, 3);
    });

    test('размер подхода не больше 10', () async {
      final e = await _env(pro: true);
      await _seed(e.store, 'u', 40);
      expect(e.store.buildSession().length, 10);
      expect(e.store.buildSession(size: 4).length, 4);
    });
  });

  group('лимит новых задач', () {
    test('Free: 5 новых в день, лимит считается по журналу и не обходится повторным запуском', () async {
      final e = await _env();
      await _seed(e.store, 'u', 12);
      var s = e.store.buildSession();
      expect(s.length, 5);
      expect(s.every((p) => p.isNew), isTrue);
      expect(e.store.newAvailableToday, 5);

      for (final p in s.take(3)) {
        await _answer(e.store, p);
      }
      expect(e.store.newQuotaLeft, 2);
      s = e.store.buildSession(); // «ещё подход»
      expect(s.where((p) => p.isNew).length, 2);

      for (final p in s.where((p) => p.isNew)) {
        await _answer(e.store, p);
      }
      expect(e.store.newQuotaLeft, 0);
      expect(e.store.newLimitReached, isTrue);
      expect(e.store.buildSession().where((p) => p.isNew), isEmpty);
    });

    test('Free: режим any и размер подхода лимит не обходят', () async {
      final e = await _env();
      await _seed(e.store, 'u', 12);
      final s = e.store.buildSession(size: 50, any: true);
      expect(s.length, 5);
      for (final p in s) {
        await _answer(e.store, p);
      }
      final again = e.store.buildSession(size: 50, any: true);
      expect(again.where((p) => p.isNew), isEmpty);
      expect(again.length, 5); // решённые можно повторять, новых больше нет
    });

    test('лимит не касается повторений: Free получает все просроченные', () async {
      final e = await _env();
      final ids = await _seed(e.store, 'u', 25);
      for (final id in ids) {
        _review(_p(e.store, id), interval: 2, dueMs: e.ms(days: -1));
      }
      expect(e.store.dueReviewCount, 25);
      expect(e.store.buildSession().length, 10);
      expect(e.store.newLimitReached, isFalse);
    });

    test('Pro: без лимита; следующий день возвращает Free его 5', () async {
      final pro = await _env(pro: true);
      await _seed(pro.store, 'u', 12);
      expect(pro.store.newQuotaLeft, isNull);
      expect(pro.store.buildSession().length, 10);

      final e = await _env();
      await _seed(e.store, 'u', 12);
      for (final p in e.store.buildSession()) {
        await _answer(e.store, p);
      }
      expect(e.store.newQuotaLeft, 0);
      e.advanceDays(1);
      expect(e.store.newQuotaLeft, kFreeNewPerDay);
    });

    test('Free: фильтр по теме тоже подчиняется лимиту, счётчик по теме лимитом не урезается', () async {
      final e = await _env();
      final ids = await _seed(e.store, 'f', 8);
      final events = AnalysisStore.forTest();
      await events.put(
        'f',
        GameSummary(
          inaccuracies: 0,
          mistakes: 0,
          blunders: 8,
          brilliants: 0,
          moves: 40,
          accuracy: 70,
          phaseErrors: const [8, 0, 0],
          events: [for (var i = 0; i < 8; i++) _ev('f', 2 * i, MistakeMotif.fork)],
        ),
      );
      const f = PuzzleFilter(motif: MistakeMotif.fork);
      expect(e.store.countMatching(f, events: events), 8);
      expect(e.store.buildSession(size: 100, any: true, filter: f, events: events).length, 5);
      e.access.set(true);
      expect(e.store.buildSession(size: 100, any: true, filter: f, events: events).length, 8);
      expect(ids.length, 8);
    });

    test('границы Free/Pro лежат в константах', () {
      expect(kFreeNewPerDay, 5);
      expect(newPerDayLimit(false), kFreeNewPerDay);
      expect(newPerDayLimit(true), kProNewPerDay);
      expect(freezeAllowed(isPro: false), kFreeFreeze);
      expect(progressForecastAllowed(isPro: true), isTrue);
    });
  });

  group('провал и возврат в подходе', () {
    test('провалившаяся задача возвращается в конец один раз', () {
      final a = TrainingPuzzle(
        id: 'a', fen: _start, userIsWhite: true, playedSan: '', playedUci: '', bestUci: 'e2e4', bestSan: '', bestLine: '',
        cls: 6, loss: 10, ply: 0, evalBeforeCp: 0, opponent: '', dateMs: 0,
      );
      final b = TrainingPuzzle(
        id: 'b', fen: _start, userIsWhite: true, playedSan: '', playedUci: '', bestUci: 'e2e4', bestSan: '', bestLine: '',
        cls: 6, loss: 10, ply: 0, evalBeforeCp: 0, opponent: '', dateMs: 0,
      );
      final s = TrainingSession([a, b]);
      expect(s.uniqueCount, 2);
      expect(s.requeueFailed(a), isTrue);
      expect(s.length, 3);
      expect(s.queue.last.id, 'a');
      expect(s.requeueFailed(a), isFalse); // второй раз не возвращаем
      expect(s.length, 3);
      expect(s.advance(), isTrue);
      expect(s.advance(), isTrue);
      expect(s.current.id, 'a');
      expect(s.isLast, isTrue);
      expect(s.advance(), isFalse);
      expect(s.finished, isTrue);
    });

    test('провал: срок сейчас; возврат в тот же день решён: интервал не растёт, в цель дня второй раз не идёт', () async {
      final e = await _env();
      await _seed(e.store, 'u', 1);
      final p = _p(e.store, 'u#0');
      await _answer(e.store, p, ok: false);
      expect(p.relearn, isTrue);
      expect(p.lapses, 1);
      expect(p.dueMs, e.nowMs);
      expect(e.store.log.entryOn(e.now)!.done, 1);
      expect(e.store.log.entryOn(e.now)!.failed, 1);
      // не решена: при следующем запуске в тот же день снова в подходе
      expect(e.store.buildSession().map((x) => x.id).toList(), ['u#0']);

      e.now = e.now.add(const Duration(minutes: 5));
      await _answer(e.store, p, first: false); // решена со второй попытки
      expect(p.relearn, isFalse);
      expect(p.intervalDays, 1);
      expect(p.dueMs, e.nowMs + kDayMs);
      final day = e.store.log.entryOn(e.now)!;
      expect(day.done, 1); // возврат второй раз не считается
      expect(day.failed, 1);
      expect(day.firstTry, 0);
      expect(day.newSeen, 1);
      expect(e.store.buildSession(), isEmpty);
    });

    test('повторный провал в возврате не множит штраф', () async {
      final e = await _env();
      await _seed(e.store, 'u', 1);
      final p = _p(e.store, 'u#0');
      await _answer(e.store, p, ok: false);
      await _answer(e.store, p, ok: false);
      expect(p.lapses, 1);
      expect(p.relearn, isTrue);
    });
  });

  group('запись ответов', () {
    test('оценки: easy (быстро с первой попытки), good, hard', () async {
      final e = await _env();
      await _seed(e.store, 'u', 3);
      final easy = _p(e.store, 'u#0'), good = _p(e.store, 'u#2'), hard = _p(e.store, 'u#4');
      await _answer(e.store, easy, spent: 5000);
      await _answer(e.store, good, spent: kEasyMs + 1);
      await _answer(e.store, hard, first: false, spent: 1000);
      expect((easy.intervalDays, easy.reps), (3.0, 1));
      expect(easy.spentMs, 5000);
      expect((good.intervalDays, good.reps), (1.0, 1));
      expect((hard.intervalDays, hard.reps), (1.0, 0));
      expect(hard.ease, closeTo(2.15, 1e-9));
      final day = e.store.log.entryOn(e.now)!;
      expect((day.done, day.firstTry, day.failed, day.newSeen), (3, 2, 0, 3));
      expect(day.ms, 5000 + kEasyMs + 1 + 1000);
    });

    test('досрочное повторение: верный ответ не двигает расписание и цель, провал учитывается', () async {
      final e = await _env();
      await _seed(e.store, 'u', 2);
      final a = _p(e.store, 'u#0'), b = _p(e.store, 'u#2');
      _review(a, interval: 7, dueMs: e.ms(days: 5), reps: 3);
      _review(b, interval: 7, dueMs: e.ms(days: 5), reps: 3);
      final before = a.srs;
      await _answer(e.store, a);
      expect(a.srs, before);
      expect(a.attempts, 4); // счётчики старого формата растут
      expect(e.store.log.entryOn(e.now), isNull); // цель дня не тронута

      await _answer(e.store, b, ok: false);
      expect(b.lapses, 1);
      expect(b.relearn, isTrue);
      expect(e.store.log.entryOn(e.now)!.done, 1);
    });
  });

  group('расписание и числа на экране', () {
    test('forecast по реальным срокам; сегодня равно dueReviewCount; завтра равно tomorrowCount', () async {
      final e = await _env();
      final ids = await _seed(e.store, 'u', 8);
      _review(_p(e.store, ids[0]), interval: 1, dueMs: e.ms(days: -3)); // просрочена: сегодня
      _review(_p(e.store, ids[1]), interval: 1, dueMs: e.ms(hours: 5)); // сегодня
      _review(_p(e.store, ids[2]), interval: 1, dueMs: e.ms(days: 1)); // завтра
      _review(_p(e.store, ids[3]), interval: 1, dueMs: e.ms(days: 1, hours: 8));
      _review(_p(e.store, ids[4]), interval: 3, dueMs: e.ms(days: 3));
      _review(_p(e.store, ids[5]), interval: 9, dueMs: e.ms(days: 6));
      _review(_p(e.store, ids[6]), interval: 9, dueMs: e.ms(days: 12)); // за пределами недели
      // ids[7] новая: в расписание повторений не входит
      final f = e.store.forecast();
      expect(f, [2, 2, 0, 1, 0, 0, 1]);
      expect(f[0], e.store.dueReviewCount);
      expect(f[1], e.store.tomorrowCount);
      expect(e.store.daysToNextReview, 0);
    });

    test('освоено, трудные и топ трудных считаются из самих задач', () async {
      final e = await _env();
      final ids = await _seed(e.store, 'u', 5, loss: (i) => 10.0 + i);
      _review(_p(e.store, ids[0]), interval: 30, dueMs: e.ms(days: 20), reps: 4);
      _review(_p(e.store, ids[1]), interval: 2, dueMs: e.ms(days: 1), lapses: 4);
      _review(_p(e.store, ids[2]), interval: 2, dueMs: e.ms(days: 1), lapses: 3);
      _review(_p(e.store, ids[3]), interval: 2, dueMs: e.ms(days: 1), lapses: 1);
      expect(e.store.masteredCount, 1);
      expect(e.store.leechCount, 2);
      expect(e.store.hardest().map((p) => p.id).toList(), [ids[1], ids[2], ids[3]]);
      expect(e.store.newCount, 1);
    });

    test('освоено по темам берётся из событий по ключу puzzle.id', () async {
      final e = await _env();
      final ids = await _seed(e.store, 'f', 4);
      _review(_p(e.store, ids[0]), interval: 30, dueMs: e.ms(days: 20), reps: 4);
      final events = AnalysisStore.forTest();
      await events.put(
        'f',
        GameSummary(
          inaccuracies: 0,
          mistakes: 0,
          blunders: 4,
          brilliants: 0,
          moves: 40,
          accuracy: 70,
          phaseErrors: const [4, 0, 0],
          events: [
            _ev('f', 0, MistakeMotif.fork),
            _ev('f', 2, MistakeMotif.fork),
            _ev('f', 4, MistakeMotif.pin),
            // ply 6 события нет: в темах не участвует
          ],
        ),
      );
      final t = e.store.topicProgress(events: events);
      expect(t.length, 2);
      expect((t[0].motif, t[0].total, t[0].mastered), (MistakeMotif.fork, 2, 1));
      expect((t[1].motif, t[1].total, t[1].mastered), (MistakeMotif.pin, 1, 0));
    });

    test('освоенные и трудные при переполнении: удаляются освоенные, потом новые, трудные последними', () async {
      final e = await _env(pro: true);
      for (var g = 0; g < 10; g++) {
        await _seed(e.store, 'g$g', 59, date: DateTime(2026, 1, 1 + g)); // 590 задач
      }
      final base = e.store.all..sort((a, b) => a.dateMs.compareTo(b.dateMs));
      final mastered = base.take(10).toList(); // самые старые, освоены
      final leeches = base.skip(10).take(10).toList(); // следом, трудные
      for (final p in mastered) {
        _review(p, interval: 40, dueMs: e.ms(days: 30), reps: 5);
      }
      for (final p in leeches) {
        _review(p, interval: 2, dueMs: e.ms(days: 1), lapses: 3);
      }
      await _seed(e.store, 'g10', 30, date: DateTime(2026, 6, 1)); // 620 > 600
      expect(e.store.total, kMaxPuzzles);
      final ids = e.store.all.map((p) => p.id).toSet();
      expect(mastered.any((p) => ids.contains(p.id)), isFalse); // освоенные ушли первыми
      expect(leeches.every((p) => ids.contains(p.id)), isTrue); // трудные остались
    });
  });

  group('серия через хранилище', () {
    Future<void> day(_Env e, {int tasks = 5}) async {
      var n = 0;
      while (n < tasks) {
        final s = e.store.buildSession(size: tasks - n);
        if (s.isEmpty) break;
        for (final p in s) {
          await _answer(e.store, p);
          n++;
        }
      }
    }

    test('цель 5: серия растёт по дням, не обнуляется до конца сегодняшнего дня', () async {
      final e = await _env();
      await _seed(e.store, 'u', 30);
      await day(e);
      expect(e.store.streak().current, 1);
      e.advanceDays(1);
      expect(e.store.streak().current, 1); // сегодня ещё не засчитан: серия до вчера
      await day(e);
      expect(e.store.streak().current, 2);
      expect(e.store.log.entryOn(e.now)!.done, 5);
    });

    test('Free: пропуск рвёт серию; Pro: один пропущенный день закрывает заморозка', () async {
      Future<int> run(bool pro) async {
        final e = await _env(pro: pro);
        await _seed(e.store, 'u', 40);
        await day(e);
        e.advanceDays(2); // один день пропущен
        await day(e);
        return e.store.streak().current;
      }

      expect(await run(false), 1);
      expect(await run(true), 2);
    });

    test('серия через переход на летнее время', () async {
      final e = await _env(now: DateTime(2026, 3, 27, 9));
      await _seed(e.store, 'u', 40);
      for (var i = 0; i < 5; i++) {
        // 27, 28, 29 (переход), 30, 31 марта
        await day(e);
        if (i < 4) e.advanceDays(1);
      }
      expect(e.store.streak().current, 5);
    });

    test('смена цели не переписывает прошлые дни', () async {
      final e = await _env();
      await _seed(e.store, 'u', 30);
      await day(e);
      e.advanceDays(1);
      await e.store.setGoal(10);
      await day(e, tasks: 5); // меньше новой цели
      expect(e.store.streak().current, 1); // вчера 5 из 5 остаётся засчитанным, сегодня 5 из 10 нет
      expect(e.store.log.entryOn(e.now)!.goal, 10);
    });

    test('пауза только в Pro', () async {
      final free = await _env();
      expect(await free.store.startPause(3), 0);
      final pro = await _env(pro: true);
      expect(await pro.store.startPause(3), 3);
      expect(pro.store.log.pausedDays.length, 3);
    });
  });

  group('хранение между запусками', () {
    test('расписание и журнал переживают перезапуск', () async {
      final e = await _env();
      await _seed(e.store, 'u', 3);
      final p = _p(e.store, 'u#0');
      await _answer(e.store, p, spent: 3000);
      final due = p.dueMs;

      final again = TrainingStore.forTest(clock: () => e.now, access: e.access);
      await again.load();
      final q = again.all.firstWhere((x) => x.id == 'u#0');
      expect(q.dueMs, due);
      expect(q.intervalDays, 3);
      expect(again.log.entryOn(e.now)!.newSeen, 1);
      expect(again.newQuotaLeft, 4);
    });
  });

  group('симуляция 120 дней (Free)', () {
    test('лёгкие растут, трудные короткие; ни одна не повторяется чаще раза в сутки вне relearn', () async {
      final e = await _env();
      await _seed(e.store, 'u', 30);
      final ids = [for (var i = 0; i < 30; i++) 'u#${2 * i}'];
      final stability = {for (var i = 0; i < 30; i++) ids[i]: i < 15 ? 400.0 : 3.0};
      final rng = Random(11);
      final maxInterval = {for (final id in ids) id: 0.0};
      var violations = 0;
      var biggest = 0;

      for (var day = 0; day < 120; day++) {
        final outsideRelearnToday = <String, int>{};
        for (var round = 0; round < 25; round++) {
          final batch = e.store.buildSession();
          if (batch.isEmpty) break;
          biggest = max(biggest, batch.length);
          final session = TrainingSession(batch);
          while (!session.finished) {
            final p = session.current;
            final wasRelearn = p.relearn;
            final iv = p.intervalDays == 0 ? 1 : p.intervalDays;
            final recalled = rng.nextDouble() < exp(-iv / stability[p.id]!);
            if (!wasRelearn) {
              outsideRelearnToday[p.id] = (outsideRelearnToday[p.id] ?? 0) + 1;
              if (outsideRelearnToday[p.id]! > 1) violations++;
            }
            await _answer(e.store, p, ok: recalled);
            maxInterval[p.id] = max(maxInterval[p.id]!, p.intervalDays);
            if (!recalled) session.requeueFailed(p);
            session.advance();
            e.now = e.now.add(const Duration(seconds: 30));
          }
        }
        expect(e.store.log.entryOn(e.now)?.newSeen ?? 0, lessThanOrEqualTo(kFreeNewPerDay));
        e.advanceDays(1);
      }

      double median(List<double> v) {
        final s = [...v]..sort();
        return s[s.length ~/ 2];
      }

      expect(violations, 0);
      expect(biggest, lessThanOrEqualTo(10));
      expect(median(ids.take(15).map((i) => maxInterval[i]!).toList()), greaterThanOrEqualTo(60));
      expect(median(ids.skip(15).map((i) => maxInterval[i]!).toList()), lessThan(15));
      expect(e.store.leechCount, greaterThan(7));
      expect(e.store.newCount, 0); // за 6 дней все 30 введены по 5 в день
    });
  });
}
