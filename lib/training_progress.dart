import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'glass.dart';
import 'mistake_event.dart';
import 'pro_offer.dart';
import 'srs.dart' show kLeechLapses;
import 'training.dart';
import 'training_log.dart';
import 'training_policy.dart';

/// Тёплый цвет «цель дня выполнена».
const Color kGoalWarm = Color(0xFFFFB74D);

String pluralRu(int n, String one, String few, String many) {
  final a = n.abs() % 100, b = n.abs() % 10;
  if (a >= 11 && a <= 19) return many;
  if (b == 1) return one;
  if (b >= 2 && b <= 4) return few;
  return many;
}

String motifTitleRu(MistakeMotif m) => switch (m) {
      MistakeMotif.hangingPiece => 'Незащищённая фигура',
      MistakeMotif.fork => 'Вилка',
      MistakeMotif.pin => 'Связка',
      MistakeMotif.skewer => 'Сквозной удар',
      MistakeMotif.discoveredAttack => 'Вскрытое нападение',
      MistakeMotif.missedTactic => 'Пропущенная тактика',
      MistakeMotif.backRank => 'Последняя горизонталь',
      MistakeMotif.kingSafety => 'Безопасность короля',
      MistakeMotif.endgameTechnique => 'Техника эндшпиля',
      MistakeMotif.unknown => 'Другое',
    };

const _weekdayShort = ['пн', 'вт', 'ср', 'чт', 'пт', 'сб', 'вс'];

// ---------- Кольцо цели ----------

class GoalRing extends StatelessWidget {
  final int done;
  final int goal;
  final double size;
  const GoalRing({super.key, required this.done, required this.goal, this.size = 112});

  @override
  Widget build(BuildContext context) {
    final reached = done >= goal;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(alignment: Alignment.center, children: [
        CustomPaint(
          size: Size.square(size),
          painter: _RingPainter(goal <= 0 ? 0 : done / goal, reached ? kGoalWarm : kWinColor),
        ),
        Column(mainAxisSize: MainAxisSize.min, children: [
          Text('$done', style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800)),
          Text('из $goal', style: const TextStyle(color: kGlassMuted, fontSize: 12)),
        ]),
      ]),
    );
  }
}

class _RingPainter extends CustomPainter {
  final double fraction;
  final Color color;
  _RingPainter(this.fraction, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    const w = 10.0;
    final rect = Offset.zero & size;
    final r = rect.deflate(w / 2);
    final base = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = w
      ..color = Colors.white.withValues(alpha: 0.08);
    canvas.drawArc(r, 0, math.pi * 2, false, base);
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = w
      ..strokeCap = StrokeCap.round
      ..color = color;
    canvas.drawArc(r, -math.pi / 2, math.pi * 2 * fraction.clamp(0.0, 1.0), false, p);
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.fraction != fraction || old.color != color;
}

// ---------- 7 точек недели ----------

/// Неделя с понедельника. Закрашена: цель выполнена; снежинка: день закрыт заморозкой; пауза: серая;
/// кольцо: сегодня.
class WeekDots extends StatelessWidget {
  final TrainingStore store;
  const WeekDots({super.key, required this.store});

  @override
  Widget build(BuildContext context) {
    final now = store.now();
    final todayK = dayKey(now);
    final start = weekStartKey(todayK);
    final streak = store.streak();
    final log = store.log;
    return Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
      for (var i = 0; i < 7; i++)
        _dot(
          label: _weekdayShort[i],
          key: addDays(start, i),
          todayK: todayK,
          log: log,
          frozen: streak.frozenDays,
        ),
    ]);
  }

  Widget _dot({
    required String label,
    required String key,
    required String todayK,
    required TrainingLog log,
    required List<String> frozen,
  }) {
    final e = log.days[key];
    final reached = e != null && e.done >= (e.goal ?? log.goal);
    final isFrozen = frozen.contains(key);
    final isPaused = log.pausedDays.contains(key);
    final future = key.compareTo(todayK) > 0;
    final isToday = key == todayK;
    final Color fill = reached ? kGoalWarm : Colors.white.withValues(alpha: future ? 0.03 : 0.07);
    return Column(children: [
      Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: fill,
          border: Border.all(
            color: isToday ? kWinColor : (isFrozen ? kWinColor.withValues(alpha: 0.6) : Colors.white.withValues(alpha: 0.10)),
            width: isToday ? 2 : 1,
          ),
        ),
        child: reached
            ? const Icon(Icons.check_rounded, size: 18, color: Color(0xFF3A2A00))
            : isFrozen
                ? Icon(Icons.ac_unit_rounded, size: 16, color: kWinColor.withValues(alpha: 0.9))
                : isPaused
                    ? const Icon(Icons.pause_rounded, size: 16, color: kGlassMuted)
                    : null,
      ),
      const SizedBox(height: 4),
      Text(label, style: const TextStyle(color: kGlassMuted, fontSize: 11)),
    ]);
  }
}

// ---------- Закрытая карточка ----------

/// Заголовок, пустой график-заглушка и число, которое не раскрывает данных Pro.
class _LockedCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String line;
  final String what;
  const _LockedCard({required this.icon, required this.title, required this.line, required this.what});

  @override
  Widget build(BuildContext context) => GlassCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SectionHeader(icon: icon, title: title, trailing: const Icon(Icons.lock_outline_rounded, size: 18, color: kGlassMuted)),
          const SizedBox(height: 14),
          SizedBox(
            height: 64,
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              for (var i = 0; i < 7; i++)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Container(
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
          const SizedBox(height: 12),
          Text(line, style: const TextStyle(color: kGlassMuted)),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              onPressed: () => showTrainingProOffer(context, what: what),
              child: const Text('Что даёт Pro'),
            ),
          ),
        ]),
      );
}

// ---------- Экран «Прогресс» ----------

class TrainingProgressScreen extends StatefulWidget {
  final TrainingStore store;

  /// Запуск тренировки по теме (проверка Pro и числа задач делается снаружи).
  final void Function(MistakeMotif motif, String title) onTrainTopic;
  const TrainingProgressScreen({super.key, required this.store, required this.onTrainTopic});

  @override
  State<TrainingProgressScreen> createState() => _TrainingProgressScreenState();
}

class _TrainingProgressScreenState extends State<TrainingProgressScreen> {
  TrainingStore get s => widget.store;

  @override
  void initState() {
    super.initState();
    s.addListener(_onChange);
  }

  @override
  void dispose() {
    s.removeListener(_onChange);
    super.dispose();
  }

  void _onChange() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final pro = s.isPro;
    final blocks = <Widget>[
      _overall(),
      progressForecastAllowed(isPro: pro) ? _forecast() : _locked(Icons.bar_chart_rounded, 'Прогноз на 7 дней', 'К повторению сегодня: ${s.dueReviewCount}.', 'прогноз'),
      progressAccuracyAllowed(isPro: pro) ? _accuracy() : _locked(Icons.show_chart_rounded, 'Точность с первой попытки', 'Дней с занятиями в журнале: ${_activeDays()}.', 'график точности'),
      progressCalendarAllowed(isPro: pro) ? _calendar() : _locked(Icons.calendar_month_rounded, 'Календарь', 'Серия сейчас: ${s.streak().current}.', 'календарь'),
      progressTopicsAllowed(isPro: pro) ? _topics() : _locked(Icons.category_rounded, 'По темам', 'Всего задач: ${s.total}.', 'прогресс по темам'),
      progressHardListAllowed(isPro: pro) ? _hard() : _locked(Icons.warning_amber_rounded, 'Самые трудные задачи', 'У вас ${s.leechCount} ${pluralRu(s.leechCount, 'трудная задача', 'трудные задачи', 'трудных задач')}.', 'список трудных задач'),
    ];
    return GlassBackground(
      maxWidth: 940,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (var i = 0; i < blocks.length; i++) ...[
            if (i > 0) const SizedBox(height: 14),
            FadeSlideIn(index: i, child: blocks[i]),
          ],
        ]),
      ),
    );
  }

  int _activeDays() => s.log.days.values.where((e) => e.done > 0).length;

  Widget _locked(IconData icon, String title, String line, String what) =>
      _LockedCard(icon: icon, title: title, line: line, what: what);

  // 1. Освоено / всего, трудные
  Widget _overall() {
    final total = s.total, mastered = s.masteredCount, leech = s.leechCount;
    return GlassCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SectionHeader(icon: Icons.school_rounded, title: 'Что вы запомнили', subtitle: 'Освоена: интервал от 21 дня и 3 верных повтора подряд'),
        const SizedBox(height: 14),
        Text('Освоено $mastered из $total', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        AnimatedBar(value: total == 0 ? 0 : mastered / total, color: kWinColor),
        const SizedBox(height: 10),
        Text(
          leech == 0
              ? 'Трудных задач нет. Так называются задачи, которые не удалось вспомнить $kLeechLapses раза и больше.'
              : 'Трудных задач: $leech. Они остаются в тренировке и повторяются по общему расписанию.',
          style: const TextStyle(color: kGlassMuted, fontSize: 13),
        ),
      ]),
    );
  }

  // 2. Прогноз на 7 дней
  Widget _forecast() {
    final f = s.forecast();
    final now = s.now();
    String label(int i) {
      if (i == 0) return 'сегодня';
      if (i == 1) return 'завтра';
      final d = DateTime(now.year, now.month, now.day + i);
      return _weekdayShort[d.weekday - 1];
    }

    final maxV = f.fold<int>(0, math.max);
    return GlassCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SectionHeader(icon: Icons.bar_chart_rounded, title: 'Прогноз на 7 дней', subtitle: 'Сколько задач вернётся, по реальному расписанию'),
        const SizedBox(height: 14),
        if (maxV == 0)
          const Text('На ближайшую неделю повторений не запланировано.', style: TextStyle(color: kGlassMuted))
        else
          SizedBox(
            height: 170,
            child: BarChart(BarChartData(
              maxY: maxV * 1.2,
              alignment: BarChartAlignment.spaceAround,
              gridData: const FlGridData(show: false),
              borderData: FlBorderData(show: false),
              barTouchData: BarTouchData(enabled: false),
              titlesData: FlTitlesData(
                leftTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                bottomTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 34,
                    getTitlesWidget: (v, meta) {
                      final i = v.toInt();
                      if (i < 0 || i >= f.length) return const SizedBox.shrink();
                      return Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text('${f[i]}\n${label(i)}',
                            textAlign: TextAlign.center, style: const TextStyle(fontSize: 10, color: kGlassMuted)),
                      );
                    },
                  ),
                ),
              ),
              barGroups: [
                for (var i = 0; i < f.length; i++)
                  BarChartGroupData(x: i, barRods: [
                    BarChartRodData(
                      toY: f[i].toDouble(),
                      width: 22,
                      color: i == 0 ? kWinColor : kWinColor.withValues(alpha: 0.55),
                      borderRadius: const BorderRadius.vertical(top: Radius.circular(6)),
                    ),
                  ]),
              ],
            )),
          ),
      ]),
    );
  }

  // 3. Точность с первой попытки по неделям
  Widget _accuracy() {
    final weeks = weeklyStats(s.log.days, s.now());
    const header = SectionHeader(icon: Icons.show_chart_rounded, title: 'Точность с первой попытки', subtitle: 'По неделям, из журнала занятий');
    if (_activeDays() < 7 || weeks.length < 2) {
      return const GlassCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          header,
          SizedBox(height: 12),
          Text('Пока мало данных: график появится после 7 дней занятий и двух недель в журнале.', style: TextStyle(color: kGlassMuted)),
        ]),
      );
    }
    final spots = [for (var i = 0; i < weeks.length; i++) FlSpot(i.toDouble(), weeks[i].accuracy * 100)];
    return GlassCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        header,
        const SizedBox(height: 14),
        SizedBox(
          height: 170,
          child: LineChart(LineChartData(
            minY: 0,
            maxY: 100,
            minX: 0,
            maxX: (spots.length - 1).toDouble(),
            gridData: FlGridData(
              drawVerticalLine: false,
              horizontalInterval: 25,
              getDrawingHorizontalLine: (_) => FlLine(color: Colors.white.withValues(alpha: 0.08), strokeWidth: 1),
            ),
            borderData: FlBorderData(show: false),
            lineTouchData: const LineTouchData(enabled: false),
            titlesData: FlTitlesData(
              topTitles: const AxisTitles(),
              rightTitles: const AxisTitles(),
              bottomTitles: AxisTitles(
                sideTitles: SideTitles(
                  showTitles: true,
                  reservedSize: 24,
                  interval: math.max(1, (spots.length / 5).ceilToDouble()),
                  getTitlesWidget: (v, meta) {
                    final i = v.round();
                    if (i < 0 || i >= weeks.length) return const SizedBox.shrink();
                    final k = weeks[i].weekStart;
                    return Text('${k.substring(8)}.${k.substring(5, 7)}', style: const TextStyle(color: Colors.white38, fontSize: 10));
                  },
                ),
              ),
              leftTitles: AxisTitles(
                sideTitles: SideTitles(
                  showTitles: true,
                  reservedSize: 34,
                  interval: 25,
                  getTitlesWidget: (v, meta) => Text('${v.toInt()}%', style: const TextStyle(color: Colors.white38, fontSize: 10)),
                ),
              ),
            ),
            lineBarsData: [
              LineChartBarData(
                spots: spots,
                isCurved: false,
                barWidth: 3,
                color: kWinColor,
                dotData: const FlDotData(show: true),
              ),
            ],
          )),
        ),
      ]),
    );
  }

  // 4. Календарь 5 недель
  Widget _calendar() {
    final now = s.now();
    final todayK = dayKey(now);
    final keys = calendarKeys(now);
    final streak = s.streak();
    final log = s.log;
    return GlassCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SectionHeader(
          icon: Icons.calendar_month_rounded,
          title: 'Календарь',
          subtitle: 'Серия: ${streak.current} · лучшая: ${streak.best}',
        ),
        const SizedBox(height: 14),
        Row(children: [
          for (final d in _weekdayShort)
            Expanded(child: Center(child: Text(d, style: const TextStyle(color: kGlassMuted, fontSize: 11)))),
        ]),
        const SizedBox(height: 6),
        for (var w = 0; w < 5; w++)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(children: [
              for (var d = 0; d < 7; d++) Expanded(child: Center(child: _cell(keys[w * 7 + d], todayK, log, streak.frozenDays))),
            ]),
          ),
        const SizedBox(height: 4),
        const Text('Тёплая клетка: цель дня выполнена. Снежинка: день закрыт заморозкой. Пауза: серая.',
            style: TextStyle(color: kGlassMuted, fontSize: 12)),
      ]),
    );
  }

  Widget _cell(String key, String todayK, TrainingLog log, List<String> frozen) {
    final e = log.days[key];
    final reached = e != null && e.done >= (e.goal ?? log.goal);
    final future = key.compareTo(todayK) > 0;
    final isToday = key == todayK;
    return Container(
      width: 30,
      height: 30,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: reached ? kGoalWarm : Colors.white.withValues(alpha: future ? 0.02 : 0.06),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: isToday ? kWinColor : Colors.white.withValues(alpha: 0.08), width: isToday ? 2 : 1),
      ),
      child: frozen.contains(key)
          ? Icon(Icons.ac_unit_rounded, size: 14, color: kWinColor.withValues(alpha: 0.9))
          : (log.pausedDays.contains(key) && !reached
              ? const Icon(Icons.pause_rounded, size: 14, color: kGlassMuted)
              : Text(key.substring(8), style: TextStyle(fontSize: 10, color: reached ? const Color(0xFF3A2A00) : kGlassMuted))),
    );
  }

  // 5. По темам
  Widget _topics() {
    final topics = s.topicProgress();
    return GlassCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SectionHeader(icon: Icons.category_rounded, title: 'По темам', subtitle: 'Освоено из всего по мотивам ошибок'),
        const SizedBox(height: 12),
        if (topics.isEmpty)
          const Text('Темы появятся, когда у задач будет разбор мотивов.', style: TextStyle(color: kGlassMuted)),
        for (final t in topics)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(motifTitleRu(t.motif), style: const TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 2),
                  Text('Освоено ${t.mastered} из ${t.total}', style: const TextStyle(color: kGlassMuted, fontSize: 12)),
                  const SizedBox(height: 6),
                  AnimatedBar(value: t.total == 0 ? 0 : t.mastered / t.total, color: kWinColor, height: 6),
                ]),
              ),
              const SizedBox(width: 12),
              OutlinedButton(
                onPressed: () => widget.onTrainTopic(t.motif, motifTitleRu(t.motif)),
                child: const Text('Тренировать эту тему'),
              ),
            ]),
          ),
      ]),
    );
  }

  // 6. Топ-5 трудных
  Widget _hard() {
    final list = s.hardest();
    return GlassCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SectionHeader(icon: Icons.warning_amber_rounded, title: 'Самые трудные задачи', subtitle: 'Где чаще всего не удавалось вспомнить'),
        const SizedBox(height: 12),
        if (list.isEmpty) const Text('Пока ни одна задача не забывалась.', style: TextStyle(color: kGlassMuted)),
        for (final p in list)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${p.ply ~/ 2 + 1}${p.userIsWhite ? '.' : '...'} ${p.playedSan} → лучше ${p.bestSan.isEmpty ? p.bestUci : p.bestSan}',
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                  Text('против ${p.opponent}, ${fmtDate(DateTime.fromMillisecondsSinceEpoch(p.dateMs))}',
                      style: const TextStyle(color: kGlassMuted, fontSize: 12)),
                ]),
              ),
              Text('${p.lapses} ${pluralRu(p.lapses, 'раз', 'раза', 'раз')}', style: const TextStyle(color: kGlassMuted)),
            ]),
          ),
      ]),
    );
  }
}

// ---------- Настройки тренировки ----------

Future<void> showTrainingSettings(BuildContext context, TrainingStore store) => showDialog<void>(
      context: context,
      builder: (_) => _SettingsDialog(store: store),
    );

class _SettingsDialog extends StatefulWidget {
  final TrainingStore store;
  const _SettingsDialog({required this.store});

  @override
  State<_SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<_SettingsDialog> {
  TrainingStore get s => widget.store;

  void _snack(String t) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));

  @override
  Widget build(BuildContext context) {
    final pro = s.isPro;
    final streak = s.streak();
    final todayK = dayKey(s.now());
    final paused = s.log.pausedDays;
    final year = yearOf(todayK);
    final left = kPauseDaysPerYear - pauseDaysInYear(paused, year);
    final pausedNow = paused.contains(todayK);
    final monthFrozen = streak.frozenDays.where((k) => monthOf(k) == monthOf(todayK)).toList();
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: GlassCard(
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const SectionHeader(icon: Icons.tune_rounded, title: 'Настройки тренировки'),
              const SizedBox(height: 14),
              const Text('Дневная цель, задач', style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              SegmentedButton<int>(
                segments: [for (final g in kGoalChoices) ButtonSegment<int>(value: g, label: Text('$g'))],
                selected: {s.log.goal},
                onSelectionChanged: (v) async {
                  await s.setGoal(v.first);
                  if (mounted) setState(() {});
                },
              ),
              const SizedBox(height: 16),
              const Text('Заморозка и пауза серии', style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              if (!pro)
                Text(
                  'В Pro один пропущенный день не прерывает серию: $kProFreezesPerMonth заморозки в месяц, '
                  'и до $kPauseDaysPerYear дней паузы в год.',
                  style: const TextStyle(color: kGlassMuted, fontSize: 13),
                )
              else ...[
                Text(
                  monthFrozen.isEmpty
                      ? 'Заморозка применяется сама, если пропущен ровно один день ($kProFreezesPerMonth в месяц). В этом месяце не использовалась.'
                      : 'Заморозка применяется сама, если пропущен ровно один день ($kProFreezesPerMonth в месяц). В этом месяце использована: ${monthFrozen.map((k) => '${k.substring(8)}.${k.substring(5, 7)}').join(', ')}.',
                  style: const TextStyle(color: kGlassMuted, fontSize: 13),
                ),
                const SizedBox(height: 8),
                Text('Пауза: осталось $left из $kPauseDaysPerYear дней в этом году.', style: const TextStyle(color: kGlassMuted, fontSize: 13)),
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final n in [3, 7, 14])
                    OutlinedButton(
                      onPressed: left <= 0
                          ? null
                          : () async {
                              final added = await s.startPause(n);
                              if (!mounted) return;
                              setState(() {});
                              _snack(added == 0 ? 'Пауза не поставлена' : 'Пауза: $added ${pluralRu(added, 'день', 'дня', 'дней')}');
                            },
                      child: Text('Пауза $n дн.'),
                    ),
                  if (pausedNow)
                    TextButton(
                      onPressed: () async {
                        await s.endPause();
                        if (mounted) setState(() {});
                      },
                      child: const Text('Снять паузу'),
                    ),
                ]),
              ],
              if (!pro) ...[
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton(
                    onPressed: () => showTrainingProOffer(context, what: 'заморозка и пауза'),
                    child: const Text('Что даёт Pro'),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              const Text('Данные', style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              const Text(
                'Журнал, серия и расписание задач хранятся только на этом компьютере. '
                'При переустановке приложения они пропадут. Экспорт сохраняет журнал, серию, цель и паузы '
                '(расписание отдельных задач в него не входит).',
                style: TextStyle(color: kGlassMuted, fontSize: 13),
              ),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                OutlinedButton.icon(
                  onPressed: () => showDialog<void>(context: context, builder: (_) => _ExportDialog(text: s.exportLog())),
                  icon: const Icon(Icons.upload_rounded, size: 18),
                  label: const Text('Экспорт'),
                ),
                OutlinedButton.icon(
                  onPressed: () async {
                    final n = await showDialog<int>(context: context, builder: (_) => _ImportDialog(store: s));
                    if (n != null && mounted) {
                      setState(() {});
                      _snack('Импортировано дней: $n');
                    }
                  },
                  icon: const Icon(Icons.download_rounded, size: 18),
                  label: const Text('Импорт'),
                ),
              ]),
              const SizedBox(height: 14),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(onPressed: () => Navigator.pop(context), child: const Text('Закрыть')),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _ExportDialog extends StatelessWidget {
  final String text;
  const _ExportDialog({required this.text});

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Экспорт журнала'),
        content: SizedBox(
          width: 480,
          height: 280,
          child: SingleChildScrollView(child: SelectableText(text, style: const TextStyle(fontSize: 12, fontFamily: 'Consolas'))),
        ),
        actions: [
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: text));
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Скопировано в буфер обмена')));
              }
            },
            child: const Text('Скопировать'),
          ),
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Закрыть')),
        ],
      );
}

class _ImportDialog extends StatefulWidget {
  final TrainingStore store;
  const _ImportDialog({required this.store});

  @override
  State<_ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends State<_ImportDialog> {
  final _ctl = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final d = await Clipboard.getData(Clipboard.kTextPlain);
    if (d?.text != null) setState(() => _ctl.text = d!.text!);
  }

  Future<void> _import() async {
    try {
      final n = await widget.store.importLog(_ctl.text);
      if (mounted) Navigator.pop(context, n);
    } on FormatException catch (e) {
      setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Импорт журнала'),
        content: SizedBox(
          width: 480,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text(
              'Вставьте текст экспорта. Журнал объединится с текущим: ничего не удаляется, для каждого дня остаётся запись с большим числом решённых задач.',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _ctl,
              maxLines: 8,
              style: const TextStyle(fontSize: 12),
              decoration: InputDecoration(border: const OutlineInputBorder(), errorText: _error),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: _paste, child: const Text('Вставить')),
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Отмена')),
          FilledButton(onPressed: _import, child: const Text('Импортировать')),
        ],
      );
}
