import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'analyzer.dart';
import 'chesscom_api.dart';
import 'entitlement.dart' show ProAccess, proAccess;
import 'mistake_event.dart';
import 'srs.dart';
import 'stats.dart' show AnalysisStore;
import 'training_log.dart';
import 'training_policy.dart';

/// Источник времени. В приложении DateTime.now, в тестах подставляются свои часы.
typedef Clock = DateTime Function();

/// Сколько задач храним. Выше предела удаляются сначала освоенные, потом самые старые.
const int kMaxPuzzles = 600;

/// Задача «найди лучший ход»: позиция из вашей партии, где вы ошиблись.
class TrainingPuzzle {
  final String id; // ссылка на партию + номер хода
  final String fen; // позиция ДО ошибочного хода, ходит пользователь
  final bool userIsWhite;
  final String playedSan; // что вы сыграли в партии
  final String playedUci;
  final String bestUci;
  final String bestSan;
  final String bestLine;
  final int cls; // индекс MoveClass (ошибка или грубая ошибка)
  final double loss; // потеря шансов на победу, %
  final int ply;
  final int evalBeforeCp; // оценка позиции до хода, с точки зрения белых
  final String opponent;
  final int dateMs;

  // Повторение. Источник истины: intervalDays, ease, lapses, reps, lastMs, relearn, dueMs.
  double intervalDays;
  double ease;
  int lapses;
  int reps;
  int lastMs;
  bool relearn;
  int? spentMs; // время последнего решения, мс
  int dueMs;

  // Счётчики, которые старые версии тоже понимают.
  int attempts;
  int solved;

  TrainingPuzzle({
    required this.id,
    required this.fen,
    required this.userIsWhite,
    required this.playedSan,
    required this.playedUci,
    required this.bestUci,
    required this.bestSan,
    required this.bestLine,
    required this.cls,
    required this.loss,
    required this.ply,
    required this.evalBeforeCp,
    required this.opponent,
    required this.dateMs,
    this.intervalDays = 0,
    this.ease = kEaseStart,
    this.lapses = 0,
    this.reps = 0,
    this.lastMs = 0,
    this.relearn = false,
    this.spentMs,
    this.dueMs = 0,
    this.attempts = 0,
    this.solved = 0,
  });

  SrsState get srs => SrsState(
        intervalDays: intervalDays,
        ease: ease,
        lapses: lapses,
        reps: reps,
        lastMs: lastMs,
        relearn: relearn,
        dueMs: dueMs,
      );

  void applySrs(SrsState s) {
    intervalDays = s.intervalDays;
    ease = s.ease;
    lapses = s.lapses;
    reps = s.reps;
    lastMs = s.lastMs;
    relearn = s.relearn;
    dueMs = s.dueMs;
  }

  /// Старая «коробка» 0..5, только производное значение для старых версий.
  int get box => legacyBoxFor(srs, attempts: attempts);

  bool get isNew => attempts == 0;
  bool get mastered => !isNew && srs.mastered;
  bool get leech => srs.leech;
  bool isDue(int nowMs) => attempts == 0 || dueMs <= nowMs;
  MoveClass get moveClass => MoveClass.values[cls.clamp(0, MoveClass.values.length - 1).toInt()];

  Map<String, dynamic> toJson() => {
        'id': id,
        'fen': fen,
        'w': userIsWhite,
        'ps': playedSan,
        'pu': playedUci,
        'bu': bestUci,
        'bs': bestSan,
        'bl': bestLine,
        'c': cls,
        'l': loss,
        'ply': ply,
        'e': evalBeforeCp,
        'o': opponent,
        'd': dateMs,
        // старые поля: box пишется как производное
        'box': box,
        'due': dueMs,
        'at': attempts,
        'sv': solved,
        // новые поля
        'iv': intervalDays,
        'ez': ease,
        'lp': lapses,
        'rp': reps,
        'lm': lastMs,
        'rl': relearn,
        if (spentMs != null) 'sm': spentMs,
      };

  /// Читает и новый, и старый формат. Старый (без 'iv') переносится по правилам [migrateLegacyBox].
  factory TrainingPuzzle.fromJson(Map<String, dynamic> j) {
    final attempts = (j['at'] as num?)?.toInt() ?? 0;
    final due = (j['due'] as num?)?.toInt() ?? 0;
    final SrsState s;
    if (j['iv'] is num) {
      s = SrsState(
        intervalDays: (j['iv'] as num).toDouble().clamp(0, kMaxIntervalDays).toDouble(),
        ease: ((j['ez'] as num?)?.toDouble() ?? kEaseStart).clamp(kEaseMin, kEaseMax).toDouble(),
        lapses: (j['lp'] as num?)?.toInt() ?? 0,
        reps: (j['rp'] as num?)?.toInt() ?? 0,
        lastMs: (j['lm'] as num?)?.toInt() ?? 0,
        relearn: j['rl'] as bool? ?? false,
        dueMs: due,
      );
    } else {
      s = migrateLegacyBox(box: (j['box'] as num?)?.toInt() ?? 0, dueMs: due, attempts: attempts);
    }
    return TrainingPuzzle(
      id: j['id'] as String,
      fen: j['fen'] as String,
      userIsWhite: j['w'] as bool? ?? true,
      playedSan: j['ps'] as String? ?? '',
      playedUci: j['pu'] as String? ?? '',
      bestUci: j['bu'] as String? ?? '',
      bestSan: j['bs'] as String? ?? '',
      bestLine: j['bl'] as String? ?? '',
      cls: (j['c'] as num?)?.toInt() ?? 0,
      loss: (j['l'] as num?)?.toDouble() ?? 0,
      ply: (j['ply'] as num?)?.toInt() ?? 0,
      evalBeforeCp: (j['e'] as num?)?.toInt() ?? 0,
      opponent: j['o'] as String? ?? '',
      dateMs: (j['d'] as num?)?.toInt() ?? 0,
      intervalDays: s.intervalDays,
      ease: s.ease,
      lapses: s.lapses,
      reps: s.reps,
      lastMs: s.lastMs,
      relearn: s.relearn,
      spentMs: (j['sm'] as num?)?.toInt(),
      dueMs: s.dueMs,
      attempts: attempts,
      solved: (j['sv'] as num?)?.toInt() ?? 0,
    );
  }

  /// Нужен ли записи перенос из старого формата.
  static bool isLegacyJson(Map<String, dynamic> j) => j['iv'] is! num;
}

/// Фильтр задач по теме слабости. Задачи не хранят мотив, фазу и цейтнот, поэтому они берутся
/// из событий [AnalysisStore] по ключу '${gameUrl}#${ply}' == puzzle.id.
class PuzzleFilter {
  final MistakeMotif? motif;
  final int? phase;

  /// true — только ошибки в цейтноте; false — только вне цейтнота; null — не важно.
  final bool? timeTrouble;

  const PuzzleFilter({this.motif, this.phase, this.timeTrouble});

  bool get isEmpty => motif == null && phase == null && timeTrouble == null;

  bool matches(MistakeEvent e) =>
      (motif == null || e.motif == motif) &&
      (phase == null || e.phase == phase) &&
      (timeTrouble == null || e.timeTrouble == timeTrouble);
}

/// Если после фильтра задач меньше этого числа, тренировка не запускается.
const int kMinFilteredPuzzles = 3;

const String kFewPuzzlesRu = 'Мало задач по этой теме, разберите ещё партии';

/// Освоено из всего по одной теме.
class TopicProgress {
  final MistakeMotif motif;
  final int total;
  final int mastered;
  const TopicProgress(this.motif, this.total, this.mastered);
}

/// Один подход: очередь задач. Провалившаяся задача возвращается в конец этой же очереди один раз.
class TrainingSession {
  TrainingSession(List<TrainingPuzzle> puzzles)
      : _queue = [...puzzles],
        uniqueCount = puzzles.length;

  final List<TrainingPuzzle> _queue;

  /// Сколько разных задач в подходе (возвраты не считаются).
  final int uniqueCount;
  final Set<String> _requeued = {};
  int index = 0;

  int get length => _queue.length;
  bool get isEmpty => _queue.isEmpty;
  bool get finished => index >= _queue.length;
  bool get isLast => index + 1 >= _queue.length;
  TrainingPuzzle get current => _queue[index];
  List<TrainingPuzzle> get queue => List.unmodifiable(_queue);

  /// Ставит провалившуюся задачу в конец очереди. Возвращает true, если поставил
  /// (второй раз ту же задачу в этом подходе не возвращаем).
  bool requeueFailed(TrainingPuzzle p) {
    if (!_requeued.add(p.id)) return false;
    _queue.add(p);
    return true;
  }

  /// Переход к следующей задаче. Возвращает false, если подход закончился.
  bool advance() {
    index++;
    return index < _queue.length;
  }
}

/// Хранилище задач на диске (shared_preferences) с интервальным повторением (см. srs.dart).
class TrainingStore extends ChangeNotifier {
  TrainingStore._()
      : _clock = DateTime.now,
        _access = (() => proAccess),
        _random = math.Random(),
        log = TrainingLog();

  /// Для тестов: свои часы, журнал, тариф и генератор случайных чисел.
  TrainingStore.forTest({Clock? clock, TrainingLog? log, ProAccess? access, math.Random? random})
      : _clock = clock ?? DateTime.now,
        _access = (() => access ?? proAccess),
        _random = random ?? math.Random(1),
        log = log ?? TrainingLog();

  static final TrainingStore instance = TrainingStore._();

  static const _key = 'training_puzzles_v1';
  static const _backupKey = 'training_puzzles_v1_before_srs';
  static const _doneKey = 'training_processed_v1';
  static const _maxProcessed = 3000;

  final Clock _clock;
  final ProAccess Function() _access;
  final math.Random _random;

  /// Дневной журнал и серия.
  final TrainingLog log;

  final Map<String, TrainingPuzzle> _map = {};
  final Set<String> _processed = {};
  Future<void>? _loading;

  DateTime now() => _clock();
  bool get isPro => _access().isPro;

  Future<void> load() => _loading ??= _doLoad();

  Future<void> _doLoad() async {
    var migrated = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw != null) {
        var legacy = 0;
        for (final e in jsonDecode(raw) as List) {
          final m = e as Map<String, dynamic>;
          if (TrainingPuzzle.isLegacyJson(m)) legacy++;
          final p = TrainingPuzzle.fromJson(m);
          _map[p.id] = p;
        }
        if (legacy > 0) {
          // один раз откладываем копию старых данных, прежде чем записать новый формат
          if (prefs.getString(_backupKey) == null) await prefs.setString(_backupKey, raw);
          migrated = true;
        }
      }
      _processed.addAll(prefs.getStringList(_doneKey) ?? const []);
    } catch (_) {
      // повреждённые данные игнорируем
    }
    await log.load();
    if (migrated) await _save();
    notifyListeners();
  }

  // ---------- Счётчики: всё считается из тех же задач и их расписания ----------

  /// Все сохранённые задачи (например, чтобы найти ключевые ошибки конкретной партии).
  List<TrainingPuzzle> get all => _map.values.toList();

  int get total => _map.length;
  int get masteredCount => _map.values.where((p) => p.mastered).length;
  int get leechCount => _map.values.where((p) => !p.isNew && p.leech).length;
  int get newCount => _map.values.where((p) => p.isNew).length;

  /// Повторения, доступные сегодня (не новые): срок до конца сегодняшнего локального дня.
  int get dueReviewCount {
    final end = localDayStartMs(_clock(), 1) - 1;
    return _map.values.where((p) => !p.isNew && p.dueMs <= end).length;
  }

  /// Сколько новых задач ещё можно взять сегодня. null — без предела.
  int? get newQuotaLeft {
    final limit = newPerDayLimit(_access().isPro);
    if (limit == null) return null;
    final seen = log.entryOn(_clock())?.newSeen ?? 0;
    return math.max(0, limit - seen);
  }

  /// Новые задачи, которые можно показать сегодня.
  int get newAvailableToday {
    final q = newQuotaLeft;
    return q == null ? newCount : math.min(newCount, q);
  }

  /// Дневной лимит новых исчерпан, хотя новые задачи есть.
  bool get newLimitReached => newQuotaLeft == 0 && newCount > 0;

  /// Всё, что можно пройти сегодня: повторения плюс доступные новые.
  int get dueCount => dueReviewCount + newAvailableToday;

  /// Сколько задач вернётся в каждый из ближайших [days] дней (0 — сегодня, включая просроченные).
  /// Считается по реальным срокам dueMs, по календарным дням.
  List<int> forecast({int days = 7}) {
    final n = _clock();
    final starts = [for (var i = 0; i <= days; i++) localDayStartMs(n, i)];
    final counts = List<int>.filled(days, 0);
    for (final p in _map.values) {
      if (p.isNew) continue;
      if (p.dueMs < starts[1]) {
        counts[0]++;
        continue;
      }
      for (var i = 1; i < days; i++) {
        if (p.dueMs >= starts[i] && p.dueMs < starts[i + 1]) {
          counts[i]++;
          break;
        }
      }
    }
    return counts;
  }

  /// Сколько задач вернётся завтра.
  int get tomorrowCount => forecast(days: 2)[1];

  /// Через сколько календарных дней ближайшее повторение (0 — сегодня). null, если повторений нет.
  int? get daysToNextReview {
    final n = _clock();
    int? best;
    for (final p in _map.values) {
      if (p.isNew) continue;
      var d = 0;
      while (p.dueMs >= localDayStartMs(n, d + 1) && d < 365) {
        d++;
      }
      if (best == null || d < best) best = d;
    }
    return best;
  }

  /// Самые трудные: больше всего провалов, затем по потере. Только те, что хоть раз забывались.
  List<TrainingPuzzle> hardest({int n = 5}) {
    final list = _map.values.where((p) => p.lapses > 0).toList()
      ..sort((a, b) {
        final c = b.lapses.compareTo(a.lapses);
        if (c != 0) return c;
        final l = b.loss.compareTo(a.loss);
        return l != 0 ? l : a.id.compareTo(b.id);
      });
    return list.take(n).toList();
  }

  /// Серия по журналу. Заморозка работает только в Pro; дни паузы учитываются всегда.
  StreakResult streak() => computeStreak(
        log.days,
        _clock(),
        log.goal,
        freezesPerMonth: freezeAllowed(isPro: _access().isPro) ? kProFreezesPerMonth : 0,
        pausedDays: log.pausedDays,
      );

  /// Освоено из всего по мотивам ошибок (мотив берётся из событий разбора по ключу puzzle.id).
  List<TopicProgress> topicProgress({AnalysisStore? events}) {
    final byKey = <String, MistakeEvent>{
      for (final e in (events ?? AnalysisStore.instance).allEvents) '${e.gameUrl}#${e.ply}': e,
    };
    final total = <MistakeMotif, int>{};
    final mastered = <MistakeMotif, int>{};
    for (final p in _map.values) {
      final e = byKey[p.id];
      if (e == null) continue;
      total[e.motif] = (total[e.motif] ?? 0) + 1;
      if (p.mastered) mastered[e.motif] = (mastered[e.motif] ?? 0) + 1;
    }
    final list = [for (final m in total.keys) TopicProgress(m, total[m]!, mastered[m] ?? 0)]
      ..sort((a, b) => b.total.compareTo(a.total));
    return list;
  }

  /// Партия уже просмотрена на предмет задач (даже если задач в ней не нашлось).
  bool isProcessed(String url) => _processed.contains(url);

  /// Берёт из разбора партии ваши ошибки и грубые ошибки. Возвращает, сколько задач добавлено.
  Future<int> addFromAnalysis(GameInfo g, GameAnalysis a) async {
    if (g.url.isEmpty) return 0;
    await load();
    var added = 0;
    for (final m in a.moves) {
      if (m.white != g.userIsWhite) continue;
      if (m.cls != MoveClass.mistake && m.cls != MoveClass.blunder) continue;
      if (m.bestUci.length < 4 || m.ply >= a.fens.length) continue;
      final id = '${g.url}#${m.ply}';
      if (_map.containsKey(id)) continue;
      _map[id] = TrainingPuzzle(
        id: id,
        fen: a.fens[m.ply], // позиция до хода
        userIsWhite: g.userIsWhite,
        playedSan: m.san,
        playedUci: m.playedFrom + m.playedTo,
        bestUci: m.bestUci,
        bestSan: m.bestSan,
        bestLine: m.bestLine,
        cls: m.cls.index,
        loss: m.loss,
        ply: m.ply,
        evalBeforeCp: m.evalBeforeCp,
        opponent: g.opponent,
        dateMs: g.date.millisecondsSinceEpoch,
      );
      added++;
    }
    _processed.add(g.url);
    _prune();
    notifyListeners();
    await _save();
    return added;
  }

  /// Порядок удаления при переполнении: освоенные, затем новые (самые старые первыми),
  /// затем остальные неосвоенные, трудные в последнюю очередь.
  int _pruneTier(TrainingPuzzle p) {
    if (p.mastered) return 0;
    if (p.isNew) return 1;
    if (p.leech) return 3;
    return 2;
  }

  void _prune() {
    if (_map.length > kMaxPuzzles) {
      final list = _map.values.toList()
        ..sort((a, b) {
          final t = _pruneTier(a) - _pruneTier(b);
          if (t != 0) return t;
          final d = a.dateMs - b.dateMs;
          return d != 0 ? d : a.id.compareTo(b.id);
        });
      for (final p in list.take(_map.length - kMaxPuzzles)) {
        _map.remove(p.id);
      }
    }
    while (_processed.length > _maxProcessed) {
      _processed.remove(_processed.first);
    }
  }

  // ---------- Сборка подхода ----------

  /// Набор задач для одного подхода.
  ///
  /// Сначала просроченные повторения (по убыванию [overdueRatio], при равенстве сначала трудные),
  /// затем новые (худшие ошибки первыми), но не больше дневного лимита новых: 5 в бесплатной версии,
  /// без предела в Pro. Лимит действует и в режиме [any], и при фильтре по теме, и при повторном
  /// запуске, потому что считается по журналу (сколько новых уже решено сегодня), а не по экрану.
  /// Повторения не ограничены никогда.
  ///
  /// [filter] оставляет только задачи, чьё событие (по ключу '${gameUrl}#${ply}') подходит под фильтр;
  /// задачи без события отбрасываются. События берутся из [events] (по умолчанию AnalysisStore.instance).
  List<TrainingPuzzle> buildSession({int size = 10, bool any = false, PuzzleFilter? filter, AnalysisStore? events}) {
    final n = _clock();
    final nowMs = n.millisecondsSinceEpoch;
    final end = localDayStartMs(n, 1) - 1;
    final pool = _matching(filter, events);
    final quota = newQuotaLeft; // null — без предела

    List<TrainingPuzzle> limitNew(List<TrainingPuzzle> fresh) => quota == null ? fresh : fresh.take(quota).toList();

    if (any) {
      final old = pool.where((p) => !p.isNew).toList();
      final fresh = pool.where((p) => p.isNew).toList()..shuffle(_random);
      final picked = [...old, ...limitNew(fresh)]..shuffle(_random);
      return picked.take(size).toList();
    }

    final reviews = pool.where((p) => !p.isNew && p.dueMs <= end).toList();
    final ratio = {for (final p in reviews) p.id: overdueRatio(p.srs, nowMs)};
    reviews.sort((a, b) {
      final c = ratio[b.id]!.compareTo(ratio[a.id]!);
      if (c != 0) return c;
      if (a.leech != b.leech) return a.leech ? -1 : 1;
      final d = a.dueMs.compareTo(b.dueMs);
      return d != 0 ? d : a.id.compareTo(b.id);
    });
    final fresh = pool.where((p) => p.isNew).toList()
      ..sort((a, b) {
        final c = b.loss.compareTo(a.loss);
        return c != 0 ? c : a.id.compareTo(b.id);
      });
    return [...reviews, ...limitNew(fresh)].take(size).toList();
  }

  List<TrainingPuzzle> _matching(PuzzleFilter? filter, AnalysisStore? events) {
    final pool = _map.values.toList();
    if (filter == null || filter.isEmpty) return pool;
    final byKey = <String, MistakeEvent>{
      for (final e in (events ?? AnalysisStore.instance).allEvents) '${e.gameUrl}#${e.ply}': e,
    };
    return pool.where((p) {
      final e = byKey[p.id];
      return e != null && filter.matches(e);
    }).toList();
  }

  /// Сколько сохранённых задач подходит под фильтр (независимо от расписания и дневного лимита).
  int countMatching(PuzzleFilter? filter, {AnalysisStore? events}) => _matching(filter, events).length;

  // ---------- Запись результата ----------

  /// Записывает результат: решено с первой попытки, решено не сразу или не решено.
  /// [spentMs] — время от показа до первого верного хода, по нему отличается «лёгкая» от «обычной».
  ///
  /// Если задачу решили раньше срока (её не было в расписании на сегодня), верный ответ расписание
  /// и цель дня не меняет: иначе серию можно было бы сделать повторением одной и той же задачи.
  /// Провал при досрочном повторении учитывается как обычный: это настоящее «забыл».
  Future<void> record(TrainingPuzzle p, {required bool firstTry, required bool failed, int? spentMs}) async {
    final n = _clock();
    final nowMs = n.millisecondsSinceEpoch;
    final wasNew = p.isNew;
    final early = !wasNew && p.dueMs > localDayStartMs(n, 1) - 1;
    // возврат в этом же подходе уже проваленной сегодня задачи в цель дня второй раз не идёт
    final sameDayReturn =
        p.relearn && p.lastMs != 0 && dayKey(DateTime.fromMillisecondsSinceEpoch(p.lastMs)) == dayKey(n);
    final grade = gradeAnswer(failed: failed, firstTry: firstTry, spentMs: spentMs);

    p.attempts++;
    if (!failed) p.solved++;
    if (spentMs != null) p.spentMs = spentMs;

    if (!(early && grade != Grade.again)) {
      p.applySrs(nextReview(p.srs, grade, nowMs, id: p.id));
      if (!sameDayReturn) {
        log.addResult(
          n,
          firstTry: firstTry,
          failed: failed,
          wasNew: wasNew,
          spentMs: spentMs ?? 0,
          mastered: masteredCount,
          total: total,
        );
      }
    }
    notifyListeners();
    await _save();
  }

  // ---------- Настройки журнала ----------

  Future<void> setGoal(int goal) async {
    log.setGoal(goal, _clock());
    notifyListeners();
    await log.save();
  }

  /// Пауза серии (только Pro). Возвращает, сколько дней добавлено.
  Future<int> startPause(int days) async {
    if (!pauseAllowed(isPro: _access().isPro)) return 0;
    final added = log.startPause(_clock(), days);
    notifyListeners();
    await log.save();
    return added;
  }

  Future<void> endPause() async {
    log.endPause(_clock());
    notifyListeners();
    await log.save();
  }

  String exportLog() => log.exportJson();

  /// Возвращает, сколько дней добавлено или обновлено. Бросает [FormatException] на неверный текст.
  Future<int> importLog(String text) async {
    final n = log.importJson(text);
    notifyListeners();
    await log.save();
    return n;
  }

  /// Стирает все задачи, расписание, журнал и серию (память и диск), в том числе резервную копию старого формата.
  Future<void> clearAll() async {
    _map.clear();
    _processed.clear();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_key);
      await prefs.remove(_backupKey);
      await prefs.remove(_doneKey);
    } catch (_) {}
    await log.clear();
    notifyListeners();
  }

  Future<void> _save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, jsonEncode(_map.values.map((p) => p.toJson()).toList()));
      await prefs.setStringList(_doneKey, _processed.toList());
    } catch (_) {}
    await log.save();
  }
}
