import 'dart:convert';
import 'dart:io';

import 'package:chess_analyzer/stats.dart';
import 'package:chess_analyzer/sync_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Облако в памяти по контракту /v1/sync/items.
class FakeCloud {
  final Map<String, ({Map<String, dynamic> payload, int rev})> items = {};
  int rev = 0;

  final List<List<String>> putBatches = []; // ключи каждого принятого или отклонённого PUT
  int requests = 0;
  int gets = 0;

  /// Ответы, которые отдаются первыми вместо обычной работы (по одному на запрос).
  final List<http.Response Function()> failures = [];
  bool offline = false;

  /// Любой PUT, где есть такой ключ, отклоняется кодом [rejectStatus].
  final Set<String> rejectKeys = {};
  int rejectStatus = 422;

  static http.Response json(int code, Object body, {Map<String, String>? headers}) => http.Response(
        jsonEncode(body),
        code,
        headers: {'content-type': 'application/json; charset=utf-8', ...?headers},
      );

  static http.Response error(int code, String errCode, [String message = 'ошибка', Map<String, String>? headers]) =>
      json(code, {'error': {'code': errCode, 'message': message}}, headers: headers);

  void seed(String key, Map<String, dynamic> payload) => items[key] = (payload: payload, rev: ++rev);

  late final MockClient client = MockClient(_handle);

  Future<http.Response> _handle(http.Request r) async {
    requests++;
    if (offline) throw const SocketException('нет сети');
    if (failures.isNotEmpty) return failures.removeAt(0)();
    if (!(r.headers['authorization'] ?? '').startsWith('Bearer ')) return error(401, 'unauthorized');

    if (r.method == 'GET' && r.url.path == '/v1/sync/items') {
      gets++;
      final after = int.parse(r.url.queryParameters['after'] ?? '0');
      final limit = int.parse(r.url.queryParameters['limit'] ?? '200').clamp(1, 200);
      final sorted = items.entries.where((e) => e.value.rev > after).toList()
        ..sort((a, b) => a.value.rev.compareTo(b.value.rev));
      final page = sorted.take(limit).toList();
      return json(200, {
        'items': [for (final e in page) {'key': e.key, 'payload': e.value.payload, 'rev': e.value.rev}],
        'next_after': page.isEmpty ? after : page.last.value.rev,
        'has_more': sorted.length > page.length,
      });
    }
    if (r.method == 'PUT' && r.url.path == '/v1/sync/items') {
      final body = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
      final list = (body['items'] as List).cast<Map<String, dynamic>>();
      final keys = [for (final it in list) it['key'] as String];
      putBatches.add(keys);
      if (list.length > 50) return error(413, 'payload_too_large');
      if (keys.any(rejectKeys.contains)) return error(rejectStatus, rejectStatus == 413 ? 'payload_too_large' : 'validation_error');
      for (final it in list) {
        items[it['key'] as String] = (payload: Map<String, dynamic>.from(it['payload'] as Map), rev: ++rev);
      }
      return json(200, {'accepted': list.length, 'skipped': 0, 'rev': rev});
    }
    return error(404, 'not_found');
  }
}

/// Простейший вид данных для проверки очереди без GameSummary: запись = строка.
class MapKind implements SyncKind {
  MapKind([this.kind = 'analysis']);
  @override
  final String kind;
  final Map<String, Map<String, dynamic>> data = {};
  int cleared = 0;

  @override
  Iterable<String> localKeys() => data.keys.toList();
  @override
  ({String key, Map<String, dynamic> payload})? exportRecord(String key) {
    final p = data[key];
    return p == null ? null : (key: key, payload: p);
  }

  @override
  Future<int> mergeRemote(Map<String, Map<String, dynamic>> remote) async {
    var n = 0;
    remote.forEach((k, v) {
      if (!data.containsKey(k)) {
        data[k] = v;
        n++;
      }
    });
    return n;
  }

  @override
  Future<void> clearLocal() async {
    cleared++;
    data.clear();
  }
}

GameSummary testSummary({double accuracy = 70, bool needsReanalysis = false}) => GameSummary(
      inaccuracies: 1,
      mistakes: 1,
      blunders: 1,
      brilliants: 0,
      moves: 30,
      accuracy: accuracy,
      phaseErrors: const [1, 1, 1],
      needsReanalysis: needsReanalysis,
    );

/// Ждёт, пока [cond] станет истинным (реальные короткие таймеры сервиса).
Future<void> waitFor(bool Function() cond, {Duration timeout = const Duration(seconds: 5)}) async {
  final sw = Stopwatch()..start();
  while (!cond()) {
    if (sw.elapsed > timeout) throw StateError('не дождались условия за ${timeout.inSeconds} с');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
