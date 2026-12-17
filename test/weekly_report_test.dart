import 'package:chess_analyzer/chesscom_api.dart';
import 'package:chess_analyzer/mistake_event.dart';
import 'package:chess_analyzer/player_level.dart';
import 'package:chess_analyzer/stats.dart';
import 'package:chess_analyzer/weekly_report.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_summaries.dart';

final _now = DateTime(2026, 6, 10, 12); // среда

/// Партия, сыгранная [daysAgo] дней назад: точность [acc], [errors] ошибок на 40 ходов.
FakeGame _game(int i, double daysAgo, double acc, {int errors = 2, String outcome = 'win', DateTime? at}) {
  final url = 'https://www.chess.com/game/live/w$i';
  final info = GameInfo(
    pgn: '',
    url: url,
    timeClass: 'blitz',
    date: at ?? _now.subtract(Duration(minutes: (daysAgo * 24 * 60).round())),
    userIsWhite: true,
    opponent: 'x',
    userRating: 1500,
    opponentRating: 1500,
    outcome: outcome,
    baseSeconds: 180,
    incrementSeconds: 0,
  );
  return FakeGame(
    info,
    GameSummary(
      inaccuracies: 0,
      mistakes: errors,
      blunders: 0,
      brilliants: 0,
      moves: 40,
      accuracy: acc,
      phaseErrors: [0, errors, 0],
      events: [
        for (var k = 0; k < errors; k++)
          MistakeEvent(
            gameUrl: url,
            ply: 20 + 2 * k,
            moveNo: 11 + k,
            phase: 1,
            cls: 5,
            loss: 12,
            winPctBefore: 50,
            winPctAfter: 38,
            timeTrouble: false,
            motif: MistakeMotif.hangingPiece,
            missedWin: false,
            timeClass: 'blitz',
            userIsWhite: true,
          ),
      ],
    ),
  );
}

Future<WeeklyReport> _report(List<FakeGame> games, {PlayerLevel level = PlayerLevel.club, DateTime? now}) async {
  final store = await storeWith(games);
  return WeeklyReport.build([for (final g in games) g.info], store, now: now ?? _now, level: level);
}

/// [n] партий на неделе, которая началась [weekAgo] недель назад (0 = последние 7 дней).
List<FakeGame> _week(int startIndex, int weekAgo, int n, double acc, {int errors = 2}) =>
    [for (var k = 0; k < n; k++) _game(startIndex + k, weekAgo * 7 + 1.0 + k * 0.5, acc, errors: errors)];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('нет партий за неделю', () async {
    final r = await _report([_game(1, 12, 80)]); // партия только позапрошлой недели
    expect(r.hasGames, isFalse);
    expect(r.headlineRu, 'На этой неделе партий нет.');
    expect(r.trend, WeeklyTrend.unknown);
  });

  test('точность выросла: 4 партии по 80% против 4 по 70%', () async {
    final r = await _report([..._week(0, 0, 4, 80), ..._week(10, 1, 4, 70)]);
    expect(r.gamesThis, 4);
    expect(r.analyzedThis, 4);
    expect(r.analyzedPrev, 4);
    expect(r.trend, WeeklyTrend.improved);
    expect(r.accuracyDelta, closeTo(10, 1e-9));
    expect(r.headlineRu, contains('За неделю точность выросла на 10,0 п.п. (с 70,0 до 80,0%)'));
    // ошибок на 100 ходов: 8 на 160 ходов = 5,0 и у прошлой недели те же
    expect(r.errorsPer100This, closeTo(5.0, 1e-9));
  });

  test('точность снизилась; новичку без «п.п.»', () async {
    final games = [..._week(0, 0, 4, 60), ..._week(10, 1, 4, 75)];
    final club = await _report(games);
    expect(club.trend, WeeklyTrend.worsened);
    expect(club.headlineRu, contains('снизилась на 15,0 п.п.'));
    final b = await _report(games, level: PlayerLevel.beginner);
    expect(b.headlineRu, contains('снизилась: с 75% до 60%'));
    expect(b.headlineRu.contains('п.п.'), isFalse);
    expect(b.linesRu.any((l) => l.contains('на 100 ходов')), isFalse);
  });

  test('граница «почти без изменений»: 0,5 п.п. — плоско, ровно 1,0 — уже рост', () async {
    final flat = await _report([..._week(0, 0, 3, 80), ..._week(10, 1, 3, 79.5)]);
    expect(flat.trend, WeeklyTrend.flat);
    expect(flat.headlineRu, contains('почти не изменилась'));
    final up = await _report([..._week(0, 0, 3, 80), ..._week(10, 1, 3, 79)]);
    expect(up.trend, WeeklyTrend.improved);
  });

  test('меньше 3 разобранных партий в одной из недель — сравнивать нельзя', () async {
    final r = await _report([..._week(0, 0, 4, 80), ..._week(10, 1, 2, 60)]);
    expect(r.trend, WeeklyTrend.unknown);
    expect(r.accuracyDelta, isNull);
    expect(r.headlineRu.contains('выросла'), isFalse);
    expect(r.linesRu.any((l) => l.contains('сейчас: 4 и 2')), isTrue);
  });

  test('границы окна: ровно 7 дней назад — прошлая неделя, ровно сейчас — эта', () async {
    final onEdge = _game(1, 0, 80, at: _now.subtract(const Duration(days: 7)));
    final atNow = _game(2, 0, 80, at: _now);
    final r = await _report([onEdge, atNow]);
    expect(r.gamesThis, 1);
    expect(r.gamesPrev, 1);
  });

  test('неразобранные партии считаются в сыгранных, но не в разобранных; исходы', () async {
    final a = _game(1, 1, 80, outcome: 'win');
    final b = _game(2, 2, 80, outcome: 'loss');
    final c = _game(3, 3, 80, outcome: 'draw');
    final unanalyzed = _game(4, 1, 80);
    final store = await storeWith([a, b, c]);
    final r = WeeklyReport.build([a.info, b.info, c.info, unanalyzed.info], store, now: _now);
    expect(r.gamesThis, 4);
    expect(r.analyzedThis, 3);
    expect(r.wins, 2); // a и неразобранная (по умолчанию win)
    expect(r.losses, 1);
    expect(r.draws, 1);
    expect(r.headlineRu, contains('разобрано 3 из 4'));
  });

  test('главная слабость в заголовке, когда набралось 15 партий за 30 дней', () async {
    final fake = fakeSummaries(40);
    final last = fake.last.info.date;
    final r = await _report(fake, now: last.add(const Duration(hours: 1)));
    expect(r.weakness, isNotNull);
    expect(r.headlineRu, contains('главная слабость — '));
    expect(r.headlineRu, contains(r.weakness!.valueRu));
    final few = await _report(fakeSummaries(5), now: fakeSummaries(5).last.info.date.add(const Duration(hours: 1)));
    expect(few.weakness, isNull);
    expect(few.linesRu.any((l) => l.contains('Главная слабость пока не определена')), isTrue);
  });

  test('напоминание раз в календарную неделю', () async {
    expect(WeeklyReportStore.weekKey(DateTime(2026, 6, 10)), '2026-06-08'); // среда
    expect(WeeklyReportStore.weekKey(DateTime(2026, 6, 14, 23)), '2026-06-08'); // воскресенье
    expect(WeeklyReportStore.weekKey(DateTime(2026, 6, 15)), '2026-06-15'); // понедельник
    expect(await WeeklyReportStore.isNew(DateTime(2026, 6, 10)), isTrue);
    await WeeklyReportStore.markShown(DateTime(2026, 6, 10));
    expect(await WeeklyReportStore.isNew(DateTime(2026, 6, 12)), isFalse);
    expect(await WeeklyReportStore.isNew(DateTime(2026, 6, 15)), isTrue);
  });
}
