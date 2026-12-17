import 'dart:async';

import 'chesscom_api.dart';
import 'stats.dart' show AnalysisStore;
import 'weakness_profile.dart';

// ================= Бесплатно и платно (платёжной системы здесь нет) =================

/// Лимиты разбора: сколько партий всего может быть разобрано.
const int kFreeAnalysisLimit = 20;
const int kProAnalysisLimit = 100;

/// Точка подключения платной подписки. Настоящая реализация (магазин приложений, сервер лицензий)
/// просто реализует этот интерфейс, остальной код не меняется.
abstract class ProAccess {
  bool get isPro;
  Stream<bool> get changes;
}

/// Отладочная реализация: переключатель в профиле. Платёж не выполняется.
class DebugProAccess implements ProAccess {
  DebugProAccess([bool initial = false]) : _pro = initial;

  static final DebugProAccess instance = DebugProAccess();

  final StreamController<bool> _ctl = StreamController<bool>.broadcast();
  bool _pro;

  @override
  bool get isPro => _pro;

  @override
  Stream<bool> get changes => _ctl.stream;

  void set(bool value) {
    if (value == _pro) return;
    _pro = value;
    _ctl.add(value);
  }
}

/// Доступ по тарифу с сервера: читает plan из GET /v1/auth/me (см. LinksService.onPlan).
/// Сейчас сервер всегда отдаёт "free"; Pro включится, когда сервер начнёт присылать "pro".
class ServerProAccess implements ProAccess {
  ServerProAccess([String plan = 'free']) : _pro = _isPro(plan);

  final StreamController<bool> _ctl = StreamController<bool>.broadcast();
  bool _pro;

  static bool _isPro(String plan) => plan == 'pro';

  @override
  bool get isPro => _pro;

  @override
  Stream<bool> get changes => _ctl.stream;

  /// Новый тариф из /me. Подписчики получают событие только при смене.
  void applyPlan(String plan) {
    final v = _isPro(plan);
    if (v == _pro) return;
    _pro = v;
    _ctl.add(v);
  }
}

/// Текущий источник доступа. Чтобы подключить оплату, подменить одной строкой при старте.
ProAccess proAccess = DebugProAccess.instance;

int analysisLimitFor(bool isPro) => isPro ? kProAnalysisLimit : kFreeAnalysisLimit;

/// Результат проверки лимита до старта очереди.
class QuotaResult {
  /// Что можно ставить в очередь (передавать в BatchAnalyzer.run).
  final List<GameInfo> allowed;

  /// Сколько партий, которые надо разобрать, не поместилось в лимит.
  final int blocked;
  final int limit;

  /// Сколько партий уже разобрано (v2) и учтено в лимите.
  final int alreadyAnalyzed;

  const QuotaResult(this.allowed, this.blocked, this.limit, this.alreadyAnalyzed);

  bool get limitReached => blocked > 0;
  int get remaining => (limit - alreadyAnalyzed).clamp(0, limit).toInt();
}

/// Проверка лимита. Вызывается ПЕРЕД BatchAnalyzer.run (и перед любым другим запуском разбора),
/// поэтому обойти её, просто не показав кнопку на экране, нельзя.
///
/// [needsAnalysis] — та же проверка, что использует очередь (BatchAnalyzer.needsAnalysis).
/// Партии, у которых уже есть разбор v2 (им не хватает только задач для тренировки), в лимит
/// не засчитываются и проходят всегда.
QuotaResult applyAnalysisQuota(
  List<GameInfo> games, {
  required AnalysisStore store,
  required bool Function(GameInfo) needsAnalysis,
  ProAccess? access,
}) {
  final limit = analysisLimitFor((access ?? proAccess).isPro);
  final analyzed = store.all.where((s) => !s.needsReanalysis).length;
  var room = (limit - analyzed).clamp(0, limit).toInt();
  final allowed = <GameInfo>[];
  var blocked = 0;
  for (final g in games) {
    if (!needsAnalysis(g)) continue;
    if (store.isAnalyzedV2(g.url)) {
      allowed.add(g); // уже разобрана, нужны только задачи
    } else if (room > 0) {
      allowed.add(g);
      room--;
    } else {
      blocked++;
    }
  }
  return QuotaResult(allowed, blocked, limit, analyzed);
}

// ================= Что видно бесплатно =================

/// Видна ли карточка целиком. Бесплатно: только главная слабость. Pro: всё.
bool insightVisible(Insight insight, WeaknessProfile profile, {required bool isPro}) {
  if (isPro) return true;
  final main = profile.main;
  return main != null && main.id == insight.id;
}

/// Экспорт полного отчёта в PDF — только в Pro. Карточка «поделиться» (главная слабость) бесплатна.
bool pdfExportAllowed({required bool isPro}) => isPro;

/// Динамика и тренировка по слабостям доступны только в Pro.
bool trainByWeaknessAllowed({required bool isPro}) => isPro;

// ================= Подготовка к сопернику =================

/// Сколько последних партий соперника разбирается движком за один запуск.
const int kScoutEngineGames = 12;

/// Разбор партий соперника движком: только в Pro.
bool scoutEngineAllowed({required bool isPro}) => isPro;

/// Какие пункты плана, линии и выводы видны целиком. Бесплатно: первый из каждого списка. Pro: все.
bool scoutItemVisible(int index, {required bool isPro}) => isPro || index == 0;
