import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:chess/chess.dart' as ch;

/// Движок, как его видит остальное приложение: локальный Stockfish ([EngineService])
/// или сервер анализа (remote_engine.dart, [RemoteEngineService]).
abstract class ChessEngine {
  Future<void> ensureInit();

  /// Оценка позиции: (оценка в сотых пешки со стороны белых, лучший ход UCI, главная линия UCI).
  Future<(int, String, String)> evaluate(String fen, bool whiteToMove, {int movetimeMs = 150});

  /// Оценивает список позиций. Возвращает null, если [cancelled] вернул true.
  /// Удалённый движок отправляет всё одним пакетом; локальный считает по одной.
  Future<List<(int, String, String)>?> evaluateMany(
    List<String> fens, {
    int movetimeMs = 150,
    void Function(int done, int total)? onProgress,
    bool Function()? cancelled,
  });

  void dispose();
}

/// Запускает stockfish.exe как отдельную программу и общается с ней текстом.
/// Запросы выстраиваются в очередь: два анализа одновременно не перепутаются.
class EngineService implements ChessEngine {
  Process? _proc;
  Future<void>? _initFuture;
  StreamSubscription<String>? _sub;
  Completer<(int, String, String)>? _pending;
  Completer<void>? _ready;
  int _cp = 0;
  String _pv = '';
  bool _whiteToMove = true;
  Future<void> _tail = Future.value();

  // последние строки, которые написал движок (для диагностики)
  final List<String> _log = [];
  String get _logText => _log.isEmpty ? '(движок ничего не написал)' : _log.join('\n');

  /// Ищет stockfish*.exe в папке engine.
  String? _findExe() {
    final sep = Platform.pathSeparator;
    final dirs = <String>[
      '${Directory.current.path}${sep}engine',
      '${File(Platform.resolvedExecutable).parent.path}${sep}engine',
      r'C:\src\chess_analyzer\engine',
    ];
    for (final d in dirs) {
      final dir = Directory(d);
      if (!dir.existsSync()) continue;
      for (final f in dir.listSync()) {
        if (f is! File) continue;
        final name = f.uri.pathSegments.last.toLowerCase();
        if (name.startsWith('stockfish') && name.endsWith('.exe')) return f.path;
      }
    }
    return null;
  }

  @override
  Future<void> ensureInit() => _initFuture ??= _init();

  Future<void> _init() async {
    try {
      final exe = _findExe();
      if (exe == null) {
        throw Exception('Не найден stockfish.exe.\n'
            'Положите его в папку C:\\src\\chess_analyzer\\engine\n'
            '(имя должно начинаться со слова stockfish).');
      }
      final proc = await Process.start(exe, []);
      _proc = proc;

      proc.stderr
          .transform(utf8.decoder)
          .listen((s) => _log.add('stderr: ${s.trim()}'));
      _sub = proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) => _onLine(line.trim()));

      proc.exitCode.then((code) {
        _log.add('движок завершился с кодом $code');
        final p = _pending;
        _pending = null;
        if (p != null && !p.isCompleted) {
          p.completeError(Exception('Stockfish неожиданно завершился (код $code).\n'
              'Ответ движка:\n$_logText'));
        }
        _proc = null;
        _initFuture = null;
      });

      final threads = (Platform.numberOfProcessors ~/ 2).clamp(1, 4);
      _ready = Completer<void>();
      _send('uci');
      _send('setoption name Threads value $threads');
      _send('setoption name Hash value 64');
      _send('isready');
      await _ready!.future.timeout(
        const Duration(seconds: 15),
        onTimeout: () => throw Exception(
            'Stockfish запустился, но не ответил.\nФайл: $exe\nОтвет движка:\n$_logText'),
      );
    } catch (e) {
      _proc?.kill();
      _proc = null;
      _initFuture = null; // чтобы можно было попробовать ещё раз
      rethrow;
    }
  }

  void _send(String cmd) => _proc?.stdin.writeln(cmd);

  void _onLine(String line) {
    if (line.isEmpty) return;
    // в журнал не пишем бесконечные "info ..." строки
    if (!line.startsWith('info')) {
      _log.add(line);
      if (_log.length > 12) _log.removeAt(0);
    }
    if (line == 'readyok') {
      if (_ready != null && !_ready!.isCompleted) _ready!.complete();
      return;
    }
    if (line.startsWith('info') && line.contains(' pv ')) {
      final pvMatch = RegExp(r'\bpv (.+)$').firstMatch(line);
      if (pvMatch != null) _pv = pvMatch.group(1)!.trim();
    }
    if (line.startsWith('info') && line.contains(' score ')) {
      if (line.contains('lowerbound') || line.contains('upperbound')) return;
      final m = RegExp(r'score (cp|mate) (-?\d+)').firstMatch(line);
      if (m == null) return;
      final v = int.parse(m.group(2)!);
      if (m.group(1) == 'cp') {
        _cp = v;
      } else {
        _cp = v > 0 ? 10000 - v : -10000 - v;
      }
    } else if (line.startsWith('bestmove')) {
      final parts = line.split(' ');
      final best = parts.length > 1 ? parts[1] : '';
      // Stockfish отдаёт оценку со стороны ходящего -> переводим к белым
      final p = _pending;
      _pending = null;
      if (p != null && !p.isCompleted) {
        p.complete((_whiteToMove ? _cp : -_cp, best, _pv));
      }
    }
  }

  @override
  Future<List<(int, String, String)>?> evaluateMany(
    List<String> fens, {
    int movetimeMs = 150,
    void Function(int done, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    final out = <(int, String, String)>[];
    for (var i = 0; i < fens.length; i++) {
      if (cancelled?.call() ?? false) return null;
      final white = fens[i].split(' ')[1] == 'w';
      out.add(await evaluate(fens[i], white, movetimeMs: movetimeMs));
      onProgress?.call(i + 1, fens.length);
    }
    return out;
  }

  /// Ставит запрос в очередь и возвращает результат, когда до него дойдёт очередь.
  @override
  Future<(int, String, String)> evaluate(String fen, bool whiteToMove, {int movetimeMs = 150}) {
    final result = _tail.then((_) => _run(fen, whiteToMove, movetimeMs));
    _tail = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<(int, String, String)> _run(String fen, bool whiteToMove, int movetimeMs) {
    if (_proc == null) {
      throw Exception('Stockfish не запущен.');
    }
    _whiteToMove = whiteToMove;
    _cp = 0;
    _pv = '';
    final completer = Completer<(int, String, String)>();
    _pending = completer;
    _send('position fen $fen');
    _send('go movetime $movetimeMs');
    return completer.future.timeout(
      Duration(milliseconds: movetimeMs + 10000),
      onTimeout: () {
        _send('stop');
        _pending = null;
        throw Exception('Stockfish не ответил на позицию за ${(movetimeMs + 10000) ~/ 1000} сек.\n'
            'Позиция: $fen\nОтвет движка:\n$_logText');
      },
    );
  }

  @override
  void dispose() {
    _sub?.cancel();
    _proc?.kill();
    _proc = null;
    _initFuture = null;
  }
}

enum MoveClass { brilliant, best, excellent, good, inaccuracy, mistake, blunder }

bool isCriticalClass(MoveClass c) => c == MoveClass.inaccuracy || c == MoveClass.mistake || c == MoveClass.blunder;

String moveMark(MoveClass c) => switch (c) {
  MoveClass.brilliant => '!!', MoveClass.best => '!', MoveClass.excellent => '★',
  MoveClass.good => '✓', MoveClass.inaccuracy => '?!', MoveClass.mistake => '?', MoveClass.blunder => '??',
};

String moveClassName(MoveClass c) => switch (c) {
  MoveClass.brilliant => 'Brilliant · блестящий', MoveClass.best => 'Best · лучший ход',
  MoveClass.excellent => 'Excellent · отличный', MoveClass.good => 'Good · хороший',
  MoveClass.inaccuracy => 'Inaccuracy · неточность', MoveClass.mistake => 'Mistake · ошибка',
  MoveClass.blunder => 'Blunder · грубая ошибка',
};

class MoveAnalysis {
  final int ply; // 0-based
  final String san;
  final bool white;
  final double loss; // потеря шансов на победу в %
  final MoveClass cls;
  final String bestUci; // лучший ход в позиции ДО этого хода (например, e2e4)
  final String bestSan; // он же в обычной нотации (например, e4)
  final String playedFrom; // откуда пошла фигура (например, e2)
  final String playedTo; // куда пошла (например, e4)
  final int evalBeforeCp;
  final int evalAfterCp;
  final String bestLine;
  /// Главная линия движка для позиции ДО хода, UCI, до 8 полуходов (первый ход = bestUci).
  /// Пусто, если линии нет. Нужна для проверки тактики на доске (tactics.dart).
  final List<String> bestPv;
  final String explanation;
  final String? capturedPiece;
  final String? movedPiece;
  final bool givesCheck;

  MoveAnalysis({
    required this.ply,
    required this.san,
    required this.white,
    required this.loss,
    required this.cls,
    required this.bestUci,
    required this.bestSan,
    required this.playedFrom,
    required this.playedTo,
    required this.evalBeforeCp,
    required this.evalAfterCp,
    required this.bestLine,
    required this.explanation,
    required this.capturedPiece,
    required this.movedPiece,
    required this.givesCheck,
    this.bestPv = const [],
  });

  String get label => white ? '${ply ~/ 2 + 1}. $san' : '${ply ~/ 2 + 1}... $san';

  /// Номер хода и лучший ход: "12. Nf3"
  String get bestLabel =>
      bestSan.isEmpty ? '' : (white ? '${ply ~/ 2 + 1}. $bestSan' : '${ply ~/ 2 + 1}... $bestSan');
}

class GameAnalysis {
  final List<MoveAnalysis> moves;
  final List<int> evalsCp; // длина = ходов + 1, с точки зрения белых
  final List<String> fens; // длина = ходов + 1, позиция после каждого хода (0 = начальная)
  final double accuracyWhite;
  final double accuracyBlack;

  GameAnalysis(this.moves, this.evalsCp, this.fens, this.accuracyWhite, this.accuracyBlack);
}

double winPct(int cp) {
  final c = cp.clamp(-1000, 1000);
  return 50 + 50 * (2 / (1 + exp(-0.00368208 * c)) - 1);
}

double _accuracy(double loss) =>
    (103.1668 * exp(-0.04354 * loss) - 3.1669).clamp(0.0, 100.0);

MoveClass _classify(double loss, {required bool isEngineBest, required bool brilliant}) {
  if (brilliant) return MoveClass.brilliant;
  if (isEngineBest) return MoveClass.best;
  if (loss >= 15) return MoveClass.blunder;
  if (loss >= 10) return MoveClass.mistake;
  if (loss >= 5) return MoveClass.inaccuracy;
  if (loss < 1.5) return MoveClass.excellent;
  if (loss < 3.0) return MoveClass.good;
  return MoveClass.inaccuracy;
}

const _pieceValue = {'p': 1.0, 'n': 3.0, 'b': 3.25, 'r': 5.0, 'q': 9.0, 'k': 0.0};

String _explainMove({required MoveClass cls, required double loss, required int before, required int after,
  required bool white, required String bestSan, required String bestLine, required String? captured,
  required String? moved, required bool check, required bool sacrifice}) {
  final signedBefore = white ? before : -before;
  final signedAfter = white ? after : -after;
  final delta = signedAfter - signedBefore;
  final parts = <String>[];
  if (cls == MoveClass.brilliant) {
    parts.add('Нестандартный материальный жертвенный ход: компенсация подтверждается оценкой движка.');
  } else if (cls == MoveClass.blunder) {
    parts.add('Грубая ошибка: после хода оценка позиции резко ухудшилась (${loss.toStringAsFixed(1)} п.п. по модели шансов на победу).');
  } else if (cls == MoveClass.mistake) {
    parts.add('Ход существенно уступает лучшему продолжению и заметно ухудшает позицию.');
  } else if (cls == MoveClass.inaccuracy) {
    parts.add('Неточность: сохранялось более сильное продолжение, ход немного ухудшает оценку.');
  } else if (cls == MoveClass.best) {
    parts.add('Это выбор Stockfish с наилучшей оценкой в данной позиции.');
  } else if (cls == MoveClass.excellent) {
    parts.add('Очень сильный ход: оценка практически не уступает лучшему продолжению.');
  } else {
    parts.add('Хороший ход: преимущество в целом сохраняется.');
  }
  if (captured != null && captured.isNotEmpty) parts.add('Ход забирает фигуру соперника (${captured.toUpperCase()}).');
  if (check) parts.add('Создаётся шах, поэтому соперник должен немедленно отвечать на угрозу королю.');
  if (sacrifice && cls != MoveClass.brilliant) parts.add('Похоже на жертву ${moved?.toUpperCase() ?? 'фигуры'}; компенсацию следует оценивать по активности и тактике.');
  if (delta > 0.25) parts.add('Позиционная оценка для этой стороны улучшилась.');
  if (delta < -0.25) parts.add('Позиционная оценка для этой стороны ухудшилась.');
  if (bestSan.isNotEmpty && cls != MoveClass.best) parts.add('Предпочтительнее было: $bestSan.');
  if (bestLine.isNotEmpty) parts.add('Линия движка: $bestLine.');
  return parts.join(' ');
}

String _cleanSan(String s) => s.replaceAll(RegExp(r'[+#!?]'), '');

/// Тип фигуры (p n b r q k, строчной буквой) на клетке [sq] в позиции [fen].
/// Пакет chess в режиме verbose НЕ отдаёт ключ 'piece', поэтому читаем его из FEN.
String _pieceAt(String fen, String sq) {
  final rows = fen.split(' ').first.split('/');
  final rowIdx = 8 - (sq.codeUnitAt(1) - 48);
  final file = sq.codeUnitAt(0) - 97;
  if (rowIdx < 0 || rowIdx > 7 || file < 0 || file > 7) return '';
  var f = 0;
  for (final ch0 in rows[rowIdx].split('')) {
    final d = int.tryParse(ch0);
    if (d != null) {
      f += d;
    } else {
      if (f == file) return ch0.toLowerCase();
      f++;
    }
  }
  return '';
}

/// Ищет ход в позиции: либо по SAN, либо по UCI. Возвращает {from, to, san} или null.
Map<String, String>? _findMove(ch.Chess c, {String? san, String? uci}) {
  try {
    final list = c.moves({'verbose': true});
    for (final raw in list) {
      final m = raw as Map;
      final from = m['from'].toString();
      final to = m['to'].toString();
      final s = m['san'].toString();
      if (san != null) {
        if (_cleanSan(s) == _cleanSan(san)) return {'from': from, 'to': to, 'san': s, 'piece': _pieceAt(c.fen, from), 'captured': (m['captured'] ?? '').toString()};
      } else if (uci != null && uci.length >= 4) {
        if (from + to != uci.substring(0, 4)) continue;
        if (uci.length == 5 && !s.toLowerCase().contains('=${uci[4].toLowerCase()}')) continue;
        return {'from': from, 'to': to, 'san': s, 'piece': _pieceAt(c.fen, from), 'captured': (m['captured'] ?? '').toString()};
      }
    }
  } catch (_) {
    // если пакет вернул что-то неожиданное — просто работаем без стрелок/SAN
  }
  return null;
}

String _pvToSan(ch.Chess initial, String pv) {
  if (pv.isEmpty) return '';
  final board = ch.Chess.fromFEN(initial.fen);
  final sans = <String>[];
  for (final uci in pv.split(RegExp(r'\s+')).take(8)) {
    final move = _findMove(board, uci: uci);
    if (move == null) break;
    sans.add(move['san']!);
    if (!board.move(move['san'])) break;
  }
  return sans.join(' ');
}

/// Главная линия движка как список UCI-ходов, не больше 8 полуходов.
List<String> _pvToUci(String pv) =>
    pv.trim().isEmpty ? const [] : pv.trim().split(RegExp(r'\s+')).take(8).toList(growable: false);

Future<GameAnalysis?> analyzeGame(
  List<String> sans,
  ChessEngine engine, {
  int movetimeMs = 150,
  void Function(int done, int total)? onProgress,
  bool Function()? cancelled,
}) async {
  await engine.ensureInit();

  // 1. Проигрываем партию: FEN каждой позиции + откуда/куда ходили
  final board = ch.Chess();
  final fens = [board.fen];
  final playedFrom = <String>[];
  final playedTo = <String>[];
  final capturedPieces = <String?>[];
  final movedPieces = <String?>[];
  final checks = <bool>[];
  for (final san in sans) {
    final found = _findMove(board, san: san);
    playedFrom.add(found?['from'] ?? '');
    playedTo.add(found?['to'] ?? '');
    final verbose = _findMove(board, san: san);
    capturedPieces.add((verbose?['captured'] ?? '').isEmpty ? null : verbose?['captured']);
    movedPieces.add(verbose?['piece']);
    if (!board.move(san)) throw Exception('Не удалось разобрать ход: $san');
    checks.add(board.in_check);
    fens.add(board.fen);
  }

  // 2. Оцениваем каждую позицию
  final cps = <int>[];
  final bests = <String>[];
  final bestSans = <String>[];
  final bestLines = <String>[];
  final bestPvs = <List<String>>[];
  // Мат и ничья известны сразу, остальные позиции считает движок
  // (локальный — по одной, удалённый — одним пакетным запросом).
  final chs = [for (final f in fens) ch.Chess.fromFEN(f)];
  final needEngine = <int>[
    for (var i = 0; i < fens.length; i++)
      if (!chs[i].in_checkmate && !chs[i].in_draw) i,
  ];
  final evals = await engine.evaluateMany(
    [for (final i in needEngine) fens[i]],
    movetimeMs: movetimeMs,
    onProgress: onProgress,
    cancelled: cancelled,
  );
  if (evals == null || (cancelled?.call() ?? false)) return null;
  var evalIdx = 0;
  for (var i = 0; i < fens.length; i++) {
    final c = chs[i];
    final white = c.turn == ch.Color.WHITE;
    if (c.in_checkmate) {
      cps.add(white ? -10000 : 10000);
      bests.add('');
      bestSans.add('');
      bestLines.add('');
      bestPvs.add(const []);
    } else if (c.in_draw) {
      cps.add(0);
      bests.add('');
      bestSans.add('');
      bestLines.add('');
      bestPvs.add(const []);
    } else {
      final (cp, best, pv) = evals[evalIdx++];
      cps.add(cp);
      bests.add(best);
      bestSans.add(best.isEmpty ? '' : (_findMove(c, uci: best)?['san'] ?? best));
      bestLines.add(_pvToSan(c, pv));
      bestPvs.add(_pvToUci(pv));
    }
  }

  // 3. Считаем потери и классифицируем ходы
  final moves = <MoveAnalysis>[];
  final accW = <double>[], accB = <double>[];
  for (var i = 0; i < sans.length; i++) {
    final whiteMoved = i % 2 == 0;
    var loss = whiteMoved
        ? winPct(cps[i]) - winPct(cps[i + 1])
        : winPct(cps[i + 1]) - winPct(cps[i]);
    if (loss < 0) loss = 0;
    final playedUci = playedFrom[i] + playedTo[i];
    final isEngineBest = playedUci.length >= 4 && bests[i].isNotEmpty && bests[i].startsWith(playedUci);
    final opponentReply = i + 1 < bests.length && bests[i + 1].isNotEmpty
        ? _findMove(ch.Chess.fromFEN(fens[i + 1]), uci: bests[i + 1])
        : null;
    final movedValue = _pieceValue[movedPieces[i] ?? ''] ?? 0.0;
    final sacrificed = movedValue >= 3.0 && opponentReply != null &&
        opponentReply['from'] == playedTo[i] && (opponentReply['captured'] ?? '').isNotEmpty;
    // Brilliant: движок подтверждает неочевидную жертву фигуры, которую соперник может взять,
    // при этом оценка после хода остаётся практически прежней и есть тактический контекст.
    final evalLossForMover = whiteMoved ? cps[i] - cps[i + 1] : cps[i + 1] - cps[i];
    final brilliant = !isEngineBest && sacrificed && loss < 0.8 && evalLossForMover <= 60 &&
        (checks[i] || capturedPieces[i] != null) && cps[i + 1].abs() < 9000;
    final cls = _classify(loss, isEngineBest: isEngineBest, brilliant: brilliant);
    final explanation = _explainMove(cls: cls, loss: loss, before: cps[i], after: cps[i + 1],
      white: whiteMoved, bestSan: bestSans[i], bestLine: bestLines[i], captured: capturedPieces[i],
      moved: movedPieces[i], check: checks[i], sacrifice: sacrificed);
    moves.add(MoveAnalysis(
      ply: i,
      san: sans[i],
      white: whiteMoved,
      loss: loss,
      cls: cls,
      bestUci: bests[i],
      bestSan: bestSans[i],
      playedFrom: playedFrom[i],
      playedTo: playedTo[i],
      evalBeforeCp: cps[i],
      evalAfterCp: cps[i + 1],
      bestLine: bestLines[i],
      bestPv: bestPvs[i],
      explanation: explanation,
      capturedPiece: capturedPieces[i],
      movedPiece: movedPieces[i],
      givesCheck: checks[i],
    ));
    (whiteMoved ? accW : accB).add(_accuracy(loss));
  }
  double avg(List<double> l) => l.isEmpty ? 0 : l.reduce((a, b) => a + b) / l.length;
  return GameAnalysis(moves, cps, fens, avg(accW), avg(accB));
}