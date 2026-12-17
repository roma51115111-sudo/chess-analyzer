import 'package:chess_analyzer/chesscom_api.dart';
import 'package:chess_analyzer/player_level.dart';
import 'package:chess_analyzer/weakness_profile.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_summaries.dart';

GameInfo _g(int day, int? rating, {String tc = 'blitz'}) => GameInfo(
      pgn: '',
      url: 'u$day',
      timeClass: tc,
      date: DateTime(2026, 1, day),
      userIsWhite: true,
      opponent: 'x',
      userRating: rating,
      opponentRating: 1500,
      outcome: 'win',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('границы уровней: 999 — новичок, 1000 — любитель, 1799 — любитель, 1800 — продвинутый', () {
    expect(levelForRating(999), PlayerLevel.beginner);
    expect(levelForRating(1000), PlayerLevel.club);
    expect(levelForRating(1799), PlayerLevel.club);
    expect(levelForRating(1800), PlayerLevel.advanced);
    expect(levelForRating(null), PlayerLevel.club);
  });

  test('типичный рейтинг — медиана последних 20 недневных партий', () {
    final games = [for (var d = 1; d <= 25; d++) _g(d, 1000 + d)];
    // последние 20 = дни 6..25 -> рейтинги 1006..1025, медиана (1015 + 1016) / 2 = 1015,5 -> 1016
    expect(typicalRating(games), 1016);
    expect(typicalRating([_g(1, null)]), isNull);
    expect(typicalRating(const []), isNull);
    // только дневные: берём их
    expect(typicalRating([_g(1, 900, tc: 'daily')]), 900);
    // одна победа над сильным не сдвигает медиану
    final odd = [for (var d = 1; d <= 9; d++) _g(d, 800), _g(10, 2400)];
    expect(typicalRating(odd), 800);
  });

  test('подробность по уровням', () {
    expect(LevelDetail.of(PlayerLevel.beginner).linePlies, 0);
    expect(LevelDetail.of(PlayerLevel.club).linePlies, 4);
    expect(LevelDetail.of(PlayerLevel.advanced).linePlies, 8);
    expect(LevelDetail.of(PlayerLevel.beginner).numericLoss, isFalse);
    expect(LevelDetail.of(PlayerLevel.advanced).numericLoss, isTrue);
  });

  test('линия движка обрезается по числу полуходов; новичку — пусто', () {
    const line = 'Nf3 d5 e4 dxe4 Nc3 Nf6 Bg5 Be7 O-O';
    expect(trimLine(line, 8), 'Nf3 d5 e4 dxe4 Nc3 Nf6 Bg5 Be7');
    expect(trimLine(line, 4), 'Nf3 d5 e4 dxe4');
    expect(trimLine(line, 0), '');
    expect(trimLine('  ', 4), '');
    expect(trimLine('Nf3', 4), 'Nf3');
  });

  test('потеря: новичку словами, остальным числом', () {
    final b = LevelDetail.of(PlayerLevel.beginner);
    expect(b.lossText(25), contains('сильно'));
    expect(b.lossText(10), contains('заметно'));
    expect(b.lossText(9.9), contains('Небольшая'));
    expect(b.lossText(25).contains('п.п.'), isFalse);
    expect(LevelDetail.of(PlayerLevel.club).lossText(12.34), 'Потеря: 12.3 п.п. вероятности победы');
  });

  test('хранилище: уровень по рейтингу, ручной выбор важнее, сохраняется', () async {
    final s = PlayerLevelStore.forTest();
    await s.updateFromGames([for (var d = 1; d <= 10; d++) _g(d, 850)]);
    expect(s.rating, 850);
    expect(s.level, PlayerLevel.beginner);
    await s.setManual(PlayerLevel.advanced);
    expect(s.level, PlayerLevel.advanced);
    final again = PlayerLevelStore.forTest();
    await again.load();
    expect(again.rating, 850);
    expect(again.manual, PlayerLevel.advanced);
    await again.setManual(null);
    expect(again.level, PlayerLevel.beginner);
  });

  test('инсайты: новичку — короткий plainRu без «п.п.» и терминов, остальным — полный текст', () async {
    final games = fakeSummaries(60);
    final store = await storeWith(games);
    final p = WeaknessProfile.build([for (final g in games) g.info], store);
    for (final i in p.all.where((i) => i.isOk)) {
      expect(i.plainRu, isNotEmpty, reason: i.id);
      expect(i.textFor(PlayerLevel.beginner), i.plainRu);
      expect(i.textFor(PlayerLevel.club), i.textRu);
      expect(i.textFor(PlayerLevel.advanced), i.textRu);
      expect(i.plainRu.contains('п.п.'), isFalse, reason: i.id);
      expect(i.plainRu.length, lessThanOrEqualTo(i.textRu.length + 40), reason: i.id);
    }
    // не-ok карточки (нужно больше данных) одинаковы для всех
    final p0 = WeaknessProfile.build(const [], store);
    for (final i in p0.all) {
      expect(i.textFor(PlayerLevel.beginner), i.textRu);
    }
  });
}
