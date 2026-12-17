// lib/time_screen.dart
//
// Анализ времени:
//   * TimeAnalysisScreen — одна партия (открывается из экрана разбора, кнопка с часами);
//   * TimeProfileScreen  — раздел «Время»: закономерности по многим партиям.
// Вся логика в time_analysis.dart, здесь только отображение.

import 'dart:async';
import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import 'analyzer.dart' show GameAnalysis;
import 'chesscom_api.dart';
import 'entitlement.dart';
import 'glass.dart';
import 'main.dart' show api;
import 'start.dart' show friendlyError;
import 'stats.dart';
import 'time_analysis.dart';

const _mineColor = Color(0xFF4A9BFF);
const _theirColor = Color(0xFFB0BEC5);
const _amber = Color(0xFFFFCA28);
const _orange = Color(0xFFFF9800);
const _red = Color(0xFFFF5252);
const _hurryColor = Color(0xFF4DD0E1);
const _thinkColor = Color(0xFFB39DDB);
const _okColor = Color(0xFF66BB6A);
const _tooltipBg = Color(0xFF14233F);
const _phaseNames = ['Дебют (1–10)', 'Миттельшпиль (11–30)', 'Эндшпиль (31+)'];

Color _errColor(int level) => level == 0 ? _amber : (level == 1 ? _orange : _red);

String _errWord(int level) => level == 0 ? 'неточность' : (level == 1 ? 'ошибка' : 'зевок');

String _axisTime(double s) {
  final t = s.round();
  if (t >= 3600) return '${t ~/ 3600}:${((t % 3600) ~/ 60).toString().padLeft(2, '0')}';
  final m = t ~/ 60;
  return m > 0 ? '$m:${(t % 60).toString().padLeft(2, '0')}' : '$t с';
}

double _niceStep(double maxY) {
  const steps = [5.0, 10.0, 15.0, 30.0, 60.0, 120.0, 180.0, 300.0, 600.0, 900.0, 1800.0, 3600.0];
  for (final s in steps) {
    if (maxY / s <= 5) return s;
  }
  return 3600;
}

IconData _kindIcon(TimeFindingKind k) => switch (k) {
      TimeFindingKind.flag => Icons.flag_rounded,
      TimeFindingKind.trouble => Icons.hourglass_bottom_rounded,
      TimeFindingKind.think => Icons.psychology_rounded,
      TimeFindingKind.hurry => Icons.bolt_rounded,
      TimeFindingKind.pace => Icons.speed_rounded,
      TimeFindingKind.compare => Icons.compare_arrows_rounded,
      TimeFindingKind.ok => Icons.check_circle_rounded,
    };

Color _kindColor(TimeFindingKind k) => switch (k) {
      TimeFindingKind.flag => _red,
      TimeFindingKind.trouble => _orange,
      TimeFindingKind.think => _thinkColor,
      TimeFindingKind.hurry => _hurryColor,
      TimeFindingKind.pace => _amber,
      TimeFindingKind.compare => const Color(0xFF8EC5FF),
      TimeFindingKind.ok => _okColor,
    };

// ================= Общие элементы =================

class _Tile extends StatelessWidget {
  final String value;
  final String label;
  final Color? color;
  const _Tile(this.value, this.label, {this.color});

  @override
  Widget build(BuildContext context) => Container(
        width: 150,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          color: Colors.white.withOpacity(0.05),
          border: Border.all(color: Colors.white.withOpacity(0.08)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(value, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: color)),
          const SizedBox(height: 2),
          Text(label, style: const TextStyle(color: kGlassMuted, fontSize: 12)),
        ]),
      );
}

class _Legend extends StatelessWidget {
  final List<(Color, String)> items;
  const _Legend(this.items);

  @override
  Widget build(BuildContext context) => Wrap(spacing: 14, runSpacing: 6, children: [
        for (final (c, t) in items)
          Row(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 10, height: 10, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
            const SizedBox(width: 6),
            Text(t, style: const TextStyle(color: kGlassMuted, fontSize: 12)),
          ]),
      ]);
}

class _FindingCard extends StatelessWidget {
  final TimeFinding f;
  const _FindingCard(this.f);

  @override
  Widget build(BuildContext context) {
    final c = _kindColor(f.kind);
    return GlassCard(
      blur: false,
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            color: c.withOpacity(0.16),
            border: Border.all(color: c.withOpacity(0.35)),
          ),
          child: Icon(_kindIcon(f.kind), size: 20, color: c),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(f.title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
            const SizedBox(height: 6),
            Text(f.text, style: const TextStyle(fontSize: 13, height: 1.4)),
            if (f.advice != null) ...[
              const SizedBox(height: 8),
              Text(f.advice!, style: const TextStyle(color: kGlassMuted, fontSize: 12.5, height: 1.4)),
            ],
          ]),
        ),
      ]),
    );
  }
}

/// Карточка, закрытая без Pro: название видно, содержание нет.
class _LockedCard extends StatelessWidget {
  final TimeFinding f;
  const _LockedCard(this.f);

  @override
  Widget build(BuildContext context) => GlassCard(
        blur: false,
        onTap: () => _showLockDialog(context),
        child: Row(children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              color: Colors.white.withOpacity(0.06),
            ),
            child: const Icon(Icons.lock_rounded, size: 20, color: kGlassMuted),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(f.title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15))),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), color: _amber.withOpacity(0.16)),
            child: const Text('Pro', style: TextStyle(color: _amber, fontWeight: FontWeight.w800, fontSize: 12)),
          ),
        ]),
      );
}

void _showLockDialog(BuildContext context) {
  showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Доступно в Pro'),
      content: const Text(
        'Бесплатно видно главный вывод по времени и анализ времени в каждой партии. '
        'В Pro открываются все выводы по многим партиям. Оплата в этой версии не подключена.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Не сейчас')),
        if (proAccess is DebugProAccess)
          TextButton(
            onPressed: () {
              (proAccess as DebugProAccess).set(true);
              Navigator.pop(ctx);
            },
            child: const Text('Включить Pro (отладка)'),
          ),
      ],
    ),
  );
}

Widget _axisLabel(String s) => Text(s, style: const TextStyle(color: Colors.white38, fontSize: 10));

// ================= Одна партия =================

class TimeAnalysisScreen extends StatelessWidget {
  final GameInfo game;
  final GameAnalysis? analysis;
  const TimeAnalysisScreen({super.key, required this.game, this.analysis});

  @override
  Widget build(BuildContext context) {
    final gt = GameTime.build(game, analysis: analysis);
    return Scaffold(
      appBar: AppBar(title: Text('Время: vs ${game.opponent}')),
      body: gt == null
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'В этой партии нет часов: это партия по переписке или в PGN нет отметок времени.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: kGlassMuted),
                ),
              ),
            )
          : SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 900),
                  child: _GameTimeBody(gt),
                ),
              ),
            ),
    );
  }
}

class _GameTimeBody extends StatelessWidget {
  final GameTime gt;
  const _GameTimeBody(this.gt);

  @override
  Widget build(BuildContext context) {
    final tf = gt.troubleFromMove;
    final fl = gt.finalLeftMine;
    final findings = gt.findings();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Wrap(spacing: 10, runSpacing: 10, children: [
        _Tile(fmtDur(gt.totalMine), 'Всего времени потрачено'),
        _Tile(gt.avgMine == null ? '—' : fmtDur(gt.avgMine!), 'В среднем на ход'),
        _Tile(tf == null ? 'не было' : 'с хода $tf', 'Цейтнот', color: tf == null ? _okColor : _orange),
        _Tile('${gt.hurriedCount}', 'Торопливых ходов', color: gt.hurriedCount > 0 ? _hurryColor : null),
        _Tile('${gt.thoughtCount}', 'Долгих раздумий', color: gt.thoughtCount > 0 ? _thinkColor : null),
        _Tile(fl == null ? '—' : fmtDur(fl), 'Осталось в конце'),
      ]),
      const SizedBox(height: 16),
      GlassCard(
        blur: false,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SectionHeader(icon: Icons.show_chart_rounded, title: 'Остаток времени', subtitle: 'ты и соперник по ходам'),
          const SizedBox(height: 14),
          SizedBox(height: 210, child: _clockChart(gt)),
          const SizedBox(height: 10),
          _Legend([
            (_mineColor, 'ты'),
            (_theirColor, 'соперник'),
            if (gt.analyzed) (_orange, 'твоя ошибка'),
            (_red.withOpacity(0.6), 'порог цейтнота'),
          ]),
        ]),
      ),
      const SizedBox(height: 16),
      GlassCard(
        blur: false,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SectionHeader(icon: Icons.bar_chart_rounded, title: 'Время на ход', subtitle: 'сколько ты думал над каждым ходом'),
          const SizedBox(height: 14),
          SizedBox(height: 190, child: _spentChart(gt)),
          const SizedBox(height: 10),
          _Legend([
            (_mineColor.withOpacity(0.55), 'обычный ход'),
            (_hurryColor, 'слишком быстро'),
            (_thinkColor, 'долго думал'),
            if (gt.analyzed) (_orange, 'ошибка'),
          ]),
          const SizedBox(height: 6),
          const Text(
            'Нажми на столбик, чтобы увидеть ход и время. Очень длинные столбики обрезаны, точное время в подсказке.',
            style: TextStyle(color: kGlassMuted, fontSize: 11.5),
          ),
        ]),
      ),
      const SizedBox(height: 16),
      _phaseCard(gt),
      if (!gt.analyzed) ...[
        const SizedBox(height: 12),
        const Text(
          'Партия не разобрана движком, поэтому связь времени с ошибками не показана. Откройте разбор, и здесь появятся ошибки на графиках.',
          style: TextStyle(color: kGlassMuted, fontSize: 12.5, height: 1.4),
        ),
      ],
      const SizedBox(height: 16),
      for (final f in findings) ...[
        _FindingCard(f),
        const SizedBox(height: 10),
      ],
    ]);
  }

  Widget _clockChart(GameTime gt) {
    final base = (gt.base ?? 0).toDouble();
    final mine = <FlSpot>[];
    final theirs = <FlSpot>[];
    var maxLeft = base;
    final errByMove = <int, int>{};
    for (final m in gt.moves) {
      final left = m.left;
      if (left == null) continue;
      maxLeft = math.max(maxLeft, left);
      (m.mine ? mine : theirs).add(FlSpot(m.moveNo.toDouble(), left));
      if (m.mine && m.errLevel != null) errByMove[m.moveNo] = m.errLevel!;
    }
    if (base > 0) {
      mine.insert(0, FlSpot(0, base));
      theirs.insert(0, FlSpot(0, base));
    }
    if (mine.length < 2) return const Center(child: Text('Мало данных'));
    final step = _niceStep(maxLeft);
    final maxY = (maxLeft / step).ceil() * step;
    final limit = troubleLimitSec(gt.base, gt.game.timeClass);
    final maxX = math.max(mine.last.x, theirs.isEmpty ? 0.0 : theirs.last.x);

    return LineChart(LineChartData(
      minX: 0,
      maxX: maxX,
      minY: 0,
      maxY: maxY,
      gridData: FlGridData(
        show: true,
        drawVerticalLine: false,
        horizontalInterval: step,
        getDrawingHorizontalLine: (_) => FlLine(color: Colors.white.withOpacity(0.08), strokeWidth: 1),
      ),
      borderData: FlBorderData(show: false),
      titlesData: FlTitlesData(
        topTitles: const AxisTitles(),
        rightTitles: const AxisTitles(),
        bottomTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 22,
            interval: math.max(1.0, (maxX / 6).ceilToDouble()),
            getTitlesWidget: (v, meta) => _axisLabel(v.round().toString()),
          ),
        ),
        leftTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 42,
            interval: step,
            getTitlesWidget: (v, meta) => _axisLabel(_axisTime(v)),
          ),
        ),
      ),
      extraLinesData: ExtraLinesData(horizontalLines: [
        HorizontalLine(y: limit, color: _red.withOpacity(0.6), strokeWidth: 1, dashArray: [5, 4]),
      ]),
      lineTouchData: LineTouchData(
        touchTooltipData: LineTouchTooltipData(
          getTooltipColor: (_) => _tooltipBg,
          getTooltipItems: (spots) => spots
              .map((s) => LineTooltipItem(
                    'ход ${s.x.round()}: ${fmtDur(s.y)}',
                    TextStyle(color: s.bar.color ?? Colors.white, fontWeight: FontWeight.w700, fontSize: 12),
                  ))
              .toList(),
        ),
      ),
      lineBarsData: [
        LineChartBarData(
          spots: theirs,
          isCurved: false,
          barWidth: 2,
          color: _theirColor,
          dotData: const FlDotData(show: false),
        ),
        LineChartBarData(
          spots: mine,
          isCurved: false,
          barWidth: 3,
          color: _mineColor,
          dotData: FlDotData(
            show: true,
            checkToShowDot: (spot, bar) => spot.x > 0 && errByMove.containsKey(spot.x.round()),
            getDotPainter: (spot, percent, bar, index) => FlDotCirclePainter(
              radius: 4.5,
              color: _errColor(errByMove[spot.x.round()] ?? 1),
              strokeWidth: 1.5,
              strokeColor: const Color(0xFF0B1426),
            ),
          ),
        ),
      ],
    ));
  }

  Widget _spentChart(GameTime gt) {
    final mv = gt.mine.where((m) => m.spent != null).toList();
    if (mv.isEmpty) return const Center(child: Text('Мало данных'));
    final sorted = mv.map((m) => m.spent!).toList()..sort();
    final p90 = sorted[math.min(sorted.length - 1, (sorted.length * 0.9).floor())];
    final cap = math.max(15.0, p90 * 2.5);
    final top = math.min(cap, sorted.last);
    final step = _niceStep(math.max(top, 5.0));
    final maxY = math.max(step, (top / step).ceil() * step);

    return LayoutBuilder(builder: (context, c) {
      final w = (((c.maxWidth - 46) / mv.length) * 0.62).clamp(3.0, 12.0).toDouble();
      return BarChart(BarChartData(
        maxY: maxY,
        alignment: BarChartAlignment.spaceBetween,
        gridData: FlGridData(
          show: true,
          drawVerticalLine: false,
          horizontalInterval: step,
          getDrawingHorizontalLine: (_) => FlLine(color: Colors.white.withOpacity(0.08), strokeWidth: 1),
        ),
        borderData: FlBorderData(show: false),
        titlesData: FlTitlesData(
          topTitles: const AxisTitles(),
          rightTitles: const AxisTitles(),
          leftTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 42,
              interval: step,
              getTitlesWidget: (v, meta) => _axisLabel(_axisTime(v)),
            ),
          ),
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              reservedSize: 22,
              getTitlesWidget: (v, meta) {
                final n = v.round();
                final every = math.max(1, (mv.length / 8).ceil());
                return n % every == 0 ? _axisLabel('$n') : const SizedBox.shrink();
              },
            ),
          ),
        ),
        barTouchData: BarTouchData(
          touchTooltipData: BarTouchTooltipData(
            getTooltipColor: (_) => _tooltipBg,
            getTooltipItem: (group, gi, rod, ri) {
              final m = mv[gi];
              final extra = m.errLevel != null
                  ? '\n${_errWord(m.errLevel!)}'
                  : m.hurried
                      ? '\nслишком быстро'
                      : m.thought
                          ? '\nдолгое раздумье'
                          : '';
              return BarTooltipItem(
                '${m.label}\n${fmtDur(m.spent!)}$extra',
                const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 12),
              );
            },
          ),
        ),
        barGroups: [
          for (final m in mv)
            BarChartGroupData(x: m.moveNo, barRods: [
              BarChartRodData(
                toY: math.min(m.spent!, maxY),
                width: w,
                color: m.errLevel != null
                    ? _errColor(m.errLevel!)
                    : m.hurried
                        ? _hurryColor
                        : m.thought
                            ? _thinkColor
                            : _mineColor.withOpacity(0.55),
                borderRadius: const BorderRadius.vertical(top: Radius.circular(2)),
              ),
            ]),
        ],
      ));
    });
  }

  Widget _phaseCard(GameTime gt) {
    final (t, n) = gt.phases;
    final total = t[0] + t[1] + t[2];
    final moves = n[0] + n[1] + n[2];
    if (total <= 0) return const SizedBox.shrink();
    return GlassCard(
      blur: false,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SectionHeader(icon: Icons.pie_chart_rounded, title: 'Где ушло время', subtitle: 'по фазам партии'),
        const SizedBox(height: 14),
        for (var i = 0; i < 3; i++)
          if (n[i] > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text(_phaseNames[i], style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13))),
                  Text(
                    '${(t[i] / total * 100).round()}% времени · ${(n[i] / moves * 100).round()}% ходов',
                    style: const TextStyle(color: kGlassMuted, fontSize: 12),
                  ),
                ]),
                const SizedBox(height: 6),
                AnimatedBar(value: t[i] / total, color: _mineColor),
              ]),
            ),
      ]),
    );
  }
}

// ================= Много партий =================

/// Раздел «Время»: как ты распоряжаешься часами по многим партиям.
class TimeProfileScreen extends StatefulWidget {
  final String user;
  const TimeProfileScreen({super.key, required this.user});

  @override
  State<TimeProfileScreen> createState() => _TimeProfileScreenState();
}

class _TimeProfileScreenState extends State<TimeProfileScreen> {
  final AnalysisStore _store = AnalysisStore.instance;
  StreamSubscription<bool>? _proSub;

  List<GameInfo>? _games;
  bool _loading = true;
  String? _error;
  int _months = 3;
  String? _timeClass;
  TimeProfile? _profile;
  bool _isPro = proAccess.isPro;
  int _reqId = 0;

  @override
  void initState() {
    super.initState();
    _store.addListener(_onStore);
    _store.load();
    _proSub = proAccess.changes.listen((v) {
      if (mounted) setState(() => _isPro = v);
    });
    _load();
  }

  @override
  void dispose() {
    _store.removeListener(_onStore);
    _proSub?.cancel();
    super.dispose();
  }

  void _onStore() {
    if (mounted) setState(_recompute);
  }

  void _recompute() {
    final games = _games;
    if (games == null) return;
    final items = <GameTime>[];
    var total = 0;
    for (final g in games) {
      if (g.timeClass == 'daily') continue;
      if (_timeClass != null && g.timeClass != _timeClass) continue;
      total++;
      final gt = GameTime.build(g, summary: _store.of(g.url));
      if (gt != null) items.add(gt);
    }
    _profile = TimeProfile.build(items, totalGames: total);
  }

  Future<void> _load() async {
    final id = ++_reqId;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await _store.load();
      final g = await api.fetchGames(widget.user, months: _months);
      if (!mounted || id != _reqId) return;
      setState(() {
        _games = g;
        _recompute();
      });
    } catch (e) {
      if (mounted && id == _reqId) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted && id == _reqId) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _profile;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: GlassBackground(
        maxWidth: 900,
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 32), children: [
          const SectionHeader(
            icon: Icons.timer_rounded,
            title: 'Время',
            subtitle: 'как ты распоряжаешься часами',
          ),
          const SizedBox(height: 14),
          _filters(),
          const SizedBox(height: 14),
          if (_loading && p == null)
            const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))
          else if (_error != null && p == null)
            _errorBox()
          else if (p != null) ..._content(p),
        ]),
      ),
    );
  }

  Widget _errorBox() => GlassCard(
        blur: false,
        child: Column(children: [
          Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: kGlassMuted)),
          const SizedBox(height: 10),
          FilledButton(onPressed: _load, child: const Text('Повторить')),
        ]),
      );

  Widget _filters() => Wrap(spacing: 8, runSpacing: 8, children: [
        for (final (m, label) in const [(1, '1 мес'), (3, '3 мес'), (6, '6 мес'), (12, '12 мес')])
          ChoiceChip(
            label: Text(label),
            selected: _months == m,
            onSelected: (_) {
              if (_months == m) return;
              _months = m;
              _load();
            },
          ),
        const SizedBox(width: 8),
        for (final (c, label) in const [(null, 'Все'), ('bullet', 'Пуля'), ('blitz', 'Блиц'), ('rapid', 'Рапид')])
          ChoiceChip(
            label: Text(label),
            selected: _timeClass == c,
            onSelected: (_) => setState(() {
              _timeClass = c;
              _recompute();
            }),
          ),
      ]);

  List<Widget> _content(TimeProfile p) {
    final cov = StringBuffer('Часы есть в ${p.withClocks} из ${p.games} партий');
    if (p.withClocks > 0) cov.write(', разобрано ${p.analyzed}');
    cov.write('.');

    if (!p.enough) {
      return [
        GlassCard(
          blur: false,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(cov.toString(), style: const TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Text(
              'Чтобы увидеть закономерности, нужно хотя бы ${TimeProfile.minGames} партий с часами (блиц, рапид или пуля). '
              'Выберите период побольше или сыграйте ещё несколько партий.',
              style: const TextStyle(color: kGlassMuted, height: 1.4),
            ),
          ]),
        ),
      ];
    }

    final out = <Widget>[
      Text(cov.toString(), style: const TextStyle(color: kGlassMuted, fontSize: 12.5)),
      const SizedBox(height: 10),
      Wrap(spacing: 10, runSpacing: 10, children: [
        _Tile(p.avgMine == null ? '—' : fmtDur(p.avgMine!), 'На ход (ты)'),
        _Tile(p.avgTheirs == null ? '—' : fmtDur(p.avgTheirs!), 'На ход (соперники)'),
        _Tile('${p.troubleGames} из ${p.withClocks}', 'Партий с цейтнотом', color: p.troubleGames > 0 ? _orange : _okColor),
        _Tile(
          p.hurryEligible == 0 ? '—' : '${(p.hurriedMoves / p.hurryEligible * 100).round()}%',
          'Торопливых ходов',
          color: p.hurriedMoves > 0 ? _hurryColor : null,
        ),
        _Tile('${p.thoughtMoves}', 'Долгих раздумий', color: p.thoughtMoves > 0 ? _thinkColor : null),
        if (p.lostOnTime > 0) _Tile('${p.lostOnTime}', 'Проиграно по времени', color: _red),
      ]),
      const SizedBox(height: 16),
      if (p.curve.length >= 5) ...[_curveCard(p), const SizedBox(height: 16)],
      _phaseCard(p),
      const SizedBox(height: 16),
    ];

    // выводы: бесплатно виден первый, остальные только в Pro
    for (var i = 0; i < p.findings.length; i++) {
      final f = p.findings[i];
      out.add(_isPro || i == 0 ? _FindingCard(f) : _LockedCard(f));
      out.add(const SizedBox(height: 10));
    }
    if (p.findings.isEmpty) {
      out.add(const GlassCard(
        blur: false,
        child: Text(
          'Явных проблем со временем не видно. Продолжайте играть: чем больше партий с часами, тем точнее выводы.',
          style: TextStyle(color: kGlassMuted, height: 1.4),
        ),
      ));
      out.add(const SizedBox(height: 10));
    }

    if (p.analyzed < 5) {
      out.add(GlassCard(
        blur: false,
        child: Text(
          'Разобрано ${p.analyzed} из ${p.withClocks} партий с часами. Разберите партии движком (раздел «Партии» или «Слабости»), '
          'и появится связь времени с ошибками: ошибочны ли твои быстрые ходы и окупаются ли долгие раздумья.',
          style: const TextStyle(color: kGlassMuted, fontSize: 12.5, height: 1.4),
        ),
      ));
    }
    return out;
  }

  Widget _curveCard(TimeProfile p) {
    final mine = [for (final c in p.curve) FlSpot(c.moveNo.toDouble(), c.mine * 100)];
    final theirs = [
      for (final c in p.curve)
        if (c.theirs != null) FlSpot(c.moveNo.toDouble(), c.theirs! * 100),
    ];
    return GlassCard(
      blur: false,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SectionHeader(
          icon: Icons.show_chart_rounded,
          title: 'Сколько времени остаётся',
          subtitle: 'в среднем, в % от стартового времени',
        ),
        const SizedBox(height: 14),
        SizedBox(
          height: 200,
          child: LineChart(LineChartData(
            minX: 1,
            maxX: p.curve.last.moveNo.toDouble(),
            minY: 0,
            maxY: 100,
            gridData: FlGridData(
              show: true,
              drawVerticalLine: false,
              horizontalInterval: 25,
              getDrawingHorizontalLine: (_) => FlLine(color: Colors.white.withOpacity(0.08), strokeWidth: 1),
            ),
            borderData: FlBorderData(show: false),
            titlesData: FlTitlesData(
              topTitles: const AxisTitles(),
              rightTitles: const AxisTitles(),
              bottomTitles: AxisTitles(
                sideTitles: SideTitles(
                  showTitles: true,
                  reservedSize: 22,
                  interval: math.max(1.0, (p.curve.length / 6).ceilToDouble()),
                  getTitlesWidget: (v, meta) => _axisLabel(v.round().toString()),
                ),
              ),
              leftTitles: AxisTitles(
                sideTitles: SideTitles(
                  showTitles: true,
                  reservedSize: 36,
                  interval: 25,
                  getTitlesWidget: (v, meta) => _axisLabel('${v.round()}%'),
                ),
              ),
            ),
            lineTouchData: LineTouchData(
              touchTooltipData: LineTouchTooltipData(
                getTooltipColor: (_) => _tooltipBg,
                getTooltipItems: (spots) => spots
                    .map((s) => LineTooltipItem(
                          'ход ${s.x.round()}: ${s.y.round()}%',
                          TextStyle(color: s.bar.color ?? Colors.white, fontWeight: FontWeight.w700, fontSize: 12),
                        ))
                    .toList(),
              ),
            ),
            lineBarsData: [
              if (theirs.length >= 2)
                LineChartBarData(
                  spots: theirs,
                  isCurved: true,
                  curveSmoothness: 0.15,
                  barWidth: 2,
                  color: _theirColor,
                  dotData: const FlDotData(show: false),
                ),
              LineChartBarData(
                spots: mine,
                isCurved: true,
                curveSmoothness: 0.15,
                barWidth: 3,
                color: _mineColor,
                dotData: const FlDotData(show: false),
              ),
            ],
          )),
        ),
        const SizedBox(height: 10),
        const _Legend([(_mineColor, 'ты'), (_theirColor, 'соперники')]),
      ]),
    );
  }

  Widget _phaseCard(TimeProfile p) {
    if (p.moves == 0) return const SizedBox.shrink();
    return GlassCard(
      blur: false,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SectionHeader(icon: Icons.pie_chart_rounded, title: 'Где уходит время', subtitle: 'по фазам партии'),
        const SizedBox(height: 14),
        for (var i = 0; i < 3; i++)
          if (p.phaseMoveShare[i] > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text(_phaseNames[i], style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13))),
                  Text(
                    '${(p.phaseTimeShare[i] * 100).round()}% времени · ${(p.phaseMoveShare[i] * 100).round()}% ходов · ${fmtDur(p.phaseAvgSec[i])} на ход',
                    style: const TextStyle(color: kGlassMuted, fontSize: 12),
                  ),
                ]),
                const SizedBox(height: 6),
                AnimatedBar(value: p.phaseTimeShare[i], color: _mineColor),
              ]),
            ),
      ]),
    );
  }
}
