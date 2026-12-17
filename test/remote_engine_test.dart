import 'dart:convert';

import 'package:chess_analyzer/analyzer.dart';
import 'package:chess_analyzer/remote_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _start = 'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1';

http.Response _json(int code, Object body) =>
    http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json; charset=utf-8'});

/// Сервер-заглушка: принимает пакет, на втором опросе отдаёт результат.
MockClient _fakeServer({List<String>? seenKeys, List<Map<String, dynamic>>? seenBodies}) {
  var polls = 0;
  return MockClient((req) async {
    if (req.url.path == '/v1/health') return _json(200, {'ok': true});
    seenKeys?.add(req.headers['x-api-key'] ?? '');
    if (req.method == 'POST' && req.url.path == '/v1/analyze') {
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      seenBodies?.add(body);
      final n = (body['fens'] as List).length;
      if (body['wait'] == true) {
        return _json(200, {
          'jobId': 'a' * 16, 'status': 'done', 'done': n, 'total': n,
          'results': [for (var i = 0; i < n; i++) {'cp': 25, 'best': 'e2e4', 'pv': 'e2e4 e7e5'}],
        });
      }
      return _json(202, {'jobId': 'b' * 16, 'status': 'queued', 'done': 0, 'total': n});
    }
    if (req.method == 'GET' && req.url.path == '/v1/jobs/${'b' * 16}') {
      polls++;
      if (polls < 2) return _json(200, {'jobId': 'b' * 16, 'status': 'running', 'done': 1, 'total': 3});
      return _json(200, {
        'jobId': 'b' * 16, 'status': 'done', 'done': 3, 'total': 3,
        'results': [
          {'cp': 10, 'best': 'e2e4', 'pv': 'e2e4'},
          {'cp': -20, 'best': 'e7e5', 'pv': 'e7e5 g1f3'},
          {'cp': 9990, 'best': 'a1a8', 'pv': ''},
        ],
      });
    }
    return _json(404, {'error': 'нет'});
  });
}

void main() {
  RemoteEngineService make(MockClient c, {int chunk = 300}) => RemoteEngineService(
        baseUrl: 'https://api.example.test/',
        apiKey: 'k1',
        client: c,
        pollInterval: const Duration(milliseconds: 1),
        chunkSize: chunk,
      );

  test('это ChessEngine', () {
    expect(make(_fakeServer()), isA<ChessEngine>());
  });

  test('evaluate: одна позиция, ключ и число узлов уходят на сервер', () async {
    final keys = <String>[];
    final bodies = <Map<String, dynamic>>[];
    final e = make(_fakeServer(seenKeys: keys, seenBodies: bodies));
    final (cp, best, pv) = await e.evaluate(_start, true, movetimeMs: 150);
    expect((cp, best, pv), (25, 'e2e4', 'e2e4 e7e5'));
    expect(bodies.single['nodes'], 45000); // 150 мс * 300 узлов/мс
    expect(bodies.single['wait'], true);
    expect(keys, ['k1']);
  });

  test('evaluateMany: пакет, опрос, прогресс и результаты по порядку', () async {
    final e = make(_fakeServer());
    final progress = <int>[];
    final r = await e.evaluateMany([_start, _start, _start], onProgress: (d, t) {
      expect(t, 3);
      progress.add(d);
    });
    expect(r, [(10, 'e2e4', 'e2e4'), (-20, 'e7e5', 'e7e5 g1f3'), (9990, 'a1a8', '')]);
    expect(progress, isNotEmpty);
  });

  test('evaluateMany: отмена возвращает null', () async {
    final e = make(_fakeServer());
    final r = await e.evaluateMany([_start, _start, _start], cancelled: () => true);
    expect(r, isNull);
  });

  test('неверный ключ даёт понятную ошибку', () async {
    final e = make(MockClient((req) async =>
        req.url.path == '/v1/health' ? _json(200, {'ok': true}) : _json(401, {'error': 'x'})));
    expect(
      () => e.evaluate(_start, true),
      throwsA(isA<RemoteEngineException>().having((x) => x.message, 'message', contains('ключ'))),
    );
  });

  test('сервер недоступен: ensureInit бросает понятную ошибку и повторяется', () async {
    var up = false;
    final e = make(MockClient((req) async {
      if (!up) throw http.ClientException('нет сети');
      return _json(200, {'ok': true});
    }));
    await expectLater(e.ensureInit(), throwsA(isA<RemoteEngineException>()));
    up = true;
    await e.ensureInit(); // второй вызов не залип на старой ошибке
  });
}
