import 'package:shared_preferences/shared_preferences.dart';

import 'chesscom_api.dart';
import 'player_level.dart';
import 'stats.dart';
import 'weakness_profile.dart';

/// Минимум разобранных партий в КАЖДОЙ из двух недель, чтобы сравнивать точность.
const int kWeeklyMinAnalyzed = 3;

/// Изменение точности меньше этого (п.п.) считается «почти без изменений».
const double kWeeklyFlatBand = 1.0;

/// За какой период берутся партии для «главной слабости» в отчёте.
const int kWeeklyWeaknessDays = 30;

enum WeeklyTrend { improved, worsened, flat, unknown }

class WeeklyReport {
  final DateTime from; // начало последних 7 дней
  final DateTime to; // момент построения отчёта
  final int gamesThis; // сыграно за 7 дней (все загруженные партии)
  final int gamesPrev; // сыграно за предыдущие 7 дней
  final int analyzedThis;
  final int analyzedPrev;
  final int wins, draws, losses; // за последние 7 дней
  final double? accuracyThis;
  final double? accuracyPrev;
  final double? errorsPer100This;
  final double? errorsPer100Prev;
  final WeeklyTrend trend;

  /// Главная слабость по партиям за последние [kWeeklyWeaknessDays] дней (null, если данных мало).
  final Insight? weakness;
  final String headlineRu;
  final List<String> linesRu;

  const WeeklyReport({
    required this.from,
    required this.to,
    required this.gamesThis,
    required this.gamesPrev,
    required this.analyzedThis,
    required this.analyzedPrev,
    required this.wins,
    required this.draws,
    required this.losses,
    required this.accuracyThis,
    required this.accuracyPrev,
    required this.errorsPer100This,
    required this.errorsPer100Prev,
    required this.trend,
    required this.weakness,
    required this.headlineRu,
    required this.linesRu,
  });

  bool get hasGames => gamesThis > 0;

  /// Изменение точности в п.п. (только если сравнение возможно).
  double? get accuracyDelta =>
      (accuracyThis == null || accuracyPrev == null || trend == WeeklyTrend.unknown) ? null : accuracyThis! - accuracyPrev!;

  static WeeklyReport build(
    List<GameInfo> games,
    AnalysisStore store, {
    DateTime? now,
    PlayerLevel level = PlayerLevel.club,
  }) {
    final to = now ?? DateTime.now();
    final from = to.subtract(const Duration(days: 7));
    final prevFrom = from.subtract(const Duration(days: 7));
    bool inWindow(GameInfo g, DateTime a, DateTime b) => g.date.isAfter(a) && !g.date.isAfter(b);

    final seen = <String>{};
    final all = [for (final g in games) if (g.url.isNotEmpty && seen.add(g.url)) g];
    final thisW = all.where((g) => inWindow(g, from, to)).toList();
    final prevW = all.where((g) => inWindow(g, prevFrom, from)).toList();

    List<GameInfo> analyzed(List<GameInfo> l) => l.where((g) => store.isAnalyzedV2(g.url)).toList();
    final aThis = analyzed(thisW), aPrev = analyzed(prevW);

    double? acc(List<GameInfo> l) {
      if (l.isEmpty) return null;
      return l.fold<double>(0, (a, g) => a + store.of(g.url)!.accuracy) / l.length;
    }

    double? per100(List<GameInfo> l) {
      final moves = l.fold<int>(0, (a, g) => a + store.of(g.url)!.moves);
      if (moves == 0) return null;
      final errs = l.fold<int>(0, (a, g) => a + store.of(g.url)!.events.where((e) => e.cls >= kErrorMinCls).length);
      return errs * 100 / moves;
    }

    final accThis = acc(aThis), accPrev = acc(aPrev);
    final canCompare = aThis.length >= kWeeklyMinAnalyzed && aPrev.length >= kWeeklyMinAnalyzed;
    var trend = WeeklyTrend.unknown;
    if (canCompare && accThis != null && accPrev != null) {
      final d = accThis - accPrev;
      trend = d.abs() < kWeeklyFlatBand ? WeeklyTrend.flat : (d > 0 ? WeeklyTrend.improved : WeeklyTrend.worsened);
    }

    final recent = all.where((g) => inWindow(g, to.subtract(const Duration(days: kWeeklyWeaknessDays)), to)).toList();
    final weakness = WeaknessProfile.build(recent, store).main;

    final wins = thisW.where((g) => g.outcome == 'win').length;
    final draws = thisW.where((g) => g.outcome == 'draw').length;
    final losses = thisW.where((g) => g.outcome == 'loss').length;

    final texts = _texts(
      level: level,
      gamesThis: thisW.length,
      analyzedThis: aThis.length,
      analyzedPrev: aPrev.length,
      accThis: accThis,
      accPrev: accPrev,
      trend: trend,
      weakness: weakness,
      wins: wins,
      draws: draws,
      losses: losses,
      errThis: per100(aThis),
      errPrev: per100(aPrev),
    );
    return WeeklyReport(
      from: from,
      to: to,
      gamesThis: thisW.length,
      gamesPrev: prevW.length,
      analyzedThis: aThis.length,
      analyzedPrev: aPrev.length,
      wins: wins,
      draws: draws,
      losses: losses,
      accuracyThis: accThis,
      accuracyPrev: accPrev,
      errorsPer100This: per100(aThis),
      errorsPer100Prev: per100(aPrev),
      trend: trend,
      weakness: weakness,
      headlineRu: texts.$1,
      linesRu: texts.$2,
    );
  }
}

String _f1(double v) => v.toStringAsFixed(1).replaceAll('.', ',');

(String, List<String>) _texts({
  required PlayerLevel level,
  required int gamesThis,
  required int analyzedThis,
  required int analyzedPrev,
  required double? accThis,
  required double? accPrev,
  required WeeklyTrend trend,
  required Insight? weakness,
  required int wins,
  required int draws,
  required int losses,
  required double? errThis,
  required double? errPrev,
}) {
  final beginner = level == PlayerLevel.beginner;
  if (gamesThis == 0) {
    return ('На этой неделе партий нет.', const ['Сыграйте несколько партий и разберите их, чтобы увидеть итоги недели.']);
  }
  final lines = <String>[
    'Сыграно партий: $gamesThis (побед $wins, ничьих $draws, поражений $losses). Разобрано: $analyzedThis.',
  ];
  String head;
  final weak = weakness == null ? '' : ', главная слабость — ${weakness.titleRu.toLowerCase()}: ${weakness.valueRu}';
  switch (trend) {
    case WeeklyTrend.improved:
      head = beginner
          ? 'За неделю точность выросла: с ${accPrev!.round()}% до ${accThis!.round()}%$weak.'
          : 'За неделю точность выросла на ${_f1(accThis! - accPrev!)} п.п. (с ${_f1(accPrev)} до ${_f1(accThis)}%)$weak.';
    case WeeklyTrend.worsened:
      head = beginner
          ? 'За неделю точность снизилась: с ${accPrev!.round()}% до ${accThis!.round()}%$weak.'
          : 'За неделю точность снизилась на ${_f1(accPrev! - accThis!)} п.п. (с ${_f1(accPrev)} до ${_f1(accThis)}%)$weak.';
    case WeeklyTrend.flat:
      head = 'За неделю точность почти не изменилась (${_f1(accPrev!)} → ${_f1(accThis!)}%)$weak.';
    case WeeklyTrend.unknown:
      head = analyzedThis == 0
          ? 'За неделю сыграно $gamesThis, но ни одна партия не разобрана$weak.'
          : 'За неделю разобрано $analyzedThis из $gamesThis партий$weak.';
      lines.add('Чтобы сравнить с прошлой неделей, нужно минимум $kWeeklyMinAnalyzed разобранных партий за каждую неделю '
          '(сейчас: $analyzedThis и $analyzedPrev).');
  }
  if (!beginner && errThis != null && errPrev != null && trend != WeeklyTrend.unknown) {
    lines.add('Ошибок на 100 ходов: ${_f1(errThis)} (неделей раньше ${_f1(errPrev)}).');
  }
  if (weakness == null) {
    lines.add('Главная слабость пока не определена: нужно $kMinAnalyzedGames разобранных партий за $kWeeklyWeaknessDays дней.');
  } else {
    lines.add(weakness.textFor(level));
  }
  return (head, lines);
}

/// Помнит, за какую календарную неделю отчёт уже показан, чтобы не напоминать каждый запуск.
class WeeklyReportStore {
  static const _key = 'weekly_report_shown_week';

  /// Понедельник недели, в которую попадает [now]: ключ «одно напоминание в неделю».
  static String weekKey(DateTime now) {
    final d = DateTime(now.year, now.month, now.day).subtract(Duration(days: now.weekday - 1));
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  static Future<bool> isNew(DateTime now) async =>
      (await SharedPreferences.getInstance()).getString(_key) != weekKey(now);

  static Future<void> markShown(DateTime now) async =>
      (await SharedPreferences.getInstance()).setString(_key, weekKey(now));
}
