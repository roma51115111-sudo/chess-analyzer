import 'package:fl_chart/fl_chart.dart';
import 'dart:ui';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';

import 'analyzer.dart';
import 'auth_screen.dart';
import 'auth_service.dart';
import 'link_screen.dart';
import 'links_service.dart';
import 'sync_service.dart';
import 'remote_engine.dart';
import 'board.dart';
import 'chesscom_api.dart';
import 'game_source.dart';
import 'player_level.dart';
import 'settings.dart';
import 'voice.dart';
import 'coach.dart';
import 'entitlement.dart';
import 'tactic_explainer.dart';
import 'tactic_text.dart';
import 'tactics.dart' show TacticConfidence, TacticRole;
import 'loading.dart';
import 'splash.dart';
import 'start.dart';
import 'stats.dart';
import 'time_screen.dart' show TimeAnalysisScreen;
import 'training.dart';

/// Движок анализа. По умолчанию локальный Stockfish (Windows). Если при сборке заданы
/// --dart-define=ENGINE_URL=https://api.zackzack-hilfe.de и --dart-define=ENGINE_KEY=...,
/// анализ идёт на сервере (так собирается Android; на Windows это удобно для проверки).
final ChessEngine engine = _createEngine();

ChessEngine _createEngine() {
  const url = String.fromEnvironment('ENGINE_URL');
  const key = String.fromEnvironment('ENGINE_KEY');
  if (url.isNotEmpty) return RemoteEngineService(baseUrl: url, apiKey: key);
  return EngineService();
}

final api = GameSources();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // настройки нужны до первого разбора: пороги цейтнота подставляются в TimeTroubleConfig.current
  await AppSettings.instance.load();
  // вход через Google на нашем сервере; на Windows и без ключей при сборке ничего не делает
  try {
    await AuthService.instance.init();
    SyncService.instance.attach(); // синхронизация разборов: запускается при входе и при старте с сохранённой сессией
    if (AuthService.instance.available && !kDebugMode) {
      // тариф берём с сервера (из /v1/auth/me); в debug остаётся переключатель Pro для отладки
      final access = ServerProAccess();
      proAccess = access;
      LinksService.instance.onPlan = access.applyPlan;
    }
  } on AuthConfigError {
    rethrow; // небезопасная настройка релиза (http://): работать не должны
  } catch (e) {
    debugPrint('Вход отключён: ${e.runtimeType}');
  }
  runApp(const ChessAnalyzerApp());
}

class ChessAnalyzerApp extends StatelessWidget {
  const ChessAnalyzerApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Chess Analyzer',
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(),
        home: const SplashGate(child: AuthGate(child: LinkGate(child: AppRoot()))),
      );
}

// ---------------- Список партий ----------------

class GamesScreen extends StatelessWidget {
  final String user;
  final List<GameInfo> games;
  const GamesScreen({super.key, required this.user, required this.games});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text('${Account.parse(user).name} · ${games.length} партий')),
        body: ListView.separated(
          itemCount: games.length,
          separatorBuilder: (_, __) => const Divider(height: 1),
          itemBuilder: (_, i) {
            final g = games[i];
            final color = {'win': Colors.blue, 'loss': Colors.red, 'draw': Colors.grey}[g.outcome]!;
            return ListTile(
              leading: CircleAvatar(
                backgroundColor: g.userIsWhite ? Colors.white : Colors.black,
                child: Icon(
                  g.outcome == 'win' ? Icons.add : (g.outcome == 'loss' ? Icons.remove : Icons.drag_handle),
                  color: color,
                ),
              ),
              title: Text('vs ${g.opponent} (${g.opponentRating ?? '?'})'),
              subtitle: Text('${g.timeClass} · ${g.date.day}.${g.date.month}.${g.date.year}'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(
                  context, MaterialPageRoute(builder: (_) => AnalysisScreen(game: g))),
            );
          },
        ),
      );
}

// ---------------- Анализ партии ----------------

class AnalysisScreen extends StatefulWidget {
  final GameInfo game;
  const AnalysisScreen({super.key, required this.game});
  @override
  State<AnalysisScreen> createState() => _AnalysisScreenState();
}

class _AnalysisScreenState extends State<AnalysisScreen> {
  GameAnalysis? _result;
  double _progress = 0;
  String? _error;
  bool _cancelled = false;
  // есть ли у партии часы (кнопка «Анализ времени»); считаем один раз, а не при каждой перерисовке
  late final bool _hasClocks = widget.game.clocks != null;

  int _ply = 0; // номер позиции на доске: 0 = начальная, n = после последнего хода
  bool _showArrows = true;
  bool _voiceEnabled = AppSettings.instance.voiceEnabled;
  int _analysisTab = 0;
  final FlutterTts _tts = FlutterTts();
  late Future<void> _voiceInit;

  @override
  void initState() {
    super.initState();
    _voiceInit = _initVoice();
    _run();
  }

  Future<void> _initVoice() async {
    await AppSettings.instance.load();
    await applyVoiceSettings(_tts, AppSettings.instance);
  }

  /// Комментарий тренера: см. coach.dart (учитывает фазу партии, оценку, мат,
  /// реакцию на ошибки и ходы соперника; для одного хода текст всегда одинаковый).
  ///
  /// Тактическое объяснение (Pro) или строка-тизер (бесплатно) добавляется для ходов пользователя,
  /// если [tactic] = true. Для выбранного хода оно показывается в блоке разбора (см. _tacticBlock),
  /// поэтому там и в панели тренера вызывается с tactic: false, чтобы не дублировать.
  String _coachComment(MoveAnalysis m, {bool tactic = true}) {
    final r = _result;
    if (r == null) return '';
    final ex = tactic ? _tactics?.explain(m.ply) : null;
    return coachComment(
      m,
      moves: r.moves,
      fens: r.fens,
      userIsWhite: widget.game.userIsWhite,
      seedText: widget.game.url,
      tactics: !tactic ? TacticMode.off : (proAccess.isPro ? TacticMode.full : TacticMode.teaser),
      tacticExplanation: ex,
    );
  }

  // Кеш объяснений тактики: один объект на разбор, ключ — номер хода; считается лениво при показе.
  TacticExplainer? _explainer;
  GameAnalysis? _explainerFor;
  TacticExplainer? get _tactics {
    final r = _result;
    if (r == null) return null;
    if (_explainerFor != r) {
      _explainerFor = r;
      _explainer = TacticExplainer(
        analysis: r,
        userIsWhite: widget.game.userIsWhite,
        seedText: widget.game.url,
        eval: (fen, white, {int movetimeMs = 150}) => engine.evaluate(fen, white, movetimeMs: movetimeMs),
      );
    }
    return _explainer;
  }

  /// Проверка ключевой позиции движком глубже (шаг 3.5), только при показе хода.
  Future<void> _verifyTactic(int ply) async {
    final x = _tactics;
    if (x == null || !x.needsVerification(ply)) return;
    await x.ensureVerified(ply);
    if (mounted && _ply == ply) setState(() {});
  }

  /// Блок «Тактика» для выбранного хода: Pro — название и текст, бесплатно — честная строка-тизер.
  Widget? _tacticBlock(MoveAnalysis cur) {
    final e = _tactics?.explain(cur.ply);
    if (e == null || e.confidence == TacticConfidence.low) return null;
    if (!proAccess.isPro) {
      return Text(e.teaserLine, style: const TextStyle(color: Colors.amberAccent));
    }
    return Text.rich(TextSpan(children: [
      TextSpan(text: 'Тактика: ${e.title}. ', style: const TextStyle(fontWeight: FontWeight.bold)),
      TextSpan(text: e.body),
    ]));
  }

  Future<void> _speakCurrent() async {
    if (!_voiceEnabled || _result == null || _ply >= _result!.moves.length) return;
    await _voiceInit;
    await _tts.stop();
    final m = _result!.moves[_ply];
    var text = _coachComment(m, tactic: false);
    if (proAccess.isPro) {
      // озвучка читает вариант без шахматной нотации; сначала дожидаемся проверки движком
      await _verifyTactic(m.ply);
      final e = _tactics?.explain(m.ply);
      if (e != null && e.confidence != TacticConfidence.low) text = '$text ${e.spoken}';
    }
    await _tts.speak(text);
  }

  Widget _coachPanel(MoveAnalysis? move) {
    final r = _result;
    final comment = move == null
        ? coachFinale(
            outcome: widget.game.outcome,
            accuracy: r == null ? null : (widget.game.userIsWhite ? r.accuracyWhite : r.accuracyBlack),
            seedText: widget.game.url,
          )
        : _coachComment(move, tactic: false);
    final color = move == null ? Colors.blueGrey : _color(move.cls);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF202A35),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: color.withOpacity(0.55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Container(
              width: 54,
              height: 54,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: const Color(0xFF34495E),
                border: Border.all(color: color, width: 2),
              ),
              child: const Icon(Icons.face_rounded, size: 36, color: Color(0xFFE7C6A5)),
            ),
            const SizedBox(width: 10),
            const Expanded(child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('CHESS COACH', style: TextStyle(
                    fontWeight: FontWeight.w800, letterSpacing: 1.1, color: Colors.white)),
                SizedBox(height: 3),
                Text('Твой комментатор', style: TextStyle(color: Colors.white60, fontSize: 12)),
              ],
            )),
            Icon(Icons.graphic_eq_rounded, color: _voiceEnabled ? Colors.lightBlueAccent : Colors.white38),
          ]),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white.withOpacity(0.07),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(comment, style: const TextStyle(color: Colors.white, height: 1.4)),
          ),
          const SizedBox(height: 10),
          Row(children: [
            IconButton(
              tooltip: 'Прослушать комментарий',
              onPressed: move == null ? null : _speakCurrent,
              icon: const Icon(Icons.volume_up_rounded, color: Colors.lightBlueAccent),
            ),
            const Text('Озвучить', style: TextStyle(color: Colors.white70, fontSize: 12)),
            const Spacer(),
            const Text('Голос', style: TextStyle(color: Colors.white70, fontSize: 12)),
            Switch.adaptive(
              value: _voiceEnabled,
              onChanged: (v) async {
                setState(() => _voiceEnabled = v);
                AppSettings.instance.setVoiceEnabled(v); // голос — общая настройка, помним выбор
                if (!v) {
                  await _tts.stop();
                } else {
                  await _speakCurrent();
                }
              },
            ),
          ]),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _cancelled = true;
    _tts.stop();
    super.dispose();
  }

  Future<void> _run() async {
    try {
      final sans = pgnToSans(widget.game.pgn);
      await AppSettings.instance.load();
      final r = await analyzeGame(
        sans,
        engine,
        movetimeMs: AppSettings.instance.movetimeMs,
        cancelled: () => _cancelled,
        onProgress: (d, t) {
          if (mounted) setState(() => _progress = d / t);
        },
      );
      if (r != null) {
        // сохраняем итоги разбора для статистики на главном экране
        try {
          await AnalysisStore.instance
              .put(widget.game.url, GameSummary.fromAnalysis(widget.game, r));
          await TrainingStore.instance.addFromAnalysis(widget.game, r);
        } catch (_) {}
      }
      if (mounted && r != null) {
        setState(() {
          _result = r;
          // сразу показываем первый критический момент, если он есть
          final firstCrit = r.moves.where((m) => isCriticalClass(m.cls));
          _ply = firstCrit.isEmpty ? 0 : firstCrit.first.ply;
        });
        if (_ply < r.moves.length) _verifyTactic(_ply);
        _speakCurrent();
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Color _color(MoveClass c) => switch (c) {
        MoveClass.brilliant => Colors.white,
        MoveClass.best => Colors.lightBlueAccent,
        MoveClass.excellent => Colors.blueAccent,
        MoveClass.good => Colors.blue,
        MoveClass.inaccuracy => Colors.amber,
        MoveClass.mistake => Colors.orange,
        MoveClass.blunder => Colors.redAccent,
      };

  String _mark(MoveClass c) => moveMark(c);

  String _formatEval(int cp) {
    if (cp.abs() >= 9000) return cp > 0 ? 'мат в пользу белых' : 'мат в пользу чёрных';
    final v = cp / 100;
    return '${v > 0 ? '+' : ''}${v.toStringAsFixed(2)}';
  }

  void _go(int p) {
    final n = _result!.moves.length;
    setState(() => _ply = p.clamp(0, n));
    if (_ply < n) _verifyTactic(_ply); // лениво, только для показанного хода
    _speakCurrent();
  }

  void _goCritical(bool forward) {
    final crit = _result!.moves.where((m) => isCriticalClass(m.cls)).toList();
    if (forward) {
      final next = crit.where((m) => m.ply > _ply);
      if (next.isNotEmpty) _go(next.first.ply);
    } else {
      final prev = crit.where((m) => m.ply < _ply);
      if (prev.isNotEmpty) _go(prev.last.ply);
    }
  }

  @override
  Widget build(BuildContext context) {
    final g = widget.game;
    return Scaffold(
      appBar: AppBar(
        title: Text('Анализ: vs ${g.opponent}'),
        actions: [
          if (_result != null && _hasClocks)
            IconButton(
              tooltip: 'Анализ времени',
              icon: const Icon(Icons.timer_rounded),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => TimeAnalysisScreen(game: g, analysis: _result)),
              ),
            ),
        ],
      ),
      body: _error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(20), child: Text(_error!)))
          : _result == null
              ? Center(
                  child: ChessLoader(
                    label: 'Stockfish анализирует… ${(_progress * 100).round()}%',
                    progress: _progress,
                  ),
                )
              : Focus(
                  autofocus: true,
                  onKeyEvent: (node, event) {
                    if (event is KeyDownEvent || event is KeyRepeatEvent) {
                      if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
                        _go(_ply - 1);
                        return KeyEventResult.handled;
                      }
                      if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
                        _go(_ply + 1);
                        return KeyEventResult.handled;
                      }
                    }
                    return KeyEventResult.ignored;
                  },
                  child: _buildResult(_result!),
                ),
    );
  }

  Widget _buildBoardSection(GameAnalysis a) {
    final n = a.moves.length;
    final atEnd = _ply >= n;
    final cur = atEnd ? null : a.moves[_ply]; // ход, который будет сыгран из этой позиции
    final prev = _ply > 0 ? a.moves[_ply - 1] : null; // ход, который привёл к позиции

    final arrows = <BoardArrow>[];
    if (_showArrows && cur != null) {
      final isBad = isCriticalClass(cur.cls);
      final playedUci = cur.playedFrom + cur.playedTo;
      if (isBad && playedUci.length == 4) {
        arrows.add(BoardArrow(playedUci, Colors.redAccent));
      }
      if (cur.bestUci.isNotEmpty) {
        arrows.add(BoardArrow(cur.bestUci, Colors.lightBlueAccent));
      }
      // Pro: стрелки тактики. Доска показывает позицию ДО хода, поэтому рисуем только «упущенное»
      // (там ключевой ход и цели стоят на этой доске); для «позволенного» поля относятся к позиции после хода.
      final te = proAccess.isPro ? _tactics?.explain(cur.ply) : null;
      if (te != null && te.finding.role == TacticRole.missed) {
        for (final ar in te.arrows) {
          arrows.add(BoardArrow(ar.uci, ar.key ? Colors.orangeAccent : Colors.yellowAccent));
        }
      }
    }

    final crit = a.moves.where((m) => isCriticalClass(m.cls)).toList();
    final hasPrevCrit = crit.any((m) => m.ply < _ply);
    final hasNextCrit = crit.any((m) => m.ply > _ply);

    return Column(children: [
      LayoutBuilder(builder: (context, constraints) {
        final board = Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: ChessBoardView(
              fen: a.fens[_ply],
              flipped: !widget.game.userIsWhite,
              lastFrom: prev?.playedFrom,
              lastTo: prev?.playedTo,
              arrows: arrows,
            ),
          ),
        );
        final coach = _coachPanel(cur);
        if (constraints.maxWidth >= 760) {
          return Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            Expanded(flex: 3, child: board),
            const SizedBox(width: 16),
            Expanded(flex: 2, child: coach),
          ]);
        }
        return Column(children: [board, const SizedBox(height: 12), coach]);
      }),
      const SizedBox(height: 8),
      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        IconButton(
            tooltip: 'Предыдущий критический момент',
            onPressed: hasPrevCrit ? () => _goCritical(false) : null,
            icon: const Icon(Icons.warning_amber_rounded)),
        IconButton(
            tooltip: 'В начало',
            onPressed: _ply > 0 ? () => _go(0) : null,
            icon: const Icon(Icons.first_page)),
        IconButton(
            tooltip: 'Назад',
            onPressed: _ply > 0 ? () => _go(_ply - 1) : null,
            icon: const Icon(Icons.chevron_left)),
        Text('$_ply / $n'),
        IconButton(
            tooltip: 'Вперёд',
            onPressed: _ply < n ? () => _go(_ply + 1) : null,
            icon: const Icon(Icons.chevron_right)),
        IconButton(
            tooltip: 'В конец',
            onPressed: _ply < n ? () => _go(n) : null,
            icon: const Icon(Icons.last_page)),
        IconButton(
            tooltip: 'Следующий критический момент',
            onPressed: hasNextCrit ? () => _goCritical(true) : null,
            icon: const Icon(Icons.warning_amber_rounded)),
      ]),
      SwitchListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: const Text('Показывать стрелки'),
        value: _showArrows,
        onChanged: (v) => setState(() => _showArrows = v),
      ),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('ДО ХОДА · ${_formatEval(a.evalsCp[_ply])}',
                style: const TextStyle(color: Colors.grey, fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            if (cur == null)
              const Text('Конец партии')
            else ...[
              Row(children: [
                Icon(Icons.circle, size: 12, color: _color(cur.cls)),
                const SizedBox(width: 8),
                Expanded(child: Text('${cur.label}${_mark(cur.cls)}  ·  ${moveClassName(cur.cls)}',
                    style: const TextStyle(fontWeight: FontWeight.bold))),
              ]),
              const SizedBox(height: 8),
              Text('ПОСЛЕ ХОДА · ${_formatEval(cur.evalAfterCp)}',
                  style: const TextStyle(color: Colors.grey, fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              Text(cur.explanation),
              if (_tacticBlock(cur) case final tb?) ...[
                const SizedBox(height: 8),
                tb,
              ],
              if (cur.bestSan.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text('Лучший ход Stockfish: ${cur.bestLabel}',
                    style: const TextStyle(fontWeight: FontWeight.w600)),
              ],
              if (trimLine(cur.bestLine, LevelDetail.of(levelForRating(widget.game.userRating)).linePlies).isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                    'Вариант: ${trimLine(cur.bestLine, LevelDetail.of(levelForRating(widget.game.userRating)).linePlies)}',
                    style: const TextStyle(color: Colors.lightBlueAccent)),
              ],
              const SizedBox(height: 4),
              Text(LevelDetail.of(levelForRating(widget.game.userRating)).lossText(cur.loss),
                  style: const TextStyle(color: Colors.grey, fontSize: 12)),
            ],
          ]),
        ),
      ),
    ]);
  }

  Widget _buildResult(GameAnalysis a) {
    final critical = a.moves.where((m) => isCriticalClass(m.cls)).toList();
    final tabs = const [
      (Icons.auto_awesome_rounded, 'Обзор'),
      (Icons.show_chart_rounded, 'График'),
      (Icons.forum_rounded, 'Комментарии'),
      (Icons.format_list_numbered_rounded, 'Ходы'),
    ];

    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 22),
            children: [
              _buildBoardSection(a),
              const SizedBox(height: 18),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 280),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                child: KeyedSubtree(
                  key: ValueKey(_analysisTab),
                  child: switch (_analysisTab) {
                    0 => _buildOverviewTab(a, critical),
                    1 => _buildGraphTab(a),
                    2 => _buildCommentsTab(a, critical),
                    _ => _buildMovesTab(a, critical),
                  },
                ),
              ),
            ],
          ),
        ),
        _GlassAnalysisBar(
          tabs: tabs,
          selectedIndex: _analysisTab,
          onSelected: (index) => setState(() => _analysisTab = index),
        ),
      ],
    );
  }

  Widget _buildOverviewTab(GameAnalysis a, List<MoveAnalysis> critical) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          Expanded(child: _accuracyGlass('Белые', a.accuracyWhite, Icons.circle, const Color(0xFFE8E8E8))),
          const SizedBox(width: 10),
          Expanded(child: _accuracyGlass('Чёрные', a.accuracyBlack, Icons.circle, const Color(0xFF8A929D))),
        ]),
        const SizedBox(height: 14),
        _GlassPanel(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const _PanelHeading(icon: Icons.insights_rounded, title: 'Ключевые моменты', subtitle: 'Самое важное в этой партии'),
            const SizedBox(height: 14),
            Row(children: [
              _MiniStat(value: '${critical.length}', label: 'Критических', color: const Color(0xFFFFB74D)),
              const SizedBox(width: 10),
              _MiniStat(value: '${a.moves.length}', label: 'Всего ходов', color: const Color(0xFF8CCBFF)),
              const SizedBox(width: 10),
              _MiniStat(value: '${((a.accuracyWhite + a.accuracyBlack) / 2).toStringAsFixed(0)}%', label: 'Средняя точность', color: const Color(0xFF6BB0FF)),
            ]),
            const SizedBox(height: 14),
            if (critical.isEmpty)
              const Text('Партия прошла без критических ошибок. Отличная работа!', style: TextStyle(color: Colors.white70, height: 1.4))
            else
              ...critical.take(3).map((m) => _criticalRow(m)),
            if (critical.length > 3)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => setState(() => _analysisTab = 2),
                  child: const Text('Все комментарии'),
                ),
              ),
          ]),
        ),
      ],
    );
  }

  Widget _buildGraphTab(GameAnalysis a) {
    final spots = [
      for (var i = 0; i < a.evalsCp.length; i++)
        FlSpot(i.toDouble(), (a.evalsCp[i] / 100).clamp(-10.0, 10.0)),
    ];
    return _GlassPanel(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const _PanelHeading(icon: Icons.show_chart_rounded, title: 'График преимущества', subtitle: 'Оценка Stockfish по ходу партии'),
        const SizedBox(height: 16),
        Row(children: [
          _LegendDot(color: const Color(0xFF6BB0FF), label: 'Преимущество белых'),
          const Spacer(),
          Text('Ход $_ply', style: const TextStyle(color: Colors.white60, fontSize: 12)),
        ]),
        const SizedBox(height: 8),
        SizedBox(
          height: 230,
          child: LineChart(LineChartData(
            minY: -10,
            maxY: 10,
            minX: 0,
            maxX: (spots.length - 1).clamp(1, 999999).toDouble(),
            gridData: FlGridData(
              show: true,
              drawVerticalLine: false,
              horizontalInterval: 5,
              getDrawingHorizontalLine: (_) => FlLine(color: Colors.white.withOpacity(0.08), strokeWidth: 1),
            ),
            borderData: FlBorderData(show: false),
            lineTouchData: LineTouchData(
              enabled: true,
              touchCallback: (event, response) {
                final touched = response?.lineBarSpots;
                final spot = (touched != null && touched.isNotEmpty) ? touched.first : null;
                if (spot != null && (event is FlTapUpEvent || event is FlPanUpdateEvent)) {
                  _go(spot.x.round());
                }
              },
              getTouchedSpotIndicator: (bar, indexes) => indexes.map((_) => TouchedSpotIndicatorData(
                FlLine(color: Colors.white54, strokeWidth: 1, dashArray: [4, 4]),
                FlDotData(show: true, getDotPainter: (spot, percent, bar, index) => FlDotCirclePainter(
                  radius: 5, color: const Color(0xFF8EC5FF), strokeWidth: 2, strokeColor: const Color(0xFF0B1426),
                )),
              )).toList(),
              touchTooltipData: LineTouchTooltipData(
                getTooltipColor: (_) => const Color(0xFF14233F),
                getTooltipItems: (spots) => spots.map((s) => LineTooltipItem(
                  '${s.y >= 0 ? '+' : ''}${s.y.toStringAsFixed(1)}',
                  const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
                )).toList(),
              ),
            ),
            titlesData: FlTitlesData(
              topTitles: const AxisTitles(),
              rightTitles: const AxisTitles(),
              bottomTitles: AxisTitles(sideTitles: SideTitles(
                showTitles: true, reservedSize: 24, interval: (spots.length / 5).ceilToDouble().clamp(1, 999999).toDouble(),
                getTitlesWidget: (value, meta) => Text(value.round().toString(), style: const TextStyle(color: Colors.white38, fontSize: 10)),
              )),
              leftTitles: AxisTitles(sideTitles: SideTitles(
                showTitles: true, reservedSize: 34, interval: 5,
                getTitlesWidget: (value, meta) => Text(value > 0 ? '+${value.toInt()}' : value.toInt().toString(), style: const TextStyle(color: Colors.white38, fontSize: 10)),
              )),
            ),
            extraLinesData: ExtraLinesData(horizontalLines: [
              HorizontalLine(y: 0, color: Colors.white24, strokeWidth: 1),
            ], verticalLines: [
              VerticalLine(x: _ply.toDouble(), color: const Color(0xFF8EC5FF), strokeWidth: 2, dashArray: [5, 4]),
            ]),
            lineBarsData: [
              LineChartBarData(
                spots: spots,
                isCurved: true,
                curveSmoothness: 0.18,
                barWidth: 3,
                gradient: const LinearGradient(colors: [Color(0xFF3F86E0), Color(0xFF8EC5FF)]),
                belowBarData: BarAreaData(show: true, gradient: LinearGradient(
                  begin: Alignment.topCenter, end: Alignment.bottomCenter,
                  colors: [const Color(0xFF6BB0FF).withOpacity(0.22), const Color(0xFF6BB0FF).withOpacity(0.01)],
                )),
                dotData: const FlDotData(show: false),
              ),
            ],
          )),
        ),
        const SizedBox(height: 8),
        const Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text('−10 · перевес чёрных', style: TextStyle(color: Colors.white38, fontSize: 10)),
          Text('+10 · перевес белых', style: TextStyle(color: Colors.white38, fontSize: 10)),
        ]),
        const SizedBox(height: 12),
        Text('Нажми на график, чтобы перейти к соответствующему ходу.', style: TextStyle(color: Colors.white.withOpacity(0.58), fontSize: 12)),
      ]),
    );
  }

  Widget _buildCommentsTab(GameAnalysis a, List<MoveAnalysis> critical) {
    final items = critical.isEmpty ? a.moves : critical;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _GlassPanel(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const _PanelHeading(icon: Icons.forum_rounded, title: 'Комментарии тренера', subtitle: 'Разбор важных решений по ходу партии'),
          const SizedBox(height: 14),
          Row(children: [
            Container(
              width: 42, height: 42,
              decoration: BoxDecoration(shape: BoxShape.circle, color: const Color(0xFF8EC5FF).withOpacity(0.14), border: Border.all(color: const Color(0xFF8EC5FF).withOpacity(0.45))),
              child: const Icon(Icons.person_rounded, color: Color(0xFF8EC5FF), size: 25),
            ),
            const SizedBox(width: 10),
            const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('CHESS COACH', style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: 1, fontSize: 11)),
              SizedBox(height: 2),
              Text('Персональный разбор', style: TextStyle(color: Colors.white54, fontSize: 11)),
            ])),
            IconButton(
              tooltip: 'Озвучить текущий комментарий',
              onPressed: _result == null || _ply >= _result!.moves.length ? null : _speakCurrent,
              icon: const Icon(Icons.volume_up_rounded, color: Color(0xFF8EC5FF)),
            ),
          ]),
        ]),
      ),
      const SizedBox(height: 12),
      if (items.isEmpty)
        const _GlassPanel(child: Text('Пока нет комментариев. Партия сыграна очень аккуратно!', style: TextStyle(color: Colors.white70)))
      else
        ...items.map((m) => Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _CommentCard(
            move: m,
            color: _color(m.cls),
            mark: _mark(m.cls),
            comment: _coachComment(m, tactic: m.ply != _ply),
            selected: m.ply == _ply,
            onTap: () => _go(m.ply),
            onSpeak: () async { _go(m.ply); await Future<void>.delayed(const Duration(milliseconds: 120)); await _speakCurrent(); },
          ),
        )),
    ]);
  }

  Widget _buildMovesTab(GameAnalysis a, List<MoveAnalysis> critical) {
    return _GlassPanel(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const _PanelHeading(icon: Icons.format_list_numbered_rounded, title: 'Все ходы', subtitle: 'Выбери ход, чтобы посмотреть позицию'),
        const SizedBox(height: 14),
        Wrap(spacing: 7, runSpacing: 8, children: [
          for (final m in a.moves)
            InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => _go(m.ply),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: m.ply == _ply ? _color(m.cls).withOpacity(0.24) : Colors.white.withOpacity(0.045),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: m.ply == _ply ? _color(m.cls) : Colors.white.withOpacity(0.08)),
                ),
                child: Text('${m.label}${_mark(m.cls)}', style: TextStyle(color: _color(m.cls), fontWeight: FontWeight.w700, fontSize: 12)),
              ),
            ),
        ]),
        const SizedBox(height: 18),
        const Divider(color: Colors.white12),
        Text('Критические моменты · ${critical.length}', style: const TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        if (critical.isEmpty) const Text('Ошибок не обнаружено 👏', style: TextStyle(color: Colors.white60)),
        for (final m in critical) _criticalRow(m),
      ]),
    );
  }

  Widget _criticalRow(MoveAnalysis m) => InkWell(
    onTap: () => _go(m.ply),
    borderRadius: BorderRadius.circular(12),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(children: [
        Container(width: 8, height: 8, decoration: BoxDecoration(color: _color(m.cls), shape: BoxShape.circle, boxShadow: [BoxShadow(color: _color(m.cls).withOpacity(0.45), blurRadius: 8)])),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${m.label}${_mark(m.cls)} · ${moveClassName(m.cls)}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
          Text(m.bestSan.isEmpty ? 'Потеря ${m.loss.toStringAsFixed(0)}%' : 'Лучше было ${m.bestSan} · потеря ${m.loss.toStringAsFixed(0)}%', style: const TextStyle(color: Colors.white54, fontSize: 11)),
        ])),
        const Icon(Icons.chevron_right_rounded, color: Colors.white38, size: 18),
      ]),
    ),
  );

  Widget _accuracyGlass(String label, double value, IconData icon, Color color) => _GlassPanel(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
    child: Row(children: [
      Icon(icon, size: 12, color: color),
      const SizedBox(width: 8),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: const TextStyle(color: Colors.white60, fontSize: 11)),
        const SizedBox(height: 3),
        Text('${value.toStringAsFixed(1)}%', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, letterSpacing: -0.5)),
      ])),
    ]),
  );

  Widget _accuracyBox(String title, double acc) => Column(children: [
        Text(title),
        Text('${acc.toStringAsFixed(1)}%',
            style: const TextStyle(fontSize: 28, fontWeight: FontWeight.bold)),
        const Text('точность', style: TextStyle(color: Colors.grey)),
      ]);
}
// ---------------- Стеклянные элементы нижней панели ----------------

class _GlassAnalysisBar extends StatelessWidget {
  final List<(IconData, String)> tabs;
  final int selectedIndex;
  final ValueChanged<int> onSelected;
  const _GlassAnalysisBar({required this.tabs, required this.selectedIndex, required this.onSelected});

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
    child: BackdropFilter(
      filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 10, 10, 12),
        decoration: BoxDecoration(
          color: const Color(0xE80B1220),
          border: Border(top: BorderSide(color: Colors.white.withOpacity(0.15))),
          boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.24), blurRadius: 24, offset: const Offset(0, -8))],
        ),
        child: SafeArea(
          top: false,
          child: Row(children: [
            for (var i = 0; i < tabs.length; i++)
              Expanded(child: _GlassTab(
                icon: tabs[i].$1,
                label: tabs[i].$2,
                selected: selectedIndex == i,
                onTap: () => onSelected(i),
              )),
          ]),
        ),
      ),
    ),
  );
}

class _GlassTab extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _GlassTab({required this.icon, required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: onTap,
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      margin: const EdgeInsets.symmetric(horizontal: 3),
      padding: const EdgeInsets.symmetric(vertical: 9),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(17),
        gradient: selected ? LinearGradient(
          begin: Alignment.topLeft, end: Alignment.bottomRight,
          colors: [const Color(0xFF8EC5FF).withOpacity(0.24), const Color(0xFF4A97F5).withOpacity(0.10)],
        ) : null,
        border: Border.all(color: selected ? const Color(0xFF8EC5FF).withOpacity(0.30) : Colors.transparent),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 20, color: selected ? const Color(0xFF8EC5FF) : Colors.white54),
        const SizedBox(height: 4),
        Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 10, fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
            color: selected ? const Color(0xFFDCEBFF) : Colors.white54)),
      ]),
    ),
  );
}

class _GlassPanel extends StatelessWidget {
  final Widget child;
  final EdgeInsets padding;
  const _GlassPanel({required this.child, this.padding = const EdgeInsets.all(16)});

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(22),
    child: BackdropFilter(
      filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
      child: Container(
        padding: padding,
        decoration: BoxDecoration(
          gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
            colors: [Colors.white.withOpacity(0.105), Colors.white.withOpacity(0.035)]),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: Colors.white.withOpacity(0.12)),
          boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.12), blurRadius: 18, offset: const Offset(0, 8))],
        ),
        child: child,
      ),
    ),
  );
}

class _PanelHeading extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  const _PanelHeading({required this.icon, required this.title, required this.subtitle});

  @override
  Widget build(BuildContext context) => Row(children: [
    Container(width: 38, height: 38, decoration: BoxDecoration(
      color: const Color(0xFF8EC5FF).withOpacity(0.12), borderRadius: BorderRadius.circular(13),
      border: Border.all(color: const Color(0xFF8EC5FF).withOpacity(0.18))),
      child: Icon(icon, color: const Color(0xFF8EC5FF), size: 20)),
    const SizedBox(width: 11),
    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800, letterSpacing: -0.2)),
      const SizedBox(height: 2),
      Text(subtitle, style: const TextStyle(color: Colors.white54, fontSize: 11)),
    ])),
  ]);
}

class _MiniStat extends StatelessWidget {
  final String value;
  final String label;
  final Color color;
  const _MiniStat({required this.value, required this.label, required this.color});

  @override
  Widget build(BuildContext context) => Expanded(child: Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 11),
    decoration: BoxDecoration(color: Colors.white.withOpacity(0.045), borderRadius: BorderRadius.circular(14), border: Border.all(color: Colors.white.withOpacity(0.06))),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(value, style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: color)),
      const SizedBox(height: 3),
      Text(label, maxLines: 2, style: const TextStyle(fontSize: 9, color: Colors.white54, height: 1.2)),
    ]),
  ));
}

class _LegendDot extends StatelessWidget {
  final Color color;
  final String label;
  const _LegendDot({required this.color, required this.label});
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
    Container(width: 7, height: 7, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
    const SizedBox(width: 6),
    Text(label, style: const TextStyle(color: Colors.white60, fontSize: 10)),
  ]);
}

class _CommentCard extends StatelessWidget {
  final MoveAnalysis move;
  final Color color;
  final String mark;
  final String comment;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onSpeak;
  const _CommentCard({required this.move, required this.color, required this.mark, required this.comment, required this.selected, required this.onTap, required this.onSpeak});

  @override
  Widget build(BuildContext context) => _GlassPanel(
    padding: EdgeInsets.zero,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(width: 34, height: 34, decoration: BoxDecoration(color: color.withOpacity(0.14), shape: BoxShape.circle, border: Border.all(color: color.withOpacity(0.45))),
              child: Icon(Icons.person_rounded, color: color, size: 19)),
            const SizedBox(width: 9),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${move.label}${mark}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
              Text(moveClassName(move.cls), style: TextStyle(color: color, fontSize: 10, fontWeight: FontWeight.w700)),
            ])),
            IconButton(onPressed: onSpeak, visualDensity: VisualDensity.compact, icon: const Icon(Icons.volume_up_rounded, color: Color(0xFF8EC5FF), size: 20)),
            if (selected) const Icon(Icons.radio_button_checked_rounded, color: Color(0xFF8EC5FF), size: 17),
          ]),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: Colors.black.withOpacity(0.13), borderRadius: BorderRadius.circular(14), border: Border(left: BorderSide(color: color, width: 3))),
            child: Text(comment, style: TextStyle(color: Colors.white.withOpacity(0.88), height: 1.42, fontSize: 12)),
          ),
          if (move.bestSan.isNotEmpty) ...[
            const SizedBox(height: 9),
            Row(children: [const Icon(Icons.lightbulb_outline_rounded, size: 15, color: Color(0xFF8EC5FF)), const SizedBox(width: 6),
              Expanded(child: Text('Лучше: ${move.bestSan}', style: const TextStyle(color: Color(0xFF8EC5FF), fontSize: 11, fontWeight: FontWeight.w600))) ]),
          ],
        ]),
      ),
    ),
  );
}
