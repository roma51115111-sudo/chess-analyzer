import 'package:chess_analyzer/api_error.dart';
import 'package:chess_analyzer/auth_service.dart';
import 'package:chess_analyzer/stats.dart';
import 'package:chess_analyzer/sync_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/fake_auth_backend.dart';
import 'helpers/fake_cloud.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeCloud cloud;
  late FakeAuthBackend backend;
  late AuthService auth;

  Future<void> signIn(String uid) async {
    backend = FakeAuthBackend(userId: uid);
    auth = AuthService.forTest(backend: backend, google: FakeGoogleIdTokenSource());
    await auth.init();
    await auth.signInWithGoogle();
  }

  SyncService make(List<SyncKind> kinds) => SyncService(
        auth: auth,
        client: cloud.client,
        baseUrl: 'https://api.test',
        kinds: kinds,
        debounce: const Duration(milliseconds: 20),
        backoffBase: const Duration(milliseconds: 20),
        backoffMax: const Duration(milliseconds: 80),
        requestTimeout: const Duration(seconds: 2),
      );

  Map<String, dynamic> rec(String v) => {'v': v};

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    cloud = FakeCloud();
    await signIn('u1');
  });

  test('pull постранично: 450 записей = 3 запроса, всё слито, ничего не отправлено', () async {
    for (var i = 0; i < 450; i++) {
      cloud.seed('g$i', rec('$i'));
    }
    final kind = MapKind();
    final svc = make([kind]);

    await svc.start();

    expect(kind.data.length, 450);
    expect(cloud.gets, 3);
    expect(cloud.putBatches, isEmpty);
    expect(svc.status.value, SyncStatus.synced);
  });

  test('миграция: локальные записи до аккаунта уходят в облако пачками по 50', () async {
    final kind = MapKind();
    for (var i = 0; i < 120; i++) {
      kind.data['l$i'] = rec('$i');
    }
    final svc = make([kind]);

    await svc.start();

    expect(cloud.putBatches.map((b) => b.length), [50, 50, 20]);
    expect(cloud.items.length, 120);
    expect(svc.pendingCount, 0);
    expect((await SharedPreferences.getInstance()).getString('sync_owner_v1'), 'u1');
  });

  test('сверка: отправляется только то, чего нет в облаке', () async {
    cloud.seed('c1', rec('облако'));
    final kind = MapKind()..data['l1'] = rec('локально');
    final svc = make([kind]);

    await svc.start();

    expect(kind.data.keys, containsAll(['c1', 'l1']));
    expect(cloud.items.keys, containsAll(['c1', 'l1']));
    expect(cloud.putBatches, [
      ['l1']
    ]);
  });

  test('после put: debounce и отправка; при сбое сети повтор, пока не получится', () async {
    final kind = MapKind();
    final svc = make([kind]);
    await svc.start();

    cloud.offline = true;
    kind.data['k'] = rec('1');
    svc.markDirty('k');
    await waitFor(() => svc.status.value == SyncStatus.failed);
    expect(svc.pendingCount, 1);
    expect(cloud.items.containsKey('k'), isFalse);

    cloud.offline = false;
    await waitFor(() => cloud.items.containsKey('k'));
    await waitFor(() => svc.status.value == SyncStatus.synced);
    expect(svc.pendingCount, 0);
    svc.stop();
  });

  test('несколько put подряд собираются в одну пачку', () async {
    final kind = MapKind();
    final svc = make([kind]);
    await svc.start();

    for (var i = 0; i < 5; i++) {
      kind.data['k$i'] = rec('$i');
      svc.markDirty('k$i');
    }
    await waitFor(() => cloud.items.length == 5);

    expect(cloud.putBatches.length, 1);
    expect(cloud.putBatches.single.length, 5);
    svc.stop();
  });

  test('401 invalid_token: синхронизация останавливается до повторного входа', () async {
    final kind = MapKind();
    final svc = make([kind]);
    await svc.start();

    cloud.failures.add(() => FakeCloud.error(401, 'invalid_token', 'Войдите снова.'));
    kind.data['a'] = rec('a');
    svc.markDirty('a');
    await waitFor(() => svc.status.value == SyncStatus.failed);

    final before = cloud.requests;
    kind.data['b'] = rec('b');
    svc.markDirty('b');
    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(cloud.requests, before, reason: 'повторов и новых отправок быть не должно');
    expect(svc.pendingCount, 2);

    await svc.start(); // повторный вход
    expect(cloud.items.keys, containsAll(['a', 'b']));
    expect(svc.status.value, SyncStatus.synced);
    svc.stop();
  });

  test('401 unauthorized (токен устарел раньше срока): обновляем токен и повторяем один раз', () async {
    cloud.failures.add(() => FakeCloud.error(401, 'unauthorized'));
    final kind = MapKind()..data['l'] = rec('x');
    final svc = make([kind]);

    await svc.start();

    expect(backend.refreshCalls, 1);
    expect(cloud.items.containsKey('l'), isTrue);
    expect(svc.status.value, SyncStatus.synced);
  });

  test('очередь переживает перезапуск приложения', () async {
    final kind = MapKind();
    final first = make([kind]);
    await first.start();

    cloud.offline = true;
    kind.data['k'] = rec('1');
    first.markDirty('k');
    await waitFor(() => first.status.value == SyncStatus.failed);
    first.stop(); // «приложение закрыто»

    cloud.offline = false;
    final second = make([kind]); // новый экземпляр, те же shared_preferences
    await second.start();

    expect(cloud.items.containsKey('k'), isTrue);
    expect(second.pendingCount, 0);
    second.stop();
  });

  test('чужие локальные данные не уходят в облако нового пользователя и очищаются', () async {
    SharedPreferences.setMockInitialValues({'sync_owner_v1': 'other-user'});
    cloud.seed('c1', rec('1'));
    cloud.seed('c2', rec('2'));
    final kind = MapKind()
      ..data['x1'] = rec('чужое')
      ..data['x2'] = rec('чужое')
      ..data['x3'] = rec('чужое');
    final svc = make([kind]);

    await svc.start();

    expect(kind.cleared, 1);
    expect(kind.data.keys.toSet(), {'c1', 'c2'});
    expect(cloud.items.keys.toSet(), {'c1', 'c2'});
    expect(cloud.putBatches, isEmpty);
  });

  test('тот же пользователь возвращается: локальные данные не трогаем', () async {
    SharedPreferences.setMockInitialValues({'sync_owner_v1': 'u1'});
    final kind = MapKind()..data['mine'] = rec('1');
    cloud.seed('c1', rec('2'));
    final svc = make([kind]);

    await svc.start();

    expect(kind.cleared, 0);
    expect(kind.data.keys, containsAll(['mine', 'c1']));
    expect(cloud.items.containsKey('mine'), isTrue, reason: 'сверка при первом запуске отправляет недостающее');
  });

  test('удаление аккаунта без очистки: данные ничьи, новый пользователь их не теряет и они уходят в его облако', () async {
    final kind = MapKind()..data['mine'] = rec('1');
    final first = make([kind]);
    await first.start();
    expect(cloud.items.containsKey('mine'), isTrue);

    // аккаунт удалён (облако пользователя u1 исчезло), локальные данные оставлены
    await auth.signOut();
    await first.forgetLocalOwner();
    first.stop();
    cloud.items.clear();

    await signIn('u2'); // новый id
    final second = make([kind]);
    await second.start();

    expect(kind.cleared, 0, reason: 'данные не стираются');
    expect(kind.data.keys, contains('mine'));
    expect(cloud.items.keys, contains('mine'));
    expect((await SharedPreferences.getInstance()).getString('sync_owner_v1'), 'u2');
    second.stop();
  });

  test('запись больше 256 КБ пропускается, остальные уходят, повторов нет', () async {
    final kind = MapKind()
      ..data['big'] = {'s': 'x' * 300000}
      ..data['ok'] = rec('1');
    final svc = make([kind]);

    await svc.start();

    expect(cloud.items.keys, ['ok']);
    expect(svc.pendingCount, 0);
    expect(cloud.putBatches.expand((b) => b), isNot(contains('big')));
  });

  test('422 на пачку: записи отправляются по одной, плохая помечается и не повторяется', () async {
    cloud.rejectKeys.add('bad');
    final kind = MapKind()
      ..data['a'] = rec('a')
      ..data['bad'] = rec('b')
      ..data['c'] = rec('c');
    final svc = make([kind]);

    await svc.start();

    expect(cloud.items.keys.toSet(), {'a', 'c'});
    expect(svc.pendingCount, 0);
    final sent = cloud.putBatches.length;
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(cloud.putBatches.length, sent, reason: 'после пометки «не отправляется» повторов нет');
    expect(svc.status.value, SyncStatus.synced);
  });

  test('413 на одну запись: помечается и не повторяется', () async {
    cloud.rejectKeys.add('huge');
    cloud.rejectStatus = 413;
    final kind = MapKind()..data['huge'] = rec('h');
    final svc = make([kind]);
    await svc.start();
    expect(svc.pendingCount, 0);
    expect(cloud.putBatches.length, 1);
  });

  test('flush: без сети остаётся 1, с сетью 0', () async {
    final kind = MapKind();
    final svc = make([kind]);
    await svc.start();

    kind.data['k'] = rec('1');
    svc.markDirty('k');
    cloud.offline = true;
    expect(await svc.flush(timeout: const Duration(seconds: 2)), 1);

    cloud.offline = false;
    expect(await svc.flush(timeout: const Duration(seconds: 2)), 0);
    expect(cloud.items.containsKey('k'), isTrue);
    svc.stop();
  });

  test('stop: статус «выключено», новые изменения не отправляются', () async {
    final kind = MapKind();
    final svc = make([kind]);
    await svc.start();
    svc.stop();
    expect(svc.status.value, SyncStatus.off);

    kind.data['k'] = rec('1');
    svc.markDirty('k');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(cloud.items, isEmpty);
  });

  test('не вошли: start ничего не делает', () async {
    await auth.signOut();
    final svc = make([MapKind()]);
    await svc.start();
    expect(cloud.requests, 0);
    expect(svc.status.value, SyncStatus.off);
  });

  test('вид данных analysis поверх настоящего AnalysisStore', () async {
    cloud.seed('g1', testSummary(accuracy: 88).toJson());
    final store = AnalysisStore.forTest();
    await store.put('local', testSummary(accuracy: 60));
    final svc = make([AnalysisSyncKind(store)]);

    await svc.start();

    expect(store.of('g1')!.accuracy, 88);
    expect(cloud.items['local']!.payload['a'], 60);
  });

  test('ошибка API не просачивается наружу', () async {
    cloud.failures.add(() => FakeCloud.error(500, 'internal'));
    final svc = make([MapKind()]);
    await svc.start(); // не бросает
    expect(svc.status.value, SyncStatus.failed);
    svc.stop();
  });

  test('ApiException не раскрывает message в toString', () {
    expect(const ApiException(401, 'invalid_token', 'секрет').toString(), isNot(contains('секрет')));
  });
}
