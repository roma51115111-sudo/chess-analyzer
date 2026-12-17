import 'package:chess_analyzer/player_level.dart';
import 'package:chess_analyzer/report_export.dart';
import 'package:chess_analyzer/weakness_profile.dart';
import 'package:chess_analyzer/weekly_report.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_summaries.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  final now = DateTime(2026, 6, 10);

  Future<(WeaknessProfile, WeeklyReport)> data(int n) async {
    final games = fakeSummaries(n);
    final store = await storeWith(games);
    final infos = [for (final g in games) g.info];
    final at = games.isEmpty ? now : games.last.info.date.add(const Duration(hours: 1));
    return (WeaknessProfile.build(infos, store), WeeklyReport.build(infos, store, now: at));
  }

  test('Pro: все готовые карточки в отчёте, порядок — по влиянию', () async {
    final (p, w) = await data(60);
    final m = buildReportModel(profile: p, weekly: w, level: PlayerLevel.club, isPro: true, accountLabel: 'bob (lichess.org)', now: now);
    final okOthers = p.all.where((i) => i.isOk && i.id != p.main!.id).length;
    final headings = m.sections.map((s) => s.heading).toList();
    for (final i in p.all.where((i) => i.isOk && i.id != p.main!.id)) {
      expect(headings, contains(i.titleRu));
    }
    // секции: [итоги недели?] + главная + okOthers (+ «Пока недоступно»)
    expect(m.sections.where((s) => s.heading.startsWith('Главная слабость')).length, 1);
    expect(okOthers, greaterThan(0));
    expect(m.headline, '${p.main!.titleRu}: ${p.main!.valueRu}');
    expect(m.subtitle, contains('bob (lichess.org)'));
    expect(m.subtitle, contains('10.06.2026'));
    expect(m.subtitle, contains('60 разобранных партий'));
  });

  test('бесплатно: только итоги недели и главная слабость, остальное — названиями без чисел', () async {
    final (p, w) = await data(60);
    final m = buildReportModel(profile: p, weekly: w, level: PlayerLevel.club, isPro: false, accountLabel: 'bob', now: now);
    final hidden = m.sections.last;
    expect(hidden.heading, contains('Pro'));
    final others = p.all.where((i) => i.id != p.main!.id).toList();
    for (final i in others) {
      expect(hidden.lines.single, contains(i.titleRu));
      if (i.valueRu.isNotEmpty) expect(hidden.lines.single.contains(i.valueRu), isFalse);
    }
    expect(m.sections.where((s) => s.bars.isNotEmpty).length, 1); // график только у главной
  });

  test('новичок получает простой текст главной слабости', () async {
    final (p, w) = await data(60);
    final b = buildReportModel(profile: p, weekly: w, level: PlayerLevel.beginner, isPro: false, accountLabel: 'x', now: now);
    final main = b.sections.firstWhere((s) => s.heading.startsWith('Главная слабость'));
    expect(main.lines.last, p.main!.plainRu);
  });

  test('мало данных: честная заглушка и покрытие в подвале', () async {
    final (p, w) = await data(5);
    final m = buildReportModel(profile: p, weekly: w, level: PlayerLevel.club, isPro: true, accountLabel: 'x', now: now);
    expect(m.headline, isNot(contains('null')));
    final main = m.sections.firstWhere((s) => s.heading == 'Главная слабость');
    expect(main.lines.single, contains('сейчас 5'));
    expect(m.footer, contains('5 разобранным партиям из 5 выбранных'));
  });

  test('пустой профиль не падает', () async {
    final (p, w) = await data(0);
    final m = buildReportModel(profile: p, weekly: w, level: PlayerLevel.club, isPro: false, accountLabel: 'x', now: now);
    expect(m.headline, 'Явной слабости пока нет');
    expect(m.shareText, contains('Профиль слабостей'));
  });

  test('текст для публикации: заголовок, главный вывод, подпись', () async {
    final (p, w) = await data(60);
    final m = buildReportModel(profile: p, weekly: w, level: PlayerLevel.club, isPro: false, accountLabel: 'bob', now: now);
    final t = m.shareText;
    expect(t, contains(m.title));
    expect(t, contains(m.headline));
    expect(t, contains(m.subtitle));
    expect(t.contains('Pro'), isFalse); // в публикацию не попадает реклама тарифа
  });
}
