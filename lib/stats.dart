import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'analyzer.dart';
import 'chesscom_api.dart';
import 'mistake_builder.dart';
import 'mistake_event.dart';
import 'sync_service.dart' show SyncService;

// ================= Названия =================

const kTimeClassNames = {
  'bullet': 'Пуля',
  'blitz': 'Блиц',
  'rapid': 'Рапид',
  'daily': 'Дневные',
};

String timeClassName(String c) => kTimeClassNames[c] ?? c;

const kClassColors = {
  'bullet': Color(0xFF8EC5FF),
  'blitz': Color(0xFF4A9BFF),
  'rapid': Color(0xFFE8EEF7),
  'daily': Color(0xFF2F6FD0),
};

const kPhaseNames = ['Дебют (ходы 1–10)', 'Миттельшпиль (11–30)', 'Эндшпиль (31+)'];

// ================= Итоги анализа одной партии =================

/// Короткая выжимка из анализа партии (с точки зрения пользователя).
/// Полный анализ не хранится, только то, что нужно для статистики.
///
/// v2 добавляет [events] (ошибки с контекстом) и признаки конвертации партии.
/// Записи из v1 не содержат событий: они помечаются [needsReanalysis].
class GameSummary {
  final int inaccuracies;
  final int mistakes;
  final int blunders;
  final int brilliants;
  final int moves; // сколько ходов сделал пользователь
  final double accuracy;
  final List<int> phaseErrors; // [дебют, миттельшпиль, эндшпиль]

  /// Ошибки пользователя с контекстом (часы, фаза, мотив). Пусто у записей v1.
  final List<MistakeEvent> events;

  /// Был ли в партии хоть один момент с шансами на победу >= 70% (у пользователя).
  final bool wasWinning;

  /// Выиграл ли партию, в которой была выигранная позиция (wasWinning && победа).
  final bool resultConverted;

  /// Дошла ли партия до эндшпиля (31-й ход и дальше, как в phaseErrors).
  final bool endgameReached;

  /// Запись из v1 или из ранней v2 (нет событий либо новых полей) — партию нужно разобрать заново.
  final bool needsReanalysis;

  /// Сколько ходов пользователя (ВСЕХ, не только ошибок) сделано при остатке на часах ниже порога
  /// [isTimeTrouble]. Считается по тем же часам и по той же формуле, что и события.
  final int timeTroubleMoves;

  /// Были ли в партии часы пользователя (хотя бы один ход с известным остатком).
  final bool hasClocks;

  /// Win% пользователя в позиции перед первым ходом эндшпиля (после 60-го полухода);
  /// null, если партия до эндшпиля не дошла.
  final double? endgameStartWinPct;

  const GameSummary({
    required this.inaccuracies,
    required this.mistakes,
    required this.blunders,
    required this.brilliants,
    required this.moves,
    required this.accuracy,
    required this.phaseErrors,
    this.events = const [],
    this.wasWinning = false,
    this.resultConverted = false,
    this.endgameReached = false,
    this.needsReanalysis = false,
    this.timeTroubleMoves = 0,
    this.hasClocks = false,
    this.endgameStartWinPct,
  });

  int get errors => inaccuracies + mistakes + blunders;

  Map<String, dynamic> toJson() => {
        'i': inaccuracies,
        'm': mistakes,
        'b': blunders,
        'br': brilliants,
        'n': moves,
        'a': accuracy,
        'p': phaseErrors,
        // ссылка на партию уже есть в ключе хранилища, в событиях её не дублируем
        'ev': events.map((e) => e.toJson(withUrl: false)).toList(),
        'ww': wasWinning,
        'rc': resultConverted,
        'eg': endgameReached,
        'tm': timeTroubleMoves,
        'hc': hasClocks,
        'es': endgameStartWinPct == null ? null : (endgameStartWinPct! * 100).roundToDouble() / 100,
        if (needsReanalysis) 'nr': true,
      };

  /// Читает и v2, и v1. Нет ключа 'ev' (v1) или любого из 'tm' / 'hc' / 'es' (ранняя v2)
  /// -> needsReanalysis = true: isAnalyzedV2 вернёт false, и BatchAnalyzer разберёт партию заново.
  /// Ключ 'es' всегда пишется (значение null = «до эндшпиля не дошла»), поэтому проверяется containsKey.
  factory GameSummary.fromJson(Map<String, dynamic> j, {String? gameUrl}) {
    final p = ((j['p'] as List?) ?? const [0, 0, 0]).map((e) => (e as num).toInt()).toList();
    while (p.length < 3) {
      p.add(0);
    }
    final ev = j['ev'] as List?;
    return GameSummary(
      inaccuracies: (j['i'] as num?)?.toInt() ?? 0,
      mistakes: (j['m'] as num?)?.toInt() ?? 0,
      blunders: (j['b'] as num?)?.toInt() ?? 0,
      brilliants: (j['br'] as num?)?.toInt() ?? 0,
      moves: (j['n'] as num?)?.toInt() ?? 0,
      accuracy: (j['a'] as num?)?.toDouble() ?? 0,
      phaseErrors: p,
      events: ev == null
          ? const []
          : ev
              .map((e) => MistakeEvent.fromJson(e as Map<String, dynamic>, gameUrl: gameUrl))
              .toList(),
      wasWinning: j['ww'] == true,
      resultConverted: j['rc'] == true,
      endgameReached: j['eg'] == true,
      needsReanalysis: j['nr'] == true ||
          ev == null ||
          !j.containsKey('tm') ||
          !j.containsKey('hc') ||
          !j.containsKey('es'),
      timeTroubleMoves: (j['tm'] as num?)?.toInt() ?? 0,
      hasClocks: j['hc'] == true,
      endgameStartWinPct: (j['es'] as num?)?.toDouble(),
    );
  }

  /// [clocks] — остаток на часах после каждого полухода (pgnToClocks). Если не передан,
  /// берутся часы из самой партии (g.clocks); null = часов нет, события будут без времени.
  factory GameSummary.fromAnalysis(GameInfo g, GameAnalysis a, {List<int?>? clocks}) {
    var inacc = 0, mist = 0, blund = 0, brill = 0, count = 0;
    var ttMoves = 0;
    var hasClk = false;
    final phases = [0, 0, 0];
    // одни и те же часы для событий и для подсчёта ходов в цейтноте
    final cl = clocks ?? g.clocks;
    for (final mv in a.moves) {
      if (mv.white != g.userIsWhite) continue; // только ходы пользователя
      count++;
      if (mv.cls == MoveClass.inaccuracy) inacc++;
      if (mv.cls == MoveClass.mistake) mist++;
      if (mv.cls == MoveClass.blunder) blund++;
      if (mv.cls == MoveClass.brilliant) brill++;
      if (isCriticalClass(mv.cls)) phases[phaseOfPly(mv.ply)]++;
      if (cl != null && mv.ply < cl.length) {
        final left = cl[mv.ply];
        if (left != null) {
          hasClk = true;
          if (isTimeTrouble(clockLeftSec: left, baseSeconds: g.baseSeconds, timeClass: g.timeClass)) {
            ttMoves++;
          }
        }
      }
    }
    double mine(double whiteWinPct) => g.userIsWhite ? whiteWinPct : 100 - whiteWinPct;
    final winning = a.evalsCp.any((cp) => mine(winPct(cp)) >= kMissedWinFrom);
    // эндшпиль начинается с 31-го хода, то есть с полухода 60 (0-based); позиция перед ним = evalsCp[60]
    final endgame = a.moves.any((mv) => phaseOfPly(mv.ply) == 2);
    final egStart = (endgame && a.evalsCp.length > 60) ? mine(winPct(a.evalsCp[60])) : null;
    return GameSummary(
      inaccuracies: inacc,
      mistakes: mist,
      blunders: blund,
      brilliants: brill,
      moves: count,
      accuracy: g.userIsWhite ? a.accuracyWhite : a.accuracyBlack,
      phaseErrors: phases,
      events: buildMistakeEvents(g, a, clocks: cl),
      wasWinning: winning,
      resultConverted: winning && g.outcome == 'win',
      endgameReached: endgame,
      timeTroubleMoves: ttMoves,
      hasClocks: hasClk,
      endgameStartWinPct: egStart,
    );
  }
}

/// Хранилище итогов анализа. Ключ — ссылка на партию на chess.com.
///
/// Где лежат данные:
///  * пока JSON не больше ~1 МБ — в shared_preferences, ключ 'analysis_summaries_v2';
///  * как только больше (или файл уже создан) — в файле analysis_summaries_v2.json
///    в getApplicationSupportDirectory(); запись атомарная (tmp + rename).
///  * старый ключ 'analysis_summaries_v1' читается как запасной вариант и никогда не удаляется;
///    такие партии помечены needsReanalysis.
/// Публичный API от места хранения не зависит.
class AnalysisStore extends ChangeNotifier {
  AnalysisStore._() : _dirProvider = _defaultDir, _maxPrefsBytes = kAnalysisPrefsMaxBytes;

  /// Отдельный экземпляр для тестов: свою папку и свой порог переключения на файл.
  AnalysisStore.forTest({Future<Directory?> Function()? dirProvider, int? maxPrefsBytes})
      : _dirProvider = dirProvider ?? (() async => null),
        _maxPrefsBytes = maxPrefsBytes ?? kAnalysisPrefsMaxBytes;

  static final AnalysisStore instance = AnalysisStore._();

  static const _keyV2 = 'analysis_summaries_v2';
  static const _keyV1 = 'analysis_summaries_v1';
  static const fileName = 'analysis_summaries_v2.json';

  final Future<Directory?> Function() _dirProvider;
  final int _maxPrefsBytes;
  final Map<String, GameSummary> _map = {};
  Future<void>? _loading;
  Future<void> _writeTail = Future.value();
  bool _useFile = false;

  static Future<Directory?> _defaultDir() async {
    try {
      return await getApplicationSupportDirectory();
    } catch (_) {
      return null; // нет плагина (например, в тестах): остаёмся на shared_preferences
    }
  }

  Future<void> load() => _loading ??= _doLoad();

  void _readJson(String raw) {
    final data = jsonDecode(raw) as Map<String, dynamic>;
    data.forEach((k, v) {
      try {
        _map.putIfAbsent(k, () => GameSummary.fromJson(v as Map<String, dynamic>, gameUrl: k));
      } catch (_) {
        // одна повреждённая запись не должна ронять остальные
      }
    });
  }

  Future<void> _doLoad() async {
    SharedPreferences? prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } catch (_) {}

    var loadedV2 = false;
    try {
      final f = await _file();
      if (f != null && await f.exists()) {
        _useFile = true; // файл есть — все следующие записи идут в него
        _readJson(await f.readAsString());
        loadedV2 = true;
      }
    } catch (_) {}
    if (!loadedV2) {
      try {
        final raw = prefs?.getString(_keyV2);
        if (raw != null) _readJson(raw);
      } catch (_) {}
    }
    // v1 — только то, чего нет в v2; v2 всегда важнее
    try {
      final raw = prefs?.getString(_keyV1);
      if (raw != null) _readJson(raw);
    } catch (_) {}
    notifyListeners();
  }

  Future<File?> _file() async {
    final dir = await _dirProvider();
    if (dir == null) return null;
    return File('${dir.path}${Platform.pathSeparator}$fileName');
  }

  GameSummary? of(String url) => _map[url];
  Iterable<GameSummary> get all => _map.values;
  int get count => _map.length;

  /// Все события-ошибки по всем сохранённым партиям.
  Iterable<MistakeEvent> get allEvents => _map.values.expand((s) => s.events);

  /// Партия разобрана по схеме v2 (есть события) и перезапуск не нужен.
  bool isAnalyzedV2(String url) {
    final s = _map[url];
    return s != null && !s.needsReanalysis;
  }

  Future<void> put(String url, GameSummary s) async {
    if (url.isEmpty) return;
    await load();
    _map[url] = s;
    notifyListeners();
    await _persist();
    // облако: только для основного хранилища (тестовые экземпляры в синхронизации не участвуют)
    if (identical(this, instance)) SyncService.instance.markDirty(url);
  }

  // ---------- Синхронизация с облаком (формат и место хранения не меняются) ----------

  /// Ключи всех сохранённых партий.
  Iterable<String> get keys => _map.keys;

  /// Запись для отправки в облако: ключ партии и GameSummary.toJson(). null, если записи нет.
  ({String key, Map<String, dynamic> payload})? exportRecord(String key) {
    final s = _map[key];
    return s == null ? null : (key: key, payload: s.toJson());
  }

  /// Принимает записи из облака. Запись берётся, только если локально её нет или локальная требует
  /// повторного разбора; существующая полноценная (v2) запись не перезаписывается.
  /// Записывает на диск один раз и один раз уведомляет подписчиков. Возвращает число добавленных.
  Future<int> mergeRemote(Map<String, Map<String, dynamic>> remote) async {
    await load();
    var added = 0;
    for (final e in remote.entries) {
      if (e.key.isEmpty) continue;
      final local = _map[e.key];
      if (local != null && !local.needsReanalysis) continue;
      try {
        _map[e.key] = GameSummary.fromJson(e.value, gameUrl: e.key);
        added++;
      } catch (_) {
        // повреждённая запись из облака не должна ронять остальные
      }
    }
    if (added > 0) {
      notifyListeners();
      await _persist();
    }
    return added;
  }

  /// Удаляет все сохранённые результаты: из памяти, файла и shared_preferences (включая старый ключ v1).
  Future<void> clearAll() async {
    await load();
    _map.clear();
    notifyListeners();
    await _writeTail; // дожидаемся уже начатой записи, чтобы она не вернула данные
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_keyV2);
      await prefs.remove(_keyV1);
    } catch (_) {}
    try {
      final f = await _file();
      if (f != null && await f.exists()) await f.delete();
    } catch (_) {}
    _useFile = false;
  }

  Future<void> _persist() {
    final job = _writeTail.then((_) => _writeNow());
    _writeTail = job.catchError((_) {});
    return job;
  }

  Future<void> _writeNow() async {
    try {
      final data = <String, dynamic>{for (final e in _map.entries) e.key: e.value.toJson()};
      // большой JSON кодируем в отдельном изоляте, чтобы не фризить интерфейс
      final raw = _map.length > 40 ? await compute(_encodeJson, data) : jsonEncode(data);
      final prefs = await SharedPreferences.getInstance();
      if (_useFile || raw.length > _maxPrefsBytes) {
        if (await _writeFile(raw)) {
          _useFile = true;
          await prefs.remove(_keyV2); // данные переехали в файл
          return;
        }
        // файл недоступен — лучше записать в prefs, чем потерять результат
      }
      await prefs.setString(_keyV2, raw);
    } catch (_) {}
  }

  Future<bool> _writeFile(String raw) async {
    try {
      final f = await _file();
      if (f == null) return false;
      await f.parent.create(recursive: true);
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(raw, flush: true);
      try {
        await tmp.rename(f.path);
      } catch (_) {
        if (await f.exists()) await f.delete();
        await tmp.rename(f.path);
      }
      return true;
    } catch (_) {
      return false;
    }
  }
}

/// Размер JSON, после которого итоги уходят из shared_preferences в файл (~1 МБ).
const int kAnalysisPrefsMaxBytes = 1000 * 1000;

String _encodeJson(Map<String, dynamic> data) => jsonEncode(data);

// ================= Статистика за период =================

class ClassStats {
  int games = 0, wins = 0, losses = 0, draws = 0;
  double get winRate => games == 0 ? 0 : wins * 100 / games;
}

class PeriodStats {
  final int games, wins, losses, draws;
  final Map<String, ClassStats> byClass;
  const PeriodStats(this.games, this.wins, this.losses, this.draws, this.byClass);

  double get winRate => games == 0 ? 0 : wins * 100 / games;

  factory PeriodStats.from(List<GameInfo> list) {
    var w = 0, l = 0, d = 0;
    final by = <String, ClassStats>{};
    for (final g in list) {
      final c = by.putIfAbsent(g.timeClass, () => ClassStats());
      c.games++;
      if (g.outcome == 'win') {
        w++;
        c.wins++;
      } else if (g.outcome == 'loss') {
        l++;
        c.losses++;
      } else {
        d++;
        c.draws++;
      }
    }
    return PeriodStats(list.length, w, l, d, by);
  }
}

// ================= Рейтинг =================

class RatingPoint {
  final DateTime date;
  final int rating;
  const RatingPoint(this.date, this.rating);
}

/// Рейтинг игрока после каждой партии, отдельно по Bullet / Blitz / Rapid.
Map<String, List<RatingPoint>> buildRatingSeries(List<GameInfo> games, {int maxPoints = 120}) {
  final out = <String, List<RatingPoint>>{};
  final sorted = [...games]..sort((a, b) => a.date.compareTo(b.date));
  for (final g in sorted) {
    if (g.userRating == null) continue;
    if (g.timeClass != 'bullet' && g.timeClass != 'blitz' && g.timeClass != 'rapid') continue;
    (out[g.timeClass] ??= []).add(RatingPoint(g.date, g.userRating!));
  }
  for (final k in out.keys.toList()) {
    final l = out[k]!;
    if (l.length > maxPoints) {
      out[k] = [
        for (var i = 0; i < maxPoints; i++) l[(i * (l.length - 1) / (maxPoints - 1)).floor()],
      ];
    }
  }
  // в удобном порядке
  return {
    for (final k in const ['bullet', 'blitz', 'rapid'])
      if (out.containsKey(k)) k: out[k]!,
  };
}

// ================= Слабые места =================

class WeaknessReport {
  final int analyzed;
  final int inaccuracies, mistakes, blunders;
  final List<int> phaseErrors;
  final double? avgAccuracy;
  final Map<String, double> badMovesPerGame; // ошибки+зевки на партию, по контролю времени
  final String? worstClass;

  const WeaknessReport({
    required this.analyzed,
    required this.inaccuracies,
    required this.mistakes,
    required this.blunders,
    required this.phaseErrors,
    required this.avgAccuracy,
    required this.badMovesPerGame,
    required this.worstClass,
  });

  factory WeaknessReport.build(List<GameInfo> games, PeriodStats stats, AnalysisStore store) {
    var n = 0, i = 0, m = 0, b = 0;
    var accSum = 0.0;
    final ph = [0, 0, 0];
    final perClass = <String, List<int>>{}; // [сумма ошибок+зевков, партий]
    for (final g in games) {
      final s = store.of(g.url);
      if (s == null) continue;
      n++;
      i += s.inaccuracies;
      m += s.mistakes;
      b += s.blunders;
      accSum += s.accuracy;
      for (var k = 0; k < 3 && k < s.phaseErrors.length; k++) {
        ph[k] += s.phaseErrors[k];
      }
      final e = perClass.putIfAbsent(g.timeClass, () => [0, 0]);
      e[0] += s.mistakes + s.blunders;
      e[1]++;
    }

    // Самый проблемный контроль: меньше всего побед (минимум 5 партий и меньше 50%)
    String? worst;
    var worstRate = 101.0;
    stats.byClass.forEach((k, c) {
      if (c.games >= 5 && c.winRate < 50 && c.winRate < worstRate) {
        worst = k;
        worstRate = c.winRate;
      }
    });

    return WeaknessReport(
      analyzed: n,
      inaccuracies: i,
      mistakes: m,
      blunders: b,
      phaseErrors: ph,
      avgAccuracy: n == 0 ? null : accSum / n,
      badMovesPerGame: {
        for (final e in perClass.entries)
          if (e.value[1] >= 2) e.key: e.value[0] / e.value[1],
      },
      worstClass: worst,
    );
  }
}

// ================= Персональный тренер =================

class CoachTip {
  final IconData icon;
  final String title;
  final String text;
  const CoachTip(this.icon, this.title, this.text);
}

List<CoachTip> buildCoachTips(List<GameInfo> gamesNewestFirst, PeriodStats s, WeaknessReport w) {
  if (s.games == 0) {
    return const [
      CoachTip(Icons.sports_esports_rounded, 'Пока нет партий',
          'За выбранный период партий нет. Выберите период побольше или сыграйте несколько партий — и тренер даст советы.'),
    ];
  }
  final tips = <CoachTip>[];

  if (w.analyzed < 3) {
    tips.add(CoachTip(
        Icons.analytics_rounded,
        'Разберите свои партии',
        'Тренеру пока мало данных: разобрано ${w.analyzed} из ${s.games}. '
            'Нажмите «Анализ» — и советы станут точными.'));
  }

  final recent = gamesNewestFirst.take(3).toList();
  if (recent.length == 3 && recent.every((g) => g.outcome == 'loss')) {
    tips.add(const CoachTip(
        Icons.self_improvement_rounded,
        'Серия поражений',
        'Три партии подряд проиграны. Сделайте паузу на 15–20 минут или порешайте задачи вместо новых партий: на эмоциях ошибки множатся.'));
  }

  if (w.analyzed >= 3) {
    final total = w.phaseErrors.fold<int>(0, (a, b) => a + b);
    if (total >= 6) {
      var idx = 0;
      for (var k = 1; k < 3; k++) {
        if (w.phaseErrors[k] > w.phaseErrors[idx]) idx = k;
      }
      final share = w.phaseErrors[idx] / total;
      if (share >= 0.4) {
        const texts = [
          'Больше всего ошибок в дебюте. Выберите один простой дебют за белых и по одному ответу на e4 и d4 за чёрных. Учите идеи ходов, а не только порядок.',
          'Больше всего ошибок в миттельшпиле. Перед каждым ходом спрашивайте себя: что угрожает мне, что угрожает сопернику и какая моя фигура без защиты? И по 10 тактических задач в день.',
          'Больше всего ошибок в эндшпиле. Изучите базовые окончания: король и пешка против короля, оппозиция, простые ладейные окончания.',
        ];
        final phaseName = kPhaseNames[idx].split(' (').first.toLowerCase();
        final percent = (share * 100).round();
        tips.add(CoachTip(Icons.flag_rounded, 'Подтяните: $phaseName', '${texts[idx]} ($percent% ваших ошибок.)'));
      }
    }
    final blundersPerGame = w.blunders / w.analyzed;
    if (blundersPerGame >= 1) {
      tips.add(CoachTip(
          Icons.warning_amber_rounded,
          'Меньше зевков',
          'В среднем ${blundersPerGame.toStringAsFixed(1)} грубой ошибки за партию. '
              'Перед ходом проверяйте три вещи: шахи, взятия и угрозы соперника.'));
    } else if (w.avgAccuracy != null && w.avgAccuracy! < 75) {
      tips.add(CoachTip(
          Icons.center_focus_strong_rounded,
          'Повышайте точность',
          'Средняя точность ${w.avgAccuracy!.toStringAsFixed(0)}%. Играйте чуть медленнее в сложных позициях и разбирайте проигранные партии.'));
    }
  }

  final wc = w.worstClass;
  if (wc != null) {
    final c = s.byClass[wc]!;
    const hints = {
      'bullet': 'В пуле выигрывает скорость и простые планы: играйте только знакомые дебюты и не тратьте время на первые ходы.',
      'blitz': 'В блице держите запас времени к миттельшпилю и даже в цейтноте проверяйте шахи и взятия.',
      'rapid': 'В рапиде есть время на расчёт: просчитывайте варианты на 2–3 хода и всегда смотрите, чем ответит соперник.',
      'daily': 'В партиях по переписке спешить некуда: проверяйте каждый ход как задачу.',
    };
    tips.add(CoachTip(Icons.timer_rounded, 'Слабее всего: ${timeClassName(wc).toLowerCase()}',
        '${c.winRate.round()}% побед за ${c.games} партий. ${hints[wc] ?? ''}'));
  }

  if (tips.isEmpty) {
    tips.add(const CoachTip(Icons.emoji_events_rounded, 'Всё идёт хорошо',
        'Явных слабых мест не видно. Продолжайте играть и разбирать партии: чем больше данных, тем точнее советы.'));
  }
  return tips.take(3).toList();
}

// ================= Достижения =================

class Achievement {
  final String id;
  final IconData icon;
  final String title;
  final String description;
  final int progress;
  final int target;

  const Achievement(this.id, this.icon, this.title, this.description, this.progress, this.target);

  bool get unlocked => progress >= target;
  double get fraction => target == 0 ? 1 : (progress / target).clamp(0.0, 1.0);
}

/// Достижения по партиям за загруженный период + по всем разобранным партиям.
List<Achievement> computeAchievements(List<GameInfo> games, Iterable<GameSummary> summaries) {
  final chrono = [...games]..sort((a, b) => a.date.compareTo(b.date));
  var wins = 0, blackWins = 0, upsets = 0, bestStreak = 0, streak = 0;
  final classes = <String>{};
  for (final g in chrono) {
    if (g.timeClass == 'bullet' || g.timeClass == 'blitz' || g.timeClass == 'rapid') {
      classes.add(g.timeClass);
    }
    if (g.outcome == 'win') {
      wins++;
      streak++;
      if (streak > bestStreak) bestStreak = streak;
      if (!g.userIsWhite) blackWins++;
      if (g.userRating != null && g.opponentRating != null && g.opponentRating! - g.userRating! >= 100) {
        upsets++;
      }
    } else {
      streak = 0;
    }
  }

  final sums = summaries.toList();
  final analyzed = sums.length;
  final clean = sums.where((s) => s.moves >= 15 && s.mistakes + s.blunders == 0).length;
  final precise = sums.where((s) => s.moves >= 15 && s.accuracy >= 90).length;
  final brilliants = sums.fold<int>(0, (a, s) => a + s.brilliants);

  Achievement a(String id, IconData icon, String title, String desc, int value, int target) =>
      Achievement(id, icon, title, desc, value.clamp(0, target), target);

  return [
    a('first_win', Icons.flag_rounded, 'Первая победа', 'Выиграйте партию', wins, 1),
    a('wins_10', Icons.military_tech_rounded, '10 побед', 'Одержите 10 побед', wins, 10),
    a('wins_50', Icons.workspace_premium_rounded, '50 побед', 'Одержите 50 побед', wins, 50),
    a('streak_3', Icons.local_fire_department_rounded, 'Разгон', '3 победы подряд', bestStreak, 3),
    a('streak_5', Icons.whatshot_rounded, 'Неудержимый', '5 побед подряд', bestStreak, 5),
    a('upset', Icons.trending_up_rounded, 'Сильнее себя', 'Победите соперника, чей рейтинг выше на 100+', upsets, 1),
    a('black_10', Icons.dark_mode_rounded, 'Мастер чёрных', '10 побед чёрными', blackWins, 10),
    a('all_modes', Icons.apps_rounded, 'Универсал', 'Сыграйте в пулю, блиц и рапид', classes.length, 3),
    a('marathon', Icons.directions_run_rounded, 'Марафон', 'Сыграйте 100 партий за период', games.length, 100),
    a('analyzed_5', Icons.search_rounded, 'Любознательный', 'Разберите 5 своих партий', analyzed, 5),
    a('analyzed_25', Icons.biotech_rounded, 'Исследователь', 'Разберите 25 партий', analyzed, 25),
    a('clean', Icons.verified_rounded, 'Чистая партия', 'Партия без ошибок и зевков (от 15 ходов)', clean, 1),
    a('precise', Icons.gps_fixed_rounded, 'Снайпер', 'Точность 90%+ в разобранной партии', precise, 1),
    a('brilliant', Icons.auto_awesome_rounded, 'Блестяще!', 'Сыграйте блестящий ход (!!)', brilliants, 1),
  ];
}
