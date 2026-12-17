// lib/scout.dart
//
// Подготовка к сопернику: по последним партиям чужого ника показывает, что он играет,
// где у него слабости и что играть против него.
//
// Всё здесь считается С ТОЧКИ ЗРЕНИЯ ИЗУЧАЕМОГО ИГРОКА: GameInfo.userIsWhite и GameInfo.outcome
// относятся к нему (GameInfo.fromJson получает его ник как «user»).
//
// Что работает без движка (быстро, бесплатно): результаты, дебюты, дерево линий, рекомендации,
// ловушки, время на часах. Что требует разбора его партий движком: ошибки по темам и фазам,
// упущенные выигрыши (scoutEngineInsights). Разбор идёт в отдельном хранилище в памяти и не
// попадает ни в ваш профиль слабостей, ни в тренировку.

import 'dart:math' as math;

import 'analyzer.dart' show MoveClass;
import 'chesscom_api.dart';
import 'mistake_event.dart';
import 'openings.dart';
import 'stats.dart';
import 'time_analysis.dart';

// ---------------------------------------------------------------- пороги

/// Сколько полуходов от начала партии держим в дереве линий.
const int kScoutTreePlies = 12;

/// Сколько полуходов в одной рекомендованной линии (максимум).
const int kScoutPrepPlies = 10;

/// Линию или ход считаем надёжными, если за ними стоит хотя бы столько партий.
const int kScoutMinLineGames = 2;

/// Минимум разобранных партий, чтобы говорить о его ошибках.
const int kScoutMinAnalyzed = 5;

/// Сколько последних партий соперника берём в изучение.
const int kScoutMaxGames = 80;

String _pl(int n, String one, String few, String many) {
  final m10 = n % 10, m100 = n % 100;
  if (m10 == 1 && m100 != 11) return one;
  if (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14)) return few;
  return many;
}

String _pct(double share) => '${(share * 100).round()}%';

// ---------------------------------------------------------------- дерево линий

/// Узел дерева ходов. Счётчики — результаты изучаемого игрока в партиях, прошедших через узел.
class LineNode {
  final String san;
  final int ply; // номер полухода (0-based) этого хода; у корня -1
  int games = 0, wins = 0, draws = 0, losses = 0;
  final Map<String, LineNode> kids = {};

  LineNode(this.san, this.ply);

  /// Очки изучаемого игрока в долях (победа 1, ничья 0,5).
  double get score => games == 0 ? 0 : (wins + 0.5 * draws) / games;

  List<LineNode> get sortedKids => kids.values.toList()
    ..sort((a, b) => b.games != a.games ? b.games.compareTo(a.games) : a.san.compareTo(b.san));

  void _add(String outcome) {
    games++;
    if (outcome == 'win') {
      wins++;
    } else if (outcome == 'draw') {
      draws++;
    } else {
      losses++;
    }
  }

  /// «1.e4» для хода белых, «1...c5» для хода чёрных.
  String get label => ply < 0 ? '' : (ply.isEven ? '${ply ~/ 2 + 1}.$san' : '${ply ~/ 2 + 1}...$san');
}

String _cleanSan(String s) => s.replaceAll(RegExp(r'[!?]'), '');

/// Дерево ходов в партиях, где изучаемый игрок играл [hisWhite] цветом.
LineNode buildLineTree(List<GameInfo> games, {required bool hisWhite, int maxPly = kScoutTreePlies}) {
  final root = LineNode('', -1);
  for (final g in games) {
    if (g.userIsWhite != hisWhite) continue;
    final sans = pgnToSans(g.pgn);
    var node = root;
    node._add(g.outcome);
    for (var i = 0; i < sans.length && i < maxPly; i++) {
      final s = _cleanSan(sans[i]);
      node = node.kids.putIfAbsent(s, () => LineNode(s, i));
      node._add(g.outcome);
    }
  }
  return root;
}

/// Ходы, из которых лучше выбирать мне, по убыванию пользы: у кого против него результат лучше
/// (его очков меньше). Приоритет у ходов с достаточным числом партий.
List<LineNode> bestForMe(List<LineNode> kids) {
  final reliable = kids.where((k) => k.games >= kScoutMinLineGames).toList();
  final pool = reliable.isEmpty ? [...kids] : reliable;
  pool.sort((a, b) {
    final c = a.score.compareTo(b.score);
    return c != 0 ? c : b.games.compareTo(a.games);
  });
  return pool;
}

/// Одна рекомендованная линия дебюта.
class PrepLine {
  final List<LineNode> path;
  const PrepLine(this.path);

  LineNode get last => path.last;

  /// Партий изучаемого игрока, дошедших до конца линии, и его результат в них.
  int get games => last.games;
  double get hisScore => last.score;

  /// «1.e4 c5 2.Nf3 d6».
  String get text {
    final b = StringBuffer();
    for (var i = 0; i < path.length; i++) {
      final n = path[i];
      if (n.ply.isEven) {
        b.write('${n.ply ~/ 2 + 1}.${n.san}');
      } else {
        b.write(i == 0 ? '${n.ply ~/ 2 + 1}...${n.san}' : n.san);
      }
      if (i < path.length - 1) b.write(' ');
    }
    return b.toString();
  }
}

/// Линии, по которым стоит готовиться.
/// Его ходы берём самые частые, а свои ходы выбираем по тому, что реально приносило очки против него.
/// Линия останавливается там, где данных мало (меньше [kScoutMinLineGames] партий).
List<PrepLine> buildPrep(
  LineNode root, {
  required bool hisWhite,
  int maxPlies = kScoutPrepPlies,
  int branches = 2,
}) {
  var starts = root.sortedKids;
  if (starts.isEmpty) return const [];
  final reliable = starts.where((k) => k.games >= kScoutMinLineGames).toList();
  if (reliable.isEmpty) return const [];
  // первый ход мой, когда он чёрными: берём то, что лучше всего работало против него
  starts = hisWhite ? reliable : bestForMe(reliable);

  final out = <PrepLine>[];
  for (final s in starts.take(branches)) {
    final path = <LineNode>[s];
    var node = s;
    while (path.length < maxPlies && node.kids.isNotEmpty) {
      final nextPly = node.ply + 1;
      final hisMove = nextPly.isEven == hisWhite;
      final kids = node.sortedKids;
      final next = hisMove ? kids.first : bestForMe(kids).first;
      if (next.games < kScoutMinLineGames) break;
      path.add(next);
      node = next;
    }
    out.add(PrepLine(path));
  }
  return out;
}

// ---------------------------------------------------------------- выводы

class ScoutInsight {
  final String title;
  final String text;
  final String advice; // как этим воспользоваться
  final double weight; // для порядка: больше = важнее
  final bool fromEngine; // построен по разбору движком

  const ScoutInsight(this.title, this.text, this.advice, this.weight, {this.fromEngine = false});
}

const _motifTitle = <MistakeMotif, (String, String)>{
  MistakeMotif.hangingPiece: (
    'Оставляет фигуры без защиты',
    'Создавай несколько угроз сразу и атакуй незащищённые фигуры; он часто не замечает, что фигура осталась под боем.',
  ),
  MistakeMotif.fork: (
    'Пропускает вилки',
    'Ищи позиции, где конь или пешка могут напасть сразу на две фигуры: он плохо видит такие удары.',
  ),
  MistakeMotif.pin: (
    'Плохо играет против связок',
    'Связывай его фигуры и усиливай давление на связанную фигуру.',
  ),
  MistakeMotif.skewer: (
    'Пропускает сквозные удары',
    'Следи за линиями ладьи и слона: он плохо замечает сквозные удары.',
  ),
  MistakeMotif.discoveredAttack: (
    'Пропускает вскрытые нападения',
    'Ищи ходы, которыми открывается линия слона, ладьи или ферзя: он плохо замечает вскрытые нападения и шахи.',
  ),
  MistakeMotif.missedTactic: (
    'Упускает тактику',
    'Если у тебя есть выгодный размен или удар, он часто его не предотвращает. Играй на тактику.',
  ),
  MistakeMotif.backRank: (
    'Уязвим на последней горизонтали',
    'Ищи размены ладей и угрозы мата на первой горизонтали: у него часто нет форточки для короля.',
  ),
  MistakeMotif.endgameTechnique: (
    'Слабая техника в эндшпиле',
    'Упрощай позицию и переходи в эндшпиль: именно там он ошибается.',
  ),
};

const _phaseNames = ['дебюте', 'миттельшпиле', 'эндшпиле'];
const _phaseAdvice = [
  'Выбирай острые или малознакомые линии: в дебюте он ошибается чаще всего.',
  'Усложняй позицию в миттельшпиле: не спеши размениваться, ему труднее всего в сложных позициях.',
  'Упрощай и переходи в эндшпиль: в нём он теряет больше всего.',
];

/// Ошибки изучаемого игрока по разбору его партий. Нужно минимум [kScoutMinAnalyzed] разобранных.
List<ScoutInsight> scoutEngineInsights(List<(GameInfo, GameSummary)> rows) {
  if (rows.length < kScoutMinAnalyzed) return const [];
  final out = <ScoutInsight>[];
  final n = rows.length;
  final events = [for (final r in rows) ...r.$2.events];

  // 1. темы ошибок (только ошибки и зевки: у неточностей тема слишком шумная)
  final big = events.where((e) => e.cls >= MoveClass.mistake.index && e.motif != MistakeMotif.unknown && e.motif != MistakeMotif.kingSafety).toList();
  if (big.length >= 6) {
    final counts = <MistakeMotif, int>{};
    for (final e in big) {
      counts[e.motif] = (counts[e.motif] ?? 0) + 1;
    }
    final top = counts.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final m = top.first;
    final share = m.value / big.length;
    final info = _motifTitle[m.key];
    if (info != null && m.value >= 4 && share >= 0.3) {
      out.add(ScoutInsight(
        info.$1,
        '${m.value} из ${big.length} его серьёзных ошибок (${_pct(share)}) связаны с этой темой, в $n ${_pl(n, 'разобранной партии', 'разобранных партиях', 'разобранных партиях')}.',
        info.$2,
        70 + share * 20,
        fromEngine: true,
      ));
    }
  }

  // 2. зевки
  final blunders = rows.fold<int>(0, (a, r) => a + r.$2.blunders);
  if (blunders >= 6 && blunders / n >= 1.2) {
    out.add(ScoutInsight(
      'Часто зевает',
      '$blunders ${_pl(blunders, 'грубая ошибка', 'грубые ошибки', 'грубых ошибок')} в $n ${_pl(n, 'партии', 'партиях', 'партиях')} (${(blunders / n).toStringAsFixed(1).replaceAll('.', ',')} за партию).',
      'Не бойся играть в обострение и ставить простые угрозы: рано или поздно он ошибается.',
      60 + math.min(20, blunders / n * 5),
      fromEngine: true,
    ));
  }

  // 3. фаза партии, где ошибок больше всего (на ход, с поправкой на длину фазы)
  final errs = [0, 0, 0];
  final expo = [0, 0, 0];
  for (final r in rows) {
    final s = r.$2;
    for (var i = 0; i < 3 && i < s.phaseErrors.length; i++) {
      errs[i] += s.phaseErrors[i];
    }
    expo[0] += math.min(10, s.moves);
    expo[1] += math.max(0, math.min(20, s.moves - 10));
    expo[2] += math.max(0, s.moves - 30);
  }
  final totalErr = errs[0] + errs[1] + errs[2];
  final totalExpo = expo[0] + expo[1] + expo[2];
  if (totalErr >= 12 && totalExpo > 0) {
    final overall = totalErr / totalExpo;
    var worst = -1;
    var worstRatio = 1.4;
    for (var i = 0; i < 3; i++) {
      if (expo[i] < 40 || errs[i] < 8) continue;
      final ratio = (errs[i] / expo[i]) / overall;
      if (ratio >= worstRatio) {
        worstRatio = ratio;
        worst = i;
      }
    }
    if (worst >= 0) {
      out.add(ScoutInsight(
        'Больше всего ошибается в ${_phaseNames[worst]}',
        'В ${_phaseNames[worst]} он ошибается в ${_pct(errs[worst] / expo[worst])} ходов при ${_pct(overall)} в среднем по партии.',
        _phaseAdvice[worst],
        55 + math.min(20, (worstRatio - 1) * 20),
        fromEngine: true,
      ));
    }
  }

  // 4. выигранные позиции, которые он не доводит
  final winning = rows.where((r) => r.$2.wasWinning).toList();
  if (winning.length >= 4) {
    final converted = winning.where((r) => r.$2.resultConverted).length;
    final rate = converted / winning.length;
    if (rate <= 0.6) {
      out.add(ScoutInsight(
        'Упускает выигранные позиции',
        'Из ${winning.length} ${_pl(winning.length, 'партии', 'партий', 'партий')}, где у него был перевес, он выиграл только $converted (${_pct(rate)}).',
        'Не сдавайся в трудной позиции: усложняй игру и держись, он часто не добивает.',
        65 + (1 - rate) * 15,
        fromEngine: true,
      ));
    }
  }
  out.sort((a, b) => b.weight.compareTo(a.weight));
  return out;
}

// ---------------------------------------------------------------- отчёт

class ScoutReport {
  final int games;
  final int wins, draws, losses;

  /// Последний известный рейтинг по контролю времени (bullet / blitz / rapid) и число партий.
  final Map<String, int> ratings;
  final Map<String, int> byClass;

  /// Очки (0..1) и число партий белыми и чёрными; null, если партий нет.
  final double? scoreWhite, scoreBlack;
  final int gamesWhite, gamesBlack;

  final bool hisWhite; // каким цветом он будет играть против меня
  final List<OpeningStat> openings; // его дебюты за этот цвет, по числу партий
  final LineNode tree;
  final List<PrepLine> prep;
  final List<TrapHit> traps;
  final List<ScoutInsight> insights; // без движка
  final int clocksGames; // партий с часами
  final int analyzedGames; // партий, разобранных движком

  const ScoutReport({
    required this.games,
    required this.wins,
    required this.draws,
    required this.losses,
    required this.ratings,
    required this.byClass,
    required this.scoreWhite,
    required this.scoreBlack,
    required this.gamesWhite,
    required this.gamesBlack,
    required this.hisWhite,
    required this.openings,
    required this.tree,
    required this.prep,
    required this.traps,
    required this.insights,
    required this.clocksGames,
    required this.analyzedGames,
  });

  double get score => games == 0 ? 0 : (wins + 0.5 * draws) / games;

  /// Партии за выбранный им цвет (по ним построены дерево и дебюты).
  int get gamesAsHisColor => hisWhite ? gamesWhite : gamesBlack;

  /// [engineRows] — его партии, уже разобранные движком (может быть пусто).
  factory ScoutReport.build(
    List<GameInfo> games, {
    required bool iPlayWhite,
    List<(GameInfo, GameSummary)> engineRows = const [],
    required AnalysisStore store,
  }) {
    final hisWhite = !iPlayWhite;
    var w = 0, d = 0, l = 0;
    var gw = 0, gb = 0;
    var pw = 0.0, pb = 0.0;
    final ratings = <String, int>{};
    final byClass = <String, int>{};
    // games приходят от новых к старым: первый рейтинг по контролю самый свежий
    for (final g in games) {
      final pts = g.outcome == 'win' ? 1.0 : (g.outcome == 'draw' ? 0.5 : 0.0);
      if (g.outcome == 'win') {
        w++;
      } else if (g.outcome == 'draw') {
        d++;
      } else {
        l++;
      }
      if (g.userIsWhite) {
        gw++;
        pw += pts;
      } else {
        gb++;
        pb += pts;
      }
      byClass[g.timeClass] = (byClass[g.timeClass] ?? 0) + 1;
      final r = g.userRating;
      if (r != null) ratings.putIfAbsent(g.timeClass, () => r);
    }

    final tree = buildLineTree(games, hisWhite: hisWhite);
    final prep = buildPrep(tree, hisWhite: hisWhite);
    final openingsReport = OpeningsReport.build(games, store, white: hisWhite);

    // время на часах
    final gts = <GameTime>[];
    var timed = 0;
    for (final g in games) {
      if (g.timeClass == 'daily') continue;
      timed++;
      final gt = GameTime.build(g);
      if (gt != null) gts.add(gt);
    }
    final tp = TimeProfile.build(gts, totalGames: timed);

    final insights = <ScoutInsight>[
      ..._timeInsights(tp),
      ..._openingInsights(openingsReport, hisWhite),
      ..._resultInsights(games, gw, gb, pw, pb),
      if (engineRows.length >= kScoutMinAnalyzed) ...scoutEngineInsights(engineRows),
    ]..sort((a, b) => b.weight.compareTo(a.weight));

    return ScoutReport(
      games: games.length,
      wins: w,
      draws: d,
      losses: l,
      ratings: ratings,
      byClass: byClass,
      scoreWhite: gw == 0 ? null : pw / gw,
      scoreBlack: gb == 0 ? null : pb / gb,
      gamesWhite: gw,
      gamesBlack: gb,
      hisWhite: hisWhite,
      openings: openingsReport.families,
      tree: tree,
      prep: prep,
      traps: openingsReport.traps,
      insights: insights,
      clocksGames: tp.withClocks,
      analyzedGames: engineRows.length,
    );
  }

  /// Короткий план на партию: дебют, главные слабости, ловушки.
  List<String> get plan {
    final out = <String>[];
    if (prep.isNotEmpty) {
      final p = prep.first;
      out.add(hisWhite
          ? 'Дебют: готовься к ${p.text}. В этой линии он набрал ${_pct(p.hisScore)} в ${p.games} ${_pl(p.games, 'партии', 'партиях', 'партиях')}.'
          : 'Дебют: против него лучше всего работало ${p.text}: в ${p.games} ${_pl(p.games, 'партии', 'партиях', 'партиях')} он набрал ${_pct(p.hisScore)}.');
    }
    for (final i in insights.take(2)) {
      out.add('${i.title}. ${i.advice}');
    }
    final fell = traps.where((t) => t.userFell).toList();
    if (fell.isNotEmpty) {
      out.add('Он попадался в ловушку «${fell.first.trap.name}»: ${fell.first.trap.desc}');
    }
    return out;
  }
}

// ---------------------------------------------------------------- выводы без движка

List<ScoutInsight> _timeInsights(TimeProfile p) {
  if (p.withClocks < 8) return const [];
  final out = <ScoutInsight>[];
  final share = p.troubleGames / p.withClocks;
  final lost = p.lostOnTime;
  if (share >= 0.3 || lost >= 2) {
    final parts = <String>[];
    if (share >= 0.3) {
      parts.add(
          'Цейтнот был в ${p.troubleGames} из ${p.withClocks} партий (${_pct(share)})${p.medianTroubleMove == null ? '' : ', обычно с ${p.medianTroubleMove!.round()}-го хода'}.');
    }
    if (lost >= 1) {
      parts.add('По времени проиграно $lost ${_pl(lost, 'партия', 'партии', 'партий')}.');
    }
    out.add(ScoutInsight(
      'Попадает в цейтнот',
      parts.join(' '),
      'Играй на время: создавай задачи, над которыми нужно думать, не спеши разменивать фигуры и затягивай сложные позиции.',
      75 + math.min(15, share * 20),
    ));
  }
  return out;
}

List<ScoutInsight> _openingInsights(OpeningsReport r, bool hisWhite) {
  final out = <ScoutInsight>[];
  final total = r.families.fold<int>(0, (a, o) => a + o.games);
  if (total < 8 || r.families.isEmpty) return out;
  final top = r.families.first;
  final share = top.games / total;
  final side = hisWhite ? 'белыми' : 'чёрными';
  final name = top.ru ?? top.name;
  if (share >= 0.5) {
    if (top.games >= 5 && top.score <= 0.45) {
      out.add(ScoutInsight(
        'Любимый дебют ему не помогает',
        'Играя $side, он в ${_pct(share)} партий выбирает «$name», но набирает в нём только ${_pct(top.score)}.',
        'Веди партию в эту систему: он её знает, но результата она ему не даёт.',
        62,
      ));
    } else {
      out.add(ScoutInsight(
        'Предсказуемый дебют',
        'Играя $side, он в ${_pct(share)} партий (${top.games} из $total) выбирает «$name» и набирает в нём ${_pct(top.score)}.',
        'Подготовь конкретную линию против «$name»: шансы, что он снова её сыграет, высоки.',
        58,
      ));
    }
  }
  return out;
}

List<ScoutInsight> _resultInsights(List<GameInfo> games, int gw, int gb, double pw, double pb) {
  final out = <ScoutInsight>[];

  // быстрые поражения (до 20-го хода)
  final losses = games.where((g) => g.outcome == 'loss').toList();
  if (losses.length >= 4) {
    final quick = losses.where((g) => pgnToSans(g.pgn).length <= 40).length;
    if (quick / losses.length >= 0.4 && quick >= 3) {
      out.add(ScoutInsight(
        'Быстро проигрывает',
        '$quick из ${losses.length} его поражений закончились до 20-го хода.',
        'Играй острее и ищи тактику с первых ходов: он часто теряет партию уже в дебюте.',
        66,
      ));
    }
  }

  // разница между цветами
  if (gw >= 8 && gb >= 8) {
    final sw = pw / gw, sb = pb / gb;
    if ((sw - sb).abs() >= 0.2) {
      final weaker = sw < sb ? 'белыми' : 'чёрными';
      out.add(ScoutInsight(
        'Хуже играет $weaker',
        'Белыми он набирает ${_pct(sw)}, чёрными ${_pct(sb)}.',
        'Если есть выбор цвета, это тот случай, когда он играет слабее.',
        45,
      ));
    }
  }
  return out;
}
