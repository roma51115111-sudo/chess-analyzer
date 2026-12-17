import 'dart:math' as math;

/// Тактический «мотив» ошибки. Определяется эвристикой, см. motif_detector.dart.
/// Хранится в JSON по имени, поэтому значения можно добавлять и переставлять.
enum MistakeMotif {
  hangingPiece,
  fork,
  pin,
  skewer,
  discoveredAttack, // вскрытое нападение
  missedTactic,
  backRank,
  kingSafety, // зарезервировано: детектор пока его не выставляет
  endgameTechnique,
  unknown,
}

// ---------- Пороги «цейтнота» (в одном месте, чтобы их было легко подкрутить) ----------

/// Доля от базового времени партии.
const double kTimeTroubleFraction = 0.15;

/// Абсолютный потолок порога, сек. Реальный порог = min(15% базового времени, потолок),
/// то есть берётся то из двух условий, которое для контроля строже по смыслу:
/// блиц 3+2 -> 27 с, рапид 10+0 -> 30 с, пуля 1+0 -> 9 с.
const int kTimeTroubleSec = 30;

/// То же для пули.
const int kTimeTroubleSecBullet = 10;

/// «Упущенная победа»: позиция была не хуже этого (win%) ...
const double kMissedWinFrom = 70;

/// ... а после хода стала хуже этого.
const double kMissedWinTo = 55;

// ---------- Фазы партии ----------

/// 0 = дебют (ходы 1–10), 1 = миттельшпиль (11–30), 2 = эндшпиль (31+).
/// То же разбиение, что и в GameSummary.phaseErrors.
int phaseOfMoveNo(int moveNo) => moveNo <= 10 ? 0 : (moveNo <= 30 ? 1 : 2);

/// Фаза по номеру полухода (0-based).
int phaseOfPly(int ply) => phaseOfMoveNo(ply ~/ 2 + 1);

/// Пороги цейтнота. По умолчанию — константы выше; приложение подставляет значения из настроек
/// (см. settings.dart) через [TimeTroubleConfig.current]. Чистый Dart, без зависимостей от Flutter.
class TimeTroubleConfig {
  /// Доля от базового времени партии.
  final double fraction;

  /// Потолок порога для не-пули, сек.
  final int capSec;

  /// Потолок порога для пули, сек.
  final int bulletCapSec;

  const TimeTroubleConfig({
    this.fraction = kTimeTroubleFraction,
    this.capSec = kTimeTroubleSec,
    this.bulletCapSec = kTimeTroubleSecBullet,
  });

  static const defaults = TimeTroubleConfig();

  /// Действующие пороги. Меняется только из настроек (и в тестах).
  static TimeTroubleConfig current = defaults;

  /// Порог в секундах: min(fraction × базовое время, потолок); без базового времени — потолок.
  double limitSec(int? baseSeconds, String timeClass) {
    final cap = (timeClass == 'bullet' ? bulletCapSec : capSec).toDouble();
    return (baseSeconds == null || baseSeconds <= 0) ? cap : math.min(baseSeconds * fraction, cap);
  }

  TimeTroubleConfig copyWith({double? fraction, int? capSec, int? bulletCapSec}) => TimeTroubleConfig(
        fraction: fraction ?? this.fraction,
        capSec: capSec ?? this.capSec,
        bulletCapSec: bulletCapSec ?? this.bulletCapSec,
      );

  @override
  bool operator ==(Object other) =>
      other is TimeTroubleConfig &&
      other.fraction == fraction &&
      other.capSec == capSec &&
      other.bulletCapSec == bulletCapSec;

  @override
  int get hashCode => Object.hash(fraction, capSec, bulletCapSec);
}

/// Был ли у игрока цейтнот: остаток [clockLeftSec] меньше порога для данного контроля.
/// Без данных о часах (null) цейтнотом не считается. [config] — для тестов; по умолчанию
/// берутся действующие пороги [TimeTroubleConfig.current].
bool isTimeTrouble({
  required int? clockLeftSec,
  required int? baseSeconds,
  required String timeClass,
  TimeTroubleConfig? config,
}) {
  if (clockLeftSec == null) return false;
  return clockLeftSec < (config ?? TimeTroubleConfig.current).limitSec(baseSeconds, timeClass);
}

double _r2(double v) => (v * 100).roundToDouble() / 100;

/// Одна ошибка пользователя (неточность / ошибка / грубая ошибка) с контекстом.
class MistakeEvent {
  final String gameUrl;
  final int ply; // 0-based номер полухода
  final int moveNo;
  final int phase; // 0 дебют / 1 миттельшпиль / 2 эндшпиль
  final int cls; // индекс MoveClass (inaccuracy / mistake / blunder)
  final double loss; // потеря шансов на победу, п.п.
  final double winPctBefore; // с точки зрения пользователя
  final double winPctAfter;
  final int? clockLeftSec; // остаток на часах пользователя после хода
  final double? clockFraction; // остаток / baseSeconds
  final int? spentSec; // сколько думал над ходом (с учётом прибавки)
  final bool timeTrouble;
  final MistakeMotif motif;
  final bool missedWin; // было winPctBefore >= 70, стало < 55
  final String timeClass;
  final bool userIsWhite;
  final String? openingFamily;

  const MistakeEvent({
    required this.gameUrl,
    required this.ply,
    required this.moveNo,
    required this.phase,
    required this.cls,
    required this.loss,
    required this.winPctBefore,
    required this.winPctAfter,
    this.clockLeftSec,
    this.clockFraction,
    this.spentSec,
    required this.timeTrouble,
    required this.motif,
    required this.missedWin,
    required this.timeClass,
    required this.userIsWhite,
    this.openingFamily,
  });

  static bool computeMissedWin(double before, double after) =>
      before >= kMissedWinFrom && after < kMissedWinTo;

  /// Короткие ключи, как в GameSummary. null-поля не пишутся.
  /// [withUrl]=false используется внутри GameSummary: там ссылка на партию уже есть в ключе.
  Map<String, dynamic> toJson({bool withUrl = true}) => {
        if (withUrl) 'g': gameUrl,
        'p': ply,
        'n': moveNo,
        'ph': phase,
        'c': cls,
        'l': _r2(loss),
        'wb': _r2(winPctBefore),
        'wa': _r2(winPctAfter),
        if (clockLeftSec != null) 'cl': clockLeftSec,
        if (clockFraction != null) 'cf': _r2(clockFraction!),
        if (spentSec != null) 'sp': spentSec,
        'tt': timeTrouble,
        'mo': motif.name,
        'mw': missedWin,
        'tc': timeClass,
        'uw': userIsWhite,
        if (openingFamily != null) 'of': openingFamily,
      };

  factory MistakeEvent.fromJson(Map<String, dynamic> j, {String? gameUrl}) {
    final motifName = j['mo'] as String?;
    return MistakeEvent(
      gameUrl: (j['g'] as String?) ?? gameUrl ?? '',
      ply: (j['p'] as num?)?.toInt() ?? 0,
      moveNo: (j['n'] as num?)?.toInt() ?? 1,
      phase: (j['ph'] as num?)?.toInt() ?? 0,
      cls: (j['c'] as num?)?.toInt() ?? 0,
      loss: (j['l'] as num?)?.toDouble() ?? 0,
      winPctBefore: (j['wb'] as num?)?.toDouble() ?? 50,
      winPctAfter: (j['wa'] as num?)?.toDouble() ?? 50,
      clockLeftSec: (j['cl'] as num?)?.toInt(),
      clockFraction: (j['cf'] as num?)?.toDouble(),
      spentSec: (j['sp'] as num?)?.toInt(),
      timeTrouble: j['tt'] == true,
      motif: MistakeMotif.values.firstWhere(
        (m) => m.name == motifName,
        orElse: () => MistakeMotif.unknown,
      ),
      missedWin: j['mw'] == true,
      timeClass: (j['tc'] as String?) ?? '',
      userIsWhite: j['uw'] == true,
      openingFamily: j['of'] as String?,
    );
  }
}
