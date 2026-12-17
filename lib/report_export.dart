import 'player_level.dart';
import 'weakness_profile.dart';
import 'weekly_report.dart';

/// Содержимое отчёта без привязки к формату: из него строятся и PDF, и карточка «поделиться», и текст.
class ReportSection {
  final String heading;
  final List<String> lines;
  final List<InsightBar> bars;
  const ReportSection(this.heading, this.lines, {this.bars = const []});
}

class ReportModel {
  final String title;
  final String subtitle;

  /// Одна строка-вывод (для карточки «поделиться»).
  final String headline;
  final List<ReportSection> sections;
  final String footer;
  const ReportModel({
    required this.title,
    required this.subtitle,
    required this.headline,
    required this.sections,
    required this.footer,
  });

  /// Текст для вставки в чат или пост.
  String get shareText {
    final b = StringBuffer()..writeln(title)..writeln(headline);
    if (sections.isNotEmpty && sections.first.lines.isNotEmpty) {
      b.writeln();
      b.writeln(sections.first.lines.first);
    }
    b..writeln()..write(subtitle);
    return b.toString();
  }
}

String _date(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}';

/// Собирает отчёт. Бесплатная версия: итоги недели и главная слабость; остальные карточки только
/// перечисляются по названию (как на экране). Pro: все готовые инсайты.
ReportModel buildReportModel({
  required WeaknessProfile profile,
  required PlayerLevel level,
  required bool isPro,
  required String accountLabel,
  required DateTime now,
  WeeklyReport? weekly,
}) {
  final c = profile.coverage;
  final main = profile.main;
  final sections = <ReportSection>[];

  if (weekly != null && weekly.hasGames) {
    sections.add(ReportSection('Итоги недели', [weekly.headlineRu, ...weekly.linesRu]));
  }
  if (main != null) {
    sections.add(ReportSection(
      'Главная слабость: ${main.titleRu}',
      [
        main.valueRu,
        '${main.numerator} из ${main.denominator}',
        main.textFor(level),
      ],
      bars: main.bars,
    ));
  } else {
    sections.add(ReportSection('Главная слабость', [
      c.enough
          ? 'Ни один показатель пока не выделяется на фоне остальных.'
          : 'Главная слабость определяется, когда разобрано не меньше $kMinAnalyzedGames партий (сейчас ${c.analyzed}).',
    ]));
  }

  final others = profile.all.where((i) => main == null || i.id != main.id).toList();
  if (isPro) {
    for (final i in others.where((i) => i.isOk)) {
      sections.add(ReportSection(i.titleRu, [i.valueRu, i.textFor(level)], bars: i.bars));
    }
    final notReady = others.where((i) => !i.isOk).toList();
    if (notReady.isNotEmpty) {
      sections.add(ReportSection('Пока недоступно', [for (final i in notReady) '${i.titleRu}: ${i.textFor(level)}']));
    }
  } else if (others.isNotEmpty) {
    sections.add(ReportSection('Остальные карточки (Pro)', [
      'В бесплатной версии скрыто: ${others.map((i) => i.titleRu).join(', ')}.',
    ]));
  }

  final notes = <String>[
    'Построено по ${c.analyzed} разобранным партиям из ${c.selected} выбранных.',
    if (c.withoutClocks > 0) 'У ${c.withoutClocks} партий нет часов.',
    if (c.motifsUnreliable) 'Тип ошибки определён не у всех ошибок, разбивка по типам не показана.',
    'Тип ошибки определяется автоматически и приблизителен.',
  ];
  return ReportModel(
    title: 'Профиль слабостей',
    subtitle: '$accountLabel · ${_date(now)} · ${c.analyzed} разобранных партий',
    headline: main != null
        ? '${main.titleRu}: ${main.valueRu}'
        : (weekly != null && weekly.hasGames ? weekly.headlineRu : 'Явной слабости пока нет'),
    sections: sections,
    footer: notes.join(' '),
  );
}
