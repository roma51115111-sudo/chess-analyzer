// Алгоритм интервального повторения. Чистый Dart: без Flutter и без DateTime.now.
// Время всегда приходит параметром (nowMs), поэтому всё проверяется тестами без реальных часов.

// ---------- Константы (одно место для настройки) ----------

const int kDayMs = 86400000;

/// Ответ с первой попытки не дольше этого времени считается «лёгким».
const int kEasyMs = 12000;

const double kEaseStart = 2.3;
const double kEaseMin = 1.3;
const double kEaseMax = 2.8;

const double kMinIntervalDays = 1;
const double kMaxIntervalDays = 90;

const double kAgainIntervalFactor = 0.25;
const double kAgainEasePenalty = 0.2;
const double kHardEasePenalty = 0.15;
const double kHardIntervalFactor = 1.2;
const double kEasyIntervalBonus = 1.3;
const double kEaseEasyBonus = 0.1;

/// Разброс срока для интервалов от kJitterFromDays, ±8%.
const double kJitterFromDays = 7;
const double kJitterFraction = 0.08;

/// «Освоена»: интервал не короче 21 дня и три удачных повторения подряд.
const double kMasteredIntervalDays = 21;
const int kMasteredReps = 3;

/// «Трудная»: столько раз задачу не удалось вспомнить.
const int kLeechLapses = 3;

/// Масштаб старой системы коробок (box 0..5) в днях, нужен только для миграции.
const List<double> kLegacyBoxIntervalDays = [1, 1, 3, 7, 14, 30];

enum Grade { again, hard, good, easy }

/// Оценка ответа. [failed]: не решено или сдался. [firstTry]: верный ход с первой попытки.
/// [spentMs]: время от показа до первого верного хода (null, если неизвестно).
Grade gradeAnswer({required bool failed, required bool firstTry, int? spentMs}) {
  if (failed) return Grade.again;
  if (!firstTry) return Grade.hard;
  if (spentMs != null && spentMs <= kEasyMs) return Grade.easy;
  return Grade.good;
}

/// Состояние повторения одной задачи (неизменяемое значение).
class SrsState {
  final double intervalDays; // 0 у ещё не отвеченной задачи
  final double ease;
  final int lapses;
  final int reps; // сколько раз подряд решено
  final int lastMs; // когда отвечали в последний раз, 0 если никогда
  final bool relearn; // провалена и ещё не решена заново
  final int dueMs;

  const SrsState({
    this.intervalDays = 0,
    this.ease = kEaseStart,
    this.lapses = 0,
    this.reps = 0,
    this.lastMs = 0,
    this.relearn = false,
    this.dueMs = 0,
  });

  bool get mastered => intervalDays >= kMasteredIntervalDays && reps >= kMasteredReps;
  bool get leech => lapses >= kLeechLapses;

  SrsState copyWith({
    double? intervalDays,
    double? ease,
    int? lapses,
    int? reps,
    int? lastMs,
    bool? relearn,
    int? dueMs,
  }) =>
      SrsState(
        intervalDays: intervalDays ?? this.intervalDays,
        ease: ease ?? this.ease,
        lapses: lapses ?? this.lapses,
        reps: reps ?? this.reps,
        lastMs: lastMs ?? this.lastMs,
        relearn: relearn ?? this.relearn,
        dueMs: dueMs ?? this.dueMs,
      );

  @override
  bool operator ==(Object other) =>
      other is SrsState &&
      other.intervalDays == intervalDays &&
      other.ease == ease &&
      other.lapses == lapses &&
      other.reps == reps &&
      other.lastMs == lastMs &&
      other.relearn == relearn &&
      other.dueMs == dueMs;

  @override
  int get hashCode => Object.hash(intervalDays, ease, lapses, reps, lastMs, relearn, dueMs);

  @override
  String toString() =>
      'SrsState(interval=$intervalDays, ease=$ease, lapses=$lapses, reps=$reps, relearn=$relearn, due=$dueMs)';
}

double _clampInterval(double d) => d.clamp(kMinIntervalDays, kMaxIntervalDays).toDouble();

/// Детерминированная доля 0..1 из строки (FNV-1a, 32 бита). Без Random.
double hashFraction(String s) {
  var h = 0x811c9dc5;
  for (final u in s.codeUnits) {
    h ^= u;
    h = (h * 0x01000193) & 0xFFFFFFFF;
  }
  return h / 0x100000000;
}

/// Множитель разброса срока: 1 ± 8% для интервалов от 7 дней, иначе ровно 1.
/// Зависит от id и номера повторения, поэтому задачи не слипаются в один день.
double jitterFactor(String id, int reps, double intervalDays) {
  if (intervalDays < kJitterFromDays) return 1;
  final f = hashFraction('$id|$reps'); // 0..1
  return 1 + (f * 2 - 1) * kJitterFraction;
}

int _dueAfter(String id, SrsState s, int nowMs) =>
    nowMs + (s.intervalDays * jitterFactor(id, s.reps, s.intervalDays) * kDayMs).round();

/// Новое состояние после ответа. [id] нужен только для разброса срока.
///
/// again:  lapses+1, reps=0, ease-0.2 (не ниже 1.3), interval=max(1, floor(prev*0.25)),
///         relearn=true, срок = сейчас. Если задача уже в relearn, повторный провал
///         штрафа не добавляет (это тот же забытый момент), только оставляет её к повтору.
/// relearn и любой верный ответ: relearn=false, срок = сейчас + interval, интервал не растёт.
/// hard:   ease-0.15, interval=max(1, interval*1.2).
/// good:   reps 0 -> 1 день, reps 1 -> 3 дня, дальше interval*ease; reps+1.
/// easy:   как good, но *1.3 (при reps 0 -> 3 дня), ease+0.1 (не выше 2.8).
/// Интервал держится в [1, 90] дней; ступени 1 и 3 дня не укорачивают уже более длинный интервал.
SrsState nextReview(SrsState s, Grade grade, int nowMs, {String id = ''}) {
  if (grade == Grade.again) {
    if (s.relearn) return s.copyWith(lastMs: nowMs, dueMs: nowMs);
    return s.copyWith(
      lapses: s.lapses + 1,
      reps: 0,
      ease: (s.ease - kAgainEasePenalty).clamp(kEaseMin, kEaseMax).toDouble(),
      intervalDays: _clampInterval((s.intervalDays * kAgainIntervalFactor).floorToDouble()),
      relearn: true,
      lastMs: nowMs,
      dueMs: nowMs,
    );
  }

  if (s.relearn) {
    final r = s.copyWith(relearn: false, lastMs: nowMs, intervalDays: _clampInterval(s.intervalDays));
    return r.copyWith(dueMs: _dueAfter(id, r, nowMs));
  }

  late final double interval;
  var ease = s.ease;
  var reps = s.reps;
  switch (grade) {
    case Grade.hard:
      ease = (ease - kHardEasePenalty).clamp(kEaseMin, kEaseMax).toDouble();
      interval = s.intervalDays * kHardIntervalFactor;
    case Grade.good:
      interval = _goodInterval(s, 1);
      reps++;
    case Grade.easy:
      ease = (ease + kEaseEasyBonus).clamp(kEaseMin, kEaseMax).toDouble();
      interval = _goodInterval(s, kEasyIntervalBonus);
      reps++;
    case Grade.again:
      throw StateError('unreachable');
  }
  final next = s.copyWith(
    intervalDays: _clampInterval(interval),
    ease: ease,
    reps: reps,
    lastMs: nowMs,
    relearn: false,
  );
  return next.copyWith(dueMs: _dueAfter(id, next, nowMs));
}

double _goodInterval(SrsState s, double bonus) {
  final double step;
  if (s.reps == 0) {
    step = bonus > 1 ? 3 : 1;
  } else if (s.reps == 1) {
    step = 3.0 * bonus;
  } else {
    return s.intervalDays * s.ease * bonus;
  }
  // ступень не должна укорачивать уже накопленный интервал (после провала освоенной задачи)
  return step > s.intervalDays ? step : s.intervalDays;
}

/// Насколько повторение просрочено в долях собственного интервала. Больше значит срочнее.
double overdueRatio(SrsState s, int nowMs) {
  final span = (s.intervalDays < 1 ? 1 : s.intervalDays) * kDayMs;
  return (nowMs - s.dueMs) / span;
}

/// Перенос старой коробки 0..5 в новое состояние. [attempts] == 0 означает «новая задача».
SrsState migrateLegacyBox({required int box, required int dueMs, required int attempts}) {
  final b = box.clamp(0, kLegacyBoxIntervalDays.length - 1).toInt();
  if (attempts <= 0) return SrsState(dueMs: dueMs);
  return SrsState(
    intervalDays: kLegacyBoxIntervalDays[b],
    ease: kEaseStart,
    lapses: 0,
    reps: b,
    relearn: false,
    dueMs: dueMs,
  );
}

/// Коробка для старого кода (в JSON пишется как производное).
int legacyBoxFor(SrsState s, {required int attempts}) {
  if (attempts <= 0 || s.relearn) return 0;
  final d = s.intervalDays;
  if (d >= 30) return 5;
  if (d >= 14) return 4;
  if (d >= 7) return 3;
  if (d >= 3) return 2;
  return 1;
}
