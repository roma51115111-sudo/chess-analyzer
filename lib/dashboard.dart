import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';

import 'analyzer.dart';
import 'chesscom_api.dart';
import 'entitlement.dart';
import 'glass.dart';
import 'player_level.dart';
import 'history.dart';
import 'main.dart' show api, engine, AnalysisScreen;
import 'start.dart' show friendlyError;
import 'stats.dart';
import 'training.dart';
import 'weakness_profile.dart';
import 'weekly_report_card.dart';

// ================= Главный экран =================

class HomeScreen extends StatefulWidget {
  final String user;
  /// Переключает раздел верхнего меню (индексы как в AppShell).
  final ValueChanged<int> onNavigate;
  const HomeScreen({super.key, required this.user, required this.onNavigate});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _store = AnalysisStore.instance;

  PlayerProfile? _profile;
  bool _profileLoading = true;
  String? _profileError;

  List<GameInfo>? _games;
  bool _gamesLoading = true;
  String? _gamesError;
  int _gamesReq = 0;
  int _months = 1;

  // пакетный анализ
  static const _batchSize = 5;
  bool _batchRunning = false;
  bool _batchCancel = false;
  int _batchTotal = 0;
  int _batchDone = 0;
  double _gameProgress = 0;
  String? _batchMessage;
  bool _showDetails = false; // раскрыты ли подробные слабые места

  @override
  void initState() {
    super.initState();
    _store.addListener(_onStore);
    _store.load();
    TrainingStore.instance.addListener(_onStore);
    TrainingStore.instance.load();
    _loadAll();
  }

  @override
  void dispose() {
    _batchCancel = true;
    _store.removeListener(_onStore);
    TrainingStore.instance.removeListener(_onStore);
    super.dispose();
  }

  void _onStore() {
    if (mounted) setState(() {});
  }

  Future<void> _loadAll() => Future.wait([_loadProfile(), _loadGames()]);

  Future<void> _loadProfile() async {
    setState(() {
      _profileLoading = true;
      _profileError = null;
    });
    try {
      final p = await api.fetchProfile(widget.user);
      if (mounted) setState(() => _profile = p);
    } catch (e) {
      if (mounted) setState(() => _profileError = friendlyError(e));
    } finally {
      if (mounted) setState(() => _profileLoading = false);
    }
  }

  Future<void> _loadGames() async {
    final req = ++_gamesReq;
    setState(() {
      _gamesLoading = true;
      _gamesError = null;
    });
    try {
      final g = await api.fetchGames(widget.user, months: _months);
      PlayerLevelStore.instance.updateFromGames(g);
      if (mounted && req == _gamesReq) setState(() => _games = g);
    } catch (e) {
      if (mounted && req == _gamesReq) setState(() => _gamesError = friendlyError(e));
    } finally {
      if (mounted && req == _gamesReq) setState(() => _gamesLoading = false);
    }
  }

  Future<void> _openGame(GameInfo g) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => AnalysisScreen(game: g)));
    if (mounted) setState(() {});
  }

  /// 0 = история партий (раздел «Партии»), 1 = достижения (раздел «Профиль»).
  void _openHistory(int tab) => widget.onNavigate(tab == 0 ? 1 : 5);

  /// Анализирует несколько последних партий, у которых ещё нет разбора.
  Future<void> _runBatch() async {
    if (_batchRunning) {
      _batchCancel = true; // повторное нажатие = стоп
      return;
    }
    final games = _games ?? const <GameInfo>[];
    await TrainingStore.instance.load();
    // партии без разбора и те, что разобраны раньше, но из которых ещё не собраны задачи
    final candidates = games.where(_needsAnalysis).take(_batchSize).toList();
    // лимит бесплатного режима проверяется до старта очереди
    final quota = applyAnalysisQuota(candidates, store: _store, needsAnalysis: (_) => true);
    final todo = quota.allowed;
    if (todo.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(games.isEmpty
            ? 'Сначала нужно загрузить партии'
            : (quota.limitReached
                ? 'Достигнут лимит разбора: ${quota.alreadyAnalyzed} из ${quota.limit} партий'
                : 'Последние партии уже проанализированы')),
      ));
      return;
    }

    setState(() {
      _batchRunning = true;
      _batchCancel = false;
      _batchTotal = todo.length;
      _batchDone = 0;
      _gameProgress = 0;
      _batchMessage = null;
    });

    var ok = 0, skipped = 0;
    String? fatal;
    try {
      for (final g in todo) {
        if (_batchCancel || !mounted) break;
        try {
          final r = await analyzeGame(
            pgnToSans(g.pgn),
            engine,
            movetimeMs: 150,
            cancelled: () => _batchCancel || !mounted,
            onProgress: (d, t) {
              if (mounted) setState(() => _gameProgress = d / t);
            },
          );
          if (r != null) {
            await _store.put(g.url, GameSummary.fromAnalysis(g, r));
            try {
              await TrainingStore.instance.addFromAnalysis(g, r);
            } catch (_) {}
            ok++;
          }
        } catch (e) {
          // ошибка самого движка — останавливаем всё, ошибка одной партии — пропускаем её
          if (e.toString().toLowerCase().contains('stockfish')) rethrow;
          skipped++;
        }
        if (mounted) {
          setState(() {
            _batchDone++;
            _gameProgress = 0;
          });
        }
      }
    } catch (e) {
      fatal = friendlyError(e);
    }
    if (!mounted) return;
    setState(() {
      _batchRunning = false;
      _batchMessage = fatal ??
          (_batchCancel
              ? 'Остановлено. Разобрано партий: $ok'
              : 'Готово: разобрано $ok ${skipped > 0 ? '(пропущено: $skipped)' : ''}'.trim());
    });
  }

  bool _needsAnalysis(GameInfo g) =>
      g.url.isNotEmpty &&
      g.pgn.isNotEmpty &&
      (_store.of(g.url) == null || !TrainingStore.instance.isProcessed(g.url));

  @override
  Widget build(BuildContext context) {
    final games = _games ?? const <GameInfo>[];
    final stats = PeriodStats.from(games);
    final series = buildRatingSeries(games);
    final weak = WeaknessReport.build(games, stats, _store);
    final tips = buildCoachTips(games, stats, weak);
    final achievements = computeAchievements(games, _store.all);
    final loadingFirst = _gamesLoading && _games == null;
    final pending = games.where(_needsAnalysis).length;
    final due = TrainingStore.instance.dueCount;

    final blocks = <Widget>[
      _greeting(stats),
      if (_gamesError != null) _ErrorNote(_gamesError!, onRetry: _loadGames),
      _NextStep(
        loading: loadingFirst,
        hasGames: games.isNotEmpty,
        pending: pending,
        due: due,
        running: _batchRunning,
        total: _batchTotal,
        done: _batchDone,
        gameProgress: _gameProgress,
        message: _batchMessage,
        onAnalyze: _runBatch,
        onTrain: () => widget.onNavigate(2),
        onRefresh: _loadAll,
      ),
      if (TrainingStore.instance.total > 0)
        _TrainingStrip(store: TrainingStore.instance, onTap: () => widget.onNavigate(2)),
      _KpiStrip(stats: stats, series: series, accuracy: weak.avgAccuracy, loading: loadingFirst),
      _RatingCard(series: series, loading: loadingFirst),
      _AdviceCard(
        tips: tips,
        expanded: _showDetails,
        onToggle: () => setState(() => _showDetails = !_showDetails),
      ),
      WeeklyReportCard(
        user: widget.user,
        games: _games ?? const <GameInfo>[],
        store: _store,
        onOpenProfile: () => widget.onNavigate(6),
      ),
      _ProfilePreview(games: games, store: _store, onOpen: () => widget.onNavigate(6)),
      if (_showDetails) _WeaknessCard(report: weak, stats: stats, onAnalyze: _runBatch),
      _RecentCard(
        games: games.take(5).toList(),
        store: _store,
        loading: loadingFirst,
        onOpen: _openGame,
        onAll: () => _openHistory(0),
      ),
      _AchievementsTeaser(list: achievements, onTap: () => _openHistory(1)),
    ];

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: GlassBackground(
        maxWidth: 780,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 36),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            for (var i = 0; i < blocks.length; i++) ...[
              if (i > 0) SizedBox(height: i == 1 ? 14 : 16),
              FadeSlideIn(index: i, child: blocks[i]),
            ],
          ]),
        ),
      ),
    );
  }

  Widget _greeting(PeriodStats stats) {
    final name = _profile?.displayName ?? widget.user;
    final avatar = _profile?.avatarUrl;
    final period = _months == 1 ? 'за последний месяц' : 'за последние $_months мес';
    final busy = _gamesLoading || _profileLoading;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        if (avatar != null && avatar.isNotEmpty) ...[
          CircleAvatar(
            radius: 22,
            backgroundColor: Colors.white.withOpacity(0.08),
            foregroundImage: NetworkImage(avatar),
            onForegroundImageError: (_, __) {},
            child: const Icon(Icons.person_rounded, color: Colors.white54),
          ),
          const SizedBox(width: 12),
        ],
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Привет, $name!',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800, letterSpacing: -0.4)),
            const SizedBox(height: 2),
            Text(
              _gamesLoading && _games == null
                  ? 'Загружаем партии…'
                  : '$period · ${stats.games} ${_plural(stats.games, 'партия', 'партии', 'партий')}',
              style: const TextStyle(color: kGlassMuted, fontSize: 13),
            ),
          ]),
        ),
        IconButton(
          tooltip: 'Обновить',
          onPressed: busy ? null : _loadAll,
          icon: busy
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.refresh_rounded, color: Colors.white70),
        ),
      ]),
      const SizedBox(height: 12),
      _PeriodPills(
        value: _months,
        onChanged: (m) {
          if (m == _months) return;
          setState(() => _months = m);
          _loadGames();
        },
      ),
    ]);
  }
}

String _plural(int n, String one, String few, String many) {
  final m10 = n % 10, m100 = n % 100;
  if (m10 == 1 && m100 != 11) return one;
  if (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14)) return few;
  return many;
}

// ================= Общие элементы =================

class _Title extends StatelessWidget {
  final String text;
  final Widget? trailing;
  const _Title(this.text, {this.trailing});

  @override
  Widget build(BuildContext context) => Row(children: [
        Expanded(child: Text(text, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700))),
        if (trailing != null) trailing!,
      ]);
}

class _ErrorNote extends StatelessWidget {
  final String text;
  final VoidCallback? onRetry;
  const _ErrorNote(this.text, {this.onRetry});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0x26FF5252),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0x66FF5252)),
        ),
        child: Row(children: [
          const Icon(Icons.error_outline_rounded, color: Colors.redAccent),
          const SizedBox(width: 10),
          Expanded(child: Text(text)),
          if (onRetry != null) TextButton(onPressed: onRetry, child: const Text('Повторить')),
        ]),
      );
}

/// Выбор периода: три маленьких «таблетки» вместо тяжёлой сегментированной кнопки.
class _PeriodPills extends StatelessWidget {
  final int value;
  final ValueChanged<int> onChanged;
  const _PeriodPills({required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) => Row(children: [
        for (final m in const [1, 3, 6])
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onChanged(m),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(20),
                    color: value == m ? Colors.white.withOpacity(0.12) : Colors.transparent,
                    border: Border.all(color: value == m ? Colors.white.withOpacity(0.22) : Colors.white12),
                  ),
                  child: Text('$m мес',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: value == m ? Colors.white : kGlassMuted)),
                ),
              ),
            ),
          ),
      ]);
}

// ================= Серия и повторения =================

class _TrainingStrip extends StatelessWidget {
  final TrainingStore store;
  final VoidCallback onTap;
  const _TrainingStrip({required this.store, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final streak = store.streak().current;
    final due = store.dueReviewCount;
    return GlassCard(
      onTap: onTap,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(children: [
        const Icon(Icons.local_fire_department_rounded, size: 20, color: Color(0xFFFFB74D)),
        const SizedBox(width: 10),
        Expanded(
          child: Text('Серия $streak · к повторению $due', style: const TextStyle(fontWeight: FontWeight.w700)),
        ),
        const Icon(Icons.chevron_right_rounded, color: kGlassMuted),
      ]),
    );
  }
}

// ================= 1. Следующий шаг =================

class _NextStep extends StatelessWidget {
  final bool loading, hasGames, running;
  final int pending, due, total, done;
  final double gameProgress;
  final String? message;
  final VoidCallback onAnalyze, onTrain, onRefresh;

  const _NextStep({
    required this.loading,
    required this.hasGames,
    required this.running,
    required this.pending,
    required this.due,
    required this.total,
    required this.done,
    required this.gameProgress,
    required this.message,
    required this.onAnalyze,
    required this.onTrain,
    required this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    String title;
    String sub;
    String? button;
    IconData icon = Icons.play_arrow_rounded;
    VoidCallback? action;

    if (loading) {
      title = 'Загружаем партии…';
      sub = 'Это займёт несколько секунд.';
    } else if (running) {
      title = 'Разбираем партию ${math.min(done + 1, total)} из $total';
      sub = 'Находим ошибки и собираем из них задачи. Можно остановить в любой момент.';
      button = 'Остановить';
      icon = Icons.stop_rounded;
      action = onAnalyze;
    } else if (!hasGames) {
      title = 'Пока нет партий';
      sub = 'За выбранный период партий не найдено. Выберите период побольше или сыграйте несколько партий.';
      button = 'Обновить';
      icon = Icons.refresh_rounded;
      action = onRefresh;
    } else if (pending > 0) {
      final n = math.min(5, pending);
      title = 'Разобрать $n ${_plural(n, 'партию', 'партии', 'партий')}';
      sub = 'Найдём ошибки и соберём из них задачи для тренировки. Не разобрано: $pending.';
      button = 'Начать разбор';
      action = onAnalyze;
    } else if (due > 0) {
      final n = math.min(10, due);
      title = 'Решить $n ${_plural(n, 'задачу', 'задачи', 'задач')}';
      sub = 'Позиции из ваших собственных ошибок: найдите лучший ход.';
      button = 'К тренировке';
      icon = Icons.fitness_center_rounded;
      action = onTrain;
    } else {
      title = 'Всё разобрано';
      sub = 'Новые партии появятся здесь после обновления.';
      button = 'Обновить';
      icon = Icons.refresh_rounded;
      action = onRefresh;
    }

    final progress = total == 0 ? 0.0 : (done + gameProgress) / total;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [kWinColor.withOpacity(0.20), kWinColor.withOpacity(0.05)],
        ),
        border: Border.all(color: kWinColor.withOpacity(0.35)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('СЛЕДУЮЩИЙ ШАГ',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 1.2, color: Color(0xFF8EC5FF))),
        const SizedBox(height: 8),
        Text(title, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, height: 1.15)),
        const SizedBox(height: 6),
        Text(sub, style: const TextStyle(color: Colors.white70, height: 1.35)),
        if (!running && message != null && !loading) ...[
          const SizedBox(height: 6),
          Text(message!, style: const TextStyle(color: kGlassMuted, fontSize: 12)),
        ],
        if (running) ...[
          const SizedBox(height: 14),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 6,
              backgroundColor: Colors.white.withOpacity(0.10),
            ),
          ),
        ],
        if (button != null) ...[
          const SizedBox(height: 16),
          if (running)
            OutlinedButton.icon(onPressed: action, icon: Icon(icon, size: 18), label: Text(button))
          else
            FilledButton.icon(onPressed: action, icon: Icon(icon, size: 20), label: Text(button)),
        ],
        if (!running && !loading && pending > 0 && due > 0)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: TextButton(
              onPressed: onTrain,
              child: Text('Или решить задачи ($due)'),
            ),
          ),
      ]),
    );
  }
}

// ================= 2. Ключевые цифры =================

class _KpiStrip extends StatelessWidget {
  final PeriodStats stats;
  final Map<String, List<RatingPoint>> series;
  final double? accuracy;
  final bool loading;
  const _KpiStrip({required this.stats, required this.series, required this.accuracy, required this.loading});

  @override
  Widget build(BuildContext context) {
    // основной режим: где больше всего партий
    String? mode;
    var best = 0;
    for (final e in series.entries) {
      if (e.value.length > best) {
        best = e.value.length;
        mode = e.key;
      }
    }
    final pts = mode == null ? null : series[mode]!;
    final delta = pts == null ? null : pts.last.rating - pts.first.rating;
    final s = stats;

    final items = <_Kpi>[
      _Kpi(
        label: mode == null ? 'Рейтинг' : timeClassName(mode),
        value: pts == null ? '—' : '${pts.last.rating}',
        sub: delta == null ? null : (delta > 0 ? '+$delta' : (delta < 0 ? '−${delta.abs()}' : '0')),
        subColor: delta == null ? null : (delta > 0 ? kWinColor : (delta < 0 ? kLossColor : kGlassMuted)),
      ),
      _Kpi(
        label: 'Побед',
        value: s.games == 0 ? '—' : '${s.winRate.round()}%',
        sub: s.games == 0 ? null : '${s.wins} из ${s.games}',
      ),
      _Kpi(
        label: 'Точность',
        value: accuracy == null ? '—' : '${accuracy!.round()}%',
        sub: accuracy == null ? 'нет разборов' : 'по разобранным',
      ),
      _Kpi(label: 'Партий', value: loading ? '…' : '${s.games}'),
    ];

    return GlassCard(
      blur: false,
      radius: 20,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      child: LayoutBuilder(builder: (context, c) {
        final perRow = c.maxWidth < 440 ? 2 : 4;
        const gap = 12.0;
        final w = (c.maxWidth - gap * (perRow - 1)) / perRow;
        return Wrap(
          spacing: gap,
          runSpacing: 16,
          children: [for (final k in items) SizedBox(width: w, child: k)],
        );
      }),
    );
  }
}

class _Kpi extends StatelessWidget {
  final String label;
  final String value;
  final String? sub;
  final Color? subColor;
  const _Kpi({required this.label, required this.value, this.sub, this.subColor});

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: const TextStyle(color: kGlassMuted, fontSize: 12)),
        const SizedBox(height: 4),
        Text(value, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800, height: 1.05)),
        const SizedBox(height: 2),
        Text(sub ?? ' ',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                color: subColor ?? kGlassMuted, fontSize: 12, fontWeight: subColor != null ? FontWeight.w700 : FontWeight.w400)),
      ]);
}

// ================= 2. График рейтинга =================

class _RatingCard extends StatefulWidget {
  final Map<String, List<RatingPoint>> series;
  final bool loading;
  const _RatingCard({required this.series, required this.loading});
  @override
  State<_RatingCard> createState() => _RatingCardState();
}

class _RPoint {
  final double x;
  final int rating;
  const _RPoint(this.x, this.rating);
}

class _RSeries {
  final String key;
  final Color color;
  final List<_RPoint> pts;
  const _RSeries(this.key, this.color, this.pts);
}

class _RatingCardState extends State<_RatingCard> {
  final Set<String> _hidden = {};

  static const _months = ['янв', 'фев', 'мар', 'апр', 'мая', 'июн', 'июл', 'авг', 'сен', 'окт', 'ноя', 'дек'];
  static const _bg = Color(0xFF0B1426);

  @override
  Widget build(BuildContext context) {
    final usable = {
      for (final e in widget.series.entries)
        if (e.value.length >= 2) e.key: e.value,
    };
    final visible = usable.entries.where((e) => !_hidden.contains(e.key)).toList();

    return GlassCard(
      blur: false,
      radius: 20,
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const _Title('Рейтинг'),
        const SizedBox(height: 12),
        if (widget.loading)
          const SizedBox(height: 200, child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
        else if (usable.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Center(
              child: Text('Нужно хотя бы 2 партии в одном режиме,\nчтобы построить график.',
                  textAlign: TextAlign.center, style: TextStyle(color: kGlassMuted)),
            ),
          )
        else ...[
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final e in usable.entries) _modeChip(e.key, e.value),
          ]),
          const SizedBox(height: 16),
          SizedBox(
            height: 230,
            child: visible.isEmpty
                ? const Center(child: Text('Выберите режим выше', style: TextStyle(color: kGlassMuted)))
                : _chart(visible),
          ),
          if (visible.length == 1) ...[
            const SizedBox(height: 10),
            _summary(visible.first),
          ],
        ],
      ]),
    );
  }

  Widget _modeChip(String key, List<RatingPoint> pts) {
    final color = kClassColors[key] ?? Colors.white;
    final on = !_hidden.contains(key);
    final delta = pts.last.rating - pts.first.rating;
    return GestureDetector(
      onTap: () => setState(() => on ? _hidden.add(key) : _hidden.remove(key)),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          color: on ? color.withOpacity(0.16) : Colors.white.withOpacity(0.04),
          border: Border.all(color: on ? color.withOpacity(0.6) : Colors.white12),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 9, height: 9, decoration: BoxDecoration(color: on ? color : Colors.white30, shape: BoxShape.circle)),
          const SizedBox(width: 8),
          Text(timeClassName(key),
              style: TextStyle(fontWeight: FontWeight.w700, color: on ? Colors.white : Colors.white38)),
          const SizedBox(width: 8),
          Text('${pts.last.rating}',
              style: TextStyle(fontWeight: FontWeight.w800, color: on ? Colors.white : Colors.white38)),
          const SizedBox(width: 6),
          Text(delta > 0 ? '+$delta' : '$delta',
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: delta > 0 ? kWinColor : (delta < 0 ? kLossColor : kGlassMuted))),
        ]),
      ),
    );
  }

  /// Одна строка под графиком для выбранного режима: пик и минимум за период.
  Widget _summary(MapEntry<String, List<RatingPoint>> e) {
    final peak = e.value.map((p) => p.rating).reduce(math.max);
    final low = e.value.map((p) => p.rating).reduce(math.min);
    Widget mini(String label, int v) => Text.rich(
          TextSpan(children: [
            TextSpan(text: '$label  ', style: const TextStyle(color: kGlassMuted, fontSize: 12)),
            TextSpan(text: '$v', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
          ]),
        );
    return Row(children: [mini('Пик', peak), const SizedBox(width: 18), mini('Мин.', low)]);
  }

  static int _dayNum(DateTime d) => DateTime.utc(d.year, d.month, d.day).millisecondsSinceEpoch ~/ 86400000;

  /// Если период короче двух дней, берём каждую партию (ось в часах),
  /// иначе рейтинг на конец каждого дня: так график плавный и без вертикальных «игл».
  List<_RPoint> _prep(List<RatingPoint> raw, DateTime t0, bool daily) {
    final pts = [...raw]..sort((a, b) => a.date.compareTo(b.date));
    if (!daily) return [for (final p in pts) _RPoint(p.date.difference(t0).inMinutes / 60.0, p.rating)];
    final byDay = <int, int>{};
    for (final p in pts) {
      byDay[_dayNum(p.date) - _dayNum(t0)] = p.rating; // последняя партия дня перезаписывает предыдущие
    }
    final days = byDay.keys.toList()..sort();
    return [for (final d in days) _RPoint(d.toDouble(), byDay[d]!)];
  }

  Widget _chart(List<MapEntry<String, List<RatingPoint>>> visible) {
    final raw = [for (final e in visible) ...e.value];
    final t0 = raw.map((p) => p.date).reduce((a, b) => a.isBefore(b) ? a : b);
    final t1 = raw.map((p) => p.date).reduce((a, b) => a.isAfter(b) ? a : b);
    final daily = t1.difference(t0) >= const Duration(days: 2);

    final series = [
      for (final e in visible) _RSeries(e.key, kClassColors[e.key] ?? Colors.white, _prep(e.value, t0, daily)),
    ];
    final all = [for (final s in series) ...s.pts];

    // «красивая» шкала: границы кратны шагу, поэтому подписи не накладываются
    final minR = all.map((p) => p.rating).reduce(math.min).toDouble();
    final maxR = all.map((p) => p.rating).reduce(math.max).toDouble();
    final range = math.max(maxR - minR, 20.0);
    const steps = [5.0, 10.0, 20.0, 25.0, 50.0, 100.0, 200.0, 500.0];
    final rawStep = range * 1.25 / 4;
    final step = steps.firstWhere((s) => s >= rawStep, orElse: () => 1000.0);
    final minY = ((minR - range * 0.08) / step).floor() * step;
    final maxY = ((maxR + range * 0.08) / step).ceil() * step;
    final maxX = math.max(1.0, all.map((p) => p.x).reduce(math.max));
    final bottomStep = math.max(1.0, (maxX / 4).ceilToDouble());

    String labelAt(double v) {
      if (daily) {
        final d = DateTime(t0.year, t0.month, t0.day + v.round());
        return '${d.day} ${_months[d.month - 1]}';
      }
      final d = t0.add(Duration(minutes: (v * 60).round()));
      return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
    }

    Color lineColor(LineChartBarData bar) => bar.gradient?.colors.last ?? Colors.white;

    return Padding(
      padding: const EdgeInsets.only(right: 10, top: 6),
      child: LineChart(
        duration: const Duration(milliseconds: 700),
        curve: Curves.easeOutCubic,
        LineChartData(
          minX: 0,
          maxX: maxX,
          minY: minY,
          maxY: maxY,
          borderData: FlBorderData(show: false),
          gridData: FlGridData(
            show: true,
            drawVerticalLine: false,
            horizontalInterval: step,
            getDrawingHorizontalLine: (_) =>
                FlLine(color: Colors.white.withOpacity(0.07), strokeWidth: 1, dashArray: [4, 6]),
          ),
          titlesData: FlTitlesData(
            topTitles: const AxisTitles(),
            rightTitles: const AxisTitles(),
            leftTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 40,
                interval: step,
                getTitlesWidget: (v, meta) => Text('${v.round()}',
                    textAlign: TextAlign.right,
                    style: const TextStyle(color: kGlassMuted, fontSize: 11)),
              ),
            ),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 28,
                interval: bottomStep,
                getTitlesWidget: (v, meta) => Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(labelAt(v), style: const TextStyle(color: kGlassMuted, fontSize: 11)),
                ),
              ),
            ),
          ),
          lineTouchData: LineTouchData(
            handleBuiltInTouches: true,
            touchSpotThreshold: 28,
            getTouchedSpotIndicator: (bar, indexes) => [
              for (final _ in indexes)
                TouchedSpotIndicatorData(
                  FlLine(color: Colors.white.withOpacity(0.35), strokeWidth: 1.2, dashArray: [4, 4]),
                  FlDotData(
                    show: true,
                    getDotPainter: (spot, percent, b, i) => FlDotCirclePainter(
                        radius: 5.5, color: _bg, strokeWidth: 3, strokeColor: lineColor(bar)),
                  ),
                ),
            ],
            touchTooltipData: LineTouchTooltipData(
              getTooltipColor: (_) => const Color(0xFF14233F),
              tooltipRoundedRadius: 12,
              tooltipPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              fitInsideHorizontally: true,
              getTooltipItems: (spots) => [
                for (var i = 0; i < spots.length; i++)
                  LineTooltipItem(
                    i == 0 ? '${labelAt(spots[i].x)}\n' : '',
                    const TextStyle(color: kGlassMuted, fontSize: 11),
                    children: [
                      TextSpan(
                        text: '${timeClassName(series[spots[i].barIndex].key)}  ${spots[i].y.round()}',
                        style: TextStyle(
                            color: series[spots[i].barIndex].color, fontWeight: FontWeight.w800, fontSize: 13),
                      ),
                    ],
                  ),
              ],
            ),
          ),
          lineBarsData: [
            for (final s in series)
              LineChartBarData(
                spots: [for (final p in s.pts) FlSpot(p.x, p.rating.toDouble())],
                isCurved: s.pts.length > 2,
                curveSmoothness: 0.25,
                preventCurveOverShooting: true,
                gradient: LinearGradient(colors: [s.color.withOpacity(0.55), s.color]),
                barWidth: 3.2,
                isStrokeCapRound: true,
                shadow: Shadow(color: s.color.withOpacity(0.35), blurRadius: 10, offset: const Offset(0, 5)),
                dotData: FlDotData(
                  show: true,
                  // подробные точки только на коротких периодах, на длинных только последняя
                  checkToShowDot: (spot, bar) => s.pts.length <= 16 || spot == bar.spots.last,
                  getDotPainter: (spot, percent, bar, index) {
                    final last = spot == bar.spots.last;
                    return FlDotCirclePainter(
                      radius: last ? 6 : 3,
                      color: last ? _bg : s.color,
                      strokeWidth: last ? 3 : 0,
                      strokeColor: s.color,
                    );
                  },
                ),
                belowBarData: BarAreaData(
                  show: true,
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [s.color.withOpacity(0.30), s.color.withOpacity(0.0)],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

// ================= 3. Последние партии =================

class _RecentCard extends StatelessWidget {
  final List<GameInfo> games;
  final AnalysisStore store;
  final bool loading;
  final void Function(GameInfo) onOpen;
  final VoidCallback onAll;
  const _RecentCard({
    required this.games,
    required this.store,
    required this.loading,
    required this.onOpen,
    required this.onAll,
  });

  @override
  Widget build(BuildContext context) => GlassCard(
        blur: false,
        radius: 20,
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.only(left: 4),
            child: _Title('Последние партии', trailing: TextButton(onPressed: onAll, child: const Text('Все'))),
          ),
          if (loading)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
            )
          else if (games.isEmpty)
            const Padding(
              padding: EdgeInsets.all(20),
              child: Center(child: Text('Партий пока нет', style: TextStyle(color: kGlassMuted))),
            )
          else
            for (var i = 0; i < games.length; i++) ...[
              if (i > 0) Divider(height: 1, color: Colors.white.withOpacity(0.07)),
              GameTile(game: games[i], summary: store.of(games[i].url), onTap: () => onOpen(games[i])),
            ],
        ]),
      );
}

// ================= Превью «Профиля слабостей» =================

class _ProfilePreview extends StatefulWidget {
  final List<GameInfo> games;
  final AnalysisStore store;
  final VoidCallback onOpen;
  const _ProfilePreview({required this.games, required this.store, required this.onOpen});

  @override
  State<_ProfilePreview> createState() => _ProfilePreviewState();
}

class _ProfilePreviewState extends State<_ProfilePreview> {
  WeaknessProfile? _profile;
  Object? _key;

  /// Профиль пересчитывается только при изменении списка партий или разборов (а не на каждый кадр прогресса).
  WeaknessProfile _get() {
    final stamp = widget.store.all.fold<int>(0, (a, s) => a + (s.needsReanalysis ? 0 : 1) + s.events.length);
    final key = (identityHashCode(widget.games), widget.store.count, stamp);
    if (_profile == null || _key != key) {
      _profile = WeaknessProfile.build(widget.games, widget.store);
      _key = key;
    }
    return _profile!;
  }

  @override
  Widget build(BuildContext context) {
    final p = _get();
    final c = p.coverage;
    final m = p.main;
    return GlassCard(
      onTap: widget.onOpen,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SectionHeader(
          icon: Icons.troubleshoot_rounded,
          title: 'Профиль слабостей',
          subtitle: c.analyzed == 0 ? 'Нужен разбор партий' : 'по ${c.analyzed} разобранным партиям',
          trailing: const Icon(Icons.chevron_right_rounded, color: kGlassMuted),
        ),
        const SizedBox(height: 12),
        if (m != null) ...[
          Text(m.titleRu, style: const TextStyle(fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text(m.valueRu, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w900)),
          const SizedBox(height: 4),
          Text(m.textRu,
              maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kGlassMuted, fontSize: 12.5)),
        ] else
          Text(
            c.analyzed == 0
                ? 'Разберите партии, и здесь появятся закономерности: когда, в какой фазе и какие ошибки вы делаете чаще всего.'
                : (c.enough
                    ? 'Явной слабости пока нет.'
                    : 'Разобрано ${c.analyzed} из $kMinAnalyzedGames партий. Нужно ещё ${c.needMore}.'),
            style: const TextStyle(color: kGlassMuted, fontSize: 12.5),
          ),
      ]),
    );
  }
}

// ================= 4. Слабые места =================

class _WeaknessCard extends StatelessWidget {
  final WeaknessReport report;
  final PeriodStats stats;
  final VoidCallback onAnalyze;
  const _WeaknessCard({required this.report, required this.stats, required this.onAnalyze});

  @override
  Widget build(BuildContext context) {
    final w = report;
    const amber = Color(0xFFFFCA28);
    const orange = Color(0xFFFF9800);
    const red = Color(0xFFFF5252);

    return GlassCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SectionHeader(
          icon: Icons.troubleshoot_rounded,
          title: 'Слабые места',
          subtitle: w.analyzed == 0 ? 'Нужен анализ партий' : 'по ${w.analyzed} разобранным партиям',
        ),
        const SizedBox(height: 16),
        if (w.analyzed == 0)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              color: Colors.white.withOpacity(0.05),
            ),
            child: Column(children: [
              const Text(
                'Запустите анализ, и здесь появятся ваши неточности, ошибки и зевки.',
                textAlign: TextAlign.center,
                style: TextStyle(color: kGlassMuted),
              ),
              const SizedBox(height: 10),
              FilledButton.icon(
                style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
                onPressed: onAnalyze,
                icon: const Icon(Icons.play_arrow_rounded),
                label: const Text('Запустить анализ'),
              ),
            ]),
          )
        else ...[
          Row(children: [
            Expanded(child: _ErrCount('Неточности', '?!', w.inaccuracies, w.analyzed, amber)),
            const SizedBox(width: 8),
            Expanded(child: _ErrCount('Ошибки', '?', w.mistakes, w.analyzed, orange)),
            const SizedBox(width: 8),
            Expanded(child: _ErrCount('Зевки', '??', w.blunders, w.analyzed, red)),
          ]),
          const SizedBox(height: 18),
          const Text('Где вы ошибаетесь', style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          _phaseBars(w.phaseErrors),
        ],
        const SizedBox(height: 18),
        Divider(height: 1, color: Colors.white.withOpacity(0.1)),
        const SizedBox(height: 14),
        const Text('Контроль времени', style: TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 10),
        ..._classRows(),
        const SizedBox(height: 6),
        Text(_verdict(), style: const TextStyle(color: kGlassMuted, fontSize: 12, height: 1.35)),
      ]),
    );
  }

  Widget _phaseBars(List<int> ph) {
    final total = ph.fold<int>(0, (a, b) => a + b);
    const colors = [Color(0xFF8EC5FF), Color(0xFF4A9BFF), Color(0xFFE8EEF7)];
    if (total == 0) {
      return const Text('Ошибок не найдено, отлично!', style: TextStyle(color: kGlassMuted));
    }
    return Column(children: [
      for (var i = 0; i < 3; i++) ...[
        if (i > 0) const SizedBox(height: 10),
        Row(children: [
          SizedBox(
            width: 128,
            child: Text(kPhaseNames[i], style: const TextStyle(fontSize: 12, color: Colors.white70)),
          ),
          Expanded(child: AnimatedBar(value: ph[i] / total, color: colors[i])),
          SizedBox(
            width: 44,
            child: Text('${(ph[i] * 100 / total).round()}%',
                textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
          ),
        ]),
      ],
    ]);
  }

  List<Widget> _classRows() {
    final rows = <Widget>[];
    for (final key in const ['bullet', 'blitz', 'rapid', 'daily']) {
      final c = stats.byClass[key];
      if (c == null || c.games == 0) continue;
      final bad = report.badMovesPerGame[key];
      final isWorst = report.worstClass == key;
      rows.add(Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(children: [
          SizedBox(
            width: 128,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Flexible(
                  child: Text(timeClassName(key),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                ),
                if (isWorst) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: kLossColor.withOpacity(0.2),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const Text('слабее всего',
                        style: TextStyle(fontSize: 9, fontWeight: FontWeight.w800, color: kLossColor)),
                  ),
                ],
              ]),
              Text(
                bad == null
                    ? '${c.games} партий'
                    : '${c.games} партий · ${bad.toStringAsFixed(1)} ош./парт.',
                style: const TextStyle(color: kGlassMuted, fontSize: 10),
              ),
            ]),
          ),
          Expanded(
            child: AnimatedBar(
              value: c.winRate / 100,
              color: isWorst ? kLossColor : (kClassColors[key] ?? kWinColor),
            ),
          ),
          SizedBox(
            width: 44,
            child: Text('${c.winRate.round()}%',
                textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
          ),
        ]),
      ));
    }
    if (rows.isEmpty) {
      rows.add(const Padding(
        padding: EdgeInsets.only(bottom: 8),
        child: Text('Нет партий за период', style: TextStyle(color: kGlassMuted)),
      ));
    }
    return rows;
  }

  String _verdict() {
    final wc = report.worstClass;
    if (wc != null) {
      final c = stats.byClass[wc]!;
      return 'Самый проблемный контроль: ${timeClassName(wc).toLowerCase()}, всего ${c.winRate.round()}% побед за ${c.games} партий. '
          'Полоска показывает процент побед.';
    }
    final enough = stats.byClass.values.any((c) => c.games >= 5);
    return enough
        ? 'Явно проблемного контроля времени нет: везде не меньше половины побед. Полоска показывает процент побед.'
        : 'Сыграйте хотя бы 5 партий в одном режиме, чтобы увидеть сравнение.';
  }
}

class _ErrCount extends StatelessWidget {
  final String label, mark;
  final int count, games;
  final Color color;
  const _ErrCount(this.label, this.mark, this.count, this.games, this.color);

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 6),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          color: color.withOpacity(0.10),
          border: Border.all(color: color.withOpacity(0.35)),
        ),
        child: Column(children: [
          Text(mark, style: TextStyle(color: color, fontWeight: FontWeight.w900, fontSize: 14)),
          const SizedBox(height: 2),
          TweenAnimationBuilder<int>(
            tween: IntTween(begin: 0, end: count),
            duration: const Duration(milliseconds: 700),
            builder: (_, v, __) =>
                Text('$v', style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
          ),
          Text(label, style: const TextStyle(fontSize: 11, color: Colors.white70)),
          Text('${(count / math.max(1, games)).toStringAsFixed(1)} за партию',
              style: const TextStyle(fontSize: 10, color: kGlassMuted)),
        ]),
      );
}

// ================= 5. Совет тренера =================

class _AdviceCard extends StatelessWidget {
  final List<CoachTip> tips;
  final bool expanded;
  final VoidCallback onToggle;
  const _AdviceCard({required this.tips, required this.expanded, required this.onToggle});

  @override
  Widget build(BuildContext context) {
    final main = tips.first;
    final rest = tips.skip(1).toList();
    return GlassCard(
      blur: false,
      radius: 20,
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const _Title('Совет тренера'),
        const SizedBox(height: 12),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 300),
          child: Row(
            key: ValueKey(main.title),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(main.icon, size: 20, color: const Color(0xFF8EC5FF)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(main.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 4),
                  Text(main.text, style: const TextStyle(height: 1.4, color: Colors.white70)),
                ]),
              ),
            ],
          ),
        ),
        if (expanded)
          for (final t in rest) ...[
            const SizedBox(height: 12),
            Divider(height: 1, color: Colors.white.withOpacity(0.08)),
            const SizedBox(height: 12),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(t.icon, size: 18, color: kGlassMuted),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(t.title, style: const TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 3),
                  Text(t.text, style: const TextStyle(fontSize: 13, height: 1.35, color: kGlassMuted)),
                ]),
              ),
            ]),
          ],
        const SizedBox(height: 4),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: onToggle,
            icon: Icon(expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18),
            label: Text(expanded ? 'Свернуть' : 'Подробнее о слабых местах'),
          ),
        ),
      ]),
    );
  }
}

// ================= Достижения (превью) =================

class _AchievementsTeaser extends StatelessWidget {
  final List<Achievement> list;
  final VoidCallback onTap;
  const _AchievementsTeaser({required this.list, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final done = list.where((a) => a.unlocked).length;
    const gold = Color(0xFFDCEBFF);
    return GlassCard(
      blur: false,
      radius: 20,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      onTap: onTap,
      child: Row(children: [
        const Icon(Icons.emoji_events_rounded, color: gold, size: 24),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Достижения', style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            AnimatedBar(value: list.isEmpty ? 0 : done / list.length, color: gold, height: 5),
          ]),
        ),
        const SizedBox(width: 14),
        Text('$done/${list.length}', style: const TextStyle(fontWeight: FontWeight.w800)),
        const Icon(Icons.chevron_right_rounded, color: kGlassMuted),
      ]),
    );
  }
}
