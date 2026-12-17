import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'api_error.dart';
import 'auth_service.dart';
import 'stats.dart' show AnalysisStore;

// ================= Синхронизация данных с сервером =================
//
// Сейчас синхронизируются только итоги разборов (kind = analysis). Тренировки, журнал и настройки на сервере
// ещё не хранятся: чтобы добавить их позже, достаточно написать ещё один [SyncKind] и добавить его в список.
// Всё, что здесь происходит, идёт в фоне и не бросает исключений наружу. Токены, содержимое записей и тела
// запросов в журнал не попадают (только числа).

enum SyncStatus { off, syncing, synced, failed }

/// Один вид данных для синхронизации. Ключ записи и её JSON (payload) определяет сам вид.
abstract class SyncKind {
  String get kind;

  /// Ключи всех локальных записей.
  Iterable<String> localKeys();

  /// Запись для отправки; null, если такой записи локально уже нет.
  ({String key, Map<String, dynamic> payload})? exportRecord(String key);

  /// Принимает записи из облака, возвращает число добавленных. Решение, что перезаписывать, принимает вид данных.
  Future<int> mergeRemote(Map<String, Map<String, dynamic>> remote);

  /// Стирает локальные данные этого вида.
  Future<void> clearLocal();
}

class AnalysisSyncKind implements SyncKind {
  AnalysisSyncKind(this.store);
  final AnalysisStore store;

  @override
  String get kind => 'analysis';
  @override
  Iterable<String> localKeys() => store.keys.toList();
  @override
  ({String key, Map<String, dynamic> payload})? exportRecord(String key) => store.exportRecord(key);
  @override
  Future<int> mergeRemote(Map<String, Map<String, dynamic>> remote) => store.mergeRemote(remote);
  @override
  Future<void> clearLocal() => store.clearAll();
}

/// Границы из контракта сервера.
const int kSyncMaxItemsPerRequest = 50;
const int kSyncMaxItemBytes = 256 * 1024;
const int kSyncMaxRequestBytes = 900 * 1024; // сервер принимает 1 МБ, оставляем запас
const int kSyncPullLimit = 200;

enum _Outcome { ok, retry, halted }

class _NoToken implements Exception {
  final bool signedOut;
  const _NoToken(this.signedOut);
}

class SyncService {
  SyncService({
    AuthService? auth,
    http.Client? client,
    String? baseUrl,
    List<SyncKind>? kinds,
    this.debounce = const Duration(seconds: 5),
    this.backoffBase = const Duration(seconds: 5),
    this.backoffMax = const Duration(minutes: 5),
    this.requestTimeout = const Duration(seconds: 20),
  })  : _authOverride = auth,
        _client = client ?? http.Client(),
        _base = (baseUrl ?? AuthConfig.baseUrl).replaceAll(RegExp(r'/+$'), ''),
        _kindsOverride = kinds;

  static final SyncService instance = SyncService();

  final AuthService? _authOverride;
  final List<SyncKind>? _kindsOverride;
  final http.Client _client;
  final String _base;
  final Duration debounce;
  final Duration backoffBase;
  final Duration backoffMax;
  final Duration requestTimeout;

  AuthService get _auth => _authOverride ?? AuthService.instance;
  late final List<SyncKind> _kinds = _kindsOverride ?? [AnalysisSyncKind(AnalysisStore.instance)];

  /// Для экрана профиля.
  final ValueNotifier<SyncStatus> status = ValueNotifier(SyncStatus.off);

  String? _userId;
  bool _halted = false; // 401 invalid_token: ждём повторного входа
  bool _needsPull = true;
  int _failures = 0;
  Timer? _debounceTimer;
  Timer? _retryTimer;
  StreamSubscription<bool>? _sub;
  Future<void> _chain = Future.value();

  // очередь на отправку: вид -> ключ -> время изменения; и записи, которые сервер не принимает
  final Map<String, Map<String, String>> _dirty = {};
  final Map<String, Set<String>> _unsendable = {};

  // изменения, пришедшие, пока очередь ещё загружается при запуске: (вид, ключ)
  final List<(String, String)> _early = [];

  static const _kOwner = 'sync_owner_v1';
  String _kCursor(String kind, String uid) => 'sync_cursor_${kind}_$uid';
  String _kReconciled(String kind, String uid) => 'sync_reconciled_${kind}_$uid';
  String _kDirty(String kind, String uid) => 'sync_dirty_${kind}_$uid';
  String _kSkip(String kind, String uid) => 'sync_skip_${kind}_$uid';

  void _log(String m) {
    if (kDebugMode) debugPrint('sync: $m');
  }

  // ---------- Запуск и остановка ----------

  /// Подписывается на вход и выход; если уже вошли, запускает синхронизацию. Вызывается из main().
  void attach() {
    _sub?.cancel();
    _sub = _auth.signedInChanges.listen((signedIn) {
      if (signedIn) {
        unawaited(start());
      } else {
        stop();
      }
    });
    if (_auth.isSignedIn) unawaited(start());
  }

  /// Вход выполнен (или приложение запущено с сохранённой сессией): проверить владельца локальных данных,
  /// забрать облако и отправить то, чего там нет. Не бросает исключений.
  Future<void> start() => _serial(() async {
        try {
          final uid = _auth.userId;
          if (uid == null || !_auth.isSignedIn) return;
          _halted = false;
          _failures = 0;
          _needsPull = true;
          _retryTimer?.cancel();
          await _claimOwnership(uid);
          await _loadQueue(uid);
          _userId = uid; // с этого момента markDirty пишет прямо в очередь
          final now = DateTime.now().toUtc().toIso8601String();
          for (final (kind, key) in _early) {
            (_dirty[kind] ??= {})[key] = now;
          }
          _early.clear();
          for (final k in _kinds) {
            await _saveQueue(k.kind);
          }
          await _cycle();
        } catch (e) {
          _log('start: ${e.runtimeType}');
          _setFailed();
        }
      });

  /// Выход: таймеры останавливаются, очередь остаётся на диске.
  void stop() {
    _debounceTimer?.cancel();
    _retryTimer?.cancel();
    _userId = null;
    _halted = false;
    _early.clear();
    _dirty.clear();
    _unsendable.clear();
    status.value = SyncStatus.off;
  }

  /// После очистки локальных данных (выход): владельца и позицию в облаке забываем,
  /// чтобы следующий вход начал с чистого листа.
  Future<void> forgetLocalOwner() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final owner = prefs.getString(_kOwner);
      if (owner != null) await _resetUserState(prefs, owner);
      await prefs.remove(_kOwner);
    } catch (_) {}
  }

  Future<void> _resetUserState(SharedPreferences prefs, String uid) async {
    for (final k in _kinds) {
      await prefs.remove(_kCursor(k.kind, uid));
      await prefs.remove(_kReconciled(k.kind, uid));
      await prefs.remove(_kDirty(k.kind, uid));
      await prefs.remove(_kSkip(k.kind, uid));
    }
  }

  /// Чьи данные лежат на устройстве. Чужие (остались после сбоя) не загружаем в облако нового пользователя:
  /// очищаем и начинаем с облака нового. Данные без владельца (до появления аккаунтов) считаем его данными:
  /// они загрузятся в облако (миграция).
  Future<void> _claimOwnership(String uid) async {
    final prefs = await SharedPreferences.getInstance();
    final owner = prefs.getString(_kOwner);
    if (owner == uid) return;
    if (owner != null) {
      for (final k in _kinds) {
        await k.clearLocal();
      }
      await _resetUserState(prefs, owner);
    }
    await _resetUserState(prefs, uid); // чужая позиция в облаке для нас бессмысленна
    await prefs.setString(_kOwner, uid);
  }

  // ---------- Очередь ----------

  Future<void> _loadQueue(String uid) async {
    final prefs = await SharedPreferences.getInstance();
    _dirty.clear();
    _unsendable.clear();
    for (final k in _kinds) {
      try {
        final raw = prefs.getString(_kDirty(k.kind, uid));
        if (raw != null) {
          final m = jsonDecode(raw) as Map<String, dynamic>;
          _dirty[k.kind] = {for (final e in m.entries) e.key: e.value.toString()};
        }
      } catch (_) {}
      _unsendable[k.kind] = (prefs.getStringList(_kSkip(k.kind, uid)) ?? const []).toSet();
    }
  }

  Future<void> _saveQueue(String kind) async {
    final uid = _userId;
    if (uid == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kDirty(kind, uid), jsonEncode(_dirty[kind] ?? const {}));
      await prefs.setStringList(_kSkip(kind, uid), (_unsendable[kind] ?? const <String>{}).toList());
    } catch (_) {}
  }

  /// Сколько записей ещё не отправлено.
  int get pendingCount => _dirty.values.fold(0, (n, m) => n + m.length);

  /// Запись изменилась локально: отправить через [debounce]. Безопасно вызывать откуда угодно.
  void markDirty(String key, {String kind = 'analysis'}) {
    try {
      if (key.isEmpty || !_kinds.any((k) => k.kind == kind)) return;
      if (_userId == null) {
        if (_auth.isSignedIn) _early.add((kind, key)); // запуск ещё идёт: запомним и добавим в очередь
        return;
      }
      (_dirty[kind] ??= {})[key] = DateTime.now().toUtc().toIso8601String();
      _unsendable[kind]?.remove(key); // запись изменилась: пробуем ещё раз
      unawaited(_saveQueue(kind));
      if (_halted) return; // до повторного входа не отправляем
      _debounceTimer?.cancel();
      _debounceTimer = Timer(debounce, () => unawaited(_runQueue()));
    } catch (_) {}
  }

  /// Пробует отправить накопленное не дольше [timeout]; возвращает, сколько записей осталось неотправленными.
  Future<int> flush({Duration timeout = const Duration(seconds: 10)}) async {
    if (_userId == null) return 0;
    try {
      _debounceTimer?.cancel();
      await _serial(() async {
        if (_userId == null || _halted) return;
        status.value = SyncStatus.syncing;
        final out = await _pushAll();
        _applyOutcome(out, scheduleRetry: false);
      }).timeout(timeout);
    } catch (_) {}
    return pendingCount;
  }

  // ---------- Цикл ----------

  Future<void> _runQueue() => _serial(() async {
        if (_userId == null || _halted) return;
        await _cycle();
      });

  /// Одна попытка синхронизации: при необходимости pull, затем push. Планирует повтор при сбое.
  Future<void> _cycle() async {
    status.value = SyncStatus.syncing;
    var out = _Outcome.ok;
    try {
      if (_needsPull) {
        await _pullAll();
        _needsPull = false;
      }
      out = await _pushAll();
    } catch (e) {
      out = _classify(e);
    }
    _applyOutcome(out, scheduleRetry: true);
  }

  void _applyOutcome(_Outcome out, {required bool scheduleRetry}) {
    switch (out) {
      case _Outcome.ok:
        _failures = 0;
        _retryTimer?.cancel();
        status.value = SyncStatus.synced;
      case _Outcome.halted:
        _halted = true;
        _debounceTimer?.cancel();
        _retryTimer?.cancel();
        _setFailed();
      case _Outcome.retry:
        _setFailed();
        if (scheduleRetry) _scheduleRetry();
    }
  }

  void _setFailed() => status.value = SyncStatus.failed;

  Duration? _serverWait; // подсказка Retry-After от сервера

  void _scheduleRetry() {
    _failures++;
    final ms = math.min(backoffMax.inMilliseconds, backoffBase.inMilliseconds * math.pow(2, _failures - 1).toInt());
    var delay = Duration(milliseconds: ms);
    final hint = _serverWait;
    _serverWait = null;
    if (hint != null && hint > delay) delay = hint > backoffMax ? backoffMax : hint;
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, () => unawaited(_runQueue()));
    _log('повтор через ${delay.inSeconds} с (сбоев подряд: $_failures)');
  }

  _Outcome _classify(Object e) {
    if (e is _NoToken) {
      // вышли — ждём входа; нет связи и токен не обновился — повторим позже
      return e.signedOut ? _Outcome.halted : _Outcome.retry;
    }
    if (e is ApiException) {
      if (e.isInvalidToken) return _Outcome.halted;
      if (e.status == 429 && e.retryAfterSec != null) _serverWait = Duration(seconds: e.retryAfterSec!);
      _log('ответ сервера ${e.status} ${e.code}');
      return _Outcome.retry;
    }
    _log('сбой: ${e.runtimeType}');
    return _Outcome.retry;
  }

  // ---------- Pull ----------

  Future<void> _pullAll() async {
    final uid = _userId!;
    final prefs = await SharedPreferences.getInstance();
    for (final k in _kinds) {
      final reconciled = prefs.getBool(_kReconciled(k.kind, uid)) ?? false;
      // пока полная сверка не сделана, всегда начинаем с начала: ключи из облака нужны все
      var after = reconciled ? (prefs.getInt(_kCursor(k.kind, uid)) ?? 0) : 0;
      final seen = <String>{};
      var added = 0;
      while (true) {
        final r = await _request('GET', '/v1/sync/items?kind=${k.kind}&after=$after&limit=$kSyncPullLimit');
        if (r.statusCode != 200) throw apiErrorFrom(r);
        final body = jsonObject(r);
        final items = (body['items'] as List?) ?? const [];
        final batch = <String, Map<String, dynamic>>{};
        for (final it in items) {
          if (it is! Map) continue;
          final key = it['key'];
          final payload = it['payload'];
          if (key is! String || payload is! Map) continue;
          seen.add(key);
          batch[key] = Map<String, dynamic>.from(payload);
        }
        added += await k.mergeRemote(batch);
        final next = (body['next_after'] as num?)?.toInt() ?? after;
        await prefs.setInt(_kCursor(k.kind, uid), next);
        final more = body['has_more'] == true;
        if (!more || next <= after) break; // курсор не двигается: страховка от бесконечного цикла
        after = next;
      }
      if (!reconciled) {
        // миграция и сверка: всё, что есть на устройстве, но нет в облаке, отправляем
        final skip = _unsendable[k.kind] ?? const <String>{};
        final now = DateTime.now().toUtc().toIso8601String();
        final queue = _dirty[k.kind] ??= {};
        var missing = 0;
        for (final key in k.localKeys()) {
          if (!seen.contains(key) && !skip.contains(key)) {
            queue.putIfAbsent(key, () => now);
            missing++;
          }
        }
        await _saveQueue(k.kind);
        await prefs.setBool(_kReconciled(k.kind, uid), true);
        _log('${k.kind}: из облака добавлено $added, к отправке $missing');
      } else {
        _log('${k.kind}: из облака добавлено $added');
      }
    }
  }

  // ---------- Push ----------

  Future<_Outcome> _pushAll() async {
    try {
      for (final k in _kinds) {
        await _pushKind(k);
      }
      return _Outcome.ok;
    } catch (e) {
      return _classify(e);
    }
  }

  Future<void> _pushKind(SyncKind k) async {
    final queue = _dirty[k.kind];
    if (queue == null) return;
    var skippedBig = 0;
    while (queue.isNotEmpty) {
      final batch = <Map<String, dynamic>>[];
      final keys = <String>[];
      var bytes = 0;
      for (final key in queue.keys.toList()) {
        if (batch.length >= kSyncMaxItemsPerRequest) break;
        final rec = k.exportRecord(key);
        if (rec == null) {
          queue.remove(key); // записи уже нет локально
          continue;
        }
        final item = {'key': rec.key, 'payload': rec.payload, 'client_updated_at': queue[key]};
        final size = utf8.encode(jsonEncode(item)).length;
        if (size > kSyncMaxItemBytes) {
          queue.remove(key);
          (_unsendable[k.kind] ??= {}).add(key);
          skippedBig++;
          continue;
        }
        if (batch.isNotEmpty && bytes + size > kSyncMaxRequestBytes) break;
        batch.add(item);
        keys.add(key);
        bytes += size;
      }
      await _saveQueue(k.kind);
      if (batch.isEmpty) continue; // всё убрали как отсутствующее или слишком большое
      await _putBatch(k, queue, batch, keys);
      await _saveQueue(k.kind);
    }
    if (skippedBig > 0) _log('${k.kind}: пропущено слишком больших записей: $skippedBig');
  }

  Future<void> _putBatch(SyncKind k, Map<String, String> queue, List<Map<String, dynamic>> batch, List<String> keys) async {
    try {
      final r = await _request('PUT', '/v1/sync/items', body: {'kind': k.kind, 'items': batch});
      if (r.statusCode != 200) throw apiErrorFrom(r);
      for (final key in keys) {
        queue.remove(key); // принято или пропущено сервером как более старое: в обоих случаях запись обработана
      }
    } on ApiException catch (e) {
      if (!e.isPermanentForItem) rethrow;
      if (batch.length > 1) {
        // не знаем, какая запись плоха: отправляем по одной
        for (var i = 0; i < batch.length; i++) {
          await _putBatch(k, queue, [batch[i]], [keys[i]]);
        }
      } else {
        queue.remove(keys.single);
        (_unsendable[k.kind] ??= {}).add(keys.single);
        _log('${k.kind}: запись не принята сервером (${e.status}), больше не отправляется');
      }
    }
  }

  // ---------- HTTP ----------

  Future<http.Response> _request(String method, String path, {Object? body}) async {
    for (var attempt = 0;; attempt++) {
      final token = await _auth.accessToken();
      if (token == null) throw _NoToken(!_auth.isSignedIn);
      final headers = {
        'authorization': 'Bearer $token',
        if (body != null) 'content-type': 'application/json; charset=utf-8',
      };
      final uri = Uri.parse('$_base$path');
      final r = await guardedRequest(
        () => method == 'GET'
            ? _client.get(uri, headers: headers)
            : _client.put(uri, headers: headers, body: jsonEncode(body)),
        timeout: requestTimeout,
      );
      if (r.statusCode == 401 && attempt == 0) {
        final e = apiErrorFrom(r);
        if (e.isUnauthorized) {
          _auth.invalidateAccessToken(); // токен устарел раньше срока: обновим и повторим один раз
          continue;
        }
        throw e;
      }
      return r;
    }
  }

  // ---------- Последовательность операций ----------

  Future<T> _serial<T>(Future<T> Function() job) {
    final done = Completer<T>();
    _chain = _chain.then((_) async {
      try {
        done.complete(await job());
      } catch (e, st) {
        done.completeError(e, st);
      }
    });
    return done.future;
  }
}
