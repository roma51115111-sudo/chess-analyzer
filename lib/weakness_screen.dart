import 'dart:async';
import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';

import 'batch_analyzer.dart';
import 'chesscom_api.dart';
import 'demo_data.dart';
import 'entitlement.dart';
import 'glass.dart';
import 'main.dart' show api, engine;
import 'player_level.dart';
import 'pro_offer.dart';
import 'report_export.dart';
import 'report_share.dart';
import 'settings.dart';
import 'weekly_report.dart';
import 'game_source.dart';
import 'start.dart' show friendlyError;
import 'stats.dart';
import 'training.dart';
import 'training_screen.dart';
import 'weakness_profile.dart';

const _amber = Color(0xFFFFCA28);

String _partiesWord(int n) {
  final m10 = n % 10, m100 = n % 100;
  if (m10 == 1 && m100 != 11) return 'партия';
  if (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14)) return 'партии';
  return 'партий';
}

/// «по 1 партии», «по 5 партиям».
String _byGames(int n) {
  final m10 = n % 10, m100 = n % 100;
  return '$n ${(m10 == 1 && m100 != 11) ? 'партии' : 'партиям'}';
}

String _f1(double v) => v.toStringAsFixed(1).replaceAll('.', ',');

class _Demo {
  final List<GameInfo> games;
  final InMemoryAnalysisStore store;
  const _Demo(this.games, this.store);
}

/// Раздел «Слабости»: закономерности по многим партиям.
class WeaknessScreen extends StatefulWidget {
  final String user;
  const WeaknessScreen({super.key, required this.user});

  @override
  State<WeaknessScreen> createState() => _WeaknessScreenState();
}

class _WeaknessScreenState extends State<WeaknessScreen> {
  static const _months = 12;

  final AnalysisStore _live = AnalysisStore.instance;
  StreamSubscription<bool>? _proSub;

  List<GameInfo>? _games;
  String? _error;
  bool _loading = true;
  String? _timeClass;
  WeaknessProfile? _profile;
  bool _isPro = proAccess.isPro;
  bool _showAll = false;

  // dev-режим (только в debug): демо-данные вместо настоящих
  _Demo? _demo;
  int? _demoN;

  bool _running = false;
  bool _cancel = false;
  BatchProgress? _progress;
  BatchResult? _result;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _live.addListener(_onStore);
    _live.load();
    PlayerLevelStore.instance.addListener(_onLevel);
    PlayerLevelStore.instance.load();
    _proSub = proAccess.changes.listen((v) {
      if (mounted) setState(() => _isPro = v);
    });
    _loadGames();
  }

  @override
  void dispose() {
    _cancel = true;
    _live.removeListener(_onStore);
    PlayerLevelStore.instance.removeListener(_onLevel);
    _proSub?.cancel();
    super.dispose();
  }

  PlayerLevel get _level => PlayerLevelStore.instance.level;

  void _onLevel() {
    if (mounted) setState(() {});
  }

  void _onStore() {
    if (mounted) setState(_recompute);
  }

  void _recompute() {
    final games = _demo?.games ?? _games ?? const <GameInfo>[];
    _profile = WeaknessProfile.build(games, _demo?.store ?? _live, timeClass: _timeClass);
  }

  Future<void> _loadGames() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await _live.load();
      final g = await api.fetchGames(widget.user, months: _months);
      if (!mounted) return;
      PlayerLevelStore.instance.updateFromGames(g);
      setState(() {
        _games = g;
        _recompute();
      });
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _setDemo(int? n) {
    setState(() {
      _demoN = n;
      if (n == null) {
        _demo = null;
      } else {
        final fake = fakeSummaries(n);
        _demo = _Demo([for (final f in fake) f.info], InMemoryAnalysisStore(fake));
      }
      _result = null;
      _notice = null;
      _recompute();
    });
  }

  // ---------- Разбор ----------

  Future<void> _runBatch() async {
    if (_running) {
      _cancel = true; // повторное нажатие = стоп
      return;
    }
    if (_demo != null) return;
    final games = [
      for (final g in _games ?? const <GameInfo>[])
        if (_timeClass == null || g.timeClass == _timeClass) g,
    ];
    await AppSettings.instance.load();
    final batch = BatchAnalyzer(engine, movetimeMs: AppSettings.instance.movetimeMs);
    await _live.load();
    await TrainingStore.instance.load();

    // лимит проверяется ДО очереди: в BatchAnalyzer.run попадают только разрешённые партии
    final quota = applyAnalysisQuota(games, store: _live, needsAnalysis: batch.needsAnalysis);
    if (!mounted) return;
    if (quota.allowed.isEmpty) {
      setState(() {
        _result = null;
        _notice = quota.limitReached
            ? 'Лимит: разобрано ${quota.alreadyAnalyzed} из ${quota.limit} партий. '
                '${proAccess.isPro ? '' : 'В Pro — до $kProAnalysisLimit.'}'
            : 'Все загруженные партии уже разобраны.';
      });
      return;
    }
    setState(() {
      _running = true;
      _cancel = false;
      _progress = null;
      _result = null;
      _notice = quota.limitReached
          ? '${quota.blocked} ${_partiesWord(quota.blocked)} не поставлено в очередь: лимит ${quota.limit} партий.'
          : null;
    });
    try {
      final r = await batch.run(
        quota.allowed,
        onProgress: (p) {
          if (mounted) setState(() => _progress = p);
        },
        cancelled: () => _cancel || !mounted,
      );
      if (mounted) setState(() => _result = r);
    } finally {
      if (mounted) {
        setState(() {
          _running = false;
          _recompute();
        });
      }
    }
  }

  // ---------- Экспорт ----------

  ReportModel _reportModel(WeaknessProfile p) {
    final a = Account.parse(widget.user);
    final games = _demo?.games ?? _games ?? const <GameInfo>[];
    final store = _demo?.store ?? _live;
    return buildReportModel(
      profile: p,
      weekly: WeeklyReport.build(games, store, level: _level),
      level: _level,
      isPro: _isPro,
      accountLabel: _demo != null ? 'демо-данные' : '${a.name} (${a.siteLabel})',
      now: DateTime.now(),
    );
  }

  void _exportPdf(WeaknessProfile p) {
    if (!pdfExportAllowed(isPro: _isPro)) {
      _offer(null);
      return;
    }
    exportReportPdf(context, _reportModel(p));
  }

  // ---------- Тренировка и предложение ----------

  Future<void> _train(Insight i) async {
    final f = i.trainingFilter;
    if (f == null) return;
    if (_demo != null) {
      _snack('В демо-режиме тренировка отключена');
      return;
    }
    if (!trainByWeaknessAllowed(isPro: _isPro)) {
      _offer(i);
      return;
    }
    await TrainingStore.instance.load();
    if (!mounted) return;
    if (TrainingStore.instance.countMatching(f) < kMinFilteredPuzzles) {
      _snack(kFewPuzzlesRu);
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (ctx) => Scaffold(
          appBar: AppBar(title: Text('Тренировка: ${i.titleRu}')),
          body: TrainingScreen(onGoHome: () => Navigator.pop(ctx), filter: f, filterTitle: i.titleRu),
        ),
      ),
    );
  }

  void _offer(Insight? i) {
    final p = _profile;
    if (p != null) showProOffer(context, profile: p, tapped: i);
  }

  void _snack(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  void _details(Insight i) => showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(i.titleRu),
          content: Text('${i.valueRu.isEmpty ? '' : '${i.valueRu}\n\n'}${i.textFor(_level)}'),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Закрыть'))],
        ),
      );

  // ---------- Интерфейс ----------

  @override
  Widget build(BuildContext context) {
    final p = _profile ?? WeaknessProfile.build(const [], _live);
    final c = p.coverage;
    final blocks = <Widget>[
      _header(p),
      if (kDebugMode) _devBar(),
      if (_error != null) _note(Icons.wifi_off_rounded, _error!, kLossColor, onRetry: _loadGames),
      if (_result?.fatalError != null)
        _note(
          Icons.error_outline_rounded,
          'Движок остановил разбор: ${_result!.fatalError}\n'
          'Проверьте, что в папке engine рядом с программой лежит stockfish.exe, и запустите разбор снова: '
          'уже разобранные партии пропустятся.',
          kLossColor,
        ),
      if (_notice != null) _note(Icons.info_outline_rounded, _notice!, _amber),
      if (_loading && _demo == null && _games == null)
        const GlassCard(child: Center(child: Padding(padding: EdgeInsets.all(12), child: CircularProgressIndicator())))
      else if (c.analyzed == 0)
        _empty(p)
      else ...[
        if (!c.enough)
          _note(
            Icons.hourglass_bottom_rounded,
            'Разобрано ${c.analyzed} из $kMinAnalyzedGames партий: пока это предварительная картина. '
            'Выводы по каждой теме появляются, когда набирается достаточно ошибок.',
            _amber,
          ),
        if (c.withoutClocks > 0)
          _note(
            Icons.timer_off_outlined,
            'У ${c.withoutClocks} из ${c.analyzed} разобранных партий нет часов (дневные или без отметок времени в PGN). '
            '${c.withoutClocks * 2 > c.analyzed ? 'Поэтому связь ошибок со временем не считается.' : 'Они не входят в расчёт цейтнота.'}',
            kGlassMuted,
          ),
        if (c.motifsUnreliable)
          _note(
            Icons.help_outline_rounded,
            'Тип ошибки определён меньше чем у половины ошибок, поэтому разбивка по типам не показывается.',
            kGlassMuted,
          ),
        _mainCard(p),
        _cards(p),
      ],
    ];
    return GlassBackground(
      maxWidth: 1000,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (var i = 0; i < blocks.length; i++) ...[
            if (i > 0) const SizedBox(height: 14),
            FadeSlideIn(index: math.min(i, 4), child: blocks[i]),
          ],
        ]),
      ),
    );
  }

  Widget _header(WeaknessProfile p) {
    final c = p.coverage;
    return GlassCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SectionHeader(
          icon: Icons.troubleshoot_rounded,
          title: 'Профиль по ${_byGames(c.analyzed)}',
          subtitle: c.selected == c.analyzed ? 'все выбранные партии разобраны' : 'из ${c.selected} загруженных',
          trailing: _isPro ? const _Badge('Pro', kWinColor) : const _Badge('Free', kGlassMuted),
        ),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: AnimatedBar(value: c.analyzed / kMinAnalyzedGames, color: c.enough ? kWinColor : _amber)),
          const SizedBox(width: 10),
          Text(c.enough ? 'данных достаточно' : 'нужно ещё ${c.needMore}',
              style: const TextStyle(color: kGlassMuted, fontSize: 12)),
        ]),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
          for (final tc in const [null, 'bullet', 'blitz', 'rapid'])
            ChoiceChip(
              label: Text(tc == null ? 'Все' : timeClassName(tc)),
              selected: _timeClass == tc,
              onSelected: _running
                  ? null
                  : (_) => setState(() {
                        _timeClass = tc;
                        _recompute();
                      }),
            ),
          OutlinedButton.icon(
            onPressed: p.coverage.analyzed == 0 ? null : () => showShareCard(context, _reportModel(p)),
            icon: const Icon(Icons.share_rounded, size: 18),
            label: const Text('Поделиться'),
          ),
          OutlinedButton.icon(
            onPressed: p.coverage.analyzed == 0 ? null : () => _exportPdf(p),
            icon: Icon(pdfExportAllowed(isPro: _isPro) ? Icons.picture_as_pdf_rounded : Icons.lock_outline_rounded, size: 18),
            label: const Text('PDF'),
          ),
          FilledButton.icon(
            onPressed: _demo != null ? null : _runBatch,
            icon: Icon(_running ? Icons.stop_rounded : Icons.analytics_rounded, size: 18),
            label: Text(_running ? 'Остановить' : 'Разобрать ещё'),
          ),
        ]),
        if (_running) ...[
          const SizedBox(height: 12),
          AnimatedBar(value: _progress?.overall ?? 0, color: kWinColor),
          const SizedBox(height: 6),
          Text(
            _progress == null ? 'Запускаем движок…' : 'Партия ${_progress!.index} из ${_progress!.total}',
            style: const TextStyle(color: kGlassMuted, fontSize: 12),
          ),
        ] else if (_result != null && _result!.fatalError == null) ...[
          const SizedBox(height: 10),
          Text(
            '${_result!.cancelled ? 'Остановлено. ' : ''}Разобрано ${_result!.analyzed}, '
            'пропущено ${_result!.skipped}, ошибок ${_result!.failed}.',
            style: const TextStyle(color: kGlassMuted, fontSize: 12),
          ),
        ],
      ]),
    );
  }

  Widget _devBar() => GlassCard(
        padding: const EdgeInsets.all(12),
        child: Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
          const Text('dev: данные', style: TextStyle(color: kGlassMuted, fontSize: 12)),
          ChoiceChip(label: const Text('настоящие'), selected: _demoN == null, onSelected: (_) => _setDemo(null)),
          for (final n in const [0, 3, 20, 100])
            ChoiceChip(label: Text('демо $n'), selected: _demoN == n, onSelected: (_) => _setDemo(n)),
        ]),
      );

  Widget _note(IconData icon, String text, Color color, {VoidCallback? onRetry}) => GlassCard(
        padding: const EdgeInsets.all(14),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 20, color: color),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 12.5, height: 1.35))),
          if (onRetry != null) TextButton(onPressed: onRetry, child: const Text('Повторить')),
        ]),
      );

  Widget _empty(WeaknessProfile p) => GlassCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('Пока нет разобранных партий',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          Text(
            'Профиль строится по закономерностям в $kMinAnalyzedGames+ партиях: на каком остатке времени вы ошибаетесь, '
            'в какой фазе, какие типы ошибок встречаются чаще всего. '
            '${p.coverage.selected == 0 ? '' : 'Загружено партий: ${p.coverage.selected}. '}'
            'Нажмите «Разобрать ещё» вверху.',
            style: const TextStyle(color: kGlassMuted, height: 1.4),
          ),
        ]),
      );

  // ---------- Главная слабость и карточки ----------

  Widget _mainCard(WeaknessProfile p) {
    final m = p.main;
    if (m == null) {
      return GlassCard(
        child: Text(
          p.coverage.enough
              ? 'Ни один показатель пока не выделяется на фоне остальных. Продолжайте разбирать партии: чем больше данных, тем точнее выводы.'
              : 'Главная слабость определяется, когда набирается $kMinAnalyzedGames партий и достаточно ошибок.',
          style: const TextStyle(color: kGlassMuted, height: 1.4),
        ),
      );
    }
    return GlassCard(
      tint: kLossColor,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('ГЛАВНАЯ СЛАБОСТЬ',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: kLossColor, letterSpacing: 1)),
        const SizedBox(height: 6),
        Text(m.titleRu, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        Text(m.valueRu, style: const TextStyle(fontSize: 36, fontWeight: FontWeight.w900)),
        if (!m.valueRu.contains('из'))
          Text('${m.numerator} из ${m.denominator}', style: const TextStyle(color: kGlassMuted, fontSize: 13)),
        const SizedBox(height: 4),
        if (_level != PlayerLevel.beginner)
          Text('Потери: ${_f1(m.impactPerGame)} п.п. шансов на победу на партию',
              style: const TextStyle(color: kGlassMuted, fontSize: 12)),
        const SizedBox(height: 10),
        Text(m.textFor(_level), style: const TextStyle(height: 1.4)),
        if (m.bars.isNotEmpty) ...[
          const SizedBox(height: 14),
          _MiniChart(m.bars, height: 100),
        ],
        if (m.trainingFilter != null) ...[
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              onPressed: () => _train(m),
              icon: Icon(trainByWeaknessAllowed(isPro: _isPro) ? Icons.fitness_center_rounded : Icons.lock_outline_rounded, size: 18),
              label: const Text('Тренировать'),
            ),
          ),
        ],
      ]),
    );
  }

  Widget _cards(WeaknessProfile p) {
    final main = p.main;
    final rest = p.all.where((i) => main == null || i.id != main.id).toList();
    final shown = _showAll ? rest : rest.take(4).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      LayoutBuilder(builder: (context, box) {
        final cols = box.maxWidth >= 640 ? 2 : 1;
        final w = (box.maxWidth - 14 * (cols - 1)) / cols;
        return Wrap(spacing: 14, runSpacing: 14, children: [
          for (final i in shown)
            SizedBox(
              width: w,
              child: _InsightCard(
                insight: i,
                level: _level,
                locked: !insightVisible(i, p, isPro: _isPro),
                canTrain: trainByWeaknessAllowed(isPro: _isPro),
                onTap: () => insightVisible(i, p, isPro: _isPro) ? _details(i) : _offer(i),
                onTrain: () => _train(i),
              ),
            ),
        ]);
      }),
      if (rest.length > 4)
        Align(
          alignment: Alignment.center,
          child: TextButton(
            onPressed: () => setState(() => _showAll = !_showAll),
            child: Text(_showAll ? 'Свернуть' : 'Показать все (${rest.length})'),
          ),
        ),
    ]);
  }
}

class _Badge extends StatelessWidget {
  final String text;
  final Color color;
  const _Badge(this.text, this.color);

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.18),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.4)),
        ),
        child: Text(text, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: color)),
      );
}

class _InsightCard extends StatelessWidget {
  final Insight insight;
  final PlayerLevel level;
  final bool locked;
  final bool canTrain;
  final VoidCallback onTap;
  final VoidCallback onTrain;
  const _InsightCard({
    required this.insight,
    required this.level,
    required this.locked,
    required this.canTrain,
    required this.onTap,
    required this.onTrain,
  });

  @override
  Widget build(BuildContext context) {
    final i = insight;
    return GlassCard(
      onTap: onTap,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
            child: Text(i.titleRu,
                maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
          ),
          if (locked) const Icon(Icons.lock_outline_rounded, size: 18, color: kGlassMuted),
        ]),
        const SizedBox(height: 8),
        if (locked)
          const Text('Число и график доступны в Pro. Нажмите, чтобы увидеть, что откроется.',
              style: TextStyle(color: kGlassMuted, fontSize: 12.5, height: 1.35))
        else if (i.status == InsightStatus.ok) ...[
          Text(i.valueRu, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w900)),
          if (!i.valueRu.contains('из'))
            Text('${i.numerator} из ${i.denominator}', style: const TextStyle(color: kGlassMuted, fontSize: 12)),
          const SizedBox(height: 8),
          if (i.bars.isNotEmpty) _MiniChart(i.bars, height: 70),
          const SizedBox(height: 8),
          Text(i.textFor(level), maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, height: 1.35)),
          if (i.trainingFilter != null) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: onTrain,
                icon: Icon(canTrain ? Icons.fitness_center_rounded : Icons.lock_outline_rounded, size: 16),
                label: const Text('Тренировать'),
              ),
            ),
          ],
        ] else ...[
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(i.status == InsightStatus.needMoreData ? Icons.hourglass_bottom_rounded : Icons.remove_circle_outline_rounded,
                size: 16, color: kGlassMuted),
            const SizedBox(width: 8),
            Expanded(
              child: Text(i.textRu, maxLines: 5, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kGlassMuted, fontSize: 12.5, height: 1.35)),
            ),
          ]),
        ],
      ]),
    );
  }
}

class _MiniChart extends StatelessWidget {
  final List<InsightBar> bars;
  final double height;
  const _MiniChart(this.bars, {required this.height});

  @override
  Widget build(BuildContext context) {
    final maxV = bars.fold<double>(0, (a, b) => math.max(a, b.value));
    return SizedBox(
      height: height + 44,
      child: BarChart(BarChartData(
        maxY: maxV <= 0 ? 1 : maxV * 1.15,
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
              reservedSize: 44,
              getTitlesWidget: (v, meta) {
                final i = v.toInt();
                if (i < 0 || i >= bars.length) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    '${bars[i].valueRu}\n${bars[i].label}',
                    textAlign: TextAlign.center,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 10, color: kGlassMuted),
                  ),
                );
              },
            ),
          ),
        ),
        barGroups: [
          for (var i = 0; i < bars.length; i++)
            BarChartGroupData(x: i, barRods: [
              BarChartRodData(
                toY: bars[i].value,
                width: 22,
                color: bars[i].highlight ? kLossColor : kWinColor.withValues(alpha: 0.55),
                borderRadius: const BorderRadius.vertical(top: Radius.circular(6)),
              ),
            ]),
        ],
      )),
    );
  }
}
