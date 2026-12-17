import 'package:chess_analyzer/chesscom_api.dart';
import 'package:chess_analyzer/game_source.dart';
import 'package:chess_analyzer/lichess_api.dart';
import 'package:chess_analyzer/openings.dart';
import 'package:flutter_test/flutter_test.dart';

const _g1 = '''[Event "Rated Blitz game"]
[Site "https://lichess.org/AbCdEfGh"]
[Date "2026.03.04"]
[White "Alice"]
[Black "bob"]
[Result "1-0"]
[UTCDate "2026.03.04"]
[UTCTime "18:30:05"]
[WhiteElo "1510"]
[BlackElo "1488"]
[TimeControl "180+2"]
[ECO "B90"]
[Opening "Sicilian Defense: Najdorf Variation"]
[Termination "Normal"]
[Variant "Standard"]

1. e4 { [%clk 0:03:00] } c5 { [%clk 0:03:00] } 2. Nf3 { [%clk 0:02:58] } d6 { [%clk 0:02:57] } 1-0
''';

const _g2 = '''[Event "Rated Bullet game"]
[Site "https://lichess.org/ZyXwVuTs"]
[White "carol"]
[Black "Bob"]
[Result "1/2-1/2"]
[UTCDate "2026.03.05"]
[UTCTime "09:00:00"]
[WhiteElo "1700"]
[BlackElo "1650"]
[TimeControl "60+0"]
[Variant "Standard"]

1. d4 d5 1/2-1/2
''';

const _variant = '''[Event "Rated Crazyhouse game"]
[Site "https://lichess.org/Cra2yH0u"]
[White "bob"]
[Black "x"]
[Result "1-0"]
[TimeControl "180+0"]
[Variant "Crazyhouse"]

1. e4 e5 1-0
''';

const _unfinished = '''[Event "Casual Rapid game"]
[Site "https://lichess.org/Unf1n1sh"]
[White "bob"]
[Black "x"]
[Result "*"]
[TimeControl "600+0"]
[Variant "Standard"]

1. e4 *
''';

const _daily = '''[Event "Rated Correspondence game"]
[Site "https://lichess.org/Dai1yGam"]
[White "x"]
[Black "bob"]
[Result "0-1"]
[UTCDate "2026.02.01"]
[BlackElo "1400"]
[TimeControl "-"]
[Variant "Standard"]

1. e4 e5 0-1
''';

void main() {
  test('разбор потока PGN: цвет, исход, рейтинги, контроль времени, дата', () {
    final text = [_g1, _g2, _variant, _unfinished, _daily].join('\n\n');
    final games = parseLichessPgn(text, 'Bob');
    // вариант и незавершённая партия пропущены
    expect(games.length, 3);

    final a = games[0];
    expect(a.url, 'https://lichess.org/AbCdEfGh');
    expect(a.userIsWhite, isFalse);
    expect(a.opponent, 'Alice');
    expect(a.outcome, 'loss'); // 1-0, пользователь чёрными
    expect(a.userRating, 1488);
    expect(a.opponentRating, 1510);
    expect(a.timeClass, 'blitz');
    expect(a.baseSeconds, 180);
    expect(a.incrementSeconds, 2);
    expect(a.date, DateTime.utc(2026, 3, 4, 18, 30, 5));

    final b = games[1];
    expect(b.outcome, 'draw');
    expect(b.timeClass, 'bullet');
    expect(b.userIsWhite, isFalse);

    final d = games[2];
    expect(d.timeClass, 'daily');
    expect(d.outcome, 'win'); // 0-1, пользователь чёрными
    expect(d.baseSeconds, isNull);
    expect(d.clocks, isNull);
  });

  test('часы [%clk] из PGN Lichess читаются существующим парсером', () {
    final g = parseLichessPgn(_g1, 'bob').single;
    expect(g.clocks, [180, 180, 178, 177]);
    expect(pgnToSans(g.pgn), ['e4', 'c5', 'Nf3', 'd6']);
  });

  test('чужие партии и пустой ввод', () {
    expect(parseLichessPgn(_g1, 'someone-else'), isEmpty);
    expect(parseLichessPgn('', 'bob'), isEmpty);
    expect(parseLichessPgn('мусор', 'bob'), isEmpty);
  });

  test('windows-переводы строк', () {
    final text = [_g1, _g2].join('\n\n').replaceAll('\n', '\r\n');
    expect(parseLichessPgn(text, 'bob').length, 2);
  });

  test('граница 180 с оценки: 180+0 = блиц, 179 = пуля; 480 = рапид', () {
    expect(lichessTimeClass(baseSeconds: 179, incrementSeconds: 0), 'bullet');
    expect(lichessTimeClass(baseSeconds: 180, incrementSeconds: 0), 'blitz');
    expect(lichessTimeClass(baseSeconds: 479, incrementSeconds: 0), 'blitz');
    expect(lichessTimeClass(baseSeconds: 480, incrementSeconds: 0), 'rapid');
    expect(lichessTimeClass(baseSeconds: 3600, incrementSeconds: 0), 'rapid'); // классика
    expect(lichessTimeClass(event: 'Rated Correspondence game'), 'daily');
    expect(lichessTimeClass(event: 'Rated Blitz game'), 'blitz');
  });

  test('дебют из заголовка [Opening] приводится к тем же семействам, что и у chess.com', () {
    final o = parseOpening(_g1)!;
    expect(o.family, 'Sicilian Defense');
    expect(o.variation, 'Najdorf Variation');
    expect(o.eco, 'B90');
    expect(parseOpening('[Opening "Queen\'s Gambit Declined: Orthodox Defense"]\n\n1. d4 *')!.family, "Queen's Gambit");
    expect(parseOpening('[ECO "C50"]\n\n1. e4 *')!.family, 'Дебют C50'); // без названия: как раньше
  });

  test('профиль Lichess', () {
    final p = parseLichessProfile({
      'username': 'Bob',
      'title': 'NM',
      'createdAt': 1500000000000,
      'perfs': {
        'blitz': {'games': 321, 'rating': 1712},
        'rapid': {'games': 0, 'rating': 1500},
        'puzzle': {'games': 5, 'rating': 2000},
      },
    }, 'bob');
    expect(p.username, 'Bob');
    expect(p.title, 'NM');
    expect(p.ratings['blitz']!.rating, 1712);
    expect(p.ratings['blitz']!.games, 321);
    expect(p.ratings.containsKey('puzzle'), isFalse);
    expect(p.joined!.year, 2017);
  });

  group('Account', () {
    test('старые сохранённые ники chess.com читаются как раньше', () {
      final a = Account.parse('hikaru');
      expect(a.source, GameSource.chesscom);
      expect(a.name, 'hikaru');
      expect(a.stored, 'hikaru');
    });
    test('lichess хранится с префиксом', () {
      final a = Account.parse('lichess:DrNykterstein');
      expect(a.source, GameSource.lichess);
      expect(a.name, 'DrNykterstein');
      expect(a.stored, 'lichess:DrNykterstein');
      expect(a.siteLabel, 'lichess.org');
      expect(Account.parse(Account(GameSource.lichess, 'x').stored).source, GameSource.lichess);
    });
  });
}
