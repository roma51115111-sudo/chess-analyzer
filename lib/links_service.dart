import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_error.dart';
import 'auth_service.dart';
import 'game_source.dart';
import 'lichess_oauth.dart' show LinkFailure;
import 'links_backend.dart';

// ================= Привязанные шахматные аккаунты =================
//
// Источник правды: сервер (GET /v1/auth/me). Ники для разборов берутся только отсюда.
// На диске лежит один выбор: какой из привязанных аккаунтов активен (строка Account.stored).
// Старый ник из ProfileStore сюда не переносится.

enum LinksPhase { idle, loading, loaded, failed }

const _kActiveKey = 'active_chess_account';

class LinksService extends ChangeNotifier {
  LinksService({
    required LinksBackend backend,
    required Future<String?> Function() accessToken,
    required void Function() invalidateAccessToken,
  })  : _backend = backend,
        _accessToken = accessToken,
        _invalidate = invalidateAccessToken;

  static LinksService? _instance;

  static LinksService get instance => _instance ??= LinksService(
        backend: ApiLinksBackend(baseUrl: AuthConfig.baseUrl),
        accessToken: AuthService.instance.accessToken,
        invalidateAccessToken: AuthService.instance.invalidateAccessToken,
      );

  @visibleForTesting
  static set instance(LinksService? v) => _instance = v;

  final LinksBackend _backend;
  final Future<String?> Function() _accessToken;
  final void Function() _invalidate;

  /// Вызывается после каждого успешного /me с тарифом сервера (см. ServerProAccess).
  void Function(String plan)? onPlan;

  LinksPhase _phase = LinksPhase.idle;
  MeInfo? _me;
  Object? _error;
  String? _userId;
  String? _activeStored;
  int _gen = 0; // устаревшие ответы (после выхода или нового запроса) отбрасываем

  LinksPhase get phase => _phase;
  MeInfo? get me => _me;

  /// Последняя ошибка загрузки /me (для экрана «Повторить»).
  Object? get error => _error;

  /// Сервер сказал, что аккаунт готов: можно пускать в приложение.
  bool get isReady => _me?.ready == true;

  List<ChessLink> get links => _me?.links ?? const [];
  List<Account> get accounts => [for (final l in links) l.account];

  /// Активный аккаунт: всегда один из привязанных, иначе null.
  Account? get active => _activeStored == null ? null : Account.parse(_activeStored!);

  ChessLink? linkFor(GameSource s) {
    for (final l in links) {
      if (l.provider == s) return l;
    }
    return null;
  }

  /// Привязывает состояние к пользователю. Данные другого пользователя сбрасываются.
  void bindUser(String? userId) {
    if (userId == _userId) return;
    _userId = userId;
    _gen++;
    _me = null;
    _error = null;
    _activeStored = null;
    _phase = LinksPhase.idle;
  }

  // ---------- Загрузка ----------

  /// GET /v1/auth/me. Не бросает исключений: итог в [phase], [me] и [error].
  /// Если данные уже есть, неудачное обновление их не стирает.
  Future<void> refresh() async {
    final gen = ++_gen;
    if (_me == null) _phase = LinksPhase.loading;
    _error = null;
    notifyListeners();
    try {
      final me = await _call((t) => _backend.me(t));
      if (gen != _gen) return;
      await _apply(me, gen);
    } catch (e) {
      if (gen != _gen) return;
      _error = e;
      _phase = _me == null ? LinksPhase.failed : LinksPhase.loaded;
      notifyListeners();
    }
  }

  Future<void> _apply(MeInfo me, int gen) async {
    String? saved;
    try {
      saved = (await SharedPreferences.getInstance()).getString(_kActiveKey);
    } catch (_) {}
    if (gen != _gen) return;
    _me = me;
    _error = null;
    _phase = LinksPhase.loaded;
    _activeStored = _pick(me.links, saved);
    onPlan?.call(me.plan);
    notifyListeners();
  }

  static String? _pick(List<ChessLink> links, String? saved) {
    if (links.isEmpty) return null;
    for (final l in links) {
      if (l.account.stored == saved) return saved;
    }
    return links.first.account.stored;
  }

  // ---------- Действия ----------

  /// Выбор активного аккаунта (только из привязанных).
  Future<void> setActive(Account a) async {
    if (!links.any((l) => l.account.stored == a.stored)) return;
    _activeStored = a.stored;
    notifyListeners();
    try {
      await (await SharedPreferences.getInstance()).setString(_kActiveKey, a.stored);
    } catch (_) {}
  }

  /// Токен Lichess передаётся одним аргументом и дальше не сохраняется.
  Future<ChessLink> linkLichess(String lichessToken) async {
    final l = await _call((t) => _backend.linkLichess(t, lichessToken));
    await _afterChange();
    return l;
  }

  Future<ChesscomChallenge> startChesscom(String username) => _call((t) => _backend.chesscomChallenge(t, username.trim()));

  Future<ChessLink> verifyChesscom(String username) async {
    final l = await _call((t) => _backend.chesscomVerify(t, username.trim()));
    await _afterChange();
    return l;
  }

  Future<void> unlink(GameSource provider) async {
    await _call((t) => _backend.unlink(t, provider));
    await _afterChange();
  }

  /// После привязки или отвязки заново читаем /me (ready и список решает сервер).
  /// Если не вышло, состояние сбрасывается и шлюз предложит «Повторить»: гадать ready мы не будем.
  Future<void> _afterChange() async {
    final gen = ++_gen;
    try {
      final me = await _call((t) => _backend.me(t));
      if (gen != _gen) return;
      await _apply(me, gen);
    } catch (e) {
      if (gen != _gen) return;
      _me = null;
      _activeStored = null;
      _error = e;
      _phase = LinksPhase.failed;
      notifyListeners();
    }
  }

  /// Запрос с access-токеном; при 401 unauthorized токен обновляется и запрос повторяется один раз.
  Future<T> _call<T>(Future<T> Function(String token) f) async {
    for (var attempt = 0;; attempt++) {
      final t = await _accessToken();
      if (t == null) throw const ApiException(401, 'unauthorized', 'Войдите в аккаунт заново.');
      try {
        return await f(t);
      } on ApiException catch (e) {
        if (e.isUnauthorized && attempt == 0) {
          _invalidate();
          continue;
        }
        rethrow;
      }
    }
  }
}

// ================= Тексты ошибок =================

String _days(int n) {
  final m100 = n % 100, m10 = n % 10;
  if (m100 >= 11 && m100 <= 14) return '$n дней';
  if (m10 == 1) return '$n день';
  if (m10 >= 2 && m10 <= 4) return '$n дня';
  return '$n дней';
}

String _platform(GameSource? s) => switch (s) {
      GameSource.lichess => 'Lichess',
      GameSource.chesscom => 'chess.com',
      null => 'шахматная платформа',
    };

/// Понятный русский текст по коду ошибки сервера. [provider] уточняет, о какой платформе речь.
String linkErrorMessage(Object e, {GameSource? provider}) {
  if (e is LinkFailure) return e.message;
  if (e is ApiNetworkException) {
    return e.timeout ? 'Сервер отвечает слишком долго. Попробуйте ещё раз.' : 'Нет связи с сервером. Проверьте интернет.';
  }
  if (e is ApiException) {
    switch (e.code) {
      case 'link_conflict':
        return 'Этот аккаунт уже привязан к другому пользователю.';
      case 'provider_already_linked':
        return 'У вас уже привязан другой ник на этой платформе. Сначала отвяжите его.';
      case 'code_not_found':
        return 'Кода пока нет в вашем профиле. Проверьте, что он вписан в поле Location профиля этого ника и ещё не истёк. '
            'chess.com иногда обновляет профиль с задержкой: повторите проверку через минуту.';
      case 'player_not_found':
        return 'Игрока с таким ником на ${_platform(provider)} нет. Проверьте написание.';
      case 'link_locked':
        final s = e.retryAfterSec;
        final when = s == null ? 'Попробуйте позже.' : 'Повторите через ${_days((s / 86400).ceil().clamp(1, 1000000).toInt())}.';
        return 'Сейчас это действие недоступно: привязывать и отвязывать аккаунты можно не чаще раза в 30 дней. $when';
      case 'rate_limited':
        final s = e.retryAfterSec;
        return s == null ? 'Слишком много попыток. Подождите немного.' : 'Слишком много попыток. Повторите через $s сек.';
      case 'upstream_unavailable':
        return 'Сервис ${_platform(provider)} сейчас не отвечает. Попробуйте через несколько минут.';
    }
    return e.message.isNotEmpty ? e.message : 'Не удалось выполнить запрос. Попробуйте позже.';
  }
  return 'Что-то пошло не так. Попробуйте ещё раз.';
}

/// code_not_found не фатален: код остаётся на экране, можно проверить ещё раз позже.
bool isSoftLinkError(Object e) => e is ApiException && e.code == 'code_not_found';
