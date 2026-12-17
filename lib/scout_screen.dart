// lib/scout_screen.dart
//
// Раздел «Соперник»: подготовка к конкретному игроку.
// Вводите ник (chess.com или Lichess) и свой цвет в предстоящей партии, приложение разбирает
// его последние публичные партии: что он играет, где слабее, что играть против него.
// Вся логика в scout.dart; разбор движком идёт в отдельном хранилище в памяти,
// поэтому ваш профиль слабостей и тренировка не затрагиваются.

import 'dart:async';

import 'package:flutter/material.dart';

import 'analyzer.dart' show analyzeGame;
import 'chesscom_api.dart';
import 'demo_data.dart' show FakeGame, InMemoryAnalysisStore;
import 'entitlement.dart';
import 'game_source.dart';
import 'glass.dart';
import 'main.dart' show api, engine;
import 'scout.dart';
import 'start.dart' show friendlyError;
import 'stats.dart' show GameSummary;

const _amber = Color(0xFFFFCA28);
const _red = Color(0xFFFF5252);

String _gamesWord(int n) => _pl(n, 'партия', 'партии', 'партий');

String _pl(int n, String one, String few, String many) {
  final m10 = n % 10, m100 = n % 100;
  if (m10 == 1 && m100 != 11) return one;
  if (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14)) return few;
  return many;
}

String _pct(double v) => '${(v * 100).round()}%';

const _classNames = {'bullet': 'Пуля', 'blitz': 'Блиц', 'rapid': 'Рапид', 'classical': 'Классика', 'daily': 'По переписке'};

class ScoutScreen extends StatefulWidget {
  /// Ваш аккаунт (строка хранения): нужен, чтобы по умолчанию выбрать тот же сайт.
  final String user;
  const ScoutScreen({super.key, required this.user});

  @override
  State<ScoutScreen> createState() => _ScoutScreenState();
}

class _ScoutScreenState extends State<ScoutScreen> {
  final _ctrl = TextEditingController();
  StreamSubscription<bool>? _proSub;

  late GameSource _site = Account.parse(widget.user).source;
  bool _iWhite = true;
  String? _timeClass;
  int _months = 3;

  bool _loading = false;
  String? _error;
  String? _name; // чей отчёт показан
  GameSource? _nameSite;
  List<GameInfo> _all = const [];
  ScoutReport? _report;
  InMemoryAnalysisStore _scout = InMemoryAnalysisStore(const <FakeGame>[]);
  bool _isPro = proAccess.isPro;

  // разбор движком
  bool _running = false;
  bool _cancel = false;
  int _done = 0, _total = 0;
  double _frac = 0;
  String? _engineError;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _proSub = proAccess.changes.listen((v) {
      if (mounted) setState(() => _isPro = v);
    });
  }

  @override
  void dispose() {
    _cancel = true;
    _proSub?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  // ---------- данные ----------

  List<GameInfo> _filtered() => [
        for (final g in _all)
          if (_timeClass == null || g.timeClass == _timeClass) g,
      ];

  void _rebuild() {
    if (_all.isEmpty) {
      _report = null;
      return;
    }
    final games = _filtered();
    final rows = <(GameInfo, GameSummary)>[
      for (final g in games)
        if (_scout.isAnalyzedV2(g.url)) (g, _scout.of(g.url)!),
    ];
    _report = ScoutReport.build(games, iPlayWhite: _iWhite, engineRows: rows, store: _scout);
  }

  Future<void> _study() async {
    final name = _ctrl.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Введите ник соперника.');
      return;
    }
    if (_running) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _loading = true;
      _error = null;
      _notice = null;
      _engineError = null;
    });
    try {
      final fetched = await api.fetchGames(Account(_site, name).stored, months: _months);
      final games = [...fetched]..sort((a, b) => b.date.compareTo(a.date));
      if (!mounted) return;
      setState(() {
        _all = games.take(kScoutMaxGames).toList();
        _name = name;
        _nameSite = _site;
        _scout = InMemoryAnalysisStore(const <FakeGame>[]); // новый ник: прежний разбор не нужен
        if (_all.isEmpty) {
          _error = 'У игрока «$name» нет партий за выбранный период.';
          _report = null;
        } else {
          _rebuild();
        }
      });
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _runEngine() async {
    if (!scoutEngineAllowed(isPro: _isPro)) {
      _showProDialog();
      return;
    }
    if (_running) {
      _cancel = true;
      return;
    }
    final target = _filtered().where((g) => g.pgn.isNotEmpty).take(kScoutEngineGames).toList();
    final todo = [for (final g in target) if (!_scout.isAnalyzedV2(g.url)) g];
    if (todo.isEmpty) {
      setState(() => _notice = 'Все последние партии уже разобраны.');
      return;
    }
    setState(() {
      _running = true;
      _cancel = false;
      _done = 0;
      _total = todo.length;
      _frac = 0;
      _engineError = null;
      _notice = null;
    });
    try {
      for (var i = 0; i < todo.length; i++) {
        if (_cancel || !mounted) break;
        final g = todo[i];
        setState(() {
          _done = i;
          _frac = 0;
        });
        try {
          final r = await analyzeGame(
            pgnToSans(g.pgn),
            engine,
            movetimeMs: 150,
            cancelled: () => _cancel || !mounted,
            onProgress: (d, t) {
              if (mounted && t > 0) setState(() => _frac = d / t);
            },
          );
          if (r == null) break; // отмена посреди партии
          await _scout.put(g.url, GameSummary.fromAnalysis(g, r));
          if (mounted) setState(_rebuild);
        } catch (e) {
          if (e.toString().toLowerCase().contains('stockfish')) {
            _engineError = e.toString();
            break;
          }
          // ошибка одной партии: пропускаем её и идём дальше
        }
        await Future<void>.delayed(Duration.zero);
      }
    } finally {
      if (mounted) {
        setState(() {
          _running = false;
          _rebuild();
        });
      }
    }
  }

  void _showProDialog() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Доступно в Pro'),
        content: Text(
          'Бесплатно: результаты, дебюты, дерево линий, ловушки, первая рекомендация и первый вывод. '
          'В Pro: разбор его партий движком (до $kScoutEngineGames), ошибки по темам и фазам, полный план на партию. '
          'Оплата в этой версии не подключена.',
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

  // ---------- интерфейс ----------

  @override
  Widget build(BuildContext context) {
    final r = _report;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: GlassBackground(
        maxWidth: 900,
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 32), children: [
          const SectionHeader(
            icon: Icons.travel_explore_rounded,
            title: 'Подготовка к сопернику',
            subtitle: 'что он играет, где слабее и что играть против него',
          ),
          const SizedBox(height: 14),
          _inputCard(),
          const SizedBox(height: 14),
          if (_loading)
            const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
          else if (_error != null)
            GlassCard(blur: false, child: Text(_error!, style: const TextStyle(color: kGlassMuted, height: 1.4)))
          else if (r != null) ..._sections(r),
        ]),
      ),
    );
  }

  Widget _inputCard() => GlassCard(
        blur: false,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            const Text('Сайт:', style: TextStyle(color: kGlassMuted)),
            for (final (s, label) in const [(GameSource.chesscom, 'chess.com'), (GameSource.lichess, 'lichess.org')])
              ChoiceChip(label: Text(label), selected: _site == s, onSelected: (_) => setState(() => _site = s)),
          ]),
          const SizedBox(height: 10),
          TextField(
            controller: _ctrl,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _study(),
            decoration: const InputDecoration(
              labelText: 'Ник соперника',
              prefixIcon: Icon(Icons.person_search_rounded),
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            const Text('Я играю:', style: TextStyle(color: kGlassMuted)),
            for (final (w, label) in const [(true, 'белыми'), (false, 'чёрными')])
              ChoiceChip(
                label: Text(label),
                selected: _iWhite == w,
                onSelected: (_) => setState(() {
                  _iWhite = w;
                  _rebuild();
                }),
              ),
            const SizedBox(width: 12),
            const Text('Контроль:', style: TextStyle(color: kGlassMuted)),
            for (final (c, label) in const [(null, 'все'), ('bullet', 'пуля'), ('blitz', 'блиц'), ('rapid', 'рапид')])
              ChoiceChip(
                label: Text(label),
                selected: _timeClass == c,
                onSelected: (_) => setState(() {
                  _timeClass = c;
                  _rebuild();
                }),
              ),
            const SizedBox(width: 12),
            const Text('Период:', style: TextStyle(color: kGlassMuted)),
            for (final (m, label) in const [(1, '1 мес'), (3, '3 мес'), (6, '6 мес')])
              ChoiceChip(label: Text(label), selected: _months == m, onSelected: (_) => setState(() => _months = m)),
          ]),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              onPressed: _loading || _running ? null : _study,
              icon: const Icon(Icons.search_rounded),
              label: const Text('Изучить соперника'),
            ),
          ),
        ]),
      );

  List<Widget> _sections(ScoutReport r) {
    final hisSide = r.hisWhite ? 'белыми' : 'чёрными';
    final siteLabel = Account(_nameSite ?? _site, _name ?? '').siteLabel;
    return [
      _summaryCard(r, siteLabel),
      const SizedBox(height: 14),
      _planCard(r),
      const SizedBox(height: 14),
      _openingsCard(r, hisSide),
      const SizedBox(height: 14),
      _prepCard(r),
      const SizedBox(height: 14),
      if (r.traps.isNotEmpty) ...[_trapsCard(r), const SizedBox(height: 14)],
      _weaknessCard(r),
      const SizedBox(height: 14),
      const Text(
        'Используются только публичные партии игрока. Выводы статистические: чем меньше партий, тем они менее надёжны.',
        style: TextStyle(color: kGlassMuted, fontSize: 11.5, height: 1.4),
      ),
    ];
  }

  // ----- сводка -----

  Widget _summaryCard(ScoutReport r, String siteLabel) {
    final ratings = r.ratings.entries.where((e) => _classNames.containsKey(e.key)).toList();
    return GlassCard(
      blur: false,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Text('$_name', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18)),
          ),
          Text(siteLabel, style: const TextStyle(color: kGlassMuted, fontSize: 12)),
        ]),
        const SizedBox(height: 4),
        Text(
          'Изучено ${r.games} ${_gamesWord(r.games)} · очки ${_pct(r.score)}',
          style: const TextStyle(color: kGlassMuted, fontSize: 13),
        ),
        const SizedBox(height: 12),
        Wrap(spacing: 16, runSpacing: 8, children: [
          _stat('${r.wins}', 'побед', kWinColor),
          _stat('${r.draws}', 'ничьих', kDrawColor),
          _stat('${r.losses}', 'поражений', kLossColor),
          if (r.scoreWhite != null) _stat(_pct(r.scoreWhite!), 'белыми (${r.gamesWhite})', null),
          if (r.scoreBlack != null) _stat(_pct(r.scoreBlack!), 'чёрными (${r.gamesBlack})', null),
        ]),
        if (ratings.isNotEmpty) ...[
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 6, children: [
            for (final e in ratings)
              Chip(
                visualDensity: VisualDensity.compact,
                label: Text('${_classNames[e.key]} ${e.value} · ${r.byClass[e.key] ?? 0} ${_gamesWord(r.byClass[e.key] ?? 0)}'),
              ),
          ]),
        ],
        if (r.games < 10) ...[
          const SizedBox(height: 10),
          const Text(
            'Партий мало: выводы приблизительные. Увеличьте период или уберите фильтр по контролю.',
            style: TextStyle(color: _amber, fontSize: 12.5),
          ),
        ],
      ]),
    );
  }

  Widget _stat(String value, String label, Color? color) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(value, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: color)),
        Text(label, style: const TextStyle(color: kGlassMuted, fontSize: 12)),
      ]);

  // ----- план -----

  Widget _planCard(ScoutReport r) {
    final plan = r.plan;
    return GlassCard(
      blur: false,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SectionHeader(icon: Icons.flag_rounded, title: 'План на партию', subtitle: 'коротко, что делать'),
        const SizedBox(height: 12),
        if (plan.isEmpty)
          const Text('Пока мало данных для плана.', style: TextStyle(color: kGlassMuted))
        else ...[
          for (var i = 0; i < plan.length; i++)
            if (scoutItemVisible(i, isPro: _isPro))
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${i + 1}. ', style: const TextStyle(fontWeight: FontWeight.w800)),
                  Expanded(child: Text(plan[i], style: const TextStyle(fontSize: 13.5, height: 1.4))),
                ]),
              ),
          if (!_isPro && plan.length > 1) _lockedRow('Ещё ${plan.length - 1} ${_pl(plan.length - 1, 'пункт', 'пункта', 'пунктов')} плана'),
        ],
      ]),
    );
  }

  Widget _lockedRow(String text) => InkWell(
        onTap: _showProDialog,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            const Icon(Icons.lock_rounded, size: 18, color: kGlassMuted),
            const SizedBox(width: 8),
            Expanded(child: Text(text, style: const TextStyle(color: kGlassMuted))),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), color: _amber.withOpacity(0.16)),
              child: const Text('Pro', style: TextStyle(color: _amber, fontWeight: FontWeight.w800, fontSize: 12)),
            ),
          ]),
        ),
      );

  // ----- дебюты и дерево -----

  Widget _openingsCard(ScoutReport r, String hisSide) {
    final roots = r.tree.sortedKids.where((k) => k.games >= kScoutMinLineGames).take(6).toList();
    final rootsAreMine = !r.hisWhite; // у чёрных первый ход делает соперник, то есть я
    final bestRoot = (rootsAreMine && roots.isNotEmpty) ? bestForMe(roots).first : null;
    return GlassCard(
      blur: false,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SectionHeader(
          icon: Icons.menu_book_rounded,
          title: 'Что он играет $hisSide',
          subtitle: '${r.gamesAsHisColor} ${_gamesWord(r.gamesAsHisColor)} за этот цвет',
        ),
        const SizedBox(height: 12),
        if (r.openings.isEmpty)
          const Text('Нет партий за этот цвет.', style: TextStyle(color: kGlassMuted))
        else
          for (final o in r.openings.take(5))
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text(o.ru ?? o.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5))),
                  Text('${o.games} ${_gamesWord(o.games)} · он набирает ${_pct(o.score)}',
                      style: const TextStyle(color: kGlassMuted, fontSize: 12)),
                ]),
                const SizedBox(height: 5),
                AnimatedBar(value: o.score, color: o.score >= 0.5 ? kWinColor : kLossColor),
              ]),
            ),
        const SizedBox(height: 6),
        const Text('Линии', style: TextStyle(fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        Text(
          rootsAreMine
              ? 'Звёздочка: ход, который лучше всего работал против него. Проценты — очки соперника.'
              : 'Показаны только повторяющиеся линии. Проценты — очки соперника в партиях через эту позицию.',
          style: const TextStyle(color: kGlassMuted, fontSize: 12, height: 1.35),
        ),
        const SizedBox(height: 6),
        if (roots.isEmpty)
          const Text('Пока нет повторяющихся линий: нужно больше партий.', style: TextStyle(color: kGlassMuted))
        else
          for (final k in roots) _LineTile(node: k, hisWhite: r.hisWhite, best: identical(k, bestRoot), depth: 0),
      ]),
    );
  }

  // ----- что играть -----

  Widget _prepCard(ScoutReport r) {
    return GlassCard(
      blur: false,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SectionHeader(
          icon: Icons.route_rounded,
          title: 'Что играть против него',
          subtitle: 'по тому, что работало в его партиях',
        ),
        const SizedBox(height: 12),
        if (r.prep.isEmpty)
          const Text('Недостаточно повторяющихся линий для рекомендации.', style: TextStyle(color: kGlassMuted))
        else
          for (var i = 0; i < r.prep.length; i++)
            if (scoutItemVisible(i, isPro: _isPro))
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _prepLine(r, r.prep[i], i + 1),
              )
            else
              _lockedRow('Ещё одна линия'),
      ]),
    );
  }

  Widget _prepLine(ScoutReport r, PrepLine p, int n) {
    final tail = r.hisWhite
        ? 'В этой линии он набрал ${_pct(p.hisScore)} в ${p.games} ${_gamesWord(p.games)}.'
        : 'Против этой линии он набрал ${_pct(p.hisScore)} в ${p.games} ${_gamesWord(p.games)}.';
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: Colors.white.withOpacity(0.05),
        border: Border.all(color: Colors.white.withOpacity(0.08)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Линия $n', style: const TextStyle(color: kGlassMuted, fontSize: 11.5)),
        const SizedBox(height: 4),
        Text(p.text, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
        const SizedBox(height: 4),
        Text(tail, style: const TextStyle(color: kGlassMuted, fontSize: 12.5)),
      ]),
    );
  }

  // ----- ловушки -----

  Widget _trapsCard(ScoutReport r) {
    final fell = <String, int>{}, used = <String, int>{};
    final names = <String, String>{};
    for (final t in r.traps) {
      names[t.trap.id] = t.trap.name;
      final m = t.userFell ? fell : used; // «user» здесь сам соперник
      m[t.trap.id] = (m[t.trap.id] ?? 0) + 1;
    }
    String line(Map<String, int> m) => m.entries.map((e) => '${names[e.key]}${e.value > 1 ? ' ×${e.value}' : ''}').join(', ');
    return GlassCard(
      blur: false,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SectionHeader(icon: Icons.warning_amber_rounded, title: 'Ловушки', subtitle: 'в его партиях'),
        const SizedBox(height: 12),
        if (fell.isNotEmpty)
          Text('Попадался: ${line(fell)}. Можно пробовать эти же ловушки.', style: const TextStyle(fontSize: 13.5, height: 1.4)),
        if (fell.isNotEmpty && used.isNotEmpty) const SizedBox(height: 8),
        if (used.isNotEmpty)
          Text('Применял: ${line(used)}. Будь осторожен в этих линиях.', style: const TextStyle(fontSize: 13.5, height: 1.4)),
      ]),
    );
  }

  // ----- слабости -----

  Widget _weaknessCard(ScoutReport r) {
    final remaining = _filtered().where((g) => g.pgn.isNotEmpty).take(kScoutEngineGames).where((g) => !_scout.isAnalyzedV2(g.url)).length;
    final minutes = (remaining * 14 / 60).ceil();
    return GlassCard(
      blur: false,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SectionHeader(icon: Icons.troubleshoot_rounded, title: 'Слабости', subtitle: 'где его можно обыграть'),
        const SizedBox(height: 12),
        if (r.insights.isEmpty)
          const Text(
            'Явных закономерностей пока не видно. Разбор его партий движком показывает ошибки по темам и фазам.',
            style: TextStyle(color: kGlassMuted, height: 1.4),
          )
        else
          for (var i = 0; i < r.insights.length; i++) ...[
            if (scoutItemVisible(i, isPro: _isPro)) _insightTile(r.insights[i]) else _lockedRow(r.insights[i].title),
            const SizedBox(height: 10),
          ],
        const Divider(height: 24),
        Text('Разбор движком: ${r.analyzedGames} ${_gamesWord(r.analyzedGames)} разобрано',
            style: const TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        Text(
          r.analyzedGames < kScoutMinAnalyzed
              ? 'Чтобы увидеть, на каких темах и в какой фазе он ошибается, нужно разобрать минимум $kScoutMinAnalyzed его партий (до $kScoutEngineGames). Разбор идёт локально и не затрагивает ваш профиль.'
              : 'Разобрано достаточно для выводов по ошибкам. Можно разобрать ещё до $kScoutEngineGames последних партий.',
          style: const TextStyle(color: kGlassMuted, fontSize: 12.5, height: 1.4),
        ),
        const SizedBox(height: 10),
        if (_running) ...[
          LinearProgressIndicator(value: _total == 0 ? null : (_done + _frac) / _total),
          const SizedBox(height: 6),
          Text('Разбираю партию ${_done + 1} из $_total…', style: const TextStyle(color: kGlassMuted, fontSize: 12)),
          const SizedBox(height: 6),
        ],
        if (_engineError != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(_engineError!, style: const TextStyle(color: _red, fontSize: 12.5)),
          ),
        if (_notice != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(_notice!, style: const TextStyle(color: kGlassMuted, fontSize: 12.5)),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _loading ? null : _runEngine,
            icon: Icon(_running ? Icons.stop_rounded : (_isPro ? Icons.memory_rounded : Icons.lock_rounded), size: 18),
            label: Text(_running
                ? 'Остановить'
                : (remaining == 0 ? 'Все партии разобраны' : 'Разобрать его партии (≈ $minutes мин)')),
          ),
        ),
      ]),
    );
  }

  Widget _insightTile(ScoutInsight i) {
    final c = i.fromEngine ? const Color(0xFFB39DDB) : const Color(0xFF8EC5FF);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: Colors.white.withOpacity(0.05),
        border: Border.all(color: c.withOpacity(0.3)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(i.title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5)),
        const SizedBox(height: 5),
        Text(i.text, style: const TextStyle(fontSize: 13, height: 1.4)),
        const SizedBox(height: 6),
        Text('Как использовать: ${i.advice}', style: const TextStyle(color: kGlassMuted, fontSize: 12.5, height: 1.4)),
      ]),
    );
  }
}

/// Строка дерева линий: раскрывается до повторяющихся продолжений.
class _LineTile extends StatelessWidget {
  final LineNode node;
  final bool hisWhite;
  final bool best; // лучший для меня ход среди соседних
  final int depth;
  const _LineTile({required this.node, required this.hisWhite, required this.best, required this.depth});

  @override
  Widget build(BuildContext context) {
    final hisMove = node.ply.isEven == hisWhite;
    final kids = node.sortedKids.where((k) => k.games >= kScoutMinLineGames).toList();
    final kidsAreMine = (node.ply + 1).isEven != hisWhite;
    final bestKid = (kids.isNotEmpty && kidsAreMine) ? bestForMe(kids).first : null;

    final title = Row(children: [
      Text(
        node.label,
        style: TextStyle(fontWeight: FontWeight.w800, color: hisMove ? const Color(0xFF8EC5FF) : null),
      ),
      if (best) const Padding(padding: EdgeInsets.only(left: 6), child: Icon(Icons.star_rounded, size: 16, color: _amber)),
    ]);
    final subtitle = Text(
      '${node.games} ${_gamesWord(node.games)} · очки соперника ${_pct(node.score)}',
      style: const TextStyle(color: kGlassMuted, fontSize: 12),
    );
    final left = 8.0 + depth * 14;

    if (kids.isEmpty) {
      return ListTile(
        dense: true,
        contentPadding: EdgeInsets.only(left: left + 16, right: 8),
        title: title,
        subtitle: subtitle,
      );
    }
    return ExpansionTile(
      shape: const Border(),
      collapsedShape: const Border(),
      tilePadding: EdgeInsets.only(left: left, right: 8),
      childrenPadding: EdgeInsets.zero,
      title: title,
      subtitle: subtitle,
      children: [
        for (final k in kids.take(5)) _LineTile(node: k, hisWhite: hisWhite, best: identical(k, bestKid), depth: depth + 1),
      ],
    );
  }
}
