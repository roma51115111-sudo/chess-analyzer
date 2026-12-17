import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'analyzer.dart';

/// Ошибка обращения к серверу анализа. [message] можно показывать пользователю.
class RemoteEngineException implements Exception {
  final String message;

  /// Временный сбой (сервер перезапускается): опрос можно продолжать.
  final bool transient;
  const RemoteEngineException(this.message, {this.transient = false});
  @override
  String toString() => message;
}

/// Движок на сервере анализа (server/server.py).
///
/// Работает так же, как [EngineService], но считает не на устройстве, а у вас на сервере:
/// * Партия уходит одним пакетом, дальше приложение раз в пару секунд спрашивает, как дела.
///   Если телефон на время заснул, разбор на сервере продолжается.
/// * Время на позицию (movetimeMs) переводится в число узлов ([nodesPerMs]). Число узлов
///   не зависит от загрузки сервера, поэтому оценки воспроизводимы и кэшируются.
class RemoteEngineService implements ChessEngine {
  RemoteEngineService({
    required this.baseUrl,
    required this.apiKey,
    http.Client? client,
    this.nodesPerMs = 300,
    this.pollInterval = const Duration(milliseconds: 800),
    this.chunkSize = 300,
  }) : _client = client ?? http.Client();

  final String baseUrl;
  final String apiKey;
  final int nodesPerMs;
  final Duration pollInterval;

  /// Сервер принимает не больше 400 позиций за раз; очень длинные партии режем на части.
  final int chunkSize;

  final http.Client _client;
  Future<void>? _initFuture;

  /// Сколько подряд могут не удаваться опросы (телефон без сети), прежде чем сдаться.
  static const Duration _giveUpAfter = Duration(minutes: 2);

  Map<String, String> get _headers => {
        'content-type': 'application/json',
        'x-api-key': apiKey,
      };

  String get _base => baseUrl.replaceAll(RegExp(r'/+$'), '');

  Uri _uri(String path) => Uri.parse('$_base$path');

  int _nodes(int movetimeMs) => (movetimeMs * nodesPerMs).clamp(1000, 1500000).toInt();

  @override
  Future<void> ensureInit() => _initFuture ??= _check();

  Future<void> _check() async {
    try {
      final r = await _client.get(_uri('/v1/health')).timeout(const Duration(seconds: 10));
      if (r.statusCode != 200) {
        throw RemoteEngineException('Сервер анализа ответил ошибкой (${r.statusCode}).');
      }
    } on RemoteEngineException {
      _initFuture = null;
      rethrow;
    } catch (_) {
      _initFuture = null;
      throw const RemoteEngineException(
          'Не удалось связаться с сервером анализа. Проверьте интернет и попробуйте ещё раз.');
    }
  }

  @override
  Future<(int, String, String)> evaluate(String fen, bool whiteToMove, {int movetimeMs = 150}) async {
    await ensureInit();
    // wait: true — сервер отвечает, когда посчитает (до 90 с); короткие запросы идут вне очереди.
    var job = await _post(
      {'fens': [fen], 'nodes': _nodes(movetimeMs), 'wait': true},
      timeout: const Duration(seconds: 100),
    );
    final id = job['jobId'] as String;
    final sw = Stopwatch()..start();
    while (job['status'] == 'queued' || job['status'] == 'running') {
      if (sw.elapsed > const Duration(seconds: 60)) {
        throw const RemoteEngineException('Сервер анализа слишком долго не отвечает.');
      }
      await Future<void>.delayed(pollInterval);
      job = await _get(id);
    }
    return _results(job).first;
  }

  @override
  Future<List<(int, String, String)>?> evaluateMany(
    List<String> fens, {
    int movetimeMs = 150,
    void Function(int done, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    if (fens.isEmpty) return const [];
    await ensureInit();
    final out = <(int, String, String)>[];
    for (var start = 0; start < fens.length; start += chunkSize) {
      final end = (start + chunkSize).clamp(0, fens.length).toInt();
      final part = await _runChunk(
        fens.sublist(start, end),
        _nodes(movetimeMs),
        cancelled: cancelled,
        onProgress: (d, _) => onProgress?.call(start + d, fens.length),
      );
      if (part == null) return null;
      out.addAll(part);
    }
    return out;
  }

  Future<List<(int, String, String)>?> _runChunk(
    List<String> fens,
    int nodes, {
    bool Function()? cancelled,
    required void Function(int done, int total) onProgress,
  }) async {
    var job = await _post({'fens': fens, 'nodes': nodes});
    final id = job['jobId'] as String;
    var lastOk = Stopwatch()..start();
    while (true) {
      final status = job['status'];
      if (status == 'done') return _results(job);
      if (status == 'failed') {
        throw const RemoteEngineException('Сервер анализа не смог разобрать партию. Попробуйте позже.');
      }
      if (status == 'cancelled') return null;
      onProgress((job['done'] as num?)?.toInt() ?? 0, fens.length);

      await Future<void>.delayed(pollInterval);
      if (cancelled?.call() ?? false) {
        unawaited(_cancel(id));
        return null;
      }
      try {
        job = await _get(id);
        lastOk = Stopwatch()..start();
      } on RemoteEngineException catch (e) {
        // ответ сервера (например, задача потеряна): повторять бесполезно,
        // кроме временных сбоев вроде перезапуска сервера
        if (!e.transient || lastOk.elapsed > _giveUpAfter) rethrow;
      } catch (_) {
        // нет сети / телефон спал: продолжаем пытаться, пока не пройдёт _giveUpAfter
        if (lastOk.elapsed > _giveUpAfter) {
          throw const RemoteEngineException('Пропала связь с сервером анализа.');
        }
      }
    }
  }

  List<(int, String, String)> _results(Map<String, dynamic> job) {
    if (job['status'] == 'failed') {
      throw const RemoteEngineException('Сервер анализа не смог посчитать позицию.');
    }
    final list = job['results'];
    if (list is! List) throw const RemoteEngineException('Сервер анализа вернул неполный ответ.');
    return [
      for (final r in list)
        (
          (r['cp'] as num).toInt(),
          (r['best'] as String?) ?? '',
          (r['pv'] as String?) ?? '',
        ),
    ];
  }

  Future<Map<String, dynamic>> _post(Map<String, dynamic> body,
      {Duration timeout = const Duration(seconds: 20)}) async {
    final http.Response r;
    try {
      r = await _client
          .post(_uri('/v1/analyze'), headers: _headers, body: jsonEncode(body))
          .timeout(timeout);
    } catch (_) {
      throw const RemoteEngineException('Не удалось связаться с сервером анализа.');
    }
    return _decode(r);
  }

  Future<Map<String, dynamic>> _get(String id) async {
    final r = await _client
        .get(_uri('/v1/jobs/$id'), headers: _headers)
        .timeout(const Duration(seconds: 15));
    return _decode(r);
  }

  Future<void> _cancel(String id) async {
    try {
      await _client
          .delete(_uri('/v1/jobs/$id'), headers: _headers)
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      // не страшно: задача сама удалится на сервере
    }
  }

  Map<String, dynamic> _decode(http.Response r) {
    if (r.statusCode == 200 || r.statusCode == 202) {
      final d = jsonDecode(utf8.decode(r.bodyBytes));
      if (d is Map<String, dynamic>) return d;
      throw const RemoteEngineException('Сервер анализа вернул непонятный ответ.');
    }
    throw RemoteEngineException(switch (r.statusCode) {
      401 => 'Сервер анализа не принял ключ доступа.',
      404 => 'Разбор потерян на сервере (возможно, он перезапускался). Запустите разбор заново.',
      429 => 'Сервер сейчас занят. Попробуйте через минуту.',
      _ => 'Сервер анализа ответил ошибкой (${r.statusCode}).',
    }, transient: r.statusCode == 502 || r.statusCode == 503 || r.statusCode == 504);
  }

  @override
  void dispose() => _client.close();
}
