import 'package:flutter/foundation.dart' show debugPrint;

import 'analyzer.dart';
import 'chesscom_api.dart';
import 'mistake_event.dart';
import 'stats.dart';
import 'training.dart';

/// Время на позицию в пакетном режиме, если вызывающий код не передал своё, мс.
/// В приложении берётся из настроек (settings.dart, [AppSettings.movetimeMs]).
const int kBatchDefaultMovetimeMs = 150;

/// Состояние очереди для индикатора прогресса.
class BatchProgress {
  /// Номер партии в очереди (с 1) и размер очереди (только партии, которые надо разобрать).
  final int index;
  final int total;

  /// Доля готовности текущей партии, 0..1.
  final double gameFraction;
  final GameInfo? game;
  const BatchProgress(this.index, this.total, this.gameFraction, this.game);

  /// Общая доля очереди, 0..1.
  double get overall => total == 0 ? 1 : ((index - 1) + gameFraction) / total;
}

/// Итог по одной партии: нужен для лога и контроля качества детектора мотивов.
class BatchGameLog {
  final String url;
  final int events;
  final int withClock; // у скольких событий известен остаток на часах
  final Map<MistakeMotif, int> motifs;
  const BatchGameLog(this.url, this.events, this.withClock, this.motifs);

  @override
  String toString() {
    final m = motifs.entries.where((e) => e.value > 0).map((e) => '${e.key.name}=${e.value}');
    return 'events=$events withClock=$withClock motifs: ${m.isEmpty ? '-' : m.join(' ')} · $url';
  }
}

class BatchResult {
  int analyzed = 0; // разобрано в этом запуске
  int skipped = 0; // уже были разобраны (v2) или нет pgn/ссылки
  int failed = 0; // ошибка одной партии (пропущена, очередь продолжилась)
  bool cancelled = false;
  String? fatalError; // ошибка движка: очередь остановлена, повторный запуск продолжит
  final List<BatchGameLog> logs = [];

  /// Распределение мотивов по всем разобранным в этом запуске партиям.
  Map<MistakeMotif, int> get motifTotals {
    final t = <MistakeMotif, int>{};
    for (final l in logs) {
      l.motifs.forEach((k, v) => t[k] = (t[k] ?? 0) + v);
    }
    return t;
  }

  /// Текстовый отчёт: по каждой партии число событий, сколько с часами, мотивы; и итого.
  String report() {
    final b = StringBuffer();
    for (var i = 0; i < logs.length; i++) {
      b.writeln('${i + 1}. ${logs[i]}');
    }
    final ev = logs.fold<int>(0, (s, l) => s + l.events);
    final clk = logs.fold<int>(0, (s, l) => s + l.withClock);
    final tot = motifTotals.entries.where((e) => e.value > 0).map((e) => '${e.key.name}=${e.value}');
    b.write('Итого: партий ${logs.length}, событий $ev, с часами $clk; мотивы: ${tot.isEmpty ? '-' : tot.join(' ')}');
    return b.toString();
  }
}

/// Пакетный разбор партий через один общий [ChessEngine].
///
/// * Партии идут строго по одной (движок один, запросы всё равно в очереди).
/// * Уже разобранные по схеме v2 пропускаются, поэтому прерванный пакет
///   «продолжается» простым повторным запуском с тем же списком.
/// * Результат сохраняется после КАЖДОЙ партии: сначала итоги (AnalysisStore), потом
///   задачи (TrainingStore). Если приложение упало между ними, партия попадёт в очередь снова.
/// * UI не блокируется: вся работа — await на процесс движка, между партиями
///   отдаём управление циклу событий.
class BatchAnalyzer {
  final ChessEngine engine;
  final int movetimeMs;
  final AnalysisStore store;
  final TrainingStore training;

  /// Куда писать строку лога по каждой партии (по умолчанию debugPrint).
  final void Function(String line) log;

  BatchAnalyzer(
    this.engine, {
    this.movetimeMs = kBatchDefaultMovetimeMs,
    AnalysisStore? store,
    TrainingStore? training,
    void Function(String line)? log,
  })  : store = store ?? AnalysisStore.instance,
        training = training ?? TrainingStore.instance,
        log = log ?? ((s) => debugPrint(s));

  /// Партию надо разбирать: у неё нет итогов v2, либо итоги из v1, либо по ней ещё не собраны задачи.
  bool needsAnalysis(GameInfo g) =>
      g.url.isNotEmpty &&
      g.pgn.isNotEmpty &&
      (!store.isAnalyzedV2(g.url) || !training.isProcessed(g.url));

  Future<BatchResult> run(
    List<GameInfo> games, {
    void Function(BatchProgress progress)? onProgress,
    bool Function()? cancelled,
  }) async {
    final result = BatchResult();
    await store.load();
    await training.load();

    final todo = <GameInfo>[];
    for (final g in games) {
      if (needsAnalysis(g)) {
        todo.add(g);
      } else {
        result.skipped++;
      }
    }

    for (var i = 0; i < todo.length; i++) {
      if (cancelled?.call() ?? false) {
        result.cancelled = true;
        break;
      }
      final g = todo[i];
      onProgress?.call(BatchProgress(i + 1, todo.length, 0, g));
      try {
        final r = await analyzeGame(
          pgnToSans(g.pgn),
          engine,
          movetimeMs: movetimeMs,
          cancelled: cancelled,
          onProgress: (d, t) => onProgress?.call(BatchProgress(i + 1, todo.length, d / t, g)),
        );
        if (r == null) {
          result.cancelled = true; // прервали посреди партии: она не сохранена и разберётся при продолжении
          break;
        }
        final summary = GameSummary.fromAnalysis(g, r);
        await store.put(g.url, summary);
        try {
          await training.addFromAnalysis(g, r);
        } catch (_) {
          // задачи не критичны: партия попадёт в очередь снова, т.к. isProcessed == false
        }
        result.analyzed++;
        final entry = _logOf(g, summary);
        result.logs.add(entry);
        log('[batch ${i + 1}/${todo.length}] $entry');
      } catch (e) {
        // ошибка движка останавливает весь пакет, ошибка одной партии — только её
        if (e.toString().toLowerCase().contains('stockfish')) {
          result.fatalError = e.toString();
          break;
        }
        result.failed++;
        log('[batch ${i + 1}/${todo.length}] пропущена (${g.url}): $e');
      }
      await Future<void>.delayed(Duration.zero); // дать интерфейсу перерисоваться
    }
    onProgress?.call(BatchProgress(todo.length, todo.length, 1, null));
    return result;
  }

  BatchGameLog _logOf(GameInfo g, GameSummary s) {
    final motifs = <MistakeMotif, int>{};
    var withClock = 0;
    for (final e in s.events) {
      motifs[e.motif] = (motifs[e.motif] ?? 0) + 1;
      if (e.clockLeftSec != null) withClock++;
    }
    return BatchGameLog(g.url, s.events.length, withClock, motifs);
  }
}
