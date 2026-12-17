import 'dart:convert';
import 'package:flutter/foundation.dart' show compute;
import 'package:http/http.dart' as http;

const _headers = {
  // chess.com просит указывать контакт в User-Agent
  'User-Agent': 'ChessAnalyzer/0.1 (contact: your@email.com)',
};

const _drawResults = {
  'agreed', 'repetition', 'stalemate', 'insufficient', '50move', 'timevsinsufficient',
};

class GameInfo {
  final String pgn;
  final String url;
  final String timeClass;
  final DateTime date;
  final bool userIsWhite;
  final String opponent;
  final int? userRating;
  final int? opponentRating;
  final String outcome; // win | loss | draw

  /// Контроль времени: базовое время и прибавка за ход, в секундах.
  /// null для дневных партий («1/86400») и если контроль не удалось разобрать.
  final int? baseSeconds;
  final int? incrementSeconds;

  GameInfo({
    required this.pgn,
    required this.url,
    required this.timeClass,
    required this.date,
    required this.userIsWhite,
    required this.opponent,
    required this.userRating,
    required this.opponentRating,
    required this.outcome,
    this.baseSeconds,
    this.incrementSeconds,
  });

  /// Остаток на часах (сек) после каждого полухода, по порядку ходов, или null,
  /// если часов нет (дневная партия или в PGN нет комментариев [%clk]).
  /// Длина списка совпадает с длиной pgnToSans(pgn).
  List<int?>? get clocks {
    if (timeClass == 'daily') return null;
    final c = pgnToClocks(pgn);
    return c.any((e) => e != null) ? c : null;
  }

  factory GameInfo.fromJson(Map<String, dynamic> j, String user) {
    final w = j['white'] as Map<String, dynamic>;
    final b = j['black'] as Map<String, dynamic>;
    final isWhite = (w['username'] as String).toLowerCase() == user.toLowerCase();
    final me = isWhite ? w : b;
    final opp = isWhite ? b : w;
    final r = me['result'] as String;
    final pgn = j['pgn'] as String? ?? '';
    final tc = parseTimeControl((j['time_control'] as String?) ?? pgnHeader(pgn, 'TimeControl'));
    return GameInfo(
      pgn: pgn,
      url: j['url'] as String? ?? '',
      timeClass: j['time_class'] as String? ?? '',
      date: DateTime.fromMillisecondsSinceEpoch(((j['end_time'] as int?) ?? 0) * 1000),
      userIsWhite: isWhite,
      opponent: opp['username'] as String,
      userRating: me['rating'] as int?,
      opponentRating: opp['rating'] as int?,
      outcome: r == 'win' ? 'win' : (_drawResults.contains(r) ? 'draw' : 'loss'),
      baseSeconds: tc.$1,
      incrementSeconds: tc.$2,
    );
  }
}

class RatingInfo {
  final int rating;
  final int games;
  const RatingInfo(this.rating, this.games);
}

class PlayerProfile {
  final String username;
  final String? name;
  final String? avatarUrl;
  final String? title;
  final DateTime? joined;
  final Map<String, RatingInfo> ratings; // bullet | blitz | rapid

  const PlayerProfile({
    required this.username,
    this.name,
    this.avatarUrl,
    this.title,
    this.joined,
    this.ratings = const {},
  });

  String get displayName => (name != null && name!.trim().isNotEmpty) ? name!.trim() : username;
}

/// Разбор месячного архива партий (выполняется в отдельном изоляте).
List<GameInfo> _parseArchive((String body, String user) a) {
  final out = <GameInfo>[];
  final list = jsonDecode(a.$1)['games'] as List;
  for (final g in list.reversed) {
    final m = g as Map<String, dynamic>;
    if (m['rules'] != 'chess' || (m['pgn'] as String?) == null) continue;
    out.add(GameInfo.fromJson(m, a.$2));
  }
  return out;
}

class ChessComApi {
  /// Профиль и текущие рейтинги игрока. Бросает Exception, если игрока нет.
  Future<PlayerProfile> fetchProfile(String username) async {
    final user = username.trim().toLowerCase();
    final base = 'https://api.chess.com/pub/player/$user';
    final res = await http.get(Uri.parse(base), headers: _headers);
    if (res.statusCode == 404) throw Exception('Игрок «${username.trim()}» не найден');
    if (res.statusCode != 200) throw Exception('Ошибка chess.com: ${res.statusCode}');
    final p = jsonDecode(res.body) as Map<String, dynamic>;

    final ratings = <String, RatingInfo>{};
    final sres = await http.get(Uri.parse('$base/stats'), headers: _headers);
    if (sres.statusCode == 200) {
      final s = jsonDecode(sres.body) as Map<String, dynamic>;
      for (final mode in const ['bullet', 'blitz', 'rapid']) {
        final m = s['chess_$mode'] as Map<String, dynamic>?;
        final rating = (m?['last'] as Map<String, dynamic>?)?['rating'] as int?;
        if (rating == null) continue;
        final rec = m?['record'] as Map<String, dynamic>?;
        final games = ((rec?['win'] as int?) ?? 0) +
            ((rec?['loss'] as int?) ?? 0) +
            ((rec?['draw'] as int?) ?? 0);
        ratings[mode] = RatingInfo(rating, games);
      }
    }

    final joinedSec = p['joined'] as int?;
    return PlayerProfile(
      username: (p['username'] as String?) ?? user,
      name: p['name'] as String?,
      avatarUrl: p['avatar'] as String?,
      title: p['title'] as String?,
      joined: joinedSec == null ? null : DateTime.fromMillisecondsSinceEpoch(joinedSec * 1000),
      ratings: ratings,
    );
  }

  /// Загружает партии за последние [months] месяцев (новые сверху).
  Future<List<GameInfo>> fetchGames(String username, {int months = 1}) async {
    final user = username.trim().toLowerCase();
    final res = await http.get(
      Uri.parse('https://api.chess.com/pub/player/$user/games/archives'),
      headers: _headers,
    );
    if (res.statusCode == 404) throw Exception('Игрок «$username» не найден');
    if (res.statusCode != 200) throw Exception('Ошибка chess.com: ${res.statusCode}');

    final archives = List<String>.from(jsonDecode(res.body)['archives'] as List);
    final games = <GameInfo>[];
    for (final url in archives.reversed.take(months)) {
      final r = await http.get(Uri.parse(url), headers: _headers);
      if (r.statusCode != 200) continue;
      // разбор JSON в отдельном изоляте, чтобы не фризить анимацию
      games.addAll(await compute(_parseArchive, (r.body, user)));
    }
    return games;
  }
}

/// Достаёт из PGN список ходов в SAN: убирает заголовки, комментарии {…}, номера ходов и результат.
List<String> pgnToSans(String pgn) {
  final body = pgn
      .split('\n')
      .where((l) => !l.trimLeft().startsWith('['))
      .join(' ')
      .replaceAll(RegExp(r'\{[^}]*\}'), ' ')
      .replaceAll(RegExp(r'\([^)]*\)'), ' ');
  const results = {'1-0', '0-1', '1/2-1/2', '*'};
  return body
      .split(RegExp(r'\s+'))
      .where((t) => t.isNotEmpty && !RegExp(r'^\d+\.+$').hasMatch(t) && !results.contains(t))
      .toList();
}

/// Значение тега из заголовка PGN, например pgnHeader(pgn, 'TimeControl') -> '180+2'.
String? pgnHeader(String pgn, String name) =>
    RegExp('\\[$name "([^"]*)"\\]').firstMatch(pgn)?.group(1);

/// Разбирает TimeControl: "180+2" -> (180, 2), "600" -> (600, 0).
/// Дневные ("1/86400") и всё нестандартное ("-", "40/7200+30") -> (null, null).
(int?, int?) parseTimeControl(String? tc) {
  if (tc == null) return (null, null);
  final m = RegExp(r'^(\d+)(?:\+(\d+))?$').firstMatch(tc.trim());
  if (m == null) return (null, null);
  return (int.parse(m.group(1)!), int.tryParse(m.group(2) ?? '') ?? 0);
}

final _clkRe = RegExp(r'\[%clk\s+(\d+):(\d{1,2}):(\d{1,2})(?:\.(\d+))?\]');

/// Остаток на часах (в секундах, округлённо) ПОСЛЕ каждого полухода, в том же порядке
/// и с той же длиной, что и pgnToSans. Источник: [%clk H:MM:SS(.d)] внутри {…}.
/// Если у хода нет комментария с часами, на его месте null (если часов нет совсем,
/// весь список состоит из null).
List<int?> pgnToClocks(String pgn) {
  final body = pgn
      .split('\n')
      .where((l) => !l.trimLeft().startsWith('['))
      .join(' ')
      .replaceAllMapped(RegExp(r'\{[^}]*\}'), (m) {
        final c = _clkRe.firstMatch(m.group(0)!);
        if (c == null) return ' ';
        final frac = c.group(4) == null ? 0.0 : double.parse('0.${c.group(4)}');
        final secs = int.parse(c.group(1)!) * 3600 +
            int.parse(c.group(2)!) * 60 +
            int.parse(c.group(3)!) +
            frac;
        return ' @clk${secs.round()} ';
      })
      .replaceAll(RegExp(r'\([^)]*\)'), ' ');
  const results = {'1-0', '0-1', '1/2-1/2', '*'};
  final out = <int?>[];
  var lastTaken = true; // у последнего хода часы уже прочитаны (или ходов ещё нет)
  for (final t in body.split(RegExp(r'\s+'))) {
    if (t.isEmpty) continue;
    if (t.startsWith('@clk')) {
      if (!lastTaken && out.isNotEmpty) {
        out[out.length - 1] = int.parse(t.substring(4));
        lastTaken = true;
      }
      continue;
    }
    if (RegExp(r'^\d+\.+$').hasMatch(t) || results.contains(t)) continue;
    out.add(null); // тот же фильтр, что в pgnToSans: длины совпадают
    lastTaken = false;
  }
  return out;
}
