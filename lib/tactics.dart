// lib/tactics.dart
//
// Поиск тактических тем по позиции и главной линии движка и проверка их на доске.
//
// ГЛАВНЫЙ ПРИНЦИП: ничего не утверждается без проверки. Любой вывод здесь опирается на то, что
// ход применён через пакет chess, а материал пересчитан по линии движка (bestPv).
//
// Для ХОДА ПОЛЬЗОВАТЕЛЯ ищутся две вещи (findTactic):
//   allowed — что соперник мог сделать после этого хода: ключевой ход = лучший ответ движка
//             (a.moves[idx + 1].bestUci), линия = a.moves[idx + 1].bestPv;
//   missed  — что пользователь мог сыграть вместо этого: ключевой ход = m.bestUci, линия =
//             m.bestPv. Только если ход хуже лучшего (cls >= inaccuracy).
//
// Проверка линии: bestPv применяется ход за ходом, материал считается после каждого полухода;
// итог берётся на ЧЁТНОЙ глубине (после ответа), чтобы незаконченный размен не приняли за выигрыш.
// Линия короче 2 полуходов или не применяющаяся к позиции даёт null. Единственное исключение:
// линия из одного хода допускается, если этот ход ставит мат.
//
// Уверенность:
//   high   — линия выигрывает >= 2 пешек материала либо ставит мат, и шаблон подтверждён линией;
//   medium — шаблон подтверждён, выигрыш от 1 до 2 пешек;
//   low    — шаблон геометрически есть, но линия его не подтверждает. Показывать нельзя.
//
// Порядок проверки тем: мат -> висящая фигура -> вилка -> вскрытое нападение -> связка/сквозной
// удар -> упущенная тактика (резерв). Тема, которую линия не подтвердила, пропускается, и берётся
// следующая; главной считается первая подтверждённая.
//
// ЧТО НЕ ЛОВИТСЯ (и уйдёт в low / null / прежний комментарий):
//  * Линия движка — ~150 мс на позицию, до 8 полуходов. Жертвы с компенсацией глубже и
//    тактики в 3+ хода видны только если движок их поставил в линию.
//  * Связки и сквозные удары создаёт только фигура, которая СХОДИЛА ключевым ходом; те, что
//    возникают после вскрытия линии другой фигурой, ловятся только как «вскрытое нападение».
//  * Оценка защиты упрощённая: считаются прямые защитники и нападающие, без рентгена
//    (батарея ферзь + ладья на одной линии) и без учёта связанных защитников.
//  * Вилки считаются по полям, которые атакует вилкующая фигура; «вилка» с отвлечением,
//    перегрузкой защитника или ходами-промежуточными шахами не определяется.
//  * Мат по последней горизонтали: король должен стоять на своей первой/восьмой линии,
//    быть закрытым только своими пешками, а мат/шах ставить ладья или ферзь по этой линии.
//    Задняя линия, закрытая фигурами (не пешками), не считается.
//  * «Форточка» в тексте называется только для мата в один ход и только если проверка
//    всех ответов соперника показала, что после этого хода мата в один ход нет.
//  * Взятие на проходе и превращение считаются в материале (по FEN), но темы
//    вокруг них (вилка пешкой с превращением) отдельно не ищутся.
//  * Причина (cause) определяется только для хода пользователя (allowed); если ни одна из
//    четырёх проверок не подтвердилась, cause = null, и текст её не упоминает.
//  * Ходы СОПЕРНИКА не разбираются (объяснение строится для ходов пользователя).
// Ложные срабатывания возможны, поэтому всё, что показывается, помечено уверенностью,
// а low не показывается совсем.
// =============================================================================

import 'dart:math' as math;

import 'package:chess/chess.dart' as ch;

import 'analyzer.dart';
import 'mistake_event.dart';

// ---------------------------------------------------------------- публичные типы

enum TacticTheme { fork, pin, skewer, hangingPiece, backRankMate, discoveredAttack, missedTactic }

enum TacticRole { allowed, missed }

enum TacticConfidence { low, medium, high }

/// Почему соперник получил тактику после хода пользователя (только для role == allowed).
enum TacticCause {
  /// Ход оставил фигуру без защиты (сходившая фигура стоит без защитника).
  leftHanging,

  /// Ход убрал защитника, который был до хода.
  removedDefender,

  /// Угроза была уже до хода, и ход её не снял.
  ignoredThreat,

  /// Сходившая фигура встала под вилку/связку/бой, хотя защитник у неё был.
  walkedIntoTactic,
}

/// Фигура на поле: тип p n b r q k (строчной буквой) и поле вроде e4.
class TacticSquarePiece {
  final String square;
  final String piece;
  const TacticSquarePiece(this.square, this.piece);

  @override
  bool operator ==(Object other) =>
      other is TacticSquarePiece && other.square == square && other.piece == piece;

  @override
  int get hashCode => Object.hash(square, piece);

  @override
  String toString() => '$piece@$square';
}

/// Стрелка на доске. [key] = true для ключевого хода.
class TacticArrow {
  final String from;
  final String to;
  final bool key;
  const TacticArrow(this.from, this.to, {this.key = false});

  String get uci => '$from$to';

  @override
  String toString() => '$from$to${key ? '*' : ''}';
}

class TacticFinding {
  final TacticTheme theme;
  final TacticRole role;
  final TacticConfidence confidence;

  /// Ключевой ход (UCI и SAN в позиции перед ним).
  final String keyMoveUci;
  final String keyMoveSan;

  /// Фигура, сделавшая ключевой ход: куда пришла, откуда ушла, какого типа.
  final String actorSquare;
  final String actorFrom;
  final String actorPiece;

  /// Цели: фигуры под ударом, в позиции ПОСЛЕ ключевого хода.
  final List<TacticSquarePiece> targets;

  /// Для связки и сквозного удара: к чему «привязана» фигура (король/ферзь/ладья) или что стоит сзади.
  final TacticSquarePiece? pinnedTo;

  final TacticCause? cause;
  final TacticSquarePiece? causePiece;

  /// Материальный итог линии (в пешках) для выигрывающей стороны, на чётной глубине.
  final double materialSwing;

  /// Мат в N ходах выигрывающей стороны по линии (null, если мата в линии нет).
  final int? mateIn;

  final List<TacticArrow> arrows;

  // ---- сведения о ходе пользователя (нужны для текста)
  final String playedSan;
  final String playedPiece;

  /// Тип фигуры, которую по линии забирает выигрывающая сторона (первое взятие на целях).
  final String? wonPiece;

  /// Поле этой фигуры (где она стояла после ключевого хода).
  final String? wonSquare;

  // ---- висящая фигура
  final bool victimDefended;
  final String? attackerPiece;

  // ---- связка / сквозной удар
  final bool absolutePin;
  final bool? pinnedCanMove; // для абсолютной связки: есть ли у связанной фигуры легальный ход

  // ---- вскрытое нападение
  final TacticSquarePiece? slider;
  final bool discoveredCheck;
  final bool doubleCheck;
  final String? moverCaptured; // что берёт сама сходившая фигура
  final List<TacticSquarePiece> moverTargets; // что ещё атакует сходившая фигура

  // ---- мат / удар по последней горизонтали
  final List<String> blockers; // свои пешки, закрывающие короля
  final int backRankNo; // 1 или 8
  final String? luftSan;
  final String? luftSquare;

  const TacticFinding({
    required this.theme,
    required this.role,
    required this.confidence,
    required this.keyMoveUci,
    required this.keyMoveSan,
    required this.actorSquare,
    required this.actorFrom,
    required this.actorPiece,
    this.targets = const [],
    this.pinnedTo,
    this.cause,
    this.causePiece,
    this.materialSwing = 0,
    this.mateIn,
    this.arrows = const [],
    this.playedSan = '',
    this.playedPiece = '',
    this.wonPiece,
    this.wonSquare,
    this.victimDefended = false,
    this.attackerPiece,
    this.absolutePin = false,
    this.pinnedCanMove,
    this.slider,
    this.discoveredCheck = false,
    this.doubleCheck = false,
    this.moverCaptured,
    this.moverTargets = const [],
    this.blockers = const [],
    this.backRankNo = 0,
    this.luftSan,
    this.luftSquare,
  });

  /// Можно ли показывать пользователю: уверенность не ниже medium и есть шаблон текста.
  /// «Упущенная тактика» без шаблона не показывается: достаточно прежнего комментария.
  bool get explainable => confidence != TacticConfidence.low && theme != TacticTheme.missedTactic;

  TacticFinding withConfidence(TacticConfidence c) => TacticFinding(
        theme: theme,
        role: role,
        confidence: c,
        keyMoveUci: keyMoveUci,
        keyMoveSan: keyMoveSan,
        actorSquare: actorSquare,
        actorFrom: actorFrom,
        actorPiece: actorPiece,
        targets: targets,
        pinnedTo: pinnedTo,
        cause: cause,
        causePiece: causePiece,
        materialSwing: materialSwing,
        mateIn: mateIn,
        arrows: arrows,
        playedSan: playedSan,
        playedPiece: playedPiece,
        wonPiece: wonPiece,
        wonSquare: wonSquare,
        victimDefended: victimDefended,
        attackerPiece: attackerPiece,
        absolutePin: absolutePin,
        pinnedCanMove: pinnedCanMove,
        slider: slider,
        discoveredCheck: discoveredCheck,
        doubleCheck: doubleCheck,
        moverCaptured: moverCaptured,
        moverTargets: moverTargets,
        blockers: blockers,
        backRankNo: backRankNo,
        luftSan: luftSan,
        luftSquare: luftSquare,
      );

  @override
  String toString() => 'TacticFinding(${theme.name}/${role.name}/${confidence.name} key=$keyMoveSan '
      'actor=$actorPiece@$actorSquare targets=$targets swing=${materialSwing.toStringAsFixed(2)}'
      '${mateIn != null ? ' mate=$mateIn' : ''}${cause != null ? ' cause=${cause!.name}' : ''})';
}

/// Тема -> мотив ошибки для статистики (MistakeEvent.motif).
MistakeMotif motifOfTheme(TacticTheme t) => switch (t) {
      TacticTheme.fork => MistakeMotif.fork,
      TacticTheme.pin => MistakeMotif.pin,
      TacticTheme.skewer => MistakeMotif.skewer,
      TacticTheme.hangingPiece => MistakeMotif.hangingPiece,
      TacticTheme.backRankMate => MistakeMotif.backRank,
      TacticTheme.discoveredAttack => MistakeMotif.discoveredAttack,
      TacticTheme.missedTactic => MistakeMotif.missedTactic,
    };

// ---------------------------------------------------------------- константы

const _val = <String, double>{'p': 1.0, 'n': 3.0, 'b': 3.25, 'r': 5.0, 'q': 9.0, 'k': 0.0};

/// Ценность АТАКУЮЩЕГО: король «бесконечно дорог» (он берёт только незащищённое).
double _attVal(String t) => t == 'k' ? 100 : _val[t]!;

/// Выигрыш материала при взятии, с которого считаем фигуру «зависшей».
/// 1.5 отсекает размен слон-за-коня (0.25) и «пешка за пешку», но ловит качество (1.75).
const double _minGain = 1.5;

/// Выигрыш линии (пешек), с которого уверенность high.
const double kHighSwing = 2.0;

/// Выигрыш линии (пешек), с которого уверенность medium.
const double kMediumSwing = 1.0;

/// Оценка движка (в сантипешках) от которой считаем, что он видит мат.
const int _mateCp = 9000;

// ---------------------------------------------------------------- вход

/// Ищет тактику в связи с ходом пользователя [m] (индекс [idx] в a.moves, [fenBefore] = позиция до хода).
///
/// Возвращает null, если тактики нет, данных не хватает или линия не применяется. Никогда не бросает.
/// Может вернуть находку с уверенностью low: она нужна для статистики, но показывать её нельзя
/// (см. [TacticFinding.explainable]).
TacticFinding? findTactic(String fenBefore, MoveAnalysis m, GameAnalysis a, int idx) {
  try {
    return _find(fenBefore, m, a, idx);
  } catch (_) {
    return null;
  }
}

TacticFinding? _find(String fenBefore, MoveAnalysis m, GameAnalysis a, int idx) {
  if (!isCriticalClass(m.cls)) return null; // ход не хуже «хорошего»: обвинять не в чем
  final userWhite = m.white;
  final userUci = _playedUci(m);
  if (userUci.length < 4) return null;
  final userApplied = _apply(fenBefore, userUci);
  if (userApplied == null) return null;
  final fenAfterUser = idx + 1 < a.fens.length ? a.fens[idx + 1] : userApplied.fen;

  final found = <TacticFinding>[];

  // а) allowed: лучший ответ соперника
  if (idx + 1 < a.moves.length) {
    final r = a.moves[idx + 1];
    if (r.white != userWhite && r.bestUci.length >= 4) {
      final line = _buildLine(fenAfterUser, r.bestPv, !userWhite, r.bestUci);
      if (line != null) {
        final ctx = _Ctx(
          role: TacticRole.allowed,
          pos0: fenAfterUser,
          sWhite: !userWhite,
          line: line,
          m: m,
          fenBeforeUser: fenBefore,
          userApplied: userApplied,
        );
        final f = _analyse(ctx);
        if (f != null) found.add(f);
      }
    }
  }

  // б) missed: что мог сыграть пользователь
  final bestHead = m.bestUci.length >= 4 ? m.bestUci.substring(0, 4) : '';
  if (bestHead.isNotEmpty && bestHead != userUci.substring(0, 4)) {
    final line = _buildLine(fenBefore, m.bestPv, userWhite, m.bestUci);
    if (line != null) {
      final ctx = _Ctx(
        role: TacticRole.missed,
        pos0: fenBefore,
        sWhite: userWhite,
        line: line,
        m: m,
        fenBeforeUser: fenBefore,
        userApplied: userApplied,
      );
      final f = _analyse(ctx);
      if (f != null) found.add(f);
    }
  }

  if (found.isEmpty) return null;
  // главная — та, что сильнее по уверенности, затем по материальному итогу; при равенстве allowed
  found.sort((x, y) {
    final c = y.confidence.index.compareTo(x.confidence.index);
    if (c != 0) return c;
    final sx = x.mateIn != null ? 1000.0 : x.materialSwing;
    final sy = y.mateIn != null ? 1000.0 : y.materialSwing;
    final s = sy.compareTo(sx);
    if (s != 0) return s;
    return x.role.index.compareTo(y.role.index);
  });
  return found.first;
}

/// UCI сыгранного хода пользователя (с превращением из SAN, если оно было).
String _playedUci(MoveAnalysis m) {
  if (m.playedFrom.length != 2 || m.playedTo.length != 2) return '';
  final i = m.san.indexOf('=');
  final promo = (i >= 0 && i + 1 < m.san.length) ? m.san[i + 1].toLowerCase() : '';
  return '${m.playedFrom}${m.playedTo}$promo';
}

// ---------------------------------------------------------------- контекст и кандидаты

class _Ctx {
  final TacticRole role;
  final String pos0; // позиция перед ключевым ходом
  final bool sWhite; // сторона, делающая ключевой ход (выигрывающая)
  final _Line line;
  final MoveAnalysis m;
  final String fenBeforeUser;
  final _Applied userApplied;

  _Ctx({
    required this.role,
    required this.pos0,
    required this.sWhite,
    required this.line,
    required this.m,
    required this.fenBeforeUser,
    required this.userApplied,
  });

  _Applied get key => line.steps.first;
  late final _Bd b0 = _Bd.fromFen(pos0);
  late final _Bd b1 = _Bd.fromFen(key.fen);
}

/// Результат геометрической проверки темы (до сверки с линией).
class _Cand {
  final TacticTheme theme;
  final List<TacticSquarePiece> targets;
  final Set<int> confirmSquares; // на каких полях выигрывающая сторона должна ПОЗЖЕ взять фигуру
  final bool keyCaptureCounts; // считается ли подтверждением взятие самим ключевым ходом
  final bool anyLaterCapture; // подойдёт любое позднее взятие (удар по последней горизонтали)
  final TacticSquarePiece? pinnedTo;
  final bool victimDefended;
  final String? attackerPiece;
  final bool absolutePin;
  final bool? pinnedCanMove;
  final TacticSquarePiece? slider;
  final bool discoveredCheck;
  final bool doubleCheck;
  final String? moverCaptured;
  final List<TacticSquarePiece> moverTargets;
  final List<String> blockers;
  final int backRankNo;
  final List<TacticArrow> arrows;

  const _Cand({
    required this.theme,
    required this.targets,
    this.confirmSquares = const {},
    this.keyCaptureCounts = false,
    this.anyLaterCapture = false,
    this.pinnedTo,
    this.victimDefended = false,
    this.attackerPiece,
    this.absolutePin = false,
    this.pinnedCanMove,
    this.slider,
    this.discoveredCheck = false,
    this.doubleCheck = false,
    this.moverCaptured,
    this.moverTargets = const [],
    this.blockers = const [],
    this.backRankNo = 0,
    this.arrows = const [],
  });
}

typedef _Detector = _Cand? Function(_Ctx c);

TacticFinding? _analyse(_Ctx c) {
  final detectors = <_Detector>[_detBackRank, _detHanging, _detFork, _detDiscovered, _detPinSkewer];
  _Cand? firstLow;
  for (final det in detectors) {
    final cand = det(c);
    if (cand == null) continue;
    final confirmed = _confirmed(c, cand);
    final conf = _confidence(c.line, confirmed);
    if (conf != TacticConfidence.low) return _build(c, cand, conf);
    firstLow ??= cand;
  }
  // резерв: тема шаблоном не определена, но линия движка выигрывает материал / ставит мат
  if (c.role == TacticRole.missed && (c.line.mateIn != null || c.line.swing >= kHighSwing)) {
    final conf = _confidence(c.line, true);
    return _buildReserve(c, conf);
  }
  if (firstLow != null) return _build(c, firstLow, TacticConfidence.low);
  return null;
}

bool _confirmed(_Ctx c, _Cand cand) {
  final line = c.line;
  if (line.mateIn != null) return true;
  if (cand.anyLaterCapture) {
    if (line.laterCapture(null) != null) return true;
  } else if (cand.confirmSquares.isNotEmpty && line.laterCapture(cand.confirmSquares) != null) {
    return true;
  }
  if (cand.keyCaptureCounts && c.key.captured != null) return true;
  return false;
}

TacticConfidence _confidence(_Line line, bool confirmed) {
  if (!confirmed) return TacticConfidence.low;
  if (line.mateIn != null) return TacticConfidence.high;
  final s = line.swing;
  if (s >= kHighSwing) return TacticConfidence.high;
  if (s >= kMediumSwing) return TacticConfidence.medium;
  return TacticConfidence.low;
}

TacticFinding _buildReserve(_Ctx c, TacticConfidence conf) {
  final key = c.key;
  return TacticFinding(
    theme: TacticTheme.missedTactic,
    role: c.role,
    confidence: conf,
    keyMoveUci: key.uci,
    keyMoveSan: key.san,
    actorSquare: _sqName(key.toIdx),
    actorFrom: _sqName(key.fromIdx),
    actorPiece: key.piece,
    materialSwing: c.line.swing,
    mateIn: c.line.mateIn,
    arrows: [TacticArrow(_sqName(key.fromIdx), _sqName(key.toIdx), key: true)],
    playedSan: c.m.san,
    playedPiece: c.userApplied.piece,
  );
}

TacticFinding _build(_Ctx c, _Cand cand, TacticConfidence conf) {
  final key = c.key;
  final actorSq = _sqName(key.toIdx);
  final actorFrom = _sqName(key.fromIdx);

  // что по линии берёт выигрывающая сторона
  String? won;
  String? wonSq;
  final later = c.line.laterCaptureAt(cand.anyLaterCapture ? null : cand.confirmSquares);
  if (later != null) {
    won = later.type;
    wonSq = _sqName(later.square);
  } else if (cand.keyCaptureCounts && key.captured != null) {
    won = key.captured;
    wonSq = _sqName(key.toIdx);
  }

  _CauseRes? cause;
  if (c.role == TacticRole.allowed) cause = _cause(c, cand);

  String? luftSan;
  String? luftSq;
  final mateIn = c.line.mateIn;
  if (c.role == TacticRole.allowed && cand.theme == TacticTheme.backRankMate && mateIn == 1) {
    final l = _findLuft(c);
    if (l != null) {
      luftSan = l.$1;
      luftSq = l.$2;
    }
  }

  final arrows = <TacticArrow>[TacticArrow(actorFrom, actorSq, key: true), ...cand.arrows];

  return TacticFinding(
    theme: cand.theme,
    role: c.role,
    confidence: conf,
    keyMoveUci: key.uci,
    keyMoveSan: key.san,
    actorSquare: actorSq,
    actorFrom: actorFrom,
    actorPiece: key.piece,
    targets: cand.targets,
    pinnedTo: cand.pinnedTo,
    cause: cause?.cause,
    causePiece: cause?.piece,
    materialSwing: c.line.swing,
    mateIn: mateIn,
    arrows: arrows,
    playedSan: c.m.san,
    playedPiece: c.userApplied.piece,
    wonPiece: won,
    wonSquare: wonSq,
    victimDefended: cand.victimDefended,
    attackerPiece: cand.attackerPiece,
    absolutePin: cand.absolutePin,
    pinnedCanMove: cand.pinnedCanMove,
    slider: cand.slider,
    discoveredCheck: cand.discoveredCheck,
    doubleCheck: cand.doubleCheck,
    moverCaptured: cand.moverCaptured,
    moverTargets: cand.moverTargets,
    blockers: cand.blockers,
    backRankNo: cand.backRankNo,
    luftSan: luftSan,
    luftSquare: luftSq,
  );
}

// ---------------------------------------------------------------- линия движка

class _Line {
  final List<_Applied> steps; // steps[0] — ключевой ход выигрывающей стороны S, steps[1] — ответ, ...
  final List<double> mats; // mats[i] — материал S (S минус соперник) после i полуходов; mats[0] — до ключевого хода
  const _Line(this.steps, this.mats);

  /// Индекс шага S, поставившего мат (чётный), или null.
  int? get mateStep {
    for (var j = 0; j < steps.length; j += 2) {
      if (steps[j].mate) return j;
    }
    return null;
  }

  int? get mateIn => mateStep == null ? null : mateStep! ~/ 2 + 1;

  /// Материальный итог для S на чётной глубине (после ответа соперника); при мате — на мате.
  double get swing {
    final ms = mateStep;
    if (ms != null) return mats[ms + 1] - mats[0];
    final n = steps.length;
    final e = n.isEven ? n : n - 1;
    return mats[e] - mats[0];
  }

  /// Первое ПОЗДНЕЕ (не ключевым ходом) взятие стороной S. [squares] == null — любое поле.
  /// Цели отслеживаются: если фигура соперника ушла с поля цели (или забрала что-то и встала на другое),
  /// цель считается стоящей на новом поле. Возвращает тип взятой фигуры и поле, где она стояла после
  /// ключевого хода (для нетрекаемых целей — поле взятия).
  ({String type, int square})? laterCaptureAt(Set<int>? squares) {
    final tracked = <int, int>{for (final q in squares ?? const <int>{}) q: q}; // текущее поле -> исходное
    for (var j = 1; j < steps.length; j++) {
      final s = steps[j];
      if (j.isOdd) {
        // ход соперника: его фигура-цель переезжает
        final origin = tracked.remove(s.fromIdx);
        if (origin != null) tracked[s.toIdx] = origin;
      } else {
        if (s.captured == null) continue;
        if (squares == null) return (type: s.captured!, square: s.toIdx);
        final origin = tracked[s.toIdx];
        if (origin != null) return (type: s.captured!, square: origin);
      }
    }
    return null;
  }

  String? laterCapture(Set<int>? squares) => laterCaptureAt(squares)?.type;
}

/// Применяет линию [pv] (UCI) к позиции [fen]. null, если линия пуста, не начинается с [keyUci],
/// не применяется или короче 2 полуходов (кроме одного хода, который ставит мат).
_Line? _buildLine(String fen, List<String> pv, bool sWhite, String keyUci) {
  if (pv.isEmpty || keyUci.length < 4) return null;
  if (pv.first.length < 4 || pv.first.substring(0, 4) != keyUci.substring(0, 4)) return null;
  var cur = fen;
  final steps = <_Applied>[];
  final mats = <double>[_material(fen, sWhite)];
  for (final uci in pv.take(8)) {
    final r = _apply(cur, uci);
    if (r == null) return null;
    steps.add(r);
    mats.add(_material(r.fen, sWhite));
    cur = r.fen;
    if (r.mate) break;
  }
  if (steps.length < 2 && !steps.first.mate) return null;
  return _Line(steps, mats);
}

/// Материал с точки зрения userWhite (его минус соперника), без королей.
double _material(String fen, bool userWhite) {
  var sum = 0.0;
  for (final c in fen.split(' ').first.split('')) {
    final v = _val[c.toLowerCase()];
    if (v == null) continue; // цифры и '/'
    sum += (_isWhite(c) == userWhite) ? v : -v;
  }
  return sum;
}

// ---------------------------------------------------------------- детекторы

/// Мат по последней горизонтали либо шах по ней с выигрышем материала.
_Cand? _detBackRank(_Ctx c) {
  final line = c.line;
  final tWhite = !c.sWhite;
  final backRank = tWhite ? 0 : 7;
  final rankNo = tWhite ? 1 : 8;

  // 1) мат ладьёй/ферзём по последней горизонтали
  final ms = line.mateStep;
  if (ms != null) {
    final mating = line.steps[ms];
    if ((mating.piece == 'r' || mating.piece == 'q') && mating.toIdx ~/ 8 == backRank) {
      final before = ms == 0 ? c.pos0 : line.steps[ms - 1].fen;
      final bd = _Bd.fromFen(before);
      final kSq = bd.find(tWhite ? 'K' : 'k');
      if (kSq >= 0 && kSq ~/ 8 == backRank) {
        final bl = _backRankBlockers(bd, kSq, tWhite);
        if (bl.pawns.isNotEmpty && bl.others.isEmpty) {
          return _Cand(
            theme: TacticTheme.backRankMate,
            targets: [TacticSquarePiece(_sqName(kSq), 'k')],
            blockers: bl.pawns.map(_sqName).toList(),
            backRankNo: rankNo,
            arrows: [TacticArrow(_sqName(mating.toIdx), _sqName(kSq))],
          );
        }
      }
    }
  }

  // 2) шах ладьёй/ферзём по последней горизонтали, закрытый король, по линии выигрывается материал
  final key = c.key;
  if (key.check && (key.piece == 'r' || key.piece == 'q') && key.toIdx ~/ 8 == backRank) {
    final kSq = c.b1.find(tWhite ? 'K' : 'k');
    if (kSq >= 0 && kSq ~/ 8 == backRank) {
      final bl = _backRankBlockers(c.b1, kSq, tWhite);
      if (bl.pawns.isNotEmpty && bl.others.isEmpty && _allEscapesClosed(c.b1, kSq, tWhite)) {
        return _Cand(
          theme: TacticTheme.backRankMate,
          targets: [TacticSquarePiece(_sqName(kSq), 'k')],
          anyLaterCapture: true,
          blockers: bl.pawns.map(_sqName).toList(),
          backRankNo: rankNo,
          arrows: [TacticArrow(_sqName(key.toIdx), _sqName(kSq))],
        );
      }
    }
  }
  return null;
}

/// Свои фигуры, стоящие на второй горизонтали перед королём на клетках файлов k-1..k+1.
({List<int> pawns, List<int> others}) _backRankBlockers(_Bd bd, int kSq, bool kingWhite) {
  final rank2 = (kingWhite ? 1 : 6) * 8;
  final pawns = <int>[];
  final others = <int>[];
  for (var df = -1; df <= 1; df++) {
    final f = kSq % 8 + df;
    if (f < 0 || f > 7) continue;
    final sq = rank2 + f;
    final p = bd.cells[sq];
    if (p == null || _isWhite(p) != kingWhite) continue;
    (p.toLowerCase() == 'p' ? pawns : others).add(sq);
  }
  return (pawns: pawns, others: others);
}

/// Все клетки второй горизонтали перед королём заняты своими фигурами или бьются соперником.
bool _allEscapesClosed(_Bd bd, int kSq, bool kingWhite) {
  final rank2 = (kingWhite ? 1 : 6) * 8;
  for (var df = -1; df <= 1; df++) {
    final f = kSq % 8 + df;
    if (f < 0 || f > 7) continue;
    final sq = rank2 + f;
    final p = bd.cells[sq];
    if (p != null && _isWhite(p) == kingWhite) continue;
    if (bd.attackersOf(sq, !kingWhite).isNotEmpty) continue;
    return false;
  }
  return true;
}

/// Висящая фигура: ключевой ход берёт фигуру (не пешку), которая не защищена или защищена слабее,
/// чем атакована (по разности ценностей, как раньше в _winsMaterial).
_Cand? _detHanging(_Ctx c) => _hangingGeometry(
      c.b0,
      c.key,
      c.sWhite,
      offset: c.role == TacticRole.allowed ? (_val[c.m.capturedPiece ?? ''] ?? 0.0) : 0.0,
    );

_Cand? _hangingGeometry(_Bd b0, _Applied key, bool sWhite, {double offset = 0}) {
  if (key.captured == null) return null;
  final victim = b0.cells[key.toIdx];
  if (victim == null) return null; // взятие на проходе: пешка
  final vt = victim.toLowerCase();
  if (vt == 'p' || vt == 'k') return null;
  final defended = key.piece != 'k' && b0.attackersOf(key.toIdx, !sWhite).isNotEmpty;
  final net = _val[vt]! - (defended ? _attVal(key.piece) : 0) - offset;
  if (net < _minGain) return null;
  return _Cand(
    theme: TacticTheme.hangingPiece,
    targets: [TacticSquarePiece(_sqName(key.toIdx), vt)],
    confirmSquares: {key.toIdx},
    keyCaptureCounts: true,
    victimDefended: defended,
    attackerPiece: key.piece,
    arrows: [],
  );
}

/// Вилка: ключевой ход ставит фигуру на безопасное поле, откуда она атакует >= 2 фигуры, из которых
/// минимум одна «выигрываемая» (незащищена или ценнее вилкующей), либо короля и такую фигуру.
_Cand? _detFork(_Ctx c) => _forkGeometry(c.b1, c.key, c.sWhite, needMaterial: c.line);

_Cand? _forkGeometry(_Bd b1, _Applied key, bool sWhite, {_Line? needMaterial}) {
  final t = key.piece;
  if (t == 'k') return null;
  final f = key.toIdx;
  if (!b1.isSafe(f)) return null;
  final myVal = _val[t]!;
  final targets = <TacticSquarePiece>[];
  var king = false;
  var winners = 0;
  int? kingSq;
  for (final sq in b1.attacks(f)) {
    final cell = b1.cells[sq];
    if (cell == null || _isWhite(cell) == sWhite) continue;
    final tt = cell.toLowerCase();
    if (tt == 'k') {
      king = true;
      kingSq = sq;
    } else if (tt != 'p') {
      final undefended = b1.attackersOf(sq, !sWhite).isEmpty;
      if (_val[tt]! > myVal || undefended) {
        winners++;
        targets.add(TacticSquarePiece(_sqName(sq), tt));
      }
    }
  }
  if (!(winners >= 2 || (king && winners >= 1))) return null;
  // слоновые и ладейные вилки — только при подтверждённом выигрыше материала по линии
  if ((t == 'b' || t == 'r') && needMaterial != null && needMaterial.mateIn == null && needMaterial.swing < kMediumSwing) {
    return null;
  }
  targets.sort((a, b) => _val[b.piece]!.compareTo(_val[a.piece]!));
  final all = <TacticSquarePiece>[
    if (king) TacticSquarePiece(_sqName(kingSq!), 'k'),
    ...targets,
  ];
  return _Cand(
    theme: TacticTheme.fork,
    targets: all,
    confirmSquares: {for (final x in targets) _sqIdx(x.square)},
    arrows: [for (final x in all) TacticArrow(_sqName(f), x.square)],
  );
}

/// Вскрытое нападение: фигура M уходит с поля F, и слайдер той же стороны, стоявший за F на линии,
/// начинает бить фигуру соперника, которую до хода не бил; сам ход M тоже берёт материал,
/// даёт шах или бьёт «выигрываемую» фигуру (двойной удар).
_Cand? _detDiscovered(_Ctx c) => _discoveredGeometry(c.b0, c.b1, c.key, c.sWhite);

_Cand? _discoveredGeometry(_Bd b0, _Bd b1, _Applied key, bool sWhite) {
  final from = key.fromIdx;
  final to = key.toIdx;
  final enemyKing = b1.find(sWhite ? 'k' : 'K');
  _Cand? best;
  double bestScore = -1;
  for (var x = 0; x < 64; x++) {
    if (x == from || x == to) continue;
    final p = b1.cells[x];
    if (p == null || _isWhite(p) != sWhite) continue;
    final st = p.toLowerCase();
    if (st != 'b' && st != 'r' && st != 'q') continue;
    final dirs = st == 'b' ? _diag : (st == 'r' ? _orth : [..._diag, ..._orth]);
    for (final d in dirs) {
      // до хода ближайшая фигура на луче — та, что ушла
      if (b0.firstOnRay(x, d[0], d[1]) != from) continue;
      final tgt = b1.firstOnRay(x, d[0], d[1]);
      if (tgt < 0) continue;
      final cell = b1.cells[tgt]!;
      if (_isWhite(cell) == sWhite) continue;
      final tt = cell.toLowerCase();
      final isKing = tt == 'k';
      if (!isKing) {
        if (tt == 'p') continue;
        final undefended = b1.attackersOf(tgt, !sWhite).isEmpty;
        if (!(undefended || _val[tt]! > _attVal(st))) continue;
      }
      // второй удар: сама сходившая фигура
      final moverChecks = enemyKing >= 0 && b1.attacks(to).contains(enemyKing);
      final moverTargets = <TacticSquarePiece>[];
      for (final sq in b1.attacks(to)) {
        if (sq == tgt) continue;
        final cc = b1.cells[sq];
        if (cc == null || _isWhite(cc) == sWhite) continue;
        final ct = cc.toLowerCase();
        if (ct == 'k' || ct == 'p') continue;
        final undefended = b1.attackersOf(sq, !sWhite).isEmpty;
        if (undefended || _val[ct]! > _attVal(key.piece)) moverTargets.add(TacticSquarePiece(_sqName(sq), ct));
      }
      final moverCaptured = key.captured;
      if (moverCaptured == null && !moverChecks && moverTargets.isEmpty) continue; // нет второй угрозы
      final discCheck = isKing;
      final dbl = discCheck && moverChecks;
      final double score = (isKing ? 100.0 : _val[tt]!) + (moverCaptured != null ? _val[moverCaptured]! : 0.0);
      if (score <= bestScore) continue;
      bestScore = score;
      final targets = <TacticSquarePiece>[TacticSquarePiece(_sqName(tgt), tt), ...moverTargets];
      best = _Cand(
        theme: TacticTheme.discoveredAttack,
        targets: targets,
        confirmSquares: {tgt, ...moverTargets.map((x) => _sqIdx(x.square))},
        keyCaptureCounts: moverCaptured != null,
        anyLaterCapture: discCheck, // после вскрытого шаха ответ вынужден: любое позднее взятие — следствие
        slider: TacticSquarePiece(_sqName(x), st),
        discoveredCheck: discCheck,
        doubleCheck: dbl,
        moverCaptured: moverCaptured,
        moverTargets: moverTargets,
        arrows: [
          TacticArrow(_sqName(x), _sqName(tgt)),
          for (final mt in moverTargets) TacticArrow(_sqName(to), mt.square),
        ],
      );
    }
  }
  return best;
}

/// Связка и сквозной удар: слайдер, который сходил, смотрит по линии на фигуру A соперника,
/// за которой фигура Z соперника.
_Cand? _detPinSkewer(_Ctx c) => _pinSkewerGeometry(c.b1, c.key, c.sWhite, fenAfterKey: c.key.fen);

_Cand? _pinSkewerGeometry(_Bd b, _Applied key, bool sWhite, {required String fenAfterKey}) {
  final t = key.piece;
  if (t != 'b' && t != 'r' && t != 'q') return null;
  final g = key.toIdx;
  if (!b.isSafe(g)) return null;
  final dirs = t == 'b' ? _diag : (t == 'r' ? _orth : [..._diag, ..._orth]);
  final myAtt = _attVal(t);
  _Cand? skewer;
  for (final d in dirs) {
    final first = b.firstOnRay(g, d[0], d[1]);
    if (first < 0) continue;
    final aCell = b.cells[first]!;
    if (_isWhite(aCell) == sWhite) continue;
    final second = b.firstOnRay(first, d[0], d[1]);
    if (second < 0) continue;
    final zCell = b.cells[second]!;
    if (_isWhite(zCell) == sWhite) continue;
    final a = aCell.toLowerCase();
    final z = zCell.toLowerCase();
    final aSq = _sqName(first);
    final zSq = _sqName(second);

    // связка: A прикрывает короля либо более ценную тяжёлую фигуру
    final pinnedOk = a != 'k' && a != 'p' && (z == 'k' || ((z == 'q' || z == 'r') && _val[z]! > _val[a]!));
    if (pinnedOk) {
      final undefended = b.attackersOf(first, !sWhite).isEmpty;
      final moreAttackers = b.attackersOf(first, sWhite).length > b.attackersOf(first, !sWhite).length;
      if (undefended || myAtt < _val[a]! || moreAttackers) {
        final absolute = z == 'k';
        bool? canMove;
        if (absolute) canMove = _legalMovesFrom(fenAfterKey, aSq) > 0;
        return _Cand(
          theme: TacticTheme.pin,
          targets: [TacticSquarePiece(aSq, a)],
          pinnedTo: TacticSquarePiece(zSq, z),
          confirmSquares: {first, second},
          absolutePin: absolute,
          pinnedCanMove: canMove,
          arrows: [TacticArrow(_sqName(g), aSq), TacticArrow(aSq, zSq)],
        );
      }
    }
    // сквозной удар: впереди более ценная фигура (или король), за ней — фигура, которую можно забрать
    final frontOk = a == 'k' || ((a == 'q' || a == 'r') && z != 'k' && z != 'p' && _val[a]! > _val[z]!);
    if (frontOk && z != 'k' && z != 'p') {
      final undefended = b.attackersOf(second, !sWhite).isEmpty;
      if (undefended || myAtt < _val[z]!) {
        skewer ??= _Cand(
          theme: TacticTheme.skewer,
          targets: [TacticSquarePiece(aSq, a)],
          pinnedTo: TacticSquarePiece(zSq, z),
          confirmSquares: {second},
          arrows: [TacticArrow(_sqName(g), aSq), TacticArrow(aSq, zSq)],
        );
      }
    }
  }
  return skewer;
}

/// Число легальных ходов фигуры на поле [sq] в позиции [fen] (через пакет chess).
int _legalMovesFrom(String fen, String sq) {
  final c = ch.Chess.fromFEN(fen);
  var n = 0;
  for (final raw in c.moves({'verbose': true})) {
    if ((raw as Map)['from'].toString() == sq) n++;
  }
  return n;
}

// ---------------------------------------------------------------- причина (только allowed)

class _CauseRes {
  final TacticCause cause;
  final TacticSquarePiece piece;
  const _CauseRes(this.cause, this.piece);
}

/// Определяет, почему ход пользователя дал сопернику тактику. Проверки только по доске:
/// защитники до и после хода, пустой ход (если нет шаха) и повтор той же темы на позиции без хода.
_CauseRes? _cause(_Ctx c, _Cand cand) {
  final user = c.userApplied;
  final uWhite = c.m.white;
  final bBefore = _Bd.fromFen(c.fenBeforeUser);
  final bAfter = c.b0; // позиция после хода пользователя, соперник ходит

  // защитники «до» только если на момент до хода у пользователя нет шаха (иначе пустой ход незаконен)
  final nullPos = _nullFen(c.fenBeforeUser);

  // позиция до хода: что было бы, если бы соперник ходил сразу тем же ключевым ходом
  bool threatExistedBefore(int targetSq) {
    if (nullPos == null) return false;
    final key = _apply(nullPos, c.key.uci);
    if (key == null) return false;
    final nb = _Bd.fromFen(nullPos);
    final nb1 = _Bd.fromFen(key.fen);
    _Cand? old;
    switch (cand.theme) {
      case TacticTheme.hangingPiece:
        old = _hangingGeometry(nb, key, c.sWhite);
      case TacticTheme.fork:
        old = _forkGeometry(nb1, key, c.sWhite);
      case TacticTheme.discoveredAttack:
        old = _discoveredGeometry(nb, nb1, key, c.sWhite);
      case TacticTheme.pin:
      case TacticTheme.skewer:
        old = _pinSkewerGeometry(nb1, key, c.sWhite, fenAfterKey: key.fen);
      case TacticTheme.backRankMate:
      case TacticTheme.missedTactic:
        old = null;
    }
    if (old == null || old.theme != cand.theme) return false;
    return old.targets.any((t) => _sqIdx(t.square) == targetSq);
  }

  // 1) для мата по последней горизонтали: ладья/ферзь ушли с последней горизонтали
  if (cand.theme == TacticTheme.backRankMate) {
    final backRank = uWhite ? 0 : 7;
    if ((user.piece == 'r' || user.piece == 'q') && user.fromIdx ~/ 8 == backRank && user.toIdx ~/ 8 != backRank) {
      return _CauseRes(TacticCause.removedDefender, TacticSquarePiece(_sqName(user.toIdx), user.piece));
    }
    // мат в один ход существовал уже до хода пользователя (тот же ключевой ход ставил мат на пустом ходу)
    if (c.line.mateIn == 1 && nullPos != null) {
      final old = _apply(nullPos, c.key.uci);
      if (old != null && old.mate) return _CauseRes(TacticCause.ignoredThreat, cand.targets.first);
    }
    return null;
  }

  for (final t in cand.targets) {
    final sq = _sqIdx(t.square);
    final cell = bAfter.cells[sq];
    if (cell == null || _isWhite(cell) != uWhite) continue; // цель — фигура пользователя
    final tp = cell.toLowerCase();
    if (tp == 'k') continue;
    final tsp = TacticSquarePiece(t.square, tp);
    if (sq == user.toIdx) {
      // сходившая фигура сама под ударом
      final defs = bAfter.attackersOf(sq, uWhite);
      return _CauseRes(defs.isEmpty ? TacticCause.leftHanging : TacticCause.walkedIntoTactic, tsp);
    }
    // фигура стояла на месте: проверяем, не убрал ли ход защитника
    final defsBefore = bBefore.attackersOf(sq, uWhite);
    final defsAfter = bAfter.attackersOf(sq, uWhite);
    if (defsBefore.contains(user.fromIdx) && !defsAfter.contains(user.toIdx)) {
      return _CauseRes(TacticCause.removedDefender, tsp);
    }
    if (threatExistedBefore(sq)) return _CauseRes(TacticCause.ignoredThreat, tsp);
  }
  return null;
}

/// FEN с «пустым ходом»: ход передан сопернику. null, если у стороны, которая ходила бы, шах
/// (тогда позиция после пустого хода была бы незаконной).
String? _nullFen(String fen) {
  try {
    if (ch.Chess.fromFEN(fen).in_check) return null;
  } catch (_) {
    return null;
  }
  final p = fen.split(' ');
  if (p.length < 4) return null;
  p[1] = p[1] == 'w' ? 'b' : 'w';
  p[3] = '-';
  return p.join(' ');
}

// ---------------------------------------------------------------- «форточка»

/// Для мата в один ход после хода пользователя: пешечный ход из блокирующих, после которого у соперника
/// нет мата в один ход. Возвращает (SAN хода, освобождённое поле) или null.
(String, String)? _findLuft(_Ctx c) {
  final uWhite = c.m.white;
  final fenB = c.fenBeforeUser;
  final bd = _Bd.fromFen(fenB);
  final kSq = bd.find(uWhite ? 'K' : 'k');
  if (kSq < 0) return null;
  final rank2 = (uWhite ? 1 : 6) * 8;
  final played = _playedUci(c.m);
  final game = ch.Chess.fromFEN(fenB);
  for (var df = -1; df <= 1; df++) {
    final f = kSq % 8 + df;
    if (f < 0 || f > 7) continue;
    final sq = rank2 + f;
    final p = bd.cells[sq];
    if (p == null || p.toLowerCase() != 'p' || _isWhite(p) != uWhite) continue;
    final from = _sqName(sq);
    for (final raw in game.moves({'verbose': true})) {
      final mv = raw as Map;
      if (mv['from'].toString() != from) continue;
      final uci = '${mv['from']}${mv['to']}';
      if (uci == played) continue;
      final san = mv['san'].toString();
      final g2 = ch.Chess.fromFEN(fenB);
      if (!g2.move(san)) continue;
      if (_hasMateInOne(g2)) continue;
      return (san, from);
    }
  }
  return null;
}

bool _hasMateInOne(ch.Chess g) {
  for (final raw in g.moves({'verbose': true})) {
    final san = (raw as Map)['san'].toString();
    final g2 = ch.Chess.fromFEN(g.fen);
    if (g2.move(san) && g2.in_checkmate) return true;
  }
  return false;
}

// ---------------------------------------------------------------- применение хода

class _Applied {
  final String fen; // позиция после хода
  final int fromIdx, toIdx;
  final String piece; // тип сходившей фигуры: p n b r q k
  final String? captured; // тип взятой фигуры (для взятия на проходе — 'p')
  final bool check; // после хода шах стороне, которая ходит дальше
  final bool mate;
  final String san;
  final String uci;
  const _Applied(this.fen, this.fromIdx, this.toIdx, this.piece, this.captured, this.check, this.mate,
      {this.san = '', this.uci = ''});
}

/// Применяет ход в формате UCI (e2e4, e7e8q) через пакет chess. null, если хода нет.
///
/// Тип сходившей фигуры и взятую фигуру берём с НАШЕЙ мини-доски по FEN, а не из
/// словаря пакета chess: в verbose-режиме у ходов нет ключа 'piece'.
_Applied? _apply(String fen, String uci) {
  if (uci.length < 4) return null;
  final from = uci.substring(0, 2);
  final to = uci.substring(2, 4);
  final board = _Bd.fromFen(fen);
  final fromIdx = _sqIdx(from);
  final toIdx = _sqIdx(to);
  if (fromIdx < 0 || fromIdx > 63 || toIdx < 0 || toIdx > 63) return null;
  final mover = board.cells[fromIdx];
  if (mover == null) return null;
  final target = board.cells[toIdx];
  final c = ch.Chess.fromFEN(fen);
  Map? found;
  for (final raw in c.moves({'verbose': true})) {
    final mv = raw as Map;
    if (mv['from'].toString() != from || mv['to'].toString() != to) continue;
    if (uci.length == 5 && !mv['san'].toString().toLowerCase().contains('=${uci[4].toLowerCase()}')) {
      continue;
    }
    found = mv;
    break;
  }
  if (found == null) return null;
  final san = found['san'].toString();
  if (!c.move(san)) return null;
  final mt = mover.toLowerCase();
  var captured = target?.toLowerCase();
  if (captured == null && mt == 'p' && from[0] != to[0]) captured = 'p'; // взятие на проходе
  return _Applied(c.fen, fromIdx, toIdx, mt, captured, c.in_check, c.in_checkmate, san: san, uci: uci);
}

// ---------------------------------------------------------------- мини-доска

int _sqIdx(String s) => (s.codeUnitAt(1) - 49) * 8 + (s.codeUnitAt(0) - 97);
String _sqName(int i) => String.fromCharCodes([97 + i % 8, 49 + i ~/ 8]);
bool _isWhite(String p) => p == p.toUpperCase();

const _diag = [[1, 1], [1, -1], [-1, 1], [-1, -1]];
const _orth = [[1, 0], [-1, 0], [0, 1], [0, -1]];
const _knightD = [[1, 2], [2, 1], [-1, 2], [-2, 1], [1, -2], [2, -1], [-1, -2], [-2, -1]];
const _kingD = [[1, 0], [-1, 0], [0, 1], [0, -1], [1, 1], [1, -1], [-1, 1], [-1, -1]];

/// 64 клетки: индекс = горизонталь * 8 + вертикаль (a1 = 0, h8 = 63).
/// Заглавная буква — белые, строчная — чёрные.
class _Bd {
  final List<String?> cells;
  _Bd(this.cells);

  factory _Bd.fromFen(String fen) {
    final rows = fen.split(' ').first.split('/');
    final cells = List<String?>.filled(64, null);
    for (var r = 0; r < 8; r++) {
      var f = 0;
      for (final sym in rows[r].split('')) {
        final d = int.tryParse(sym);
        if (d != null) {
          f += d;
        } else {
          cells[(7 - r) * 8 + f] = sym;
          f++;
        }
      }
    }
    return _Bd(cells);
  }

  int find(String piece) => cells.indexOf(piece);

  /// Клетки, которые бьёт фигура на [from] (защищаемые свои тоже входят).
  List<int> attacks(int from) {
    final p = cells[from]!;
    final t = p.toLowerCase();
    final f = from % 8, r = from ~/ 8;
    final out = <int>[];
    void add(int nf, int nr) {
      if (nf >= 0 && nf < 8 && nr >= 0 && nr < 8) out.add(nr * 8 + nf);
    }

    if (t == 'p') {
      final dr = _isWhite(p) ? 1 : -1;
      add(f - 1, r + dr);
      add(f + 1, r + dr);
    } else if (t == 'n') {
      for (final d in _knightD) {
        add(f + d[0], r + d[1]);
      }
    } else if (t == 'k') {
      for (final d in _kingD) {
        add(f + d[0], r + d[1]);
      }
    } else {
      final dirs = t == 'b' ? _diag : (t == 'r' ? _orth : [..._diag, ..._orth]);
      for (final d in dirs) {
        var nf = f + d[0], nr = r + d[1];
        while (nf >= 0 && nf < 8 && nr >= 0 && nr < 8) {
          out.add(nr * 8 + nf);
          if (cells[nr * 8 + nf] != null) break;
          nf += d[0];
          nr += d[1];
        }
      }
    }
    return out;
  }

  /// Клетки фигур цвета [byWhite], которые бьют клетку [sq].
  List<int> attackersOf(int sq, bool byWhite) {
    final out = <int>[];
    for (var i = 0; i < 64; i++) {
      final p = cells[i];
      if (p == null || i == sq || _isWhite(p) != byWhite) continue;
      if (attacks(i).contains(sq)) out.add(i);
    }
    return out;
  }

  /// Первая занятая клетка на луче от [from] (саму [from] не считаем), или -1.
  int firstOnRay(int from, int df, int dr) {
    var nf = from % 8 + df, nr = from ~/ 8 + dr;
    while (nf >= 0 && nf < 8 && nr >= 0 && nr < 8) {
      if (cells[nr * 8 + nf] != null) return nr * 8 + nf;
      nf += df;
      nr += dr;
    }
    return -1;
  }

  /// Фигуру на [sq] нельзя просто забрать: на неё не нападают, либо она защищена
  /// и самый дешёвый нападающий не дешевле неё.
  bool isSafe(int sq) {
    final p = cells[sq]!;
    final white = _isWhite(p);
    final enemy = attackersOf(sq, !white);
    if (enemy.isEmpty) return true;
    if (attackersOf(sq, white).isEmpty) return false;
    var minAtt = double.infinity;
    for (final s in enemy) {
      minAtt = math.min(minAtt, _attVal(cells[s]!.toLowerCase()));
    }
    return minAtt >= _val[p.toLowerCase()]!;
  }

  /// Король цвета [white] стоит на своей последней горизонтали, и на второй
  /// горизонтали все три клетки перед ним заняты своими фигурами или под боем.
  bool kingBoxedIn(bool white) {
    final k = find(white ? 'K' : 'k');
    if (k < 0) return false;
    final rank2 = (white ? 1 : 6) * 8;
    for (var df = -1; df <= 1; df++) {
      final f = k % 8 + df;
      if (f < 0 || f > 7) continue;
      final sq = rank2 + f;
      final p = cells[sq];
      if (p != null && _isWhite(p) == white) continue;
      if (attackersOf(sq, !white).isNotEmpty) continue;
      return false;
    }
    return true;
  }
}

// =============================================================================
// СТАРАЯ ЭВРИСТИКА (перенесена из motif_detector.dart без изменений логики).
//
// Нужна как запасной путь для detectMotif: когда у хода нет главной линии движка (bestPv пуст,
// старые разборы, тесты со словом «ответ» без линии) или новый поиск ничего подтверждённого не нашёл.
// Правила здесь «по одному ответу движка» и без проверки материала по линии, поэтому их результат
// нельзя использовать для текстового объяснения, только для статистики мотивов.
//
// Порядок: backRank -> hangingPiece -> fork -> pin/skewer -> missedTactic -> endgameTechnique -> unknown.
// =============================================================================

/// Выигрыш материала пользователем (пунктов), с которого ход считается пропущенной тактикой.
const double _missedTacticGain = 2.0;

/// Старая эвристика мотива ошибки. Никогда не бросает исключений.
MistakeMotif legacyDetectMotif(String fenBefore, MoveAnalysis m, GameAnalysis a, int idx) {
  try {
    return _legacyDetect(fenBefore, m, a, idx);
  } catch (_) {
    return MistakeMotif.unknown;
  }
}

MistakeMotif _legacyDetect(String fenBefore, MoveAnalysis m, GameAnalysis a, int idx) {
  final userWhite = m.white;

  // позиция после хода пользователя (там ходит соперник)
  final String? afterFen = idx + 1 < a.fens.length
      ? a.fens[idx + 1]
      : _apply(fenBefore, m.playedFrom + m.playedTo)?.fen;
  // лучший ответ соперника в этой позиции; у последнего хода партии его нет
  final reply = idx + 1 < a.moves.length ? a.moves[idx + 1].bestUci : '';

  if (afterFen != null && reply.length >= 4) {
    final r = _apply(afterFen, reply);
    if (r != null) {
      final bd = _Bd.fromFen(afterFen); // позиция, в которой соперник выбирает ответ
      final bdAfterReply = _Bd.fromFen(r.fen);
      final userCaptured = _val[m.capturedPiece ?? ''] ?? 0.0;

      if (_lgBackRank(bd, bdAfterReply, r, userWhite, userCaptured)) return MistakeMotif.backRank;
      if (_lgHanging(bd, r, userWhite, userCaptured)) return MistakeMotif.hangingPiece;
      if (_lgFork(bdAfterReply, r, userWhite)) return MistakeMotif.fork;
      final line = _lgPinOrSkewer(bdAfterReply, r, userWhite);
      if (line != null) return line;
    }
  }

  if (_lgMissedTactic(fenBefore, m)) return MistakeMotif.missedTactic;

  if (phaseOfPly(m.ply) == 2 && !_hasQueens(fenBefore)) return MistakeMotif.endgameTechnique;

  return MistakeMotif.unknown;
}

bool _lgBackRank(_Bd before, _Bd afterReply, _Applied r, bool userWhite, double userCaptured) {
  final backRank = userWhite ? 0 : 7;
  final kingSq = before.find(userWhite ? 'K' : 'k');
  if (kingSq < 0 || kingSq ~/ 8 != backRank) return false;

  if (r.mate) return true;

  final heavy = r.piece == 'r' || r.piece == 'q';
  if (!heavy || r.toIdx ~/ 8 != backRank) return false;

  if (r.check && afterReply.kingBoxedIn(userWhite)) return true;
  if (r.captured != null && _lgWinsMaterial(before, r, userWhite, userCaptured)) return true;
  return false;
}

bool _lgHanging(_Bd before, _Applied r, bool userWhite, double userCaptured) {
  if (r.captured == null) return false;
  return _lgWinsMaterial(before, r, userWhite, userCaptured);
}

bool _lgWinsMaterial(_Bd before, _Applied r, bool userWhite, double userCaptured) {
  final victim = before.cells[r.toIdx];
  if (victim == null) return false; // взятие на проходе: пешка, нас не интересует
  final vt = victim.toLowerCase();
  if (vt == 'p' || vt == 'k') return false;
  final defended = r.piece != 'k' && before.attackersOf(r.toIdx, userWhite).isNotEmpty;
  final net = _val[vt]! - (defended ? _attVal(r.piece) : 0) - userCaptured;
  return net >= _minGain;
}

bool _lgFork(_Bd b, _Applied r, bool userWhite) {
  if (r.piece != 'n' && r.piece != 'p' && r.piece != 'q') return false;
  if (!b.isSafe(r.toIdx)) return false;
  final myVal = _val[r.piece]!;
  var winners = 0;
  var king = false;
  for (final sq in b.attacks(r.toIdx)) {
    final cell = b.cells[sq];
    if (cell == null || _isWhite(cell) != userWhite) continue;
    final t = cell.toLowerCase();
    if (t == 'k') {
      king = true;
    } else if (t != 'p') {
      final undefended = b.attackersOf(sq, userWhite).isEmpty;
      if (_val[t]! > myVal || undefended) winners++;
    }
  }
  return winners >= 2 || (king && winners >= 1);
}

MistakeMotif? _lgPinOrSkewer(_Bd b, _Applied r, bool userWhite) {
  final t = r.piece;
  if (t != 'b' && t != 'r' && t != 'q') return null;
  if (!b.isSafe(r.toIdx)) return null;
  final dirs = t == 'b' ? _diag : (t == 'r' ? _orth : [..._diag, ..._orth]);
  final myAtt = _attVal(t);

  for (final d in dirs) {
    final first = b.firstOnRay(r.toIdx, d[0], d[1]);
    if (first < 0) continue;
    final aCell = b.cells[first]!;
    if (_isWhite(aCell) != userWhite) continue; // своя фигура слайдера закрывает линию
    final second = b.firstOnRay(first, d[0], d[1]);
    if (second < 0) continue;
    final bCell = b.cells[second]!;
    if (_isWhite(bCell) != userWhite) continue;
    final a = aCell.toLowerCase();
    final z = bCell.toLowerCase();

    // связка: фигура A прикрывает короля или ферзя
    if (a != 'k' && a != 'p' && (z == 'k' || (z == 'q' && _val[a]! < 9))) {
      final undefended = b.attackersOf(first, userWhite).isEmpty;
      final moreAttackers =
          b.attackersOf(first, !userWhite).length > b.attackersOf(first, userWhite).length;
      if (undefended || myAtt < _val[a]! || moreAttackers) return MistakeMotif.pin;
    }
    // линейный удар: впереди король / ферзь, за ним фигура, которую можно забрать
    if ((a == 'k' || a == 'q') && z != 'k' && z != 'p' && (a == 'k' || _val[a]! > _val[z]!)) {
      final undefended = b.attackersOf(second, userWhite).isEmpty;
      if (undefended || myAtt < _val[z]!) return MistakeMotif.skewer;
    }
  }
  return null;
}

/// Лучшая линия движка для позиции ДО хода выигрывает материал (>= 2 п.) или ставит мат.
bool _lgMissedTactic(String fenBefore, MoveAnalysis m) {
  final signed = m.white ? m.evalBeforeCp : -m.evalBeforeCp;
  if (signed >= _mateCp) return true; // движок видел форсированный мат

  if (m.bestLine.trim().isEmpty) return false;
  final c = ch.Chess.fromFEN(fenBefore);
  final mats = <double>[_material(fenBefore, m.white)];
  for (final san in m.bestLine.trim().split(RegExp(r'\s+'))) {
    if (!c.move(san)) break;
    mats.add(_material(c.fen, m.white));
    if (c.in_checkmate && (mats.length - 1).isOdd) return true; // мат поставил пользователь
  }
  // считаем только на чётной глубине (после ответа соперника), см. шапку файла
  final last = (mats.length - 1).isEven ? mats.length - 1 : mats.length - 2;
  if (last <= 0) return false;
  return mats[last] - mats[0] >= _missedTacticGain;
}

bool _hasQueens(String fen) {
  final placement = fen.split(' ').first;
  return placement.contains('q') || placement.contains('Q');
}

/// Материальный итог линии [pv] из позиции [fen] для стороны [sideWhite] на чётной глубине
/// (после ответа соперника), в пешках. Мат стороной [sideWhite] даёт 1000. Линия не
/// применяется или короче 2 полуходов (и не мат) -> null. Нужна для проверки движком глубже.
double? lineSwing(String fen, List<String> pv, bool sideWhite) {
  try {
    var cur = fen;
    final mats = <double>[_material(fen, sideWhite)];
    var n = 0;
    for (final uci in pv.take(8)) {
      final r = _apply(cur, uci);
      if (r == null) return null;
      n++;
      mats.add(_material(r.fen, sideWhite));
      cur = r.fen;
      if (r.mate) return n.isOdd ? 1000.0 : -1000.0;
    }
    final last = n.isEven ? n : n - 1;
    if (last < 2) return null;
    return mats[last] - mats[0];
  } catch (_) {
    return null;
  }
}
