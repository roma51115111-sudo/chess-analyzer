// lib/time_analysis.dart
//
// Анализ времени по часам из PGN ([%clk]).
//   * GameTime      — время по каждому ходу одной партии + выводы по ней;
//   * TimeProfile   — те же закономерности по многим партиям.
//
// Часы считаются НЕ из разбора движка: время по ходам берётся из PGN, поэтому анализ времени
// работает для любой загруженной партии. Разбор (если он есть) добавляет только связь со
// сделанными ошибками: «быстрые ходы ошибочны чаще?», «ошибки после долгих раздумий?».
//
// Пороги вынесены в константы наверху, чтобы их было легко подкрутить.

import 'dart:math' as math;

import 'analyzer.dart';
import 'chesscom_api.dart';
import 'mistake_event.dart';
import 'stats.dart' show GameSummary;

// ---------------------------------------------------------------- пороги

/// «Торопливый» ход: потрачено не больше этого времени, хотя на часах ещё много.
const double kHurrySec = 2.0;

/// ... «много» = остаток не меньше этой доли базового времени партии.
const double kHurryMinClockShare = 0.30;

/// Для пули быстрые ходы норма, поэтому «торопливость» считается только от этого контроля.
const int kHurryMinBaseSec = 180;

/// Первые ходы часто играются по теории: до этого хода «торопливость» не считается.
const int kHurryFromMoveNo = 6;

/// «Долгое раздумье»: ход занял не меньше этой доли базового времени ...
const double kThinkShareOfBase = 0.08;

/// ... и не меньше этого числа секунд.
const double kThinkMinSec = 20;

// ---------------------------------------------------------------- вспомогательное

final _clkExactRe = RegExp(r'\[%clk\s+(\d+):(\d{1,2}):(\d{1,2})(?:\.(\d+))?\]');

/// Как pgnToClocks, но с десятыми долями секунды (нужно, чтобы отличать 0,4 с от 1,4 с).
/// Длина списка совпадает с pgnToSans(pgn); где часов нет, там null.
List<double?> pgnToClocksExact(String pgn) {
  final body = pgn
      .split('\n')
      .where((l) => !l.trimLeft().startsWith('['))
      .join(' ')
      .replaceAllMapped(RegExp(r'\{[^}]*\}'), (m) {
        final c = _clkExactRe.firstMatch(m.group(0)!);
        if (c == null) return ' ';
        final frac = c.group(4) == null ? 0.0 : double.parse('0.${c.group(4)}');
        final secs = int.parse(c.group(1)!) * 3600 + int.parse(c.group(2)!) * 60 + int.parse(c.group(3)!) + frac;
        return ' @clk$secs ';
      })
      .replaceAll(RegExp(r'\([^)]*\)'), ' ');
  const results = {'1-0', '0-1', '1/2-1/2', '*'};
  final out = <double?>[];
  var lastTaken = true;
  for (final t in body.split(RegExp(r'\s+'))) {
    if (t.isEmpty) continue;
    if (t.startsWith('@clk')) {
      if (!lastTaken && out.isNotEmpty) {
        out[out.length - 1] = double.parse(t.substring(4));
        lastTaken = true;
      }
      continue;
    }
    if (RegExp(r'^\d+\.+$').hasMatch(t) || results.contains(t)) continue;
    out.add(null);
    lastTaken = false;
  }
  return out;
}

/// Порог цейтнота в секундах (та же формула, что в isTimeTrouble).
double troubleLimitSec(int? base, String timeClass) =>
    TimeTroubleConfig.current.limitSec(base, timeClass);

/// "0,8 с", "14 с", "1:12".
String fmtDur(double s) {
  if (s < 10) return '${s.toStringAsFixed(1).replaceAll('.', ',')} с';
  final t = s.round();
  if (t < 60) return '$t с';
  final h = t ~/ 3600;
  final m = (t % 3600) ~/ 60;
  final r = t % 60;
  return h > 0
      ? '$h:${m.toString().padLeft(2, '0')}:${r.toString().padLeft(2, '0')}'
      : '$m:${r.toString().padLeft(2, '0')}';
}

String _pct(double share) => '${(share * 100).round()}%';

String _plural(int n, String one, String few, String many) {
  final m10 = n % 10, m100 = n % 100;
  if (m10 == 1 && m100 != 11) return one;
  if (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14)) return few;
  return many;
}

double? _median(List<double> v) {
  if (v.isEmpty) return null;
  final s = [...v]..sort();
  final m = s.length ~/ 2;
  return s.length.isOdd ? s[m] : (s[m - 1] + s[m]) / 2;
}

int? _errLevel(MoveClass c) => c == MoveClass.inaccuracy
    ? 0
    : c == MoveClass.mistake
        ? 1
        : c == MoveClass.blunder
            ? 2
            : null;

String _errWord(int level) => level == 0 ? 'неточность' : (level == 1 ? 'ошибка' : 'зевок');

/// Клетка, на которую пришёл ход ('Nxe5+' -> 'e5'); у рокировки null.
String? _dest(String san) {
  if (san.startsWith('O-O')) return null;
  var s = san.replaceAll(RegExp(r'[+#!?]'), '');
  final eq = s.indexOf('=');
  if (eq >= 0) s = s.substring(0, eq);
  return s.length >= 2 ? s.substring(s.length - 2) : null;
}

/// Ход, который естественно сыграть быстро: рокировка, ответ на шах, ответное взятие.
bool _quickByNature(List<String> sans, int ply) {
  final san = sans[ply];
  if (san.startsWith('O-O')) return true;
  if (ply > 0) {
    final prev = sans[ply - 1];
    if (prev.contains('+') || prev.contains('#')) return true;
    if (san.contains('x') && prev.contains('x') && _dest(san) == _dest(prev)) return true;
  }
  return false;
}

// ---------------------------------------------------------------- ход с временем

class _Err {
  final int level; // 0 неточность, 1 ошибка, 2 зевок
  final double loss;
  const _Err(this.level, this.loss);
}

class MoveTime {
  final int ply;
  final bool mine;
  final String san;
  final double? left; // остаток после хода, с
  final double? spent; // потрачено на ход (с учётом прибавки), с
  final int? errLevel; // 0..2, если ход пользователя оказался ошибкой (и партия разобрана)
  final double errLoss;
  final bool trouble; // ход сделан в цейтноте
  final bool hurryEligible; // можно судить, торопливый ли ход
  final bool hurried;
  final bool thought; // долгое раздумье

  const MoveTime({
    required this.ply,
    required this.mine,
    required this.san,
    required this.left,
    required this.spent,
    required this.errLevel,
    required this.errLoss,
    required this.trouble,
    required this.hurryEligible,
    required this.hurried,
    required this.thought,
  });

  int get moveNo => ply ~/ 2 + 1;
  String get label => ply.isEven ? '$moveNo. $san' : '$moveNo... $san';
}

// ---------------------------------------------------------------- вывод

enum TimeFindingKind { flag, trouble, think, hurry, pace, compare, ok }

class TimeFinding {
  final TimeFindingKind kind;
  final String title;
  final String text; // может быть многострочным
  final String? advice;
  final List<int> plies; // ходы, о которых речь

  const TimeFinding(this.kind, this.title, this.text, {this.advice, this.plies = const []});
}

// ---------------------------------------------------------------- одна партия

class GameTime {
  final GameInfo game;
  final List<MoveTime> moves; // все полуходы партии
  final bool analyzed; // известны ошибки (есть разбор)
  final double? winPctEnd; // шансы пользователя в конце (если есть свежий разбор)
  final bool? wasWinning; // была ли выигранная позиция (если есть разбор)

  const GameTime._(this.game, this.moves, this.analyzed, this.winPctEnd, this.wasWinning);

  int? get base => game.baseSeconds;
  int get inc => game.incrementSeconds ?? 0;

  List<MoveTime> get mine => moves.where((m) => m.mine).toList();
  List<MoveTime> get theirs => moves.where((m) => !m.mine).toList();

  /// Партия по контролю времени без часов или без разбора PGN -> null.
  static GameTime? build(GameInfo g, {GameAnalysis? analysis, GameSummary? summary}) {
    if (g.timeClass == 'daily') return null;
    final sans = pgnToSans(g.pgn);
    if (sans.isEmpty) return null;
    final clocks = pgnToClocksExact(g.pgn);
    if (clocks.length != sans.length || !clocks.any((c) => c != null)) return null;

    final base = g.baseSeconds;
    final inc = g.incrementSeconds ?? 0;

    // ошибки пользователя по полуходам
    final errs = <int, _Err>{};
    var analyzed = false;
    double? winEnd;
    bool? winning;
    if (analysis != null) {
      analyzed = true;
      for (final mv in analysis.moves) {
        if (mv.white != g.userIsWhite) continue;
        final lvl = _errLevel(mv.cls);
        if (lvl != null) errs[mv.ply] = _Err(lvl, mv.loss);
      }
      double mine(double whiteWin) => g.userIsWhite ? whiteWin : 100 - whiteWin;
      if (analysis.evalsCp.isNotEmpty) winEnd = mine(winPct(analysis.evalsCp.last));
      winning = analysis.evalsCp.any((cp) => mine(winPct(cp)) >= kMissedWinFrom);
    } else if (summary != null && !summary.needsReanalysis) {
      analyzed = true;
      winning = summary.wasWinning;
      for (final e in summary.events) {
        if (e.cls < 0 || e.cls >= MoveClass.values.length) continue;
        final lvl = _errLevel(MoveClass.values[e.cls]);
        if (lvl != null) errs[e.ply] = _Err(lvl, e.loss);
      }
    }

    final thinkLimit = math.max(kThinkMinSec, (base ?? 600) * kThinkShareOfBase);
    final list = <MoveTime>[];
    for (var ply = 0; ply < sans.length; ply++) {
      final mine = ply.isEven == g.userIsWhite;
      final left = clocks[ply];
      final prev = ply >= 2 ? clocks[ply - 2] : base?.toDouble();
      final spent = (left != null && prev != null) ? math.max(0.0, prev + inc - left) : null;
      final moveNo = ply ~/ 2 + 1;

      var trouble = false, eligible = false, hurried = false, thought = false;
      if (mine && left != null) {
        trouble = isTimeTrouble(clockLeftSec: left.round(), baseSeconds: base, timeClass: g.timeClass);
        if (spent != null) {
          eligible = base != null &&
              base >= kHurryMinBaseSec &&
              moveNo >= kHurryFromMoveNo &&
              !trouble &&
              left >= base * kHurryMinClockShare &&
              !_quickByNature(sans, ply);
          hurried = eligible && spent <= kHurrySec;
          thought = spent >= thinkLimit;
        }
      }
      final err = mine ? errs[ply] : null;
      list.add(MoveTime(
        ply: ply,
        mine: mine,
        san: sans[ply],
        left: left,
        spent: spent,
        errLevel: err?.level,
        errLoss: err?.loss ?? 0,
        trouble: trouble,
        hurryEligible: eligible,
        hurried: hurried,
        thought: thought,
      ));
    }
    return GameTime._(g, list, analyzed, winEnd, winning);
  }

  // ---- числа по партии

  List<MoveTime> get _myTimed => moves.where((m) => m.mine && m.spent != null).toList();

  double get totalMine => _myTimed.fold(0.0, (a, m) => a + m.spent!);
  double? get avgMine => _myTimed.isEmpty ? null : totalMine / _myTimed.length;
  double? get avgTheirs {
    final t = moves.where((m) => !m.mine && m.spent != null).toList();
    return t.isEmpty ? null : t.fold(0.0, (a, m) => a + m.spent!) / t.length;
  }

  int get hurriedCount => moves.where((m) => m.hurried).length;
  int get thoughtCount => moves.where((m) => m.thought).length;

  /// Номер хода, с которого у пользователя начался цейтнот.
  int? get troubleFromMove {
    for (final m in moves) {
      if (m.mine && m.trouble) return m.moveNo;
    }
    return null;
  }

  double? get finalLeftMine {
    for (var i = moves.length - 1; i >= 0; i--) {
      if (moves[i].mine && moves[i].left != null) return moves[i].left;
    }
    return null;
  }

  /// Остаток у пользователя / у соперника после хода номер [moveNo].
  double? leftAt(int moveNo, {required bool mineSide}) {
    for (final m in moves) {
      if (m.mine == mineSide && m.moveNo == moveNo) return m.left;
    }
    return null;
  }

  /// Потрачено времени по фазам (дебют / миттельшпиль / эндшпиль) и ходов в них.
  (List<double>, List<int>) get phases {
    final t = [0.0, 0.0, 0.0];
    final n = [0, 0, 0];
    for (final m in _myTimed) {
      final p = phaseOfPly(m.ply);
      t[p] += m.spent!;
      n[p]++;
    }
    return (t, n);
  }

  bool get lostOnTime => game.outcome == 'loss' && _termIsTime;
  bool get wonOnTime => game.outcome == 'win' && _termIsTime;
  bool get _termIsTime => (pgnHeader(game.pgn, 'Termination') ?? '').toLowerCase().contains('on time');

  // ---- выводы по партии

  List<TimeFinding> findings() {
    final out = <TimeFinding>[];
    final my = _myTimed;
    if (my.isEmpty) return out;
    final total = totalMine;
    final base = this.base;

    // 1. флаг
    if (lostOnTime) {
      final w = winPctEnd;
      out.add(TimeFinding(
        TimeFindingKind.flag,
        'Партия проиграна по времени',
        w == null
            ? 'У тебя закончилось время. Разбери партию, и станет видно, какой была позиция в этот момент.'
            : w >= 60
                ? 'У тебя закончилось время в позиции, где ты стоял лучше (около ${w.round()}% шансов на победу). Такую партию можно было выиграть.'
                : w >= 40
                    ? 'У тебя закончилось время в примерно равной позиции (около ${w.round()}% шансов на победу).'
                    : 'У тебя закончилось время в трудной позиции (около ${w.round()}% шансов на победу).',
        advice: 'Лови момент, когда начинаешь отставать по часам, и упрощай позицию: размены и понятные планы экономят время.',
      ));
    } else if (wonOnTime) {
      final w = winPctEnd;
      out.add(TimeFinding(
        TimeFindingKind.flag,
        'Победа по времени',
        w != null && w < 40
            ? 'У соперника упал флаг, хотя позиция была хуже (около ${w.round()}% шансов на победу). Давление часами сработало.'
            : 'У соперника закончилось время.',
        advice: null,
      ));
    }

    // 2. цейтнот
    final tf = troubleFromMove;
    if (tf != null) {
      final inT = my.where((m) => m.trouble).toList();
      final outT = my.where((m) => !m.trouble).toList();
      final startMove = my.firstWhere((m) => m.trouble);
      final buf = StringBuffer(
          'Цейтнот начался с хода $tf (осталось ${fmtDur(startMove.left!)}). В нём ты сделал ${inT.length} ${_plural(inT.length, 'ход', 'хода', 'ходов')}.');
      if (analyzed && inT.isNotEmpty) {
        final e1 = inT.where((m) => m.errLevel != null).length;
        final e0 = outT.where((m) => m.errLevel != null).length;
        buf.write(' Ошибок в цейтноте: $e1 из ${inT.length}');
        if (outT.length >= 8) buf.write(', до него: $e0 из ${outT.length}');
        buf.write('.');
      }
      final at20 = leftAt(20, mineSide: true);
      out.add(TimeFinding(
        TimeFindingKind.trouble,
        'Цейтнот',
        buf.toString(),
        advice: (at20 != null && base != null && base > 0)
            ? 'К 20-му ходу у тебя осталось ${fmtDur(at20)} (${_pct(math.min(1.0, at20 / base))} от стартового времени). Старайся приходить к этому моменту не с меньшим, чем 60–70%.'
            : 'Начинай экономить время раньше: простые ходы играй быстрее, чтобы хватило на сложные позиции.',
        plies: inT.map((m) => m.ply).toList(),
      ));
    } else {
      final fl = finalLeftMine;
      out.add(TimeFinding(
        TimeFindingKind.ok,
        'Цейтнота не было',
        fl == null
            ? 'Запаса времени хватило на всю партию.'
            : 'Запаса времени хватило на всю партию: в конце на часах ${fmtDur(fl)}.',
      ));
    }

    // 3. долгие раздумья
    final thoughts = my.where((m) => m.thought).toList()..sort((a, b) => b.spent!.compareTo(a.spent!));
    if (thoughts.isNotEmpty) {
      final top = thoughts.take(3).toList();
      final lines = <String>[];
      for (final m in top) {
        final share = total > 0 ? m.spent! / total : 0.0;
        final verdict = !analyzed
            ? ''
            : m.errLevel != null
                ? ' — ${_errWord(m.errLevel!)}'
                : ' — ход нормальный';
        lines.add('· ${m.label}: ${fmtDur(m.spent!)} (${_pct(share)} всего времени)$verdict');
      }
      final bad = analyzed ? thoughts.where((m) => m.errLevel != null).length : 0;
      out.add(TimeFinding(
        TimeFindingKind.think,
        'Долгие раздумья',
        lines.join('\n'),
        advice: !analyzed
            ? 'Разбери партию, чтобы увидеть, окупились ли эти раздумья.'
            : bad * 2 >= thoughts.length
                ? 'Долгое раздумье не гарантирует точности. Заранее назначай себе лимит на ход (например, до 10% времени) и выбирай из двух кандидатов, а не пересчитывай всё подряд.'
                : 'Раздумья в основном оправданы: время ушло на ключевые позиции и ходы получились точными.',
        plies: top.map((m) => m.ply).toList(),
      ));
    }

    // 4. торопливые ходы
    final hurried = my.where((m) => m.hurried).toList();
    final hurriedErrs = hurried.where((m) => m.errLevel != null).toList();
    if (hurried.length >= 3 || hurriedErrs.isNotEmpty) {
      final lines = <String>[
        '${hurried.length} ${_plural(hurried.length, 'ход', 'хода', 'ходов')} быстрее ${kHurrySec.round()} с при большом запасе времени'
            '${analyzed ? ', из них ошибок: ${hurriedErrs.length}' : ''}.',
        for (final m in hurriedErrs.take(3))
          '· ${m.label}: ${fmtDur(m.spent!)} — ${_errWord(m.errLevel!)}',
      ];
      out.add(TimeFinding(
        TimeFindingKind.hurry,
        'Торопливые ходы',
        lines.join('\n'),
        advice: 'Когда запас времени есть, а ход кажется очевидным, всё равно задержись на 3–5 секунд: шахи, взятия и угрозы соперника.',
        plies: hurried.map((m) => m.ply).toList(),
      ));
    }

    // 5. темп по фазам: слишком много времени в дебюте
    final (pt, pn) = phases;
    if (my.length >= 20 && total > 0 && pt[0] / total >= 0.35) {
      out.add(TimeFinding(
        TimeFindingKind.pace,
        'Много времени ушло на дебют',
        'На первые 10 ходов потрачено ${_pct(pt[0] / total)} времени партии (${fmtDur(pt[0])}), а в партии было ${pn[0] + pn[1] + pn[2]} ходов.',
        advice: 'Дебют лучше играть быстро по знакомым идеям, а время беречь для миттельшпиля, где решается исход.',
      ));
    }

    // 6. сравнение с соперником
    final mineAvg = avgMine, theirAvg = avgTheirs;
    if (mineAvg != null && theirAvg != null && my.length >= 10) {
      final l20m = leftAt(20, mineSide: true), l20t = leftAt(20, mineSide: false);
      final ratio = mineAvg / math.max(0.1, theirAvg);
      if (ratio >= 1.3 || ratio <= 0.77) {
        out.add(TimeFinding(
          TimeFindingKind.compare,
          'Темп: ты и соперник',
          'В среднем на ход: ты ${fmtDur(mineAvg)}, соперник ${fmtDur(theirAvg)}.'
              '${(l20m != null && l20t != null) ? ' После 20-го хода на часах: у тебя ${fmtDur(l20m)}, у соперника ${fmtDur(l20t)}.' : ''}',
          advice: ratio >= 1.3
              ? 'Соперник играл заметно быстрее и накопил запас времени. Если часы начинают давить, упрощай позицию.'
              : 'Ты играл заметно быстрее соперника. Это запас на сложные позиции, главное, чтобы быстрые ходы не были ошибками.',
        ));
      }
    }
    return out;
  }
}

// ---------------------------------------------------------------- сравнение долей

/// Доля ошибок в двух группах ходов: A (то, что проверяем) и B (остальные).
class RateCompare {
  final int aMoves, aErrors, bMoves, bErrors;
  const RateCompare(this.aMoves, this.aErrors, this.bMoves, this.bErrors);

  double get aRate => aMoves == 0 ? 0 : aErrors / aMoves;
  double get bRate => bMoves == 0 ? 0 : bErrors / bMoves;
  double? get ratio => (aMoves == 0 || bMoves == 0 || bErrors == 0) ? null : aRate / bRate;

  /// Достаточно ли данных, чтобы сравнивать (иначе вывод был бы случайным).
  bool enough({int minA = 15, int minB = 40}) => aMoves >= minA && bMoves >= minB;
}

class CurvePoint {
  final int moveNo;
  final double mine; // средняя доля базового времени на часах после хода
  final double? theirs;
  const CurvePoint(this.moveNo, this.mine, this.theirs);
}

// ---------------------------------------------------------------- много партий

class TimeProfile {
  final int games; // партий в выборке
  final int withClocks; // из них с часами
  final int analyzed; // из них с разбором
  final int moves; // ходов пользователя с известным временем
  final double? avgMine, avgTheirs; // секунд на ход

  /// По фазам (дебют / миттельшпиль / эндшпиль): доля времени, доля ходов, секунд на ход.
  final List<double> phaseTimeShare;
  final List<double> phaseMoveShare;
  final List<double> phaseAvgSec;

  final int hurriedMoves, hurryEligible;
  final RateCompare hurry; // торопливые против остальных «подходящих» ходов
  final int thoughtMoves;
  final double thoughtTimeShare;
  final RateCompare think; // долгие раздумья против остальных ходов
  final int troubleGames;
  final double? medianTroubleMove;
  final RateCompare trouble; // ходы в цейтноте против остальных
  final int lostOnTime, lostOnTimeWinning, wonOnTime;
  final List<CurvePoint> curve;
  final List<TimeFinding> findings;

  const TimeProfile({
    required this.games,
    required this.withClocks,
    required this.analyzed,
    required this.moves,
    required this.avgMine,
    required this.avgTheirs,
    required this.phaseTimeShare,
    required this.phaseMoveShare,
    required this.phaseAvgSec,
    required this.hurriedMoves,
    required this.hurryEligible,
    required this.hurry,
    required this.thoughtMoves,
    required this.thoughtTimeShare,
    required this.think,
    required this.troubleGames,
    required this.medianTroubleMove,
    required this.trouble,
    required this.lostOnTime,
    required this.lostOnTimeWinning,
    required this.wonOnTime,
    required this.curve,
    required this.findings,
  });

  /// Партии, у которых нет часов, в [list] не входят: их число передаётся в [totalGames].
  factory TimeProfile.build(List<GameTime> list, {required int totalGames}) {
    var moves = 0;
    var mineSum = 0.0, theirSum = 0.0;
    var theirN = 0;
    final pt = [0.0, 0.0, 0.0];
    final pn = [0, 0, 0];

    var hurriedMoves = 0, eligible = 0;
    var hAn = 0, hErr = 0, cAn = 0, cErr = 0; // торопливые / спокойные (в разобранных)
    var thoughtMoves = 0;
    var thoughtTime = 0.0;
    var tAn = 0, tErr = 0, oAn = 0, oErr = 0; // раздумья / остальные (в разобранных)
    var troubleGames = 0;
    final troubleStarts = <double>[];
    var trAn = 0, trErr = 0, nrAn = 0, nrErr = 0; // цейтнот / нет цейтнота (в разобранных)
    var lost = 0, lostWinning = 0, won = 0;
    var analyzed = 0;

    for (final gt in list) {
      if (gt.analyzed) analyzed++;
      final tf = gt.troubleFromMove;
      if (tf != null) {
        troubleGames++;
        troubleStarts.add(tf.toDouble());
      }
      if (gt.lostOnTime) {
        lost++;
        if (gt.wasWinning == true) lostWinning++;
      }
      if (gt.wonOnTime) won++;

      for (final m in gt.moves) {
        if (!m.mine) {
          if (m.spent != null) {
            theirSum += m.spent!;
            theirN++;
          }
          continue;
        }
        if (m.spent == null) continue;
        moves++;
        mineSum += m.spent!;
        final p = phaseOfPly(m.ply);
        pt[p] += m.spent!;
        pn[p]++;
        if (m.thought) {
          thoughtMoves++;
          thoughtTime += m.spent!;
        }
        if (m.hurryEligible) {
          eligible++;
          if (m.hurried) hurriedMoves++;
        }
        if (!gt.analyzed) continue;
        final isErr = m.errLevel != null ? 1 : 0;
        if (m.hurryEligible) {
          if (m.hurried) {
            hAn++;
            hErr += isErr;
          } else {
            cAn++;
            cErr += isErr;
          }
        }
        if (m.thought) {
          tAn++;
          tErr += isErr;
        } else {
          oAn++;
          oErr += isErr;
        }
        if (m.trouble) {
          trAn++;
          trErr += isErr;
        } else {
          nrAn++;
          nrErr += isErr;
        }
      }
    }

    final totalPt = pt[0] + pt[1] + pt[2];
    final totalPn = pn[0] + pn[1] + pn[2];
    List<double> shares(List<num> v, num total) => [for (final x in v) total <= 0 ? 0.0 : x / total];

    final curve = _buildCurve(list);
    final profile = TimeProfile(
      games: totalGames,
      withClocks: list.length,
      analyzed: analyzed,
      moves: moves,
      avgMine: moves == 0 ? null : mineSum / moves,
      avgTheirs: theirN == 0 ? null : theirSum / theirN,
      phaseTimeShare: shares(pt, totalPt),
      phaseMoveShare: shares(pn, totalPn),
      phaseAvgSec: [for (var i = 0; i < 3; i++) pn[i] == 0 ? 0.0 : pt[i] / pn[i]],
      hurriedMoves: hurriedMoves,
      hurryEligible: eligible,
      hurry: RateCompare(hAn, hErr, cAn, cErr),
      thoughtMoves: thoughtMoves,
      thoughtTimeShare: mineSum <= 0 ? 0 : thoughtTime / mineSum,
      think: RateCompare(tAn, tErr, oAn, oErr),
      troubleGames: troubleGames,
      medianTroubleMove: _median(troubleStarts),
      trouble: RateCompare(trAn, trErr, nrAn, nrErr),
      lostOnTime: lost,
      lostOnTimeWinning: lostWinning,
      wonOnTime: won,
      curve: curve,
      findings: const [],
    );
    return profile._withFindings();
  }

  static List<CurvePoint> _buildCurve(List<GameTime> list) {
    const maxMove = 60;
    final mSum = List<double>.filled(maxMove + 1, 0), tSum = List<double>.filled(maxMove + 1, 0);
    final mN = List<int>.filled(maxMove + 1, 0), tN = List<int>.filled(maxMove + 1, 0);
    for (final gt in list) {
      final base = gt.base;
      if (base == null || base <= 0) continue;
      for (final m in gt.moves) {
        final left = m.left;
        if (left == null || m.moveNo > maxMove) continue;
        final f = math.max(0.0, math.min(1.0, left / base));
        if (m.mine) {
          mSum[m.moveNo] += f;
          mN[m.moveNo]++;
        } else {
          tSum[m.moveNo] += f;
          tN[m.moveNo]++;
        }
      }
    }
    final out = <CurvePoint>[];
    for (var mv = 1; mv <= maxMove; mv++) {
      if (mN[mv] < 3) break;
      out.add(CurvePoint(mv, mSum[mv] / mN[mv], tN[mv] >= 3 ? tSum[mv] / tN[mv] : null));
    }
    return out;
  }

  /// Средняя доля времени, оставшаяся у пользователя после хода [moveNo], или null.
  double? shareLeftAt(int moveNo) {
    for (final p in curve) {
      if (p.moveNo == moveNo) return p.mine;
    }
    return null;
  }

  TimeProfile _withFindings() => TimeProfile(
        games: games,
        withClocks: withClocks,
        analyzed: analyzed,
        moves: moves,
        avgMine: avgMine,
        avgTheirs: avgTheirs,
        phaseTimeShare: phaseTimeShare,
        phaseMoveShare: phaseMoveShare,
        phaseAvgSec: phaseAvgSec,
        hurriedMoves: hurriedMoves,
        hurryEligible: hurryEligible,
        hurry: hurry,
        thoughtMoves: thoughtMoves,
        thoughtTimeShare: thoughtTimeShare,
        think: think,
        troubleGames: troubleGames,
        medianTroubleMove: medianTroubleMove,
        trouble: trouble,
        lostOnTime: lostOnTime,
        lostOnTimeWinning: lostOnTimeWinning,
        wonOnTime: wonOnTime,
        curve: curve,
        findings: _makeFindings(),
      );

  /// Минимум партий с часами, чтобы говорить о закономерностях.
  static const minGames = 5;

  bool get enough => withClocks >= minGames;

  List<TimeFinding> _makeFindings() {
    if (!enough) return const [];
    final out = <TimeFinding>[];

    // 1. проигрыши по времени
    if (lostOnTime >= 1) {
      out.add(TimeFinding(
        TimeFindingKind.flag,
        'Проигрыши по времени',
        'По времени проиграно $lostOnTime ${_plural(lostOnTime, 'партия', 'партии', 'партий')} из $withClocks.'
        '${lostOnTimeWinning > 0 ? ' В $lostOnTimeWinning из них у тебя была выигранная позиция (по разбору).' : ''}'
        '${wonOnTime > 0 ? ' Зато на времени выиграно: $wonOnTime.' : ''}',
        advice: 'Партия, проигранная на времени в хорошей позиции, самая дорогая: следи за часами, когда позиция уже стоит лучше.',
      ));
    }

    // 2. цейтнот
    final troubleShare = troubleGames / withClocks;
    if (troubleGames >= 2 && troubleShare >= 0.2) {
      final buf = StringBuffer(
          'Цейтнот был в $troubleGames из $withClocks партий (${_pct(troubleShare)})${medianTroubleMove == null ? '' : ', обычно с ${medianTroubleMove!.round()}-го хода'}.');
      final r = trouble.ratio;
      if (trouble.enough(minA: 15, minB: 40) && r != null) {
        buf.write(' В цейтноте ты ошибаешься в ${_pct(trouble.aRate)} ходов, вне него в ${_pct(trouble.bRate)}'
            '${r >= 1.3 ? ' (в ${r.toStringAsFixed(1).replaceAll('.', ',')} раза чаще)' : ''}.');
      }
      final l20 = shareLeftAt(20);
      out.add(TimeFinding(
        TimeFindingKind.trouble,
        'Цейтнот',
        buf.toString(),
        advice: l20 != null
            ? 'После 20-го хода у тебя в среднем остаётся ${_pct(l20)} времени. Если играть быстрее первые 10 ходов, это число вырастет.'
            : 'Начинай экономить время раньше: простые ходы играй быстрее, чтобы хватило на сложные позиции.',
      ));
    } else if (withClocks >= 8 && troubleShare < 0.1) {
      out.add(TimeFinding(
        TimeFindingKind.ok,
        'Время под контролем',
        'Цейтнот был только в $troubleGames из $withClocks партий. Запаса времени обычно хватает.',
      ));
    }

    // 3. торопливые ходы
    if (hurryEligible >= 40) {
      final share = hurriedMoves / hurryEligible;
      final r = hurry.ratio;
      final compare = hurry.enough(minA: 15, minB: 40) && r != null;
      if (share >= 0.08 || (compare && r >= 1.5)) {
        final buf = StringBuffer(
            'В ${_pct(share)} ходов ты отвечаешь быстрее ${kHurrySec.round()} с, хотя на часах ещё много времени ($hurriedMoves из $hurryEligible).');
        if (compare) {
          buf.write(' В таких ходах ошибок ${_pct(hurry.aRate)}, в остальных ${_pct(hurry.bRate)}'
              '${r >= 1.3 ? ' (в ${r.toStringAsFixed(1).replaceAll('.', ',')} раза чаще)' : ''}.');
        } else {
          buf.write(' Разбери больше партий, чтобы увидеть, ошибочны ли эти ходы.');
        }
        out.add(TimeFinding(
          TimeFindingKind.hurry,
          'Торопливые ходы',
          buf.toString(),
          advice: 'Если запас времени есть, а ход кажется очевидным, задержись на 3–5 секунд: шахи, взятия и угрозы соперника.',
        ));
      }
    }

    // 4. долгие раздумья
    if (thoughtMoves >= 5) {
      final r = think.ratio;
      final compare = think.enough(minA: 8, minB: 40) && r != null;
      final buf = StringBuffer(
          '$thoughtMoves ${_plural(thoughtMoves, 'ход занял', 'хода заняли', 'ходов заняли')} по ${kThinkMinSec.round()} с и больше, это ${_pct(thoughtTimeShare)} всего твоего времени.');
      if (compare) {
        buf.write(' Ошибкой заканчивается ${_pct(think.aRate)} таких ходов, у обычных ${_pct(think.bRate)}.');
      }
      out.add(TimeFinding(
        TimeFindingKind.think,
        'Долгие раздумья',
        buf.toString(),
        advice: (compare && r >= 1.3)
            ? 'Долгие раздумья не повышают точность. Заранее назначай лимит на ход (до 10% времени) и выбирай из двух кандидатов.'
            : (compare && r < 0.9)
                ? 'Раздумья оправданы: такие ходы точнее обычных. Следи лишь за тем, чтобы на них не уходило слишком много времени.'
                : 'Если раздумья берут много времени, проверь, действительно ли это были ключевые позиции.',
      ));
    }

    // 5. темп по фазам
    var worst = -1;
    var worstRatio = 1.3;
    for (var i = 0; i < 3; i++) {
      if (phaseMoveShare[i] <= 0.05) continue;
      final r = phaseTimeShare[i] / phaseMoveShare[i];
      if (r >= worstRatio) {
        worstRatio = r;
        worst = i;
      }
    }
    if (moves >= 100 && worst >= 0) {
      const names = ['дебют', 'миттельшпиль', 'эндшпиль'];
      out.add(TimeFinding(
        TimeFindingKind.pace,
        'Где уходит время',
        'На ${names[worst]} уходит ${_pct(phaseTimeShare[worst])} времени при ${_pct(phaseMoveShare[worst])} ходов. '
        'В среднем ${fmtDur(phaseAvgSec[worst])} на ход, по всем фазам: ${phaseAvgSec.map(fmtDur).join(' / ')}.',
        advice: worst == 0
            ? 'Дебют лучше играть быстро по знакомым идеям, а время беречь для миттельшпиля.'
            : worst == 2
                ? 'В эндшпиле много времени уходит на ходы, где часто достаточно простого плана. Выучи базовые окончания, и расчёт станет быстрее.'
                : 'Миттельшпиль естественно забирает больше всего времени, но следи, чтобы его хватало и на эндшпиль.',
      ));
    }

    // 6. темп против соперников
    final a = avgMine, t = avgTheirs;
    if (a != null && t != null) {
      final ratio = a / math.max(0.1, t);
      if (ratio >= 1.3 || ratio <= 0.77) {
        out.add(TimeFinding(
          TimeFindingKind.compare,
          'Темп против соперников',
          'В среднем на ход: ты ${fmtDur(a)}, соперники ${fmtDur(t)}.',
          advice: ratio >= 1.3
              ? 'Ты думаешь заметно дольше соперников и чаще оказываешься с меньшим запасом. Играй простые позиции быстрее.'
              : 'Ты играешь быстрее соперников: запас времени есть. Используй его на сложные позиции.',
        ));
      }
    }
    return out;
  }
}
