import 'dart:convert';

import 'package:flutter/foundation.dart' show compute;
import 'package:http/http.dart' as http;

import 'chesscom_api.dart';

const _headers = {
  'User-Agent': 'ChessAnalyzer/0.1 (contact: your@email.com)',
  'Accept': 'application/x-chess-pgn',
};

/// Максимум партий за один запрос (у Lichess один открытый поток на пользователя, поэтому без пагинации).
const int kLichessMaxGames = 300;

/// Скорость партии Lichess -> time_class, как у chess.com (bullet / blitz / rapid / daily).
/// Оценка времени, как у Lichess: base + 40 × increment. Классика считается рапидом.
String lichessTimeClass({int? baseSeconds, int? incrementSeconds, String? event}) {
  if (baseSeconds != null) {
    final est = baseSeconds + 40 * (incrementSeconds ?? 0);
    if (est < 180) return 'bullet';
    if (est < 480) return 'blitz';
    return 'rapid';
  }
  final e = (event ?? '').toLowerCase();
  if (e.contains('ultrabullet') || e.contains('bullet')) return 'bullet';
  if (e.contains('blitz')) return 'blitz';
  if (e.contains('rapid') || e.contains('classical')) return 'rapid';
  return 'daily'; // correspondence и всё без контроля времени
}

DateTime _lichessDate(String pgn) {
  final d = pgnHeader(pgn, 'UTCDate') ?? pgnHeader(pgn, 'Date') ?? '';
  final t = pgnHeader(pgn, 'UTCTime') ?? '00:00:00';
  final dm = RegExp(r'^(\d{4})\.(\d{2})\.(\d{2})$').firstMatch(d);
  if (dm == null) return DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
  final tm = RegExp(r'^(\d{2}):(\d{2}):(\d{2})$').firstMatch(t);
  return DateTime.utc(
    int.parse(dm.group(1)!),
    int.parse(dm.group(2)!),
    int.parse(dm.group(3)!),
    tm == null ? 0 : int.parse(tm.group(1)!),
    tm == null ? 0 : int.parse(tm.group(2)!),
    tm == null ? 0 : int.parse(tm.group(3)!),
  );
}

/// Разбор PGN-потока Lichess (много партий подряд) в список [GameInfo], новые сверху, как отдаёт Lichess.
/// Пропускает варианты (не Standard), незавершённые партии и партии, где нет ника [user].
List<GameInfo> parseLichessPgn(String text, String user) {
  final out = <GameInfo>[];
  final me = user.trim().toLowerCase();
  final chunks = text.replaceAll('\r\n', '\n').split(RegExp(r'\n\s*\n(?=\[Event )'));
  for (final raw in chunks) {
    final pgn = raw.trim();
    if (pgn.isEmpty || !pgn.startsWith('[')) continue;
    final variant = pgnHeader(pgn, 'Variant');
    if (variant != null && variant != 'Standard') continue;
    final site = pgnHeader(pgn, 'Site') ?? '';
    final white = pgnHeader(pgn, 'White') ?? '';
    final black = pgnHeader(pgn, 'Black') ?? '';
    final result = pgnHeader(pgn, 'Result') ?? '*';
    if (site.isEmpty || result == '*') continue;
    final isWhite = white.toLowerCase() == me;
    if (!isWhite && black.toLowerCase() != me) continue;

    final tcRaw = pgnHeader(pgn, 'TimeControl');
    final tc = parseTimeControl(tcRaw);
    final timeClass = lichessTimeClass(baseSeconds: tc.$1, incrementSeconds: tc.$2, event: pgnHeader(pgn, 'Event'));
    final String outcome;
    if (result == '1/2-1/2') {
      outcome = 'draw';
    } else if ((result == '1-0') == isWhite) {
      outcome = 'win';
    } else {
      outcome = 'loss';
    }
    final myElo = int.tryParse(pgnHeader(pgn, isWhite ? 'WhiteElo' : 'BlackElo') ?? '');
    final oppElo = int.tryParse(pgnHeader(pgn, isWhite ? 'BlackElo' : 'WhiteElo') ?? '');
    out.add(GameInfo(
      pgn: pgn,
      url: site,
      timeClass: timeClass,
      date: _lichessDate(pgn),
      userIsWhite: isWhite,
      opponent: isWhite ? black : white,
      userRating: myElo,
      opponentRating: oppElo,
      outcome: outcome,
      // для дневных партий контроль времени не задаём, как у chess.com
      baseSeconds: timeClass == 'daily' ? null : tc.$1,
      incrementSeconds: timeClass == 'daily' ? null : tc.$2,
    ));
  }
  return out;
}

List<GameInfo> _parseIsolate((String body, String user) a) => parseLichessPgn(a.$1, a.$2);

/// Профиль Lichess (ответ /api/user/{name}) -> [PlayerProfile].
PlayerProfile parseLichessProfile(Map<String, dynamic> j, String fallbackName) {
  final ratings = <String, RatingInfo>{};
  final perfs = j['perfs'] as Map<String, dynamic>? ?? const {};
  for (final mode in const ['bullet', 'blitz', 'rapid']) {
    final p = perfs[mode] as Map<String, dynamic>?;
    final r = p?['rating'] as int?;
    if (r == null) continue;
    ratings[mode] = RatingInfo(r, (p?['games'] as int?) ?? 0);
  }
  final created = j['createdAt'] as int?;
  return PlayerProfile(
    username: (j['username'] as String?) ?? fallbackName,
    title: j['title'] as String?,
    joined: created == null ? null : DateTime.fromMillisecondsSinceEpoch(created),
    ratings: ratings,
  );
}

class LichessApi {
  Future<PlayerProfile> fetchProfile(String username) async {
    final user = username.trim();
    final res = await http.get(
      Uri.https('lichess.org', '/api/user/${Uri.encodeComponent(user)}'),
      headers: {..._headers, 'Accept': 'application/json'},
    );
    if (res.statusCode == 404) throw Exception('Игрок «$user» не найден на lichess.org');
    if (res.statusCode == 429) throw Exception('Lichess просит подождать минуту и повторить');
    if (res.statusCode != 200) throw Exception('Ошибка lichess.org: ${res.statusCode}');
    final j = jsonDecode(res.body) as Map<String, dynamic>;
    if (j['closed'] == true || j['disabled'] == true) throw Exception('Аккаунт «$user» закрыт');
    return parseLichessProfile(j, user);
  }

  /// Партии за последние [months] месяцев (новые сверху), не больше [kLichessMaxGames].
  Future<List<GameInfo>> fetchGames(String username, {int months = 1}) async {
    final user = username.trim();
    final since = DateTime.now().subtract(Duration(days: 31 * months)).millisecondsSinceEpoch;
    final res = await http.get(
      Uri.https('lichess.org', '/api/games/user/${Uri.encodeComponent(user)}', {
        'since': '$since',
        'max': '$kLichessMaxGames',
        'clocks': 'true', // [%clk] нужны для разбора цейтнота
        'opening': 'true', // заголовки [Opening] и [ECO]
      }),
      headers: _headers,
    );
    if (res.statusCode == 404) throw Exception('Игрок «$user» не найден на lichess.org');
    if (res.statusCode == 429) throw Exception('Lichess просит подождать минуту и повторить');
    if (res.statusCode != 200) throw Exception('Ошибка lichess.org: ${res.statusCode}');
    return compute(_parseIsolate, (utf8.decode(res.bodyBytes), user));
  }
}
