import 'dart:math' as math;

import 'chesscom_api.dart';
import 'mistake_event.dart';
import 'openings.dart';
import 'stats.dart';
import 'player_level.dart' show PlayerLevel;
import 'training.dart' show PuzzleFilter;

// ================= Пороги (в одном месте) =================

/// Минимум разобранных партий, чтобы показывать любой инсайт.
const int kMinAnalyzedGames = 15;

/// Минимум событий (ошибок) в основе инсайта.
const int kMinInsightEvents = 8;

/// Цейтнот считается слабостью, если ошибок в цейтноте не меньше стольких ...
const int kTimeTroubleMinErrors = 5;

/// ... и доля ошибок в цейтноте не меньше baseline × это число.
const double kTimeTroubleRatio = 1.5;

/// Если у ошибок неизвестен мотив чаще, чем в этой доле случаев, мотивы не показываются.
const double kMotifsUnknownMax = 0.5;

/// Фаза участвует в сравнении, только если в ней сыграно не меньше стольких ходов.
const int kMinPhaseMoves = 50;

const int kMinColorGames = 10;
const double kColorRatio = 1.3;
const int kMinOpeningGames = 4;
const int kMinClassGames = 8;

const int kTrendRecent = 20;
const int kTrendPrevious = 30;
const int kTrendMinGames = 30;

/// Серьёзность по impactPerGame (п.п. win% на партию).
const double kSeverityStrong = 4.0;
const double kSeverityNotable = 1.5;

/// Ошибка = ошибка или грубая ошибка (индексы MoveClass 5 и 6). Неточности (4) в инсайты не входят.
const int kErrorMinCls = 5;

enum InsightKind { timeTrouble, motifs, phases, conversion, color, opening, timeControl, trend }

enum InsightStatus { ok, needMoreData, unavailable }

enum InsightSeverity { info, notable, strong }

/// Столбик мини-графика карточки.
class InsightBar {
  final String label;
  final double value; // высота столбика
  final String valueRu; // подпись
  final bool highlight;
  const InsightBar(this.label, this.value, this.valueRu, {this.highlight = false});
}

class Insight {
  final String id;
  final InsightKind kind;
  final InsightStatus status;

  /// Число для показа («12 из 30», «5,2 на 100 ходов»). Пусто, если status != ok.
  final String valueRu;

  /// «M из N»: числитель и знаменатель храним всегда.
  final int numerator;
  final int denominator;

  /// Для сравнения: доля или ставка, с которой сравнивается значение (если есть).
  final double? baseline;

  /// Сумма loss по событиям инсайта / число разобранных партий, п.п. win% на партию.
  final double impactPerGame;
  final InsightSeverity severity;
  final String titleRu;
  final String textRu;

  /// Короткая формулировка без технических терминов (для новичков). Пусто — используется textRu.
  final String plainRu;
  final PuzzleFilter? trainingFilter;

  /// Сколько партий ещё нужно разобрать (для needMoreData), иначе 0.
  final int missingGames;
  final List<InsightBar> bars;

  const Insight({
    required this.id,
    required this.kind,
    required this.status,
    required this.titleRu,
    required this.textRu,
    this.plainRu = '',
    this.valueRu = '',
    this.numerator = 0,
    this.denominator = 0,
    this.baseline,
    this.impactPerGame = 0,
    this.severity = InsightSeverity.info,
    this.trainingFilter,
    this.missingGames = 0,
    this.bars = const [],
  });

  bool get isOk => status == InsightStatus.ok;

  /// Текст под уровень игрока: новичку — короткая простая версия, остальным — полная.
  String textFor(PlayerLevel level) => (level == PlayerLevel.beginner && plainRu.isNotEmpty) ? plainRu : textRu;
}

class ProfileCoverage {
  final int selected; // партий выбрано (по фильтру контроля времени)
  final int analyzed; // из них разобрано (v2)
  final int withoutClocks; // из разобранных: без часов
  final int needMore; // сколько ещё разобрать до порога kMinAnalyzedGames
  final bool motifsUnreliable; // у более чем половины ошибок мотив не определён
  final int errors; // всего ошибок (cls >= 5) в разобранных партиях

  const ProfileCoverage({
    required this.selected,
    required this.analyzed,
    required this.withoutClocks,
    required this.needMore,
    required this.motifsUnreliable,
    required this.errors,
  });

  bool get enough => analyzed >= kMinAnalyzedGames;
  int get notAnalyzed => selected - analyzed;
}

class WeaknessProfile {
  final ProfileCoverage coverage;

  /// Полный список: сначала ok по убыванию impactPerGame, затем needMoreData и unavailable.
  final List<Insight> all;

  /// Топ-5 готовых инсайтов по impactPerGame (только с impact > 0).
  final List<Insight> top;

  const WeaknessProfile(this.coverage, this.all, this.top);

  /// Главная слабость: первый в топе.
  Insight? get main => top.isEmpty ? null : top.first;

  Insight? byKind(InsightKind k) {
    for (final i in all) {
      if (i.kind == k) return i;
    }
    return null;
  }

  static WeaknessProfile build(List<GameInfo> games, AnalysisStore store, {String? timeClass}) {
    final seen = <String>{};
    final selected = <GameInfo>[];
    for (final g in games) {
      if (g.url.isEmpty || !seen.add(g.url)) continue;
      if (timeClass != null && g.timeClass != timeClass) continue;
      selected.add(g);
    }
    final rows = <_Row>[];
    for (final g in selected) {
      if (!store.isAnalyzedV2(g.url)) continue;
      rows.add(_Row(g, store.of(g.url)!));
    }
    // по дате, старые первыми; при равенстве порядок как в исходном списке
    final order = {for (var i = 0; i < selected.length; i++) selected[i].url: i};
    rows.sort((a, b) {
      final c = a.info.date.compareTo(b.info.date);
      return c != 0 ? c : order[a.info.url]!.compareTo(order[b.info.url]!);
    });

    final d = _Data(rows);
    final unknownShare = d.errs.isEmpty ? 0.0 : d.motifCount(MistakeMotif.unknown) / d.errs.length;
    final coverage = ProfileCoverage(
      selected: selected.length,
      analyzed: rows.length,
      withoutClocks: rows.where((r) => !r.s.hasClocks).length,
      needMore: math.max(0, kMinAnalyzedGames - rows.length),
      motifsUnreliable: d.errs.isNotEmpty && unknownShare > kMotifsUnknownMax,
      errors: d.errs.length,
    );

    final insights = <Insight>[
      _timeTrouble(d),
      _motifs(d, coverage.motifsUnreliable),
      _phases(d),
      _conversion(d),
      _color(d),
      _opening(d),
      _timeControl(d),
      _trend(d),
    ];
    final ok = insights.where((i) => i.isOk).toList()
      ..sort((a, b) => b.impactPerGame.compareTo(a.impactPerGame)); // sort устойчивый: ничья = порядок kind
    final rest = insights.where((i) => !i.isOk).toList();
    final top = ok.where((i) => i.impactPerGame > 0).take(5).toList();
    return WeaknessProfile(coverage, [...ok, ...rest], top);
  }
}

// ================= Данные для подсчёта =================

class _Row {
  final GameInfo info;
  final GameSummary s;
  late final List<MistakeEvent> errs = s.events.where((e) => e.cls >= kErrorMinCls).toList();
  _Row(this.info, this.s);
}

class _Data {
  final List<_Row> rows;
  late final int n = rows.length;
  late final List<MistakeEvent> errs = [for (final r in rows) ...r.errs];
  late final int moves = rows.fold<int>(0, (a, r) => a + r.s.moves);
  _Data(this.rows);

  int motifCount(MistakeMotif m) => errs.where((e) => e.motif == m).length;
}

double _loss(Iterable<MistakeEvent> e) => e.fold<double>(0, (a, x) => a + x.loss);

double _per100(int errors, int moves) => moves == 0 ? 0 : errors * 100 / moves;

String _f1(double v) => v.toStringAsFixed(1).replaceAll('.', ',');

String _pct(double fraction) => '${(fraction * 100).round()}%';

InsightSeverity _severity(double impact) => impact >= kSeverityStrong
    ? InsightSeverity.strong
    : (impact >= kSeverityNotable ? InsightSeverity.notable : InsightSeverity.info);

/// Сколько партий ещё нужно, чтобы набрать недостающие события (грубая оценка по текущей частоте).
int _missingFor(_Data d, int basis) {
  final byGames = math.max(0, kMinAnalyzedGames - d.n);
  var byEvents = 0;
  if (basis < kMinInsightEvents) {
    final est = ((kMinInsightEvents - basis) * math.max(d.n, 1) / math.max(basis, 1)).ceil();
    byEvents = math.min(est, 100);
  }
  return math.max(byGames, byEvents);
}

Insight _needMore(InsightKind kind, String title, _Data d, int basis,
    {int? missing, String? what, int minGames = kMinAnalyzedGames}) {
  final miss = math.max(1, missing ?? _missingFor(d, basis));
  final why = d.n < minGames
      ? 'Разобрано ${d.n} из $minGames партий, нужных для вывода.'
      : '${what ?? 'Событий'} в основе: $basis из $kMinInsightEvents.';
  return Insight(
    id: kind.name,
    kind: kind,
    status: InsightStatus.needMoreData,
    titleRu: title,
    textRu: '$why Разберите ещё $miss ${_gamesWord(miss)}.',
    missingGames: miss,
  );
}

String _gamesWord(int n) {
  final m10 = n % 10, m100 = n % 100;
  if (m10 == 1 && m100 != 11) return 'партию';
  if (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14)) return 'партии';
  return 'партий';
}

Insight _unavailable(InsightKind kind, String title, String text, {String valueRu = '', int num = 0, int den = 0, double? baseline, List<InsightBar> bars = const []}) =>
    Insight(
      id: kind.name,
      kind: kind,
      status: InsightStatus.unavailable,
      titleRu: title,
      textRu: text,
      valueRu: valueRu,
      numerator: num,
      denominator: den,
      baseline: baseline,
      bars: bars,
    );

// ================= 1. Цейтнот =================

/// Пояснение порога; читает действующие настройки, поэтому не const.
String get timeTroubleNote {
  final c = TimeTroubleConfig.current;
  final pct = (c.fraction * 100).round();
  return 'Цейтнот: остаток на часах меньше $pct% базового времени, но не более ${c.capSec} с (в пуле — ${c.bulletCapSec} с).';
}

Insight _timeTrouble(_Data d) {
  const title = 'Ошибки в цейтноте';
  const kind = InsightKind.timeTrouble;
  if (d.n == 0) return _needMore(kind, title, d, 0);
  final clockRows = d.rows.where((r) => r.s.hasClocks).toList();
  if ((d.n - clockRows.length) * 2 > d.n) {
    return _unavailable(kind, title,
        'У ${d.n - clockRows.length} из ${d.n} разобранных партий нет часов (дневные партии или нет данных в PGN), поэтому связь ошибок со временем не считается.');
  }
  final errs = [for (final r in clockRows) ...r.errs];
  if (d.n < kMinAnalyzedGames || errs.length < kMinInsightEvents) {
    return _needMore(kind, title, d, errs.length);
  }
  final tt = errs.where((e) => e.timeTrouble).toList();
  final moves = clockRows.fold<int>(0, (a, r) => a + r.s.moves);
  final ttMoves = clockRows.fold<int>(0, (a, r) => a + r.s.timeTroubleMoves);
  final share = tt.length / errs.length;
  final baseline = moves == 0 ? 0.0 : ttMoves / moves;
  final bars = [
    InsightBar('Ошибки в цейтноте', share * 100, _pct(share), highlight: true),
    InsightBar('Ходы в цейтноте', baseline * 100, _pct(baseline)),
  ];
  final fact = '${tt.length} из ${errs.length} ошибок сделаны в цейтноте при ${_pct(baseline)} ходов в цейтноте.';
  final flagged = tt.length >= kTimeTroubleMinErrors && share >= kTimeTroubleRatio * baseline;
  if (!flagged) {
    return _unavailable(kind, title,
        '$fact Это не заметно чаще, чем сами ходы в цейтноте. $timeTroubleNote',
        valueRu: '${tt.length} из ${errs.length}', num: tt.length, den: errs.length, baseline: baseline, bars: bars);
  }
  final impact = _loss(tt) / d.n;
  return Insight(
    id: kind.name,
    kind: kind,
    status: InsightStatus.ok,
    valueRu: '${tt.length} из ${errs.length}',
    numerator: tt.length,
    denominator: errs.length,
    baseline: baseline,
    impactPerGame: impact,
    severity: _severity(impact),
    titleRu: title,
    textRu: '$fact $timeTroubleNote',
    plainRu: '${tt.length} из ${errs.length} ошибок сделаны, когда на часах оставалось мало времени.',
    trainingFilter: const PuzzleFilter(timeTrouble: true),
    bars: bars,
  );
}

// ================= 2. Мотивы =================

const kMotifRu = {
  MistakeMotif.hangingPiece: 'зевок фигуры',
  MistakeMotif.fork: 'вилка',
  MistakeMotif.pin: 'связка',
  MistakeMotif.skewer: 'сквозной удар',
  MistakeMotif.discoveredAttack: 'вскрытое нападение',
  MistakeMotif.missedTactic: 'упущенная тактика',
  MistakeMotif.backRank: 'мат на последней линии',
  MistakeMotif.endgameTechnique: 'техника эндшпиля',
};

Insight _motifs(_Data d, bool unreliable) {
  const title = 'Типы ошибок';
  const kind = InsightKind.motifs;
  final total = d.errs.length;
  if (d.n < kMinAnalyzedGames || total < kMinInsightEvents) return _needMore(kind, title, d, total);
  if (unreliable) {
    final unknown = d.motifCount(MistakeMotif.unknown);
    return _unavailable(kind, title,
        'Тип ошибки удалось определить не у всех: у $unknown из $total он неизвестен, поэтому разбивка по типам не показывается.');
  }
  final counts = <MistakeMotif, int>{};
  for (final e in d.errs) {
    if (e.motif == MistakeMotif.unknown || e.motif == MistakeMotif.kingSafety) continue;
    counts[e.motif] = (counts[e.motif] ?? 0) + 1;
  }
  final ranked = counts.entries.toList()
    ..sort((a, b) {
      final c = b.value.compareTo(a.value);
      return c != 0 ? c : a.key.index.compareTo(b.key.index);
    });
  final top = ranked.take(3).toList();
  if (top.isEmpty) return _unavailable(kind, title, 'Ошибок с определённым типом нет: 0 из $total.');
  // влияние считается по главному мотиву (тот же, что в «M из N» и в фильтре тренировки):
  // по топ-3 оно покрывало бы почти все ошибки и всегда было бы «главной слабостью»
  final impact = _loss(d.errs.where((e) => e.motif == top.first.key)) / d.n;
  final names = [for (final t in top) '${kMotifRu[t.key] ?? t.key.name} — ${t.value} из $total'];
  return Insight(
    id: kind.name,
    kind: kind,
    status: InsightStatus.ok,
    valueRu: '${top.first.value} из $total',
    numerator: top.first.value,
    denominator: total,
    impactPerGame: impact,
    severity: _severity(impact),
    titleRu: title,
    textRu: 'Чаще всего: ${names.join('; ')}. Тип ошибки определяется автоматически и приблизителен.',
    plainRu: 'Чаще всего вы делаете ошибку «${kMotifRu[top.first.key] ?? top.first.key.name}»: ${top.first.value} из $total.',
    trainingFilter: PuzzleFilter(motif: top.first.key),
    bars: [
      for (var i = 0; i < top.length; i++)
        InsightBar(kMotifRu[top[i].key] ?? top[i].key.name, top[i].value * 100 / total, '${top[i].value} из $total',
            highlight: i == 0),
    ],
  );
}

// ================= 3. Фазы =================

const kPhaseShortRu = ['Дебют', 'Миттельшпиль', 'Эндшпиль'];
const kPhaseInRu = ['дебюте', 'миттельшпиле', 'эндшпиле'];

/// Ходы пользователя по фазам: дебют = min(n,10), миттельшпиль = clamp(n-10,0,20), эндшпиль = max(n-30,0).
List<int> phaseMoves(int n) => [math.min(n, 10), (n - 10).clamp(0, 20).toInt(), math.max(n - 30, 0)];

Insight _phases(_Data d) {
  const title = 'Ошибки по фазам партии';
  const kind = InsightKind.phases;
  final total = d.errs.length;
  if (d.n < kMinAnalyzedGames || total < kMinInsightEvents) return _needMore(kind, title, d, total);
  final moves = [0, 0, 0];
  for (final r in d.rows) {
    final pm = phaseMoves(r.s.moves);
    for (var p = 0; p < 3; p++) {
      moves[p] += pm[p];
    }
  }
  final errs = [for (var p = 0; p < 3; p++) d.errs.where((e) => e.phase == p).length];
  final overall = _per100(total, d.moves);
  var worst = -1;
  for (var p = 0; p < 3; p++) {
    if (moves[p] < kMinPhaseMoves) continue;
    if (worst < 0 || _per100(errs[p], moves[p]) > _per100(errs[worst], moves[worst])) worst = p;
  }
  if (worst < 0) {
    return _unavailable(kind, title, 'Ни в одной фазе не набралось $kMinPhaseMoves ходов для сравнения.');
  }
  final rate = _per100(errs[worst], moves[worst]);
  final impact = _loss(d.errs.where((e) => e.phase == worst)) / d.n;
  return Insight(
    id: kind.name,
    kind: kind,
    status: InsightStatus.ok,
    valueRu: '${_f1(rate)} на 100 ходов',
    numerator: errs[worst],
    denominator: moves[worst],
    baseline: overall,
    impactPerGame: impact,
    severity: _severity(impact),
    titleRu: title,
    textRu: 'Больше всего ошибок на 100 ходов — ${kPhaseShortRu[worst].toLowerCase()}: ${_f1(rate)} '
        '(${errs[worst]} ошибок за ${moves[worst]} ходов). В среднем по партии — ${_f1(overall)}.',
    plainRu: 'Больше всего ошибок вы делаете в ${kPhaseInRu[worst]}: ${errs[worst]} из ${errs.fold<int>(0, (a, b) => a + b)}.',
    trainingFilter: PuzzleFilter(phase: worst),
    bars: [
      for (var p = 0; p < 3; p++)
        InsightBar(kPhaseShortRu[p], _per100(errs[p], moves[p]), _f1(_per100(errs[p], moves[p])), highlight: p == worst),
    ],
  );
}

// ================= 4. Конверсия преимущества =================

Insight _conversion(_Data d) {
  const title = 'Реализация преимущества';
  const kind = InsightKind.conversion;
  final winning = d.rows.where((r) => r.s.wasWinning).toList();
  final w = winning.length;
  if (d.n < kMinAnalyzedGames || w < kMinInsightEvents) {
    return _needMore(kind, title, d, w, what: 'Партий с выигранной позицией');
  }
  final c = winning.where((r) => r.s.resultConverted).length;
  final eg = d.rows.where((r) => (r.s.endgameStartWinPct ?? -1) >= kMissedWinFrom).toList();
  final egWins = eg.where((r) => r.info.outcome == 'win').length;
  final missed = d.errs.where((e) => e.missedWin).toList();
  final byPhase = [for (var p = 0; p < 3; p++) missed.where((e) => e.phase == p).length];
  final impact = _loss(missed) / d.n;
  final b = StringBuffer(
      'Из $w партий, где у вас была выигранная позиция (${kMissedWinFrom.round()}% и выше), выиграно $c.');
  if (eg.isNotEmpty) {
    b.write(' В эндшпиль с преимуществом вы вошли в ${eg.length} партиях, выиграно $egWins.');
  }
  if (missed.isNotEmpty) {
    b.write(
        ' Упущенных побед (с ${kMissedWinFrom.round()}% и выше до менее ${kMissedWinTo.round()}%): ${missed.length} — '
        'дебют ${byPhase[0]}, миттельшпиль ${byPhase[1]}, эндшпиль ${byPhase[2]}.');
  }
  return Insight(
    id: kind.name,
    kind: kind,
    status: InsightStatus.ok,
    valueRu: '$c из $w',
    numerator: c,
    denominator: w,
    impactPerGame: impact,
    severity: _severity(impact),
    titleRu: title,
    textRu: b.toString(),
    plainRu: 'Из $w партий, где у вас была выигрышная позиция, до победы вы довели $c.',
    bars: [
      InsightBar('Выиграно из выигранных', c * 100 / w, '$c из $w', highlight: true),
      if (eg.isNotEmpty) InsightBar('Эндшпиль с преимуществом', egWins * 100 / eg.length, '$egWins из ${eg.length}'),
    ],
  );
}

// ================= 5. Цвет =================

Insight _color(_Data d) {
  const title = 'Белые и чёрные';
  const kind = InsightKind.color;
  final white = d.rows.where((r) => r.info.userIsWhite).toList();
  final black = d.rows.where((r) => !r.info.userIsWhite).toList();
  final total = d.errs.length;
  if (d.n < kMinAnalyzedGames || total < kMinInsightEvents) return _needMore(kind, title, d, total);
  if (white.length < kMinColorGames || black.length < kMinColorGames) {
    final miss = math.max<int>(0, kMinColorGames - white.length) + math.max<int>(0, kMinColorGames - black.length);
    return Insight(
      id: kind.name,
      kind: kind,
      status: InsightStatus.needMoreData,
      titleRu: title,
      textRu: 'Нужно минимум $kMinColorGames партий каждым цветом: белыми ${white.length}, чёрными ${black.length}. '
          'Разберите ещё $miss ${_gamesWord(miss)}.',
      missingGames: math.max(1, miss),
    );
  }
  int errsOf(List<_Row> rs) => rs.fold<int>(0, (a, r) => a + r.errs.length);
  int movesOf(List<_Row> rs) => rs.fold<int>(0, (a, r) => a + r.s.moves);
  int winsOf(List<_Row> rs) => rs.where((r) => r.info.outcome == 'win').length;
  final ew = errsOf(white), eb = errsOf(black), mw = movesOf(white), mb = movesOf(black);
  final rw = _per100(ew, mw), rb = _per100(eb, mb);
  final hi = math.max(rw, rb), lo = math.min(rw, rb);
  final ratio = lo == 0 ? (hi > 0 ? double.infinity : 1.0) : hi / lo;
  final winW = winsOf(white), winB = winsOf(black);
  final bars = [
    InsightBar('Белые', rw, _f1(rw), highlight: rw >= rb),
    InsightBar('Чёрные', rb, _f1(rb), highlight: rb > rw),
  ];
  final fact = 'Ошибок на 100 ходов: белыми ${_f1(rw)} ($ew за $mw ходов), чёрными ${_f1(rb)} ($eb за $mb ходов). '
      'Побед: белыми $winW из ${white.length}, чёрными $winB из ${black.length}.';
  if (ratio < kColorRatio) {
    return _unavailable(kind, title, '$fact Разница между цветами небольшая.', bars: bars);
  }
  final whiteWorse = rw >= rb;
  final worseRows = whiteWorse ? white : black;
  final impact = _loss(worseRows.expand((r) => r.errs)) / d.n;
  return Insight(
    id: kind.name,
    kind: kind,
    status: InsightStatus.ok,
    valueRu: '${_f1(hi)} на 100 ходов',
    numerator: whiteWorse ? ew : eb,
    denominator: whiteWorse ? mw : mb,
    baseline: lo,
    impactPerGame: impact,
    severity: _severity(impact),
    titleRu: whiteWorse ? 'Ошибок больше за белых' : 'Ошибок больше за чёрных',
    textRu: fact,
    plainRu: 'За ${whiteWorse ? 'белых' : 'чёрных'} вы ошибаетесь заметно чаще: ${whiteWorse ? ew : eb} ошибок за ${whiteWorse ? mw : mb} ходов.',
    bars: bars,
  );
}

// ================= 6. Дебют =================

String? _familyOf(_Row r) {
  final f = parseOpening(r.info.pgn)?.family;
  if (f != null && f.isNotEmpty) return f;
  for (final e in r.s.events) {
    if (e.openingFamily != null) return e.openingFamily;
  }
  return null;
}

Insight _opening(_Data d) {
  const title = 'Слабый дебют';
  const kind = InsightKind.opening;
  final byFamily = <String, List<_Row>>{};
  for (final r in d.rows) {
    final f = _familyOf(r);
    if (f != null) (byFamily[f] ??= []).add(r);
  }
  int opErrs(Iterable<_Row> rs) => rs.fold<int>(0, (a, r) => a + r.errs.where((e) => e.phase == 0).length);
  final basis = opErrs(byFamily.values.expand((x) => x));
  if (d.n < kMinAnalyzedGames || basis < kMinInsightEvents) return _needMore(kind, title, d, basis, what: 'Ошибок в дебюте');
  final maxGames = byFamily.values.fold<int>(0, (a, l) => math.max(a, l.length));
  if (maxGames == 0) return _unavailable(kind, title, 'В PGN партий нет названия дебюта.');
  final cands = byFamily.entries.where((e) => e.value.length >= kMinOpeningGames).toList();
  if (cands.isEmpty) {
    final miss = kMinOpeningGames - maxGames;
    return Insight(
      id: kind.name,
      kind: kind,
      status: InsightStatus.needMoreData,
      titleRu: title,
      textRu: 'Ни один дебют не сыгран $kMinOpeningGames раза (максимум $maxGames). Разберите ещё $miss ${_gamesWord(miss)} в том же дебюте.',
      missingGames: miss,
    );
  }
  double perGame(MapEntry<String, List<_Row>> e) => opErrs(e.value) / e.value.length;
  cands.sort((a, b) {
    final c = perGame(b).compareTo(perGame(a));
    if (c != 0) return c;
    final g = b.value.length.compareTo(a.value.length);
    return g != 0 ? g : a.key.compareTo(b.key);
  });
  final best = cands.first;
  final errs = opErrs(best.value);
  final games = best.value.length;
  final avg = d.rows.fold<int>(0, (a, r) => a + r.errs.where((e) => e.phase == 0).length) / d.n;
  final impact = _loss(best.value.expand((r) => r.errs).where((e) => e.phase == 0)) / d.n;
  String ru(String f) => kOpeningRu[f] ?? f;
  return Insight(
    id: kind.name,
    kind: kind,
    status: InsightStatus.ok,
    valueRu: '${_f1(perGame(best))} на партию',
    numerator: errs,
    denominator: games,
    baseline: avg,
    impactPerGame: impact,
    severity: _severity(impact),
    titleRu: title,
    plainRu: 'В дебюте «${ru(best.key)}» вы чаще всего ошибаетесь в первых ходах: $errs ошибок за $games партий.',
    textRu: '«${ru(best.key)}»: $errs ошибок в первых 10 ходах за $games партий (${_f1(perGame(best))} на партию). '
        'В среднем по всем партиям — ${_f1(avg)}.',
    bars: [
      for (final e in cands.take(5)) InsightBar(ru(e.key), perGame(e), _f1(perGame(e)), highlight: identical(e, best)),
    ],
  );
}

// ================= 7. Контроль времени =================

Insight _timeControl(_Data d) {
  const title = 'Контроль времени';
  const kind = InsightKind.timeControl;
  final total = d.errs.length;
  if (d.n < kMinAnalyzedGames || total < kMinInsightEvents) return _needMore(kind, title, d, total);
  final by = <String, List<_Row>>{};
  for (final r in d.rows) {
    final tc = r.info.timeClass;
    if (tc == 'bullet' || tc == 'blitz' || tc == 'rapid') (by[tc] ??= []).add(r);
  }
  if (by.length < 2) {
    return _unavailable(kind, title, 'Разобраны партии только одного контроля времени, сравнивать не с чем.');
  }
  final ok = by.entries.where((e) => e.value.length >= kMinClassGames).toList();
  if (ok.length < 2) {
    final short = by.values.where((l) => l.length < kMinClassGames).map((l) => kMinClassGames - l.length).toList()..sort();
    final miss = math.max(1, short.take(2 - ok.length).fold<int>(0, (a, b) => a + b));
    return Insight(
      id: kind.name,
      kind: kind,
      status: InsightStatus.needMoreData,
      titleRu: title,
      textRu: 'Для сравнения нужно минимум $kMinClassGames партий в двух контролях. Разберите ещё $miss ${_gamesWord(miss)}.',
      missingGames: miss,
    );
  }
  int errsOf(List<_Row> rs) => rs.fold<int>(0, (a, r) => a + r.errs.length);
  int movesOf(List<_Row> rs) => rs.fold<int>(0, (a, r) => a + r.s.moves);
  double rate(MapEntry<String, List<_Row>> e) => _per100(errsOf(e.value), movesOf(e.value));
  ok.sort((a, b) {
    final c = rate(b).compareTo(rate(a));
    return c != 0 ? c : a.key.compareTo(b.key);
  });
  final worst = ok.first;
  final qualifiedRows = ok.expand((e) => e.value).toList();
  final overall = _per100(errsOf(qualifiedRows), movesOf(qualifiedRows));
  final impact = _loss(worst.value.expand((r) => r.errs)) / d.n;
  String line(MapEntry<String, List<_Row>> e) {
    final wins = e.value.where((r) => r.info.outcome == 'win').length;
    return '${timeClassName(e.key)}: ${_f1(rate(e))} ошибок на 100 ходов, побед $wins из ${e.value.length}';
  }

  return Insight(
    id: kind.name,
    kind: kind,
    status: InsightStatus.ok,
    valueRu: '${_f1(rate(worst))} на 100 ходов',
    numerator: errsOf(worst.value),
    denominator: movesOf(worst.value),
    baseline: overall,
    impactPerGame: impact,
    severity: _severity(impact),
    titleRu: 'Больше всего ошибок: ${timeClassName(worst.key).toLowerCase()}',
    textRu: '${ok.map(line).join('. ')}.',
    plainRu: 'Больше всего ошибок в контроле «${timeClassName(worst.key).toLowerCase()}»: ${errsOf(worst.value)} за ${worst.value.length} ${worst.value.length % 10 == 1 && worst.value.length % 100 != 11 ? 'партию' : 'партий'}.',
    bars: [
      for (final e in ok) InsightBar(timeClassName(e.key), rate(e), _f1(rate(e)), highlight: identical(e, worst)),
    ],
  );
}

// ================= 8. Динамика =================

Insight _trend(_Data d) {
  const title = 'Динамика';
  const kind = InsightKind.trend;
  final total = d.errs.length;
  if (d.n < kTrendMinGames || total < kMinInsightEvents) {
    final miss = math.max(math.max(0, kTrendMinGames - d.n), d.n < kMinAnalyzedGames ? 0 : _missingFor(d, total));
    return _needMore(kind, title, d, total, missing: math.max(1, miss), minGames: kTrendMinGames);
  }
  final recent = d.rows.sublist(d.n - kTrendRecent);
  final prev = d.rows.sublist(math.max(0, d.n - kTrendRecent - kTrendPrevious), d.n - kTrendRecent);
  int errsOf(List<_Row> rs) => rs.fold<int>(0, (a, r) => a + r.errs.length);
  int movesOf(List<_Row> rs) => rs.fold<int>(0, (a, r) => a + r.s.moves);
  double acc(List<_Row> rs) => rs.fold<double>(0, (a, r) => a + r.s.accuracy) / rs.length;
  final er = errsOf(recent), mr = movesOf(recent), ep = errsOf(prev), mp = movesOf(prev);
  final rr = _per100(er, mr), rp = _per100(ep, mp);
  return Insight(
    id: kind.name,
    kind: kind,
    status: InsightStatus.ok,
    valueRu: '${_f1(rr)} против ${_f1(rp)}',
    numerator: er,
    denominator: mr,
    baseline: rp,
    impactPerGame: 0, // динамика описывает изменение, а не источник потерь: в рейтинг слабостей не входит
    severity: InsightSeverity.info,
    titleRu: title,
    plainRu: 'В последних ${recent.length} партиях вы делали ${_f1(rr)} ошибки на 100 ходов, раньше — ${_f1(rp)}.',
    textRu: 'Последние ${recent.length} партий: ${_f1(rr)} ошибок на 100 ходов ($er за $mr ходов), точность ${acc(recent).round()}%. '
        'Предыдущие ${prev.length}: ${_f1(rp)} ($ep за $mp ходов), точность ${acc(prev).round()}%.',
    bars: [
      InsightBar('Предыдущие ${prev.length}', rp, _f1(rp)),
      InsightBar('Последние ${recent.length}', rr, _f1(rr), highlight: true),
    ],
  );
}
