import 'chesscom_api.dart';
import 'stats.dart';

// ================= Название дебюта из PGN (chess.com и Lichess) =================

class OpeningName {
  final String family; // например, «Sicilian Defense»
  final String variation; // например, «Najdorf Variation» (может быть пустой)
  final String eco;
  const OpeningName(this.family, this.variation, this.eco);
}

final _ecoRe = RegExp(r'\[ECO "([^"]*)"\]');
final _urlRe = RegExp(r'\[ECOUrl "([^"]*)"\]');
final _openingRe = RegExp(r'\[Opening "([^"]*)"\]');
final _ecoCodeRe = RegExp(r'^[A-E]\d{2}$');
final _moveTokenRe = RegExp(r'^\d+\.');

// chess.com пишет названия через дефис и без апострофов, поэтому чиним самые частые
const _nameFixes = {
  'Caro Kann': 'Caro-Kann',
  'Nimzo Indian': 'Nimzo-Indian',
  'Nimzo Larsen': 'Nimzo-Larsen',
  'Smith Morra': 'Smith-Morra',
  'Semi Slav': 'Semi-Slav',
  'Queens ': "Queen's ",
  'Kings ': "King's ",
  'Bishops ': "Bishop's ",
  'Alekhines ': "Alekhine's ",
  'Owens ': "Owen's ",
  'Petrovs ': "Petrov's ",
};

const _familyKeys = [' Defense', ' Opening', ' Game', ' Gambit', ' Attack', ' System'];

String _nameFromUrl(String url) {
  var slug = url.split('?').first.split('/').last;
  try {
    slug = Uri.decodeComponent(slug);
  } catch (_) {}
  var parts = slug.split('-');
  if (parts.isNotEmpty && _ecoCodeRe.hasMatch(parts.first)) parts = parts.sublist(1);
  final words = <String>[];
  for (final w in parts) {
    if (_moveTokenRe.hasMatch(w)) break; // дальше идут ходы, например «4.dxc5-Nc6»
    words.add(w);
  }
  var name = '${words.join(' ')} ';
  _nameFixes.forEach((k, v) => name = name.replaceAll(k, v));
  return name.trim();
}

String _familyOf(String name) {
  var best = -1;
  var bestEnd = 0;
  for (final k in _familyKeys) {
    final i = name.indexOf(k);
    if (i >= 0 && (best < 0 || i < best)) {
      best = i;
      bestEnd = i + k.length;
    }
  }
  return best < 0 ? name : name.substring(0, bestEnd);
}

/// Достаёт дебют из заголовков PGN. Если у партии нет ECOUrl, использует код ECO.
OpeningName? parseOpening(String pgn) {
  final eco = _ecoRe.firstMatch(pgn)?.group(1) ?? '';
  final url = _urlRe.firstMatch(pgn)?.group(1);
  if (url != null && url.isNotEmpty) {
    final name = _nameFromUrl(url);
    if (name.isNotEmpty) {
      final fam = _familyOf(name);
      return OpeningName(fam, name.substring(fam.length).trim(), eco);
    }
  }
  // Lichess: [Opening "Sicilian Defense: Najdorf Variation"]
  final lichess = _openingRe.firstMatch(pgn)?.group(1);
  if (lichess != null && lichess.isNotEmpty && lichess != '?') {
    final name = lichess.replaceAll(':', '').replaceAll(RegExp(r'\s+'), ' ').trim();
    final fam = _familyOf(name);
    return OpeningName(fam, name.substring(fam.length).trim(), eco);
  }
  if (eco.isNotEmpty) return OpeningName('Дебют $eco', '', eco);
  return null;
}

/// Русские названия самых частых семейств дебютов (остальные показываются как есть).
const kOpeningRu = {
  'Sicilian Defense': 'Сицилианская защита',
  'French Defense': 'Французская защита',
  'Caro-Kann Defense': 'Защита Каро-Канн',
  'Scandinavian Defense': 'Скандинавская защита',
  'Pirc Defense': 'Защита Пирца',
  "Alekhine's Defense": 'Защита Алёхина',
  'Philidor Defense': 'Защита Филидора',
  'Modern Defense': 'Современная защита',
  'Slav Defense': 'Славянская защита',
  "King's Indian Defense": 'Староиндийская защита',
  "Queen's Indian Defense": 'Ферзевоиндийская защита',
  'Nimzo-Indian Defense': 'Защита Нимцовича',
  'Dutch Defense': 'Голландская защита',
  'Benoni Defense': 'Защита Бенони',
  'Italian Game': 'Итальянская партия',
  'Scotch Game': 'Шотландская партия',
  'Vienna Game': 'Венская партия',
  'Four Knights Game': 'Партия четырёх коней',
  'Two Knights Defense': 'Защита двух коней',
  'Russian Game': 'Русская партия',
  "Petrov's Defense": 'Русская партия (защита Петрова)',
  'Ruy Lopez Opening': 'Испанская партия',
  'Center Game': 'Центральная партия',
  "Bishop's Opening": 'Слоновая партия',
  "King's Gambit": 'Королевский гамбит',
  "Queen's Gambit": 'Ферзевый гамбит',
  'Danish Gambit': 'Датский гамбит',
  'Evans Gambit': 'Гамбит Эванса',
  'Englund Gambit': 'Гамбит Энглунда',
  'English Opening': 'Английское начало',
  'Reti Opening': 'Начало Рети',
  'Catalan Opening': 'Каталонское начало',
  'London System': 'Лондонская система',
  "King's Pawn Opening": 'Дебют королевской пешки',
  "Queen's Pawn Opening": 'Дебют ферзевой пешки',
  "Owen's Defense": 'Защита Оуэна',
};

// ================= Статистика по дебютам =================

class OpeningStat {
  final String name;
  int games = 0;
  int wins = 0;
  int draws = 0;
  int losses = 0;
  int analyzed = 0; // у скольких партий есть разбор
  int openingErrors = 0; // неточности и ошибки в первых 10 ходах (по разобранным)
  final Map<String, OpeningStat> variations = {};

  OpeningStat(this.name);

  void add(GameInfo g, GameSummary? s) {
    games++;
    switch (g.outcome) {
      case 'win':
        wins++;
      case 'draw':
        draws++;
      default:
        losses++;
    }
    if (s != null) {
      analyzed++;
      openingErrors += s.phaseErrors.isEmpty ? 0 : s.phaseErrors[0];
    }
  }

  /// Очки в долях: победа = 1, ничья = 0.5.
  double get score => games == 0 ? 0 : (wins + 0.5 * draws) / games;
  double? get errorsPerGame => analyzed == 0 ? null : openingErrors / analyzed;
  String? get ru => kOpeningRu[name];
}

// ================= Ловушки =================

class Trap {
  final String id;
  final String name;
  final String desc;
  final List<String> moves; // в обычной нотации (SAN), ходы обеих сторон подряд
  final bool victimIsWhite; // кто попадает в ловушку
  const Trap(this.id, this.name, this.desc, this.moves, {required this.victimIsWhite});
}

/// Небольшой справочник известных ловушек. Каждая последовательность проверена на легальность.
const kTraps = <Trap>[
  Trap(
    'scholar',
    'Детский мат',
    'Ферзь и слон целятся в пункт f7. Если чёрные его не защитили (например, сыграли …Nf6?), следует Qxf7#.',
    ['e4', 'e5', 'Qh5', 'Nc6', 'Bc4', 'Nf6', 'Qxf7#'],
    victimIsWhite: false,
  ),
  Trap(
    'fool',
    'Дурацкий мат',
    'Самый быстрый мат: ходы f3 и g4 открывают диагональ к королю белых, и ферзь ставит мат на h4.',
    ['f3', 'e5', 'g4', 'Qh4#'],
    victimIsWhite: true,
  ),
  Trap(
    'legal',
    'Ловушка Легаля',
    'Белые жертвуют ферзя (Nxe5!). Если чёрные его берут, лёгкие фигуры ставят мат: Bxf7+ и Nd5#.',
    ['e4', 'e5', 'Nf3', 'd6', 'Bc4', 'Bg4', 'Nc3', 'g6', 'Nxe5', 'Bxd1', 'Bxf7+', 'Ke7', 'Nd5#'],
    victimIsWhite: false,
  ),
  Trap(
    'fried',
    'Атака «Жареная печень»',
    'В защите двух коней взятие …Nxd5? позволяет белым пожертвовать коня на f7 и начать сильную атаку на короля. Правильно было …Na5.',
    ['e4', 'e5', 'Nf3', 'Nc6', 'Bc4', 'Nf6', 'Ng5', 'd5', 'exd5', 'Nxd5', 'Nxf7'],
    victimIsWhite: false,
  ),
  Trap(
    'elephant',
    'Слоновья ловушка',
    'В ферзевом гамбите конь берёт пешку d5, но после …Nxd5! Bxd8 Bb4+ чёрные возвращают ферзя и остаются с лишней фигурой.',
    ['d4', 'd5', 'c4', 'e6', 'Nc3', 'Nf6', 'Bg5', 'Nbd7', 'cxd5', 'exd5', 'Nxd5', 'Nxd5'],
    victimIsWhite: true,
  ),
  Trap(
    'budapest',
    'Ловушка Кининджера',
    'В венгерском гамбите белые берут слона (axb4?), и чёрные ставят мат конём: Nd3#.',
    ['d4', 'Nf6', 'c4', 'e5', 'dxe5', 'Ng4', 'Bf4', 'Nc6', 'Nf3', 'Bb4+', 'Nbd2', 'Qe7', 'a3', 'Ngxe5', 'axb4', 'Nd3#'],
    victimIsWhite: true,
  ),
  Trap(
    'caro',
    'Мат конём в Каро-Канн',
    'После …Ngf6? следует Nd6#: матующий ход конём в линии с Qe2.',
    ['e4', 'c6', 'd4', 'd5', 'Nc3', 'dxe4', 'Nxe4', 'Nd7', 'Qe2', 'Ngf6', 'Nd6#'],
    victimIsWhite: false,
  ),
  Trap(
    'lasker',
    'Ловушка Ласкера',
    'В контргамбите Альбина чёрные превращают пешку в коня (…fxg1=N+) и выигрывают материал.',
    ['d4', 'd5', 'c4', 'e5', 'dxe5', 'd4', 'e3', 'Bb4+', 'Bd2', 'dxe3', 'Bxb4', 'exf2+', 'Ke2', 'fxg1=N+'],
    victimIsWhite: true,
  ),
];

String _clean(String s) => s.replaceAll(RegExp(r'[+#!?]'), '');

class TrapHit {
  final Trap trap;
  final GameInfo game;
  final bool userFell; // true = вы попались, false = вы применили ловушку
  const TrapHit(this.trap, this.game, this.userFell);
}

// ================= Отчёт =================

class OpeningsReport {
  final List<OpeningStat> families; // по числу партий
  final int known; // партий, у которых известен дебют
  final int unknown;
  final List<TrapHit> traps;
  const OpeningsReport(this.families, this.known, this.unknown, this.traps);

  static const empty = OpeningsReport([], 0, 0, []);

  List<OpeningStat> get _qualified => families.where((f) => f.games >= 3).toList();

  /// Лучший и худший дебют по очкам (только среди дебютов минимум с тремя партиями).
  OpeningStat? get best {
    final q = _qualified;
    if (q.length < 2) return null;
    q.sort((a, b) => b.score != a.score ? b.score.compareTo(a.score) : b.games.compareTo(a.games));
    return q.first;
  }

  OpeningStat? get worst {
    final q = _qualified;
    if (q.length < 2) return null;
    q.sort((a, b) => a.score != b.score ? a.score.compareTo(b.score) : b.games.compareTo(a.games));
    return q.first;
  }

  /// [white]: null = все партии, true = только белыми, false = только чёрными.
  factory OpeningsReport.build(List<GameInfo> games, AnalysisStore store, {bool? white}) {
    final map = <String, OpeningStat>{};
    var known = 0, unknown = 0;
    for (final g in games) {
      if (white != null && g.userIsWhite != white) continue;
      final o = parseOpening(g.pgn);
      if (o == null) {
        unknown++;
        continue;
      }
      known++;
      final s = store.of(g.url);
      final fam = map.putIfAbsent(o.family, () => OpeningStat(o.family));
      fam.add(g, s);
      final vName = o.variation.isEmpty ? 'Основная линия' : o.variation;
      fam.variations.putIfAbsent(vName, () => OpeningStat(vName)).add(g, s);
    }
    final families = map.values.toList()
      ..sort((a, b) => b.games != a.games ? b.games.compareTo(a.games) : a.name.compareTo(b.name));

    // ловушки ищем по всем партиям, независимо от выбранного цвета
    final hits = <TrapHit>[];
    for (final g in games) {
      if (g.pgn.isEmpty) continue;
      final sans = pgnToSans(g.pgn).map(_clean).toList();
      for (final t in kTraps) {
        if (sans.length < t.moves.length) continue;
        var ok = true;
        for (var i = 0; i < t.moves.length; i++) {
          if (sans[i] != _clean(t.moves[i])) {
            ok = false;
            break;
          }
        }
        if (ok) hits.add(TrapHit(t, g, t.victimIsWhite == g.userIsWhite));
      }
    }
    return OpeningsReport(families, known, unknown, hits);
  }
}
