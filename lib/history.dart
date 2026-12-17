import 'package:flutter/material.dart';

import 'chesscom_api.dart';
import 'glass.dart';
import 'main.dart' show api, AnalysisScreen;
import 'start.dart' show friendlyError;
import 'stats.dart';

// ================= Строка партии (используется и на главной) =================

class GameTile extends StatelessWidget {
  final GameInfo game;
  final GameSummary? summary;
  final VoidCallback onTap;
  const GameTile({super.key, required this.game, required this.summary, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final color = switch (game.outcome) {
      'win' => kWinColor,
      'loss' => kLossColor,
      _ => kDrawColor,
    };
    final icon = switch (game.outcome) {
      'win' => Icons.add_rounded,
      'loss' => Icons.remove_rounded,
      _ => Icons.drag_handle_rounded,
    };
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
        child: Row(children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: color.withOpacity(0.18),
              border: Border.all(color: color.withOpacity(0.5)),
            ),
            child: Icon(icon, color: color, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                'vs ${game.opponent} (${game.opponentRating ?? '?'})',
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 2),
              Text(
                '${timeClassName(game.timeClass)} · ${game.userIsWhite ? 'белые' : 'чёрные'} · ${fmtDate(game.date)}',
                style: const TextStyle(color: kGlassMuted, fontSize: 12),
              ),
            ]),
          ),
          if (summary != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                color: kWinColor.withOpacity(0.16),
                border: Border.all(color: kWinColor.withOpacity(0.35)),
              ),
              child: Text('${summary!.accuracy.round()}%',
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12, color: Color(0xFF8EC5FF))),
            )
          else
            const Icon(Icons.chevron_right_rounded, color: kGlassMuted),
        ]),
      ),
    );
  }
}

// ================= Экран «История и достижения» =================

class HistoryScreen extends StatefulWidget {
  final String user;
  final List<GameInfo> initialGames;
  final int initialMonths;
  final int initialTab; // 0 = история, 1 = достижения
  /// Показ внутри оболочки с меню: без кнопки «Назад», заголовка и переключателя вкладок.
  final bool embedded;
  /// Блок над списком достижений (например, настройки аккаунта в «Профиле»).
  final Widget? header;

  const HistoryScreen({
    super.key,
    required this.user,
    required this.initialGames,
    required this.initialMonths,
    this.initialTab = 0,
    this.embedded = false,
    this.header,
  });

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  static const _monthNames = [
    'январь', 'февраль', 'март', 'апрель', 'май', 'июнь',
    'июль', 'август', 'сентябрь', 'октябрь', 'ноябрь', 'декабрь',
  ];

  final _store = AnalysisStore.instance;
  late List<GameInfo> _games = widget.initialGames;
  late int _months = widget.initialMonths;
  late int _tab = widget.initialTab;
  bool _loading = false;
  String? _error;
  int _req = 0;

  String? _classFilter; // null = все
  String? _resultFilter; // null = все

  @override
  void initState() {
    super.initState();
    _store.addListener(_onStore);
    _store.load();
    if (_games.isEmpty) _load();
  }

  @override
  void dispose() {
    _store.removeListener(_onStore);
    super.dispose();
  }

  void _onStore() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    final req = ++_req;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final g = await api.fetchGames(widget.user, months: _months);
      if (mounted && req == _req) setState(() => _games = g);
    } catch (e) {
      if (mounted && req == _req) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted && req == _req) setState(() => _loading = false);
    }
  }

  void _openGame(GameInfo g) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => AnalysisScreen(game: g)));

  @override
  Widget build(BuildContext context) {
    final monthsInList = widget.embedded && _tab == 1 && widget.header != null;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: GlassBackground(
        maxWidth: 820,
        child: Column(children: [
          if (!widget.embedded) Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 16, 0),
            child: Row(children: [
              IconButton(
                tooltip: 'Назад',
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: () => Navigator.pop(context),
              ),
              const Expanded(
                child: Text('История и достижения',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
              ),
              if (_loading)
                const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
            ]),
          ),
          if (!widget.embedded)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: _TabSwitch(selected: _tab, onChanged: (i) => setState(() => _tab = i)),
            ),
          if (!monthsInList) _monthsSelector(),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text(_error!, style: const TextStyle(color: Colors.redAccent)),
            ),
          Expanded(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 260),
              child: _tab == 0
                  ? KeyedSubtree(key: const ValueKey('history'), child: _historyTab())
                  : KeyedSubtree(key: const ValueKey('ach'), child: _achievementsTab()),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _monthsSelector() => Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: SegmentedButton<int>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: 1, label: Text('1 мес')),
            ButtonSegment(value: 3, label: Text('3 мес')),
            ButtonSegment(value: 6, label: Text('6 мес')),
            ButtonSegment(value: 12, label: Text('12 мес')),
          ],
          selected: {_months},
          onSelectionChanged: (s) {
            setState(() => _months = s.first);
            _load();
          },
        ),
      );

  // ---------- История ----------

  Widget _historyTab() {
    final classes = <String>{for (final g in _games) g.timeClass}.toList()..sort();
    final filtered = _games.where((g) {
      if (_classFilter != null && g.timeClass != _classFilter) return false;
      if (_resultFilter != null && g.outcome != _resultFilter) return false;
      return true;
    }).toList();

    // плоский список: заголовки месяцев и партии
    final items = <Object>[];
    String? lastKey;
    for (final g in filtered) {
      final key = '${g.date.year}-${g.date.month}';
      if (key != lastKey) {
        items.add('${_monthNames[g.date.month - 1]} ${g.date.year}');
        lastKey = key;
      }
      items.add(g);
    }

    return Column(children: [
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Row(children: [
          _Pill('Все режимы', _classFilter == null, () => setState(() => _classFilter = null)),
          for (final c in classes)
            _Pill(timeClassName(c), _classFilter == c, () => setState(() => _classFilter = c)),
        ]),
      ),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Row(children: [
          _Pill('Любой результат', _resultFilter == null, () => setState(() => _resultFilter = null)),
          _Pill('Победы', _resultFilter == 'win', () => setState(() => _resultFilter = 'win')),
          _Pill('Поражения', _resultFilter == 'loss', () => setState(() => _resultFilter = 'loss')),
          _Pill('Ничьи', _resultFilter == 'draw', () => setState(() => _resultFilter = 'draw')),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 6),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text('Партий: ${filtered.length}', style: const TextStyle(color: kGlassMuted, fontSize: 12)),
        ),
      ),
      Expanded(
        child: items.isEmpty
            ? Center(
                child: Text(_loading ? 'Загружаем…' : 'Партий не найдено',
                    style: const TextStyle(color: kGlassMuted)),
              )
            : ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                itemCount: items.length,
                itemBuilder: (_, i) {
                  final it = items[i];
                  if (it is String) {
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(4, 14, 4, 6),
                      child: Text(it.toUpperCase(),
                          style: const TextStyle(
                              color: kGlassMuted, fontSize: 12, fontWeight: FontWeight.w800, letterSpacing: 1)),
                    );
                  }
                  final g = it as GameInfo;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: GlassCard(
                      blur: false,
                      radius: 18,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                      child: GameTile(game: g, summary: _store.of(g.url), onTap: () => _openGame(g)),
                    ),
                  );
                },
              ),
      ),
    ]);
  }

  // ---------- Достижения ----------

  Widget _achievementsTab() {
    final list = computeAchievements(_games, _store.all);
    final done = list.where((a) => a.unlocked).length;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        if (widget.header != null) ...[
          widget.header!,
          if (widget.embedded) _monthsSelector(),
          const SizedBox(height: 8),
        ],
        GlassCard(
          child: Row(children: [
            const Icon(Icons.emoji_events_rounded, size: 40, color: Color(0xFFDCEBFF)),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Открыто $done из ${list.length}',
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                const SizedBox(height: 8),
                AnimatedBar(value: list.isEmpty ? 0 : done / list.length, color: const Color(0xFFDCEBFF)),
              ]),
            ),
          ]),
        ),
        const SizedBox(height: 8),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            'Победы и серии считаются по партиям за выбранный период, разбор — по всем проанализированным партиям.',
            style: TextStyle(color: kGlassMuted, fontSize: 12),
          ),
        ),
        const SizedBox(height: 12),
        LayoutBuilder(builder: (context, c) {
          final cols = c.maxWidth < 420 ? 1 : (c.maxWidth < 640 ? 2 : 3);
          const gap = 10.0;
          final w = (c.maxWidth - gap * (cols - 1)) / cols;
          return Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [
              for (var i = 0; i < list.length; i++)
                SizedBox(width: w, child: FadeSlideIn(index: i % 6, child: _AchievementCard(list[i]))),
            ],
          );
        }),
      ],
    );
  }
}

class _TabSwitch extends StatelessWidget {
  final int selected;
  final ValueChanged<int> onChanged;
  const _TabSwitch({required this.selected, required this.onChanged});

  @override
  Widget build(BuildContext context) => GlassCard(
        radius: 18,
        padding: const EdgeInsets.all(4),
        child: Row(children: [
          Expanded(child: _tab(0, Icons.history_rounded, 'История')),
          Expanded(child: _tab(1, Icons.emoji_events_rounded, 'Достижения')),
        ]),
      );

  Widget _tab(int i, IconData icon, String label) {
    final on = selected == i;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => onChanged(i),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        padding: const EdgeInsets.symmetric(vertical: 11),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          gradient: on
              ? LinearGradient(colors: [
                  const Color(0xFF8EC5FF).withOpacity(0.26),
                  const Color(0xFF4A97F5).withOpacity(0.10),
                ])
              : null,
          border: Border.all(color: on ? const Color(0xFF8EC5FF).withOpacity(0.32) : Colors.transparent),
        ),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(icon, size: 18, color: on ? const Color(0xFF8EC5FF) : Colors.white54),
          const SizedBox(width: 8),
          Text(label,
              style: TextStyle(
                  fontWeight: on ? FontWeight.w800 : FontWeight.w500,
                  color: on ? const Color(0xFFDCEBFF) : Colors.white54)),
        ]),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _Pill(this.label, this.selected, this.onTap);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(right: 8),
        child: GestureDetector(
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              color: selected ? kWinColor.withOpacity(0.22) : Colors.white.withOpacity(0.06),
              border: Border.all(color: selected ? kWinColor.withOpacity(0.6) : Colors.white.withOpacity(0.12)),
            ),
            child: Text(label,
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                    color: selected ? const Color(0xFFDCEBFF) : Colors.white70)),
          ),
        ),
      );
}

class _AchievementCard extends StatelessWidget {
  final Achievement a;
  const _AchievementCard(this.a);

  @override
  Widget build(BuildContext context) {
    final on = a.unlocked;
    const gold = Color(0xFFDCEBFF);
    return GlassCard(
      blur: false,
      tint: on ? gold : null,
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: on ? gold.withOpacity(0.2) : Colors.white.withOpacity(0.06),
              border: Border.all(color: on ? gold.withOpacity(0.7) : Colors.white24),
              boxShadow: on ? [BoxShadow(color: gold.withOpacity(0.3), blurRadius: 14)] : null,
            ),
            child: Icon(a.icon, color: on ? gold : Colors.white38, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(a.title,
                style: TextStyle(fontWeight: FontWeight.w800, color: on ? Colors.white : Colors.white70)),
          ),
          if (on) const Icon(Icons.check_circle_rounded, color: gold, size: 20),
        ]),
        const SizedBox(height: 10),
        Text(a.description, style: const TextStyle(color: kGlassMuted, fontSize: 12, height: 1.3)),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: AnimatedBar(value: a.fraction, color: on ? gold : kWinColor, height: 6)),
          const SizedBox(width: 10),
          Text('${a.progress}/${a.target}',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: kGlassMuted)),
        ]),
      ]),
    );
  }
}
