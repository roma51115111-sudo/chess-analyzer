// lib/tactic_text.dart
//
// Текст тактического объяснения по TacticFinding (см. tactics.dart).
//
// Каждое слово берётся из проверенных полей находки: фигуры, поля, SAN ключевого хода, причина
// (cause), что берётся по линии (wonPiece), мат в N. Если поля нет, фраза про него не пишется.
// Уровень уверенности меняет глагол: high — «теряется», medium — «мог выиграть».
// Про причину самого игрока ничего не говорится: тексты нейтральные, про позицию.
//
// Для озвучки (spoken) шахматная нотация заменяется словами: «конь ходит на d6 с шахом».

import 'analyzer.dart';
import 'ru_pieces.dart';
import 'tactics.dart';

/// Режим показа: off — как раньше, teaser — одна строка бесплатно, full — полное объяснение (Pro).
enum TacticMode { off, teaser, full }

class TacticExplanation {
  final String title;
  final String body;
  final String spoken;
  final List<TacticArrow> arrows;
  final TacticConfidence confidence;

  /// Общее название темы без деталей («вилка», «связка»): для строки в бесплатном режиме.
  final String themeName;
  final TacticFinding finding;

  const TacticExplanation({
    required this.title,
    required this.body,
    required this.spoken,
    required this.arrows,
    required this.confidence,
    required this.themeName,
    required this.finding,
  });

  /// Блок для комментария Pro: «Тактика: <title>. <body>».
  String get fullBlock => 'Тактика: $title. $body';

  /// Строка для бесплатного режима: только название темы, без цифр и деталей.
  String get teaserLine => 'Найден тактический мотив: $themeName. Подробное объяснение: в Pro.';
}

/// Название темы без деталей (родительный не нужен: «Найден тактический мотив: вилка»).
String tacticThemeName(TacticFinding f) => switch (f.theme) {
      TacticTheme.fork => 'вилка',
      TacticTheme.pin => 'связка',
      TacticTheme.skewer => 'сквозной удар',
      TacticTheme.hangingPiece => 'висящая фигура',
      TacticTheme.backRankMate => f.mateIn != null ? 'мат по последней горизонтали' : 'удар по последней горизонтали',
      TacticTheme.discoveredAttack => 'вскрытое нападение',
      TacticTheme.missedTactic => 'тактика',
    };

/// Объяснение для находки. null, если находку показывать нельзя (low или нет шаблона текста).
///
/// [seed] задаёт выбор формулировки (детерминированно, как в coach.dart). [userIsWhite] сейчас
/// на текст не влияет (цвет фигур в тексте не называется), параметр оставлен для единообразия.
TacticExplanation? tacticText(TacticFinding f, {String seed = '', bool? userIsWhite}) {
  if (!f.explainable) return null;
  final idx = (_hash(seed) + _hash(f.keyMoveUci) + f.keyMoveSan.length) & 0x7fffffff;
  final written = _Text(f, idx, spoken: false);
  final spoken = _Text(f, idx, spoken: true);
  final body = written.body();
  if (body.isEmpty) return null;
  return TacticExplanation(
    title: written.title(),
    body: body,
    spoken: spoken.body(),
    arrows: f.arrows,
    confidence: f.confidence,
    themeName: tacticThemeName(f),
    finding: f,
  );
}

/// Находка и текст для хода [m] прямо по данным разбора (без кеша и без проверки движком глубже).
/// Нужна, когда вызывающий код хочет получить объяснение одной строкой. Только для ходов пользователя.
TacticExplanation? explainTactic(
  MoveAnalysis m,
  List<MoveAnalysis> moves,
  List<String> fens, {
  String seedText = '',
  bool? userIsWhite,
}) {
  try {
    if (m.ply < 0 || m.ply >= fens.length) return null;
    final a = GameAnalysis(moves, const [], fens, 0, 0);
    final f = findTactic(fens[m.ply], m, a, m.ply);
    if (f == null) return null;
    return tacticText(f, seed: '$seedText#${m.ply}', userIsWhite: userIsWhite);
  } catch (_) {
    return null;
  }
}

int _hash(String s) {
  var h = 17;
  for (final c in s.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return h;
}

String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

String _join(List<String> parts) {
  if (parts.isEmpty) return '';
  if (parts.length == 1) return parts.first;
  return '${parts.sublist(0, parts.length - 1).join(', ')} и ${parts.last}';
}

class _Text {
  final TacticFinding f;
  final int idx;
  final bool spoken;
  _Text(this.f, this.idx, {required this.spoken});

  bool get allowed => f.role == TacticRole.allowed;
  bool get high => f.confidence == TacticConfidence.high;

  T _pick<T>(List<T> l, [int salt = 0]) => l[(idx + salt * 7) % l.length];

  // ---------------------------------------------------------- куски

  /// Ключевой ход: SAN в тексте, слова в озвучке.
  String get k {
    if (!spoken) return f.keyMoveSan;
    final san = f.keyMoveSan;
    final cap = san.contains('x');
    final mate = san.contains('#');
    final check = san.contains('+');
    var s = '${pieceNom(f.actorPiece)} ходит на ${f.actorSquare}';
    if (cap) s = '${pieceNom(f.actorPiece)} берёт на ${f.actorSquare}';
    if (mate) {
      s += ' с матом';
    } else if (check) {
      s += ' с шахом';
    }
    return s;
  }

  /// «После Bc4» / «После этого хода».
  String get afterPlayed => spoken ? 'После этого хода' : 'После ${f.playedSan}';

  /// «Ход Bc4» / «Этот ход».
  String get thePlayed => spoken ? 'Этот ход' : 'Ход ${f.playedSan}';

  String sp(TacticSquarePiece t) => '${pieceAcc(t.piece)} ${t.square}';
  String nomSq(TacticSquarePiece t) => '${pieceNom(t.piece)} ${t.square}';

  String get targetsAcc => _join(f.targets.map(sp).toList());

  /// Хвост про итог линии.
  String get suffix {
    final won = f.wonPiece;
    if (f.mateIn != null && f.theme != TacticTheme.backRankMate) {
      return ', а дальше линия ведёт к мату в ${f.mateIn}';
    }
    if (won == null) return '';
    final sq = f.wonSquare == null ? '' : ' ${f.wonSquare}';
    if (allowed) {
      return high ? ', и ${pieceNom(won)}$sq теряется' : ', и соперник мог выиграть ${pieceAcc(won)}$sq';
    }
    return high ? ', и ${pieceNom(won)}$sq выигрывается' : ', и можно было выиграть ${pieceAcc(won)}$sq';
  }

  /// Первая часть про причину (только allowed). Заканчивается двоеточием и пробелом, либо пусто.
  String get causeLead {
    final c = f.cause;
    final cp = f.causePiece;
    if (!allowed || c == null || cp == null) return '';
    switch (c) {
      case TacticCause.leftHanging:
        return '$afterPlayed ${pieceNom(cp.piece)} ${cp.square} '
            '${pastForm(cp.piece, 'остался', 'осталась')} без защиты: ';
      case TacticCause.removedDefender:
        if (f.theme == TacticTheme.backRankMate) {
          final rank = f.backRankNo == 8 ? 'восьмой' : 'первой';
          return '$afterPlayed ${pieceNom(cp.piece)} '
              '${pastForm(cp.piece, 'ушёл', 'ушла')} с $rank горизонтали: ';
        }
        return '$thePlayed убрал защитника у ${pieceGen(cp.piece)} ${cp.square}: ';
      case TacticCause.ignoredThreat:
        return spoken ? 'Угроза была уже до этого хода: ' : 'Угроза была уже до хода ${f.playedSan}: ';
      case TacticCause.walkedIntoTactic:
        return '$thePlayed ставит ${pieceAcc(cp.piece)} ${cp.square} под удар: ';
    }
  }

  /// Начало для missed: «Здесь было Nxe5: » (вариантов несколько).
  String get missedLead => spoken
      ? 'Здесь можно было сыграть так: $k: '
      : _pick(<String>['Здесь было $k: ', 'Сильнее было $k: ', 'Можно было сыграть $k: ']);

  /// Ключевой ход без пометки шаха/мата (для озвучки): «конь ходит на d6».
  String get kPlain => spoken ? '${pieceNom(f.actorPiece)} ходит на ${f.actorSquare}' : f.keyMoveSan;

  /// Подлежащее: в тексте при allowed — SAN («Bb4 связывает…»), иначе название фигуры.
  String subj({required bool sentenceStart}) {
    if (allowed && !spoken) return k;
    final n = pieceNom(f.actorPiece);
    return sentenceStart ? _cap(n) : n;
  }

  // ---------------------------------------------------------- заголовок

  String title() {
    switch (f.theme) {
      case TacticTheme.fork:
        final king = f.targets.any((t) => t.piece == 'k');
        return king ? 'Королевская вилка' : 'Вилка ${pieceIns(f.actorPiece)}';
      case TacticTheme.pin:
        return 'Связка';
      case TacticTheme.skewer:
        return 'Сквозной удар';
      case TacticTheme.hangingPiece:
        return 'Висящая фигура';
      case TacticTheme.backRankMate:
        return f.mateIn != null ? 'Мат по последней горизонтали' : 'Удар по последней горизонтали';
      case TacticTheme.discoveredAttack:
        return f.doubleCheck ? 'Двойной шах' : (f.discoveredCheck ? 'Вскрытый шах' : 'Вскрытое нападение');
      case TacticTheme.missedTactic:
        return '';
    }
  }

  // ---------------------------------------------------------- тело

  String body() {
    final s = _raw();
    return spoken ? _cap(s) : s;
  }

  String _raw() => switch (f.theme) {
        TacticTheme.fork => _fork(),
        TacticTheme.pin => _pin(),
        TacticTheme.skewer => _skewer(),
        TacticTheme.hangingPiece => _hanging(),
        TacticTheme.backRankMate => _backRank(),
        TacticTheme.discoveredAttack => _discovered(),
        TacticTheme.missedTactic => '',
      };

  String _fork() {
    final act = pieceIns(f.actorPiece);
    final what = 'вилка $act на $targetsAcc';
    if (!allowed) return '$missedLead$what$suffix.';
    final c = causeLead;
    if (c.isNotEmpty) return '$c$k — $what$suffix.';
    return _pick(<String>[
      '$afterPlayed соперник мог сыграть $k — $what$suffix.',
      '$afterPlayed возможна $what: $k$suffix.',
    ]);
  }

  String _pronoun(String piece) => pieceIsFeminine(piece) ? 'она' : 'он';

  String _pin() {
    final a = f.targets.first;
    final z = f.pinnedTo;
    if (z == null) return '';
    final head = allowed ? causeLead : missedLead;
    final verb = '${subj(sentenceStart: head.isEmpty)} связывает ${sp(a)} с ${pieceIns(z.piece)} ${z.square}';
    final String detail;
    if (f.absolutePin && f.pinnedCanMove == false) {
      detail = ': ${_pronoun(a.piece)} не может ходить';
    } else if (f.absolutePin) {
      detail = ': ${_pronoun(a.piece)} может ходить только по линии связки';
    } else {
      detail = ': если ${pieceNom(a.piece)} уйдёт, ${pieceNom(z.piece)} ${z.square} окажется под ударом';
    }
    return '$head$verb$detail$suffix.';
  }

  String _skewer() {
    final a = f.targets.first;
    final z = f.pinnedTo;
    if (z == null) return '';
    final front = a.piece == 'k'
        ? 'шах королю ${a.square}, а за ним на той же линии ${nomSq(z)}'
        : '${nomSq(a)} под боем, а за ним на той же линии ${nomSq(z)}';
    final head = allowed ? causeLead : missedLead;
    final core = allowed ? '$k — сквозной удар: $front' : 'сквозной удар: $front';
    return '$head$core$suffix.';
  }

  String _discovered() {
    final s = f.slider;
    if (s == null || f.targets.isEmpty) return '';
    final t = f.targets.first;
    final base = t.piece == 'k'
        ? '${pieceNom(s.piece)} ${s.square} открывается и даёт шах королю ${t.square}'
        : '${pieceNom(s.piece)} ${s.square} открывается и бьёт ${sp(t)}';
    final String mover;
    if (f.doubleCheck) {
      mover = ', и ${pieceNom(f.actorPiece)} тоже даёт шах';
    } else if (f.moverCaptured != null) {
      mover = ', а ${pieceNom(f.actorPiece)} забирает ${pieceAcc(f.moverCaptured)}';
    } else if (f.moverTargets.isNotEmpty) {
      mover = ', а ${pieceNom(f.actorPiece)} сам бьёт ${sp(f.moverTargets.first)}';
    } else {
      mover = '';
    }
    if (!allowed) return '${missedLead}после хода $base$mover$suffix.';
    final c = causeLead;
    if (c.isNotEmpty) return '$c$k — $base$mover$suffix.';
    final name = f.doubleCheck ? 'двойной шах' : (f.discoveredCheck ? 'вскрытый шах' : 'вскрытое нападение');
    return '$k — $name: $base$mover$suffix.';
  }

  String _hanging() {
    final v = f.targets.first;
    final vn = nomSq(v);
    final va = pieceAcc(v.piece);
    final defended = f.victimDefended;
    final noDef = '${pastForm(v.piece, 'остался', 'осталась')} без защиты';
    if (!allowed) {
      final why = defended
          ? 'защита слабее атаки'
          : '${pieceNom(v.piece)} ${pastForm(v.piece, 'стоял', 'стояла')} без защиты';
      return '${_pick(<String>['Здесь можно было забрать', 'Можно было забрать'])} ${sp(v)}: $k, $why.';
    }
    final takes = high ? 'забирает' : 'мог забрать';
    final act = spoken ? pieceNom(f.actorPiece) : k;
    switch (f.cause) {
      case TacticCause.leftHanging:
        return '$afterPlayed $vn $noDef: $act $takes $va.';
      case TacticCause.removedDefender:
        final state = defended ? '${pastForm(v.piece, 'защищён', 'защищена')} слабее, чем атакован' : noDef;
        return '$thePlayed убрал защитника: $vn $state, и $act $takes $va.';
      case TacticCause.ignoredThreat:
        return '${_cap(vn)} ${pastForm(v.piece, 'был', 'была')} под боем ещё до этого хода, и угроза осталась: '
            '$act $takes $va.';
      case TacticCause.walkedIntoTactic:
        return '$afterPlayed $vn стоит под боем ${pieceGen(f.attackerPiece)}: $act $takes $va.';
      case null:
        return '$afterPlayed можно забрать ${sp(v)}: $k, ${defended ? 'защита слабее атаки' : 'защиты нет'}.';
    }
  }

  String _backRank() {
    final bl = f.blockers;
    if (bl.isEmpty || f.backRankNo == 0) return '';
    final rank = f.backRankNo == 8 ? 'восьмой' : 'первой';
    final pawns = bl.length == 1 ? 'пешкой ${bl.first}' : 'пешками ${bl.join(', ')}';
    final String end;
    if (f.mateIn == 1) {
      end = spoken ? '$kPlain, и это мат по $rank горизонтали' : '$k ставит мат по $rank горизонтали';
    } else if (f.mateIn != null) {
      end = spoken
          ? 'ход ${pieceGen(f.actorPiece)} на ${f.actorSquare} ведёт к мату по $rank горизонтали (мат в ${f.mateIn})'
          : '$k ведёт к мату по $rank горизонтали (мат в ${f.mateIn})';
    } else {
      end = spoken ? '$kPlain с шахом по $rank горизонтали' : '$k — шах по $rank горизонтали$suffix';
    }
    final lead = allowed ? causeLead : '';
    final who = lead.isEmpty ? (allowed ? 'Король' : 'Король соперника') : (allowed ? 'король' : 'король соперника');
    final luft = (allowed && f.luftSan != null && f.luftSquare != null && f.cause == TacticCause.ignoredThreat)
        ? (spoken
            ? ' Был ход, который давал королю поле ${f.luftSquare}: мата в один ход тогда не было.'
            : ' Вместо этого ход ${f.luftSan} давал королю поле ${f.luftSquare}: мата в один ход уже не было.')
        : '';
    return '$lead$who закрыт собственными $pawns, и $end.$luft';
  }
}
