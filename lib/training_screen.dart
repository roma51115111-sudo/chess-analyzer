import 'dart:math' as math;

import 'package:chess/chess.dart' as ch;
import 'package:flutter/material.dart';

import 'analyzer.dart';
import 'board.dart';
import 'entitlement.dart' show trainByWeaknessAllowed;
import 'glass.dart';
import 'main.dart' show engine;
import 'mistake_event.dart';
import 'player_level.dart';
import 'pro_offer.dart';
import 'training.dart';
import 'training_log.dart' show addDays, dayKey;
import 'training_policy.dart';
import 'training_progress.dart';

enum _Phase { solving, checking, solved, revealed }

/// Раздел «Тренировка»: задачи «найди лучший ход» из ваших собственных ошибок.
class TrainingScreen extends StatefulWidget {
  final VoidCallback onGoHome;

  /// Если задан, тренировка идёт только по задачам этой темы (из «Профиля слабостей»).
  final PuzzleFilter? filter;
  final String? filterTitle;
  const TrainingScreen({super.key, required this.onGoHome, this.filter, this.filterTitle});

  @override
  State<TrainingScreen> createState() => _TrainingScreenState();
}

class _TrainingScreenState extends State<TrainingScreen> {
  static const _maxTries = 3;
  final _store = TrainingStore.instance;

  TrainingSession? _session;
  int _firstTry = 0;
  bool _finished = false;

  _Phase _phase = _Phase.solving;
  int _tries = 0;
  int _shownMs = 0; // когда задача показана (по часам хранилища)
  String _boardFen = '';
  String? _lastFrom;
  String? _lastTo;
  String? _selected;
  List<String> _hints = const [];
  List<Map> _legal = const [];
  String? _feedback;
  Color _feedbackColor = kGlassMuted;
  List<BoardArrow> _arrows = const [];

  TrainingPuzzle get _puzzle => _session!.current;

  @override
  void initState() {
    super.initState();
    _store.addListener(_onStore);
    PlayerLevelStore.instance.load(); // уровень игрока нужен для подробности «Линии движка»
    _store.load().then((_) {
      // тренировка по теме стартует сразу
      if (widget.filter != null && mounted && _session == null) _start(any: true);
    });
  }

  @override
  void dispose() {
    _store.removeListener(_onStore);
    super.dispose();
  }

  void _onStore() {
    if (mounted) setState(() {});
  }

  // ---------- Ход тренировки ----------

  void _start({bool any = false}) {
    final list = _store.buildSession(any: any || widget.filter != null, filter: widget.filter);
    if (list.isEmpty) {
      if (mounted) setState(() {});
      return;
    }
    setState(() {
      _session = TrainingSession(list);
      _firstTry = 0;
      _finished = false;
    });
    _loadPuzzle();
  }

  void _loadPuzzle() {
    final p = _puzzle;
    final g = ch.Chess.fromFEN(p.fen);
    final legal = <Map>[for (final m in g.moves({'verbose': true})) m as Map];
    setState(() {
      _phase = _Phase.solving;
      _tries = 0;
      _shownMs = _store.now().millisecondsSinceEpoch;
      _boardFen = p.fen;
      _lastFrom = null;
      _lastTo = null;
      _selected = null;
      _hints = const [];
      _legal = legal;
      _feedback = null;
      _arrows = const [];
    });
  }

  void _next() {
    if (!_session!.advance()) {
      setState(() => _finished = true);
      return;
    }
    _loadPuzzle();
  }

  void _close() => setState(() {
        _session = null;
        _finished = false;
      });

  void _onSquare(String sq) {
    if (_phase != _Phase.solving) return;
    final p = _puzzle;
    if (_selected != null) {
      final hit = _legal.where((m) => m['from'].toString() == _selected && m['to'].toString() == sq);
      if (hit.isNotEmpty) {
        _attempt(p, hit.first);
        return;
      }
    }
    final isOwn = _legal.any((m) => m['from'].toString() == sq);
    setState(() {
      if (isOwn && sq != _selected) {
        _selected = sq;
        _hints = [for (final m in _legal) if (m['from'].toString() == sq) m['to'].toString()];
      } else {
        _selected = null;
        _hints = const [];
      }
    });
  }

  Future<void> _attempt(TrainingPuzzle p, Map move) async {
    // время считается до момента хода, а не до конца проверки движком
    final spentMs = math.max(0, _store.now().millisecondsSinceEpoch - _shownMs);
    final from = move['from'].toString();
    final to = move['to'].toString();
    final isPromo = move['piece']?.toString() == 'p' && (to.endsWith('8') || to.endsWith('1'));
    final promoLetter = (p.bestUci.length == 5 && p.bestUci.startsWith(from + to))
        ? p.bestUci[4].toLowerCase()
        : 'q';

    final g = ch.Chess.fromFEN(p.fen);
    final ok = g.move(<String, String>{'from': from, 'to': to, if (isPromo) 'promotion': promoLetter});
    if (!ok) return;
    final afterFen = g.fen;

    _tries++;
    setState(() {
      _phase = _Phase.checking;
      _selected = null;
      _hints = const [];
      _boardFen = afterFen;
      _lastFrom = from;
      _lastTo = to;
      _feedback = null;
    });

    // 1. Лучший ход по движку
    if (from + to == p.bestUci.substring(0, 4)) {
      await _correct(p, 'Верно! Это лучший ход.', spentMs);
      return;
    }
    // 2. Тот же ход, что привёл к ошибке в партии
    if (from + to == p.playedUci) {
      _wrong(p, 'Этот ход вы уже сыграли в партии, он и был ошибкой.');
      return;
    }
    // 3. Другой ход: проверяем движком, не хуже ли он лучшего заметно
    try {
      if (g.in_checkmate) {
        await _correct(p, 'Мат! Отличное решение.', spentMs);
        return;
      }
      var cp = 0;
      if (!g.in_draw) {
        await engine.ensureInit();
        final (v, _, _) = await engine.evaluate(afterFen, g.turn == ch.Color.WHITE);
        cp = v;
      }
      final before = p.evalBeforeCp;
      final loss = p.userIsWhite ? winPct(before) - winPct(cp) : winPct(cp) - winPct(before);
      if (!mounted) return;
      if (loss < 5) {
        await _correct(
            p,
            'Тоже хороший ход! Движок предпочитал ${p.bestSan.isEmpty ? p.bestUci : p.bestSan}, '
            'но ваш вариант почти так же силён. Засчитано.',
            spentMs);
      } else {
        _wrong(p, 'Не то: этот ход заметно ухудшает позицию.');
      }
    } catch (_) {
      _wrong(p, 'Не то. (Движок недоступен, поэтому засчитывается только лучший ход.)');
    }
  }

  Future<void> _correct(TrainingPuzzle p, String text, int spentMs) async {
    if (!mounted) return;
    final first = _tries == 1;
    // возвращённая в конец подхода задача в «с первой попытки» не идёт: она уже была показана
    final isReturn = _session!.index >= _session!.uniqueCount;
    if (first && !isReturn) _firstTry++;
    setState(() {
      _phase = _Phase.solved;
      _feedback = text;
      _feedbackColor = kWinColor;
    });
    await _store.record(p, firstTry: first, failed: false, spentMs: spentMs);
  }

  void _wrong(TrainingPuzzle p, String text) {
    if (!mounted) return;
    if (_tries >= _maxTries) {
      _reveal(p, auto: true);
      return;
    }
    setState(() {
      _feedback = '$text Попытка $_tries из $_maxTries.';
      _feedbackColor = kLossColor;
    });
    // короткая пауза, чтобы был виден сделанный ход, потом возвращаем позицию
    Future.delayed(const Duration(milliseconds: 800), () {
      if (!mounted || _phase != _Phase.checking) return;
      setState(() {
        _phase = _Phase.solving;
        _boardFen = p.fen;
        _lastFrom = null;
        _lastTo = null;
      });
    });
  }

  Future<void> _reveal(TrainingPuzzle p, {bool auto = false}) async {
    final returned = _session!.requeueFailed(p); // вернётся в конец подхода один раз
    setState(() {
      _phase = _Phase.revealed;
      _boardFen = p.fen;
      _lastFrom = null;
      _lastTo = null;
      _selected = null;
      _hints = const [];
      _feedback = '${auto ? 'Не получилось.' : 'Вот правильный ответ.'}'
          '${returned ? ' Эта позиция вернётся в конце подхода.' : ''}';
      _feedbackColor = kLossColor;
      _arrows = [
        BoardArrow(p.bestUci, Colors.lightBlueAccent),
        if (p.playedUci.length >= 4) BoardArrow(p.playedUci, Colors.redAccent),
      ];
    });
    await _store.record(p, firstTry: false, failed: true);
  }

  // ---------- Интерфейс ----------

  @override
  Widget build(BuildContext context) => GlassBackground(
        maxWidth: 940,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          child: _session == null ? _overview() : (_finished ? _summary() : _puzzleView(_puzzle)),
        ),
      );

  void _openProgress() => Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (ctx) => Scaffold(
            appBar: AppBar(title: const Text('Прогресс тренировки')),
            body: TrainingProgressScreen(store: _store, onTrainTopic: _trainTopic),
          ),
        ),
      );

  /// Тренировка по теме из экрана прогресса: те же проверки, что и в профиле слабостей.
  Future<void> _trainTopic(MistakeMotif motif, String title) async {
    final f = PuzzleFilter(motif: motif);
    if (!trainByWeaknessAllowed(isPro: _store.isPro)) {
      showTrainingProOffer(context, what: 'тренировка по теме');
      return;
    }
    if (_store.countMatching(f) < kMinFilteredPuzzles) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text(kFewPuzzlesRu)));
      return;
    }
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (ctx) => Scaffold(
          appBar: AppBar(title: Text('Тренировка: $title')),
          body: TrainingScreen(onGoHome: () => Navigator.pop(ctx), filter: f, filterTitle: title),
        ),
      ),
    );
  }

  Widget _overview() {
    final total = _store.total;
    final header = SectionHeader(
      icon: Icons.fitness_center_rounded,
      title: widget.filter == null ? 'Сегодня' : 'Тренировка',
      subtitle: widget.filterTitle ?? 'Задачи из ваших собственных ошибок',
      trailing: widget.filter != null
          ? null
          : IconButton(
              tooltip: 'Настройки тренировки',
              onPressed: () => showTrainingSettings(context, _store),
              icon: const Icon(Icons.tune_rounded),
            ),
    );

    if (total == 0) {
      return FadeSlideIn(
        child: GlassCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            header,
            const SizedBox(height: 14),
            const Text(
              'Пока нет задач. Разберите свои партии: каждая грубая ошибка и зевок '
              'превратится в позицию, где нужно найти лучший ход.',
              style: TextStyle(color: kGlassMuted),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: widget.onGoHome,
              icon: const Icon(Icons.analytics_rounded),
              label: const Text('Разобрать партии'),
            ),
          ]),
        ),
      );
    }

    final streak = _store.streak();
    final goal = _store.log.goal;
    final doneToday = _store.log.entryOn(_store.now())?.done ?? 0;
    final reviews = _store.dueReviewCount;
    final fresh = _store.newAvailableToday;
    final n = math.min(10, reviews + fresh);

    return FadeSlideIn(
      child: GlassCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          header,
          const SizedBox(height: 16),
          Row(children: [
            GoalRing(done: doneToday, goal: goal),
            const SizedBox(width: 20),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(
                  'Серия: ${streak.current} ${pluralRu(streak.current, 'день', 'дня', 'дней')}',
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 2),
                Text('Лучшая: ${streak.best}', style: const TextStyle(color: kGlassMuted)),
                const SizedBox(height: 6),
                Text(
                  streak.todayDone
                      ? 'Цель на сегодня выполнена.'
                      : 'Цель на сегодня: $goal ${pluralRu(goal, 'задача', 'задачи', 'задач')}.',
                  style: const TextStyle(color: kGlassMuted, fontSize: 13),
                ),
                if (streak.frozenDays.contains(addDays(dayKey(_store.now()), -1)))
                  const Padding(
                    padding: EdgeInsets.only(top: 4),
                    child: Text('Вчера закрыт заморозкой серии.', style: TextStyle(color: kGlassMuted, fontSize: 13)),
                  ),
              ]),
            ),
          ]),
          const SizedBox(height: 14),
          WeekDots(store: _store),
          const SizedBox(height: 16),
          Row(children: [
            _Stat('К повторению', '$reviews'),
            const SizedBox(width: 10),
            _Stat('Новых', '$fresh'),
            const SizedBox(width: 10),
            _Stat('Освоено', '${_store.masteredCount} из $total'),
          ]),
          const SizedBox(height: 18),
          if (n > 0) ...[
            FilledButton.icon(
              onPressed: _start,
              icon: const Icon(Icons.play_arrow_rounded),
              label: Text('Начать ($n)'),
            ),
            if (_store.newLimitReached) ...[const SizedBox(height: 8), _limitNote()],
          ] else ...[
            Text(_nothingToday(), style: const TextStyle(color: kGlassMuted)),
            if (_store.newLimitReached) ...[const SizedBox(height: 8), _limitNote()],
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () => _start(any: true),
              icon: const Icon(Icons.shuffle_rounded, size: 18),
              label: const Text('Повторить досрочно'),
            ),
            const SizedBox(height: 4),
            const Text(
              'Верные ответы досрочного повтора расписание и цель дня не меняют.',
              style: TextStyle(color: kGlassMuted, fontSize: 12),
            ),
          ],
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _openProgress,
                icon: const Icon(Icons.insights_rounded, size: 18),
                label: const Text('Прогресс'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(child: TextButton(onPressed: widget.onGoHome, child: const Text('Разобрать ещё партии'))),
          ]),
        ]),
      ),
    );
  }

  String _nothingToday() {
    final d = _store.daysToNextReview;
    if (d == null) return 'Повторений пока нет. Новые задачи появятся после разбора партий.';
    if (d <= 1) {
      final c = _store.tomorrowCount;
      return 'На сегодня всё, следующая завтра ($c ${pluralRu(c, 'задача', 'задачи', 'задач')}).';
    }
    return 'На сегодня всё, следующая через $d ${pluralRu(d, 'день', 'дня', 'дней')}.';
  }

  Widget _limitNote() => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
          'Сегодня показано $kFreeNewPerDay новых задач: это дневной предел бесплатной версии. '
          'Повторения не ограничены, новые вернутся завтра. В Pro новых задач можно брать сколько нужно.',
          style: const TextStyle(color: kGlassMuted, fontSize: 13),
        ),
        const SizedBox(height: 6),
        OutlinedButton(
          onPressed: () => showTrainingProOffer(context, what: 'новые задачи сверх $kFreeNewPerDay в день'),
          child: const Text('Что даёт Pro'),
        ),
      ]);

  Widget _summary() {
    final session = _session!;
    final total = session.uniqueCount;
    final streak = _store.streak();
    final goal = _store.log.goal;
    final done = _store.log.entryOn(_store.now())?.done ?? 0;
    final tomorrow = _store.tomorrowCount;
    final more = _store.buildSession(any: widget.filter != null, filter: widget.filter).isNotEmpty;
    return FadeSlideIn(
      child: GlassCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SectionHeader(icon: Icons.fact_check_rounded, title: 'Подход завершён'),
          const SizedBox(height: 14),
          Text('Решено с первой попытки $_firstTry из $total',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          const SizedBox(height: 10),
          Text(
            'Серия: ${streak.current} ${pluralRu(streak.current, 'день', 'дня', 'дней')}'
            '${streak.todayDone ? '. Цель на сегодня выполнена ($done из $goal).' : '. Сегодня $done из $goal.'}',
            style: const TextStyle(color: kGlassMuted),
          ),
          const SizedBox(height: 4),
          Text(
            tomorrow == 0
                ? 'На завтра повторений не запланировано.'
                : 'Завтра вернётся $tomorrow ${pluralRu(tomorrow, 'задача', 'задачи', 'задач')}.',
            style: const TextStyle(color: kGlassMuted),
          ),
          if (_store.newLimitReached) ...[const SizedBox(height: 10), _limitNote()],
          const SizedBox(height: 16),
          if (more)
            FilledButton.icon(
              onPressed: () => _start(),
              icon: const Icon(Icons.replay_rounded),
              label: const Text('Ещё подход'),
            ),
          if (more) const SizedBox(height: 8),
          OutlinedButton(onPressed: widget.onGoHome, child: const Text('Домой')),
          const SizedBox(height: 4),
          TextButton(onPressed: _close, child: const Text('К экрану «Сегодня»')),
        ]),
      ),
    );
  }

  Widget _puzzleView(TrainingPuzzle p) {
    final board = ChessBoardView(
      fen: _boardFen,
      flipped: !p.userIsWhite,
      lastFrom: _lastFrom,
      lastTo: _lastTo,
      arrows: _arrows,
      selected: _selected,
      hints: _hints,
      onSquareTap: _phase == _Phase.solving ? _onSquare : null,
    );
    final panel = _panel(p);
    return LayoutBuilder(builder: (context, c) {
      if (c.maxWidth >= 760) {
        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: math.min(c.maxWidth * 0.55, 520), child: board),
          const SizedBox(width: 16),
          Expanded(child: panel),
        ]);
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 480), child: board)),
        const SizedBox(height: 12),
        panel,
      ]);
    });
  }

  String _clsRu(TrainingPuzzle p) => p.moveClass == MoveClass.blunder ? 'грубая ошибка' : 'ошибка';

  Widget _panel(TrainingPuzzle p) {
    final session = _session!;
    final total = session.length;
    final isLast = session.isLast;
    final working = _phase == _Phase.solving || _phase == _Phase.checking;
    final date = DateTime.fromMillisecondsSinceEpoch(p.dateMs);
    final dateText = fmtDate(date);
    final isReturn = session.index >= session.uniqueCount;

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      GlassCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(
              child: Text(isReturn ? 'Повтор ошибочной позиции' : 'Задача ${session.index + 1} из ${session.uniqueCount}',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                color: Colors.white.withValues(alpha: 0.08),
                border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
              ),
              child: Text(p.userIsWhite ? 'Ход белых' : 'Ход чёрных',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
            ),
          ]),
          const SizedBox(height: 10),
          AnimatedBar(value: (session.index + (working ? 0 : 1)) / total, color: kWinColor),
          const SizedBox(height: 14),
          Text(
            working
                ? 'Найдите лучший ход. В этой позиции вы допустили ${_clsRu(p)}: нажмите на фигуру, затем на клетку.'
                : (_phase == _Phase.solved ? 'Задача решена.' : 'Разберём ответ.'),
            style: const TextStyle(color: kGlassMuted),
          ),
          if (p.leech) ...[
            const SizedBox(height: 8),
            Text(
              'Трудная задача: эту позицию вы уже пропускали ${p.lapses} ${pluralRu(p.lapses, 'раз', 'раза', 'раз')}.',
              style: const TextStyle(color: kGlassMuted, fontSize: 13),
            ),
          ],
        ]),
      ),
      if (_feedback != null) ...[
        const SizedBox(height: 10),
        GlassCard(
          blur: false,
          tint: _feedbackColor,
          padding: const EdgeInsets.all(14),
          child: Text(_feedback!, style: const TextStyle(fontWeight: FontWeight.w700)),
        ),
      ],
      if (_phase == _Phase.checking && _feedback == null) ...[
        const SizedBox(height: 10),
        const Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))),
      ],
      if (!working) ...[
        const SizedBox(height: 10),
        GlassCard(
          blur: false,
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _kv('В партии вы сыграли',
                '${p.ply ~/ 2 + 1}${p.userIsWhite ? '.' : '...'} ${p.playedSan} (${_clsRu(p)})'),
            _kv('Лучший ход', p.bestSan.isEmpty ? p.bestUci : p.bestSan),
            if (_levelLine(p.bestLine).isNotEmpty) _kv('Линия движка', _levelLine(p.bestLine)),
            _kv('Партия', 'против ${p.opponent}, $dateText'),
          ]),
        ),
      ],
      const SizedBox(height: 12),
      if (_phase == _Phase.solving)
        OutlinedButton.icon(
          onPressed: () => _reveal(p),
          icon: const Icon(Icons.visibility_rounded, size: 18),
          label: const Text('Показать ответ'),
        ),
      if (!working)
        FilledButton(onPressed: _next, child: Text(isLast ? 'Завершить' : 'Дальше')),
    ]);
  }

  Widget _kv(String k, String v) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(k, style: const TextStyle(color: kGlassMuted, fontSize: 12)),
          Text(v, style: const TextStyle(fontWeight: FontWeight.w700)),
        ]),
      );
}

class _Stat extends StatelessWidget {
  final String label;
  final String value;
  const _Stat(this.label, this.value);

  @override
  Widget build(BuildContext context) => Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(children: [
            Text(value, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
            const SizedBox(height: 2),
            Text(label, textAlign: TextAlign.center, style: const TextStyle(color: kGlassMuted, fontSize: 12)),
          ]),
        ),
      );
}

/// Линия движка в подробности, подходящей уровню игрока (новичку не показывается).
String _levelLine(String line) =>
    trimLine(line, LevelDetail.of(PlayerLevelStore.instance.level).linePlies);
