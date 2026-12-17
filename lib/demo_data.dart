import 'dart:math' as math;

import 'chesscom_api.dart';
import 'mistake_event.dart';
import 'stats.dart';

// Синтетические партии для тестов и dev-режима экрана. Всё детерминировано (без Random):
// одинаковые n дают одинаковые партии, поэтому числа в тестах можно сверять с ручным подсчётом.

class FakeGame {
  final GameInfo info;
  final GameSummary summary;
  const FakeGame(this.info, this.summary);
}

const _families = [
  'Sicilian-Defense-Najdorf-Variation',
  'Italian-Game-Giuoco-Piano',
  'Queens-Gambit-Declined',
];

/// [n] партий; чем больше номер, тем новее партия.
/// [withClocks] = false — как будто PGN без часов. [unknownShare] — доля ошибок без определённого типа.
List<FakeGame> fakeSummaries(int n, {bool withClocks = true, double unknownShare = 0.15}) {
  return [for (var i = 0; i < n; i++) _fakeGame(i, withClocks, unknownShare)];
}

FakeGame _fakeGame(int i, bool withClocks, double unknownShare) {
  final tc = i % 4 == 3 ? 'rapid' : (i % 4 == 2 ? 'bullet' : 'blitz');
  final base = tc == 'rapid' ? 600 : (tc == 'bullet' ? 60 : 180);
  final inc = tc == 'blitz' ? 2 : 0;
  final white = i.isEven;
  final outcome = i % 5 < 2 ? 'win' : (i % 5 == 2 ? 'draw' : 'loss');
  final url = 'https://www.chess.com/game/live/9000$i';
  final moves = 28 + (i * 7) % 27;
  final winning = i % 2 == 0;

  double frac(int ply) => ply / (2 * moves);
  int? left(int ply) => withClocks ? math.max(1, (base * math.pow(1 - frac(ply), 1.6)).round()) : null;
  bool tt(int ply) => isTimeTrouble(clockLeftSec: left(ply), baseSeconds: base, timeClass: tc);

  final events = <MistakeEvent>[];
  final used = <int>{};
  final k = 2 + (i % 4);
  for (var j = 0; j < k + (i % 3 == 0 ? 1 : 0); j++) {
    var idx = (3 + j * 9 + i % 5) % moves;
    while (!used.add(idx)) {
      idx = (idx + 1) % moves;
    }
    final ply = 2 * idx + (white ? 0 : 1);
    final inacc = j == k; // последнее событие у каждой третьей партии — неточность
    final cls = inacc ? 4 : ((i + j) % 3 == 0 ? 6 : 5);
    final loss = inacc ? 6.5 : (cls == 6 ? 18.0 + (i + j) % 7 : 11.0 + (i + j) % 3);
    final before = winning ? 75.0 : 55.0;
    final after = before - loss;
    final phase = phaseOfPly(ply);
    final motifs = [
      MistakeMotif.hangingPiece,
      MistakeMotif.hangingPiece,
      MistakeMotif.fork,
      MistakeMotif.pin,
      MistakeMotif.missedTactic,
      phase == 2 ? MistakeMotif.endgameTechnique : MistakeMotif.hangingPiece,
    ];
    final unknown = (i * 3 + j * 7) % 100 < (unknownShare * 100).round();
    events.add(MistakeEvent(
      gameUrl: url,
      ply: ply,
      moveNo: ply ~/ 2 + 1,
      phase: phase,
      cls: cls,
      loss: loss,
      winPctBefore: before,
      winPctAfter: after,
      clockLeftSec: left(ply),
      clockFraction: withClocks ? left(ply)! / base : null,
      timeTrouble: tt(ply),
      motif: unknown ? MistakeMotif.unknown : motifs[(i + j) % motifs.length],
      missedWin: MistakeEvent.computeMissedWin(before, after),
      timeClass: tc,
      userIsWhite: white,
      openingFamily: _families[i % 3].replaceAll('-', ' ').split(' ').take(2).join(' '),
    ));
  }

  var ttMoves = 0;
  if (withClocks) {
    for (var m = 0; m < moves; m++) {
      if (tt(2 * m + (white ? 0 : 1))) ttMoves++;
    }
  }
  final inaccN = events.where((e) => e.cls == 4).length;
  final mistN = events.where((e) => e.cls == 5).length;
  final blunN = events.where((e) => e.cls == 6).length;
  final phases = [for (var p = 0; p < 3; p++) events.where((e) => e.phase == p).length];
  final reached = moves > 30;

  final info = GameInfo(
    pgn: '[ECOUrl "https://www.chess.com/openings/${_families[i % 3]}"]\n\n1. e4 e5 *',
    url: url,
    timeClass: tc,
    date: DateTime(2026, 1, 1).add(Duration(hours: i * 5)),
    userIsWhite: white,
    opponent: 'demo$i',
    userRating: 1500,
    opponentRating: 1500,
    outcome: outcome,
    baseSeconds: base,
    incrementSeconds: inc,
  );
  final summary = GameSummary(
    inaccuracies: inaccN,
    mistakes: mistN,
    blunders: blunN,
    brilliants: 0,
    moves: moves,
    accuracy: (88 - k * 3 + i % 7).toDouble(),
    phaseErrors: phases,
    events: events,
    wasWinning: winning,
    resultConverted: winning && outcome == 'win',
    endgameReached: reached,
    timeTroubleMoves: ttMoves,
    hasClocks: withClocks,
    endgameStartWinPct: reached ? (winning ? 72.0 : 48.0) : null,
  );
  return FakeGame(info, summary);
}

/// Хранилище только в памяти для dev-режима экрана: ничего не пишет в shared_preferences
/// и файлы, поэтому настоящие итоги разбора не затрагиваются.
class InMemoryAnalysisStore extends AnalysisStore {
  InMemoryAnalysisStore(Iterable<FakeGame> games) : super.forTest() {
    for (final g in games) {
      _m[g.info.url] = g.summary;
    }
  }

  final Map<String, GameSummary> _m = {};

  @override
  Future<void> load() async {}

  @override
  GameSummary? of(String url) => _m[url];

  @override
  Iterable<GameSummary> get all => _m.values;

  @override
  int get count => _m.length;

  @override
  Iterable<MistakeEvent> get allEvents => _m.values.expand((s) => s.events);

  @override
  bool isAnalyzedV2(String url) {
    final s = _m[url];
    return s != null && !s.needsReanalysis;
  }

  @override
  Future<void> put(String url, GameSummary s) async {
    _m[url] = s;
    notifyListeners();
  }
}
