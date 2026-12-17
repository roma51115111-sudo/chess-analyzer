import 'package:flutter/material.dart';

import 'entitlement.dart';
import 'glass.dart';
import 'training.dart';
import 'training_policy.dart';
import 'weakness_profile.dart';

/// Экран-предложение Pro. Показывает на реальных данных пользователя, что именно закрыто и что
/// откроется. Без таймеров, скрытых условий и «выгодных» подсветок: обе кнопки одинаковой силы.
Future<void> showProOffer(
  BuildContext context, {
  required WeaknessProfile profile,
  Insight? tapped,
  ProAccess? access,
}) =>
    showDialog<void>(
      context: context,
      builder: (_) => _ProOfferDialog(profile: profile, tapped: tapped, access: access ?? proAccess),
    );

class _ProOfferDialog extends StatelessWidget {
  final WeaknessProfile profile;
  final Insight? tapped;
  final ProAccess access;
  const _ProOfferDialog({required this.profile, required this.tapped, required this.access});

  @override
  Widget build(BuildContext context) {
    final c = profile.coverage;
    final main = profile.main;
    final hidden = profile.all.where((i) => main == null || i.id != main.id).toList();
    final ready = hidden.where((i) => i.isOk).toList();
    final t = tapped;
    final tapFilter = t?.trainingFilter;
    final puzzles = tapFilter == null ? 0 : TrainingStore.instance.countMatching(tapFilter);

    final lines = <String>[
      'Сейчас разобрано ${c.analyzed} из ${c.selected} загруженных партий.',
      if (ready.isNotEmpty)
        'Готово, но скрыто: ${ready.length} из ${profile.all.length - (main == null ? 0 : 1)} карточек (${ready.map((i) => i.titleRu).join(', ')}).'
      else
        'Пока ни одна из остальных карточек не набрала достаточно данных.',
      if (t != null && t.isOk)
        'Карточка «${t.titleRu}» построена на ${t.denominator} (${t.numerator} в числителе), '
            'в ней сравнивается: ${t.bars.map((b) => b.label).join(', ')}.',
      if (t != null && t.status == InsightStatus.needMoreData) 'Карточке «${t.titleRu}» нужно ещё ${t.missingGames} партий данных, и это не зависит от тарифа.',
      if (puzzles > 0) 'Тренировка по этой теме: подходит $puzzles задач из ваших ошибок.',
      if (c.notAnalyzed > 0) 'Не разобрано ${c.notAnalyzed} партий. Разбор: до $kFreeAnalysisLimit партий бесплатно, до $kProAnalysisLimit в Pro.',
    ];

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: GlassCard(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const SectionHeader(
              icon: Icons.lock_open_rounded,
              title: 'Что даёт Pro',
              subtitle: 'По вашим данным',
            ),
            const SizedBox(height: 14),
            for (final l in lines)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(l, style: const TextStyle(fontSize: 13, height: 1.35)),
              ),
            const SizedBox(height: 4),
            const Text(
              'Бесплатно остаётся: главная слабость целиком и разбор до $kFreeAnalysisLimit партий. '
              'Pro: все карточки, динамика, тренировка по слабостям, разбор до $kProAnalysisLimit партий. '
              'Оплата в этой версии не подключена.',
              style: TextStyle(color: kGlassMuted, fontSize: 12, height: 1.35),
            ),
            const SizedBox(height: 16),
            Row(children: [
              Expanded(
                child: OutlinedButton(onPressed: () => Navigator.pop(context), child: const Text('Не сейчас')),
              ),
              if (access is DebugProAccess) ...[
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton(
                    onPressed: () {
                      (access as DebugProAccess).set(true);
                      Navigator.pop(context);
                    },
                    child: const Text('Включить Pro (отладка)', textAlign: TextAlign.center),
                  ),
                ),
              ],
            ]),
          ]),
        ),
      ),
    );
  }
}

/// Предложение Pro из тренировки. Показывает числа самого пользователя и честно перечисляет,
/// что бесплатно и что в Pro. Без таймеров и «выгодных» подсветок.
Future<void> showTrainingProOffer(BuildContext context, {required String what, ProAccess? access}) =>
    showDialog<void>(
      context: context,
      builder: (_) => _TrainingProOfferDialog(what: what, access: access ?? proAccess),
    );

class _TrainingProOfferDialog extends StatelessWidget {
  final String what;
  final ProAccess access;
  const _TrainingProOfferDialog({required this.what, required this.access});

  @override
  Widget build(BuildContext context) {
    final t = TrainingStore.instance;
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: GlassCard(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SectionHeader(icon: Icons.lock_open_rounded, title: 'Что даёт Pro', subtitle: 'Закрыто: $what'),
            const SizedBox(height: 14),
            Text(
              'Сейчас у вас ${t.total} задач, освоено ${t.masteredCount}, трудных ${t.leechCount}.',
              style: const TextStyle(fontSize: 13, height: 1.35),
            ),
            const SizedBox(height: 8),
            Text(
              'Бесплатно: повторения по расписанию без ограничений, серия, дневная цель, счётчики '
              'и до $kFreeNewPerDay новых задач в день.',
              style: const TextStyle(fontSize: 13, height: 1.35),
            ),
            const SizedBox(height: 8),
            const Text(
              'Pro: новые задачи без дневного лимита, прогноз повторений, график точности, прогресс по темам, '
              'список трудных задач, заморозка и пауза серии, тренировка по теме. Оплата в этой версии не подключена.',
              style: TextStyle(color: kGlassMuted, fontSize: 12, height: 1.35),
            ),
            const SizedBox(height: 16),
            Row(children: [
              Expanded(child: OutlinedButton(onPressed: () => Navigator.pop(context), child: const Text('Не сейчас'))),
              if (access is DebugProAccess) ...[
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton(
                    onPressed: () {
                      (access as DebugProAccess).set(true);
                      Navigator.pop(context);
                    },
                    child: const Text('Включить Pro (отладка)', textAlign: TextAlign.center),
                  ),
                ),
              ],
            ]),
          ]),
        ),
      ),
    );
  }
}
