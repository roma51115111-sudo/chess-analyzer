import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

// Дневной журнал тренировки и серия дней.
//
// Всё считается по ЛОКАЛЬНЫМ календарным датам 'yyyy-MM-dd', а не делением на 24 часа,
// поэтому переход на летнее время серию не ломает. Арифметика дат идёт через DateTime.utc
// (только год-месяц-день), так что сдвиг часов на неё не влияет вообще.

const String kTrainingLogKey = 'training_log_v1';

/// Сколько последних дней храним. Размер журнала ограничен.
const int kLogMaxDays = 400;

/// Дневная цель по умолчанию и допустимые значения.
const int kDailyGoal = 5;
const List<int> kGoalChoices = [3, 5, 10];

/// Заморозка (Pro): сколько раз в календарный месяц.
const int kProFreezesPerMonth = 2;

/// Пауза (Pro): сколько дней в календарный год.
const int kPauseDaysPerYear = 14;

// ---------- Календарные даты ----------

String _two(int n) => n.toString().padLeft(2, '0');

/// Ключ дня по локальным компонентам даты.
String dayKey(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${_two(d.month)}-${_two(d.day)}';

final RegExp _keyRe = RegExp(r'^\d{4}-\d{2}-\d{2}$');

bool isDayKey(String s) {
  if (!_keyRe.hasMatch(s)) return false;
  final d = _parse(s);
  return dayKey(d) == s; // отсекает 2026-02-31
}

DateTime _parse(String key) =>
    DateTime.utc(int.parse(key.substring(0, 4)), int.parse(key.substring(5, 7)), int.parse(key.substring(8, 10)));

/// Ключ дня через [n] календарных дней (n может быть отрицательным).
String addDays(String key, int n) {
  final d = _parse(key);
  return dayKey(DateTime.utc(d.year, d.month, d.day + n));
}

/// Сколько календарных дней от [a] до [b] (b позже a даёт положительное число).
int daysBetween(String a, String b) => _parse(b).difference(_parse(a)).inDays;

/// Понедельник той недели, в которую входит день [key].
String weekStartKey(String key) => addDays(key, -(_parse(key).weekday - 1));

String monthOf(String key) => key.substring(0, 7);
String yearOf(String key) => key.substring(0, 4);

/// Начало локального дня со сдвигом [offset] дней, в миллисекундах эпохи.
/// DateTime(y, m, d + n) нормализуется календарём, а не прибавлением 24 часов.
int localDayStartMs(DateTime now, [int offset = 0]) =>
    DateTime(now.year, now.month, now.day + offset).millisecondsSinceEpoch;

// ---------- Запись за день ----------

class DayEntry {
  int done; // сколько задач решено или разобрано за день
  int firstTry; // из них решено с первой попытки
  int failed; // из них не решено
  int newSeen; // сколько из них были новыми
  int ms; // потраченное время
  int masteredSnapshot;
  int totalSnapshot;

  /// Цель, действовавшая в этот день. Нужна, чтобы смена цели не переписывала прошлые дни.
  int? goal;

  DayEntry({
    this.done = 0,
    this.firstTry = 0,
    this.failed = 0,
    this.newSeen = 0,
    this.ms = 0,
    this.masteredSnapshot = 0,
    this.totalSnapshot = 0,
    this.goal,
  });

  Map<String, dynamic> toJson() => {
        'done': done,
        'firstTry': firstTry,
        'failed': failed,
        'newSeen': newSeen,
        'ms': ms,
        'masteredSnapshot': masteredSnapshot,
        'totalSnapshot': totalSnapshot,
        if (goal != null) 'goal': goal,
      };

  static int _n(Object? v) => ((v as num?)?.toInt() ?? 0).clamp(0, 1000000).toInt();

  factory DayEntry.fromJson(Map<String, dynamic> j) => DayEntry(
        done: _n(j['done']),
        firstTry: _n(j['firstTry']),
        failed: _n(j['failed']),
        newSeen: _n(j['newSeen']),
        ms: _n(j['ms']),
        masteredSnapshot: _n(j['masteredSnapshot']),
        totalSnapshot: _n(j['totalSnapshot']),
        goal: j['goal'] is num ? (j['goal'] as num).toInt() : null,
      );
}

// ---------- Серия ----------

class StreakResult {
  /// Текущая серия: подряд засчитанные дни до сегодня. Если сегодня ещё не засчитан,
  /// считается до вчерашнего дня и не обнуляется до конца сегодняшнего.
  final int current;
  final int best;

  /// Дни, закрытые заморозкой (пропущен ровно один день).
  final List<String> frozenDays;

  /// Выполнена ли цель сегодня.
  final bool todayDone;

  const StreakResult(this.current, this.best, this.frozenDays, this.todayDone);
}

/// Серия по журналу. [goal] подставляется для дней, у которых своя цель не записана.
/// [freezesPerMonth] — сколько заморозок доступно в месяц (0 без Pro). [pausedDays] — дни паузы:
/// они не прерывают серию и не прибавляют к ней.
///
/// Записи позже [today] (системная дата ушла назад) в расчёте не участвуют, но и не удаляются.
StreakResult computeStreak(
  Map<String, DayEntry> log,
  DateTime today,
  int goal, {
  int freezesPerMonth = 0,
  Set<String> pausedDays = const {},
}) {
  final todayK = dayKey(today);
  bool qualified(String k) {
    final e = log[k];
    if (e == null) return false;
    final g = e.goal ?? goal;
    return e.done >= (g < 1 ? 1 : g);
  }

  String? first;
  for (final k in [...log.keys, ...pausedDays]) {
    if (k.compareTo(todayK) > 0) continue;
    if (first == null || k.compareTo(first) < 0) first = k;
  }
  if (first == null) return const StreakResult(0, 0, [], false);

  var running = 0;
  var best = 0;
  final used = <String, int>{};
  final frozen = <String>[];

  bool nextOk(String k) {
    final n = addDays(k, 1);
    if (n.compareTo(todayK) > 0) return false;
    return n == todayK || qualified(n) || pausedDays.contains(n);
  }

  var k = first;
  while (k.compareTo(todayK) <= 0) {
    if (qualified(k)) {
      running++;
      if (running > best) best = running;
    } else if (pausedDays.contains(k) || k == todayK) {
      // пауза и ещё не закончившийся сегодняшний день серию не трогают
    } else if (running > 0 && nextOk(k) && (used[monthOf(k)] ?? 0) < freezesPerMonth) {
      used[monthOf(k)] = (used[monthOf(k)] ?? 0) + 1;
      frozen.add(k);
    } else {
      running = 0;
    }
    k = addDays(k, 1);
  }
  return StreakResult(running, best, frozen, qualified(todayK));
}

/// Сколько дней паузы уже взято в календарном [year] ('2026').
int pauseDaysInYear(Set<String> paused, String year) => paused.where((k) => yearOf(k) == year).length;

/// Точность с первой попытки по неделям (понедельник — начало), только недели с записями.
class WeekStat {
  final String weekStart;
  final int done;
  final int firstTry;
  const WeekStat(this.weekStart, this.done, this.firstTry);
  double get accuracy => done == 0 ? 0 : firstTry / done;
}

List<WeekStat> weeklyStats(Map<String, DayEntry> log, DateTime today, {int weeks = 12}) {
  final todayK = dayKey(today);
  final from = addDays(weekStartKey(todayK), -7 * (weeks - 1));
  final byWeek = <String, List<int>>{};
  for (final e in log.entries) {
    if (e.key.compareTo(from) < 0 || e.key.compareTo(todayK) > 0) continue;
    final w = byWeek.putIfAbsent(weekStartKey(e.key), () => [0, 0]);
    w[0] += e.value.done;
    w[1] += e.value.firstTry;
  }
  final keys = byWeek.keys.toList()..sort();
  return [for (final k in keys) WeekStat(k, byWeek[k]![0], byWeek[k]![1])];
}

/// Ключи дней сетки календаря: [weeks] недель по 7 дней, понедельник первым, последняя неделя — текущая.
List<String> calendarKeys(DateTime today, {int weeks = 5}) {
  final start = addDays(weekStartKey(dayKey(today)), -7 * (weeks - 1));
  return [for (var i = 0; i < weeks * 7; i++) addDays(start, i)];
}

// ---------- Хранилище ----------

class TrainingLog {
  final Map<String, DayEntry> days = {};
  final Set<String> pausedDays = {};
  int goal = kDailyGoal;
  Future<void>? _loading;

  Future<void> load() => _loading ??= _doLoad();

  Future<void> _doLoad() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(kTrainingLogKey);
      if (raw != null) _readInto(jsonDecode(raw) as Map<String, dynamic>, replace: true);
    } catch (_) {
      // повреждённый журнал не должен ронять приложение
    }
  }

  static bool _goodGoal(Object? g) => g is num && kGoalChoices.contains(g.toInt());

  /// Возвращает, сколько дней добавлено или обновлено.
  int _readInto(Map<String, dynamic> j, {required bool replace}) {
    var changed = 0;
    final d = j['days'];
    if (d is Map) {
      for (final e in d.entries) {
        final k = e.key.toString();
        if (!isDayKey(k) || e.value is! Map) continue;
        final incoming = DayEntry.fromJson(Map<String, dynamic>.from(e.value as Map));
        final have = days[k];
        if (replace || have == null || incoming.done > have.done) {
          days[k] = incoming;
          changed++;
        }
      }
    }
    final p = j['paused'];
    if (p is List) {
      for (final k in p) {
        if (k is String && isDayKey(k)) pausedDays.add(k);
      }
    }
    if (_goodGoal(j['goal'])) goal = (j['goal'] as num).toInt();
    return changed;
  }

  Map<String, dynamic> toJson() => {
        'v': 1,
        'goal': goal,
        'days': {for (final k in (days.keys.toList()..sort())) k: days[k]!.toJson()},
        'paused': pausedDays.toList()..sort(),
      };

  Future<void> save() async {
    _prune();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(kTrainingLogKey, jsonEncode(toJson()));
    } catch (_) {}
  }

  void _prune() {
    if (days.length <= kLogMaxDays) return;
    final keys = days.keys.toList()..sort();
    for (final k in keys.take(days.length - kLogMaxDays)) {
      days.remove(k);
    }
  }

  /// Стирает журнал, серию, цель и паузы (память и диск).
  Future<void> clear() async {
    days.clear();
    pausedDays.clear();
    goal = kDailyGoal;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(kTrainingLogKey);
    } catch (_) {}
  }

  DayEntry? entryOn(DateTime now) => days[dayKey(now)];

  /// Запись за день [now]. Другие дни не трогаются, даже если системная дата ушла назад.
  DayEntry _today(DateTime now) => days.putIfAbsent(dayKey(now), () => DayEntry())..goal = goal;

  void addResult(
    DateTime now, {
    required bool firstTry,
    required bool failed,
    required bool wasNew,
    required int spentMs,
    required int mastered,
    required int total,
  }) {
    final e = _today(now);
    e.done++;
    if (failed) e.failed++;
    if (firstTry && !failed) e.firstTry++;
    if (wasNew) e.newSeen++;
    e.ms += spentMs;
    e.masteredSnapshot = mastered;
    e.totalSnapshot = total;
  }

  void setGoal(int g, DateTime now) {
    if (!kGoalChoices.contains(g)) return;
    goal = g;
    days[dayKey(now)]?.goal = g; // сегодняшний день считается по новой цели, прошлые не меняются
  }

  /// Ставит паузу на [count] дней начиная с сегодняшнего. Возвращает, сколько дней реально добавлено
  /// (в год не больше [kPauseDaysPerYear]).
  int startPause(DateTime now, int count) {
    var added = 0;
    var k = dayKey(now);
    for (var i = 0; i < count; i++) {
      if (!pausedDays.contains(k) && pauseDaysInYear(pausedDays, yearOf(k)) < kPauseDaysPerYear) {
        pausedDays.add(k);
        added++;
      }
      k = addDays(k, 1);
    }
    return added;
  }

  /// Снимает паузу с сегодняшнего дня и со всех будущих.
  void endPause(DateTime now) {
    final t = dayKey(now);
    pausedDays.removeWhere((k) => k.compareTo(t) >= 0);
  }

  // ---------- Экспорт и импорт ----------

  String exportJson() => const JsonEncoder.withIndent('  ').convert(toJson());

  /// Объединяет журнал из [text] с текущим: ничего не удаляется, для дня берётся запись с большим
  /// числом решённых. Бросает [FormatException], если это не журнал. Возвращает число обновлённых дней.
  int importJson(String text) {
    final Object? j;
    try {
      j = jsonDecode(text);
    } catch (_) {
      throw const FormatException('Это не JSON');
    }
    if (j is! Map<String, dynamic> || j['days'] is! Map) {
      throw const FormatException('В тексте нет журнала тренировки');
    }
    final n = _readInto(j, replace: false);
    _prune();
    return n;
  }
}
