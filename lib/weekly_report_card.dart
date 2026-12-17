import 'package:flutter/material.dart';

import 'chesscom_api.dart';
import 'entitlement.dart';
import 'game_source.dart';
import 'glass.dart';
import 'player_level.dart';
import 'report_export.dart';
import 'report_share.dart';
import 'stats.dart';
import 'weakness_profile.dart';
import 'weekly_report.dart';

/// Итоги недели на главном экране. Раз в календарную неделю показывает напоминание
/// (SnackBar внутри приложения); системные уведомления Windows не используются.
class WeeklyReportCard extends StatefulWidget {
  final String user;
  final List<GameInfo> games;
  final AnalysisStore store;
  final VoidCallback onOpenProfile;
  const WeeklyReportCard({
    super.key,
    required this.user,
    required this.games,
    required this.store,
    required this.onOpenProfile,
  });

  @override
  State<WeeklyReportCard> createState() => _WeeklyReportCardState();
}

class _WeeklyReportCardState extends State<WeeklyReportCard> {
  WeeklyReport? _report;
  Object? _key;
  bool _reminded = false;

  WeeklyReport _get() {
    final level = PlayerLevelStore.instance.level;
    final stamp = widget.store.all.fold<int>(0, (a, s) => a + (s.needsReanalysis ? 0 : 1));
    final key = (identityHashCode(widget.games), widget.store.count, stamp, level);
    if (_report == null || _key != key) {
      _report = WeeklyReport.build(widget.games, widget.store, level: level);
      _key = key;
    }
    return _report!;
  }

  Future<void> _remind(WeeklyReport r) async {
    _reminded = true; // не больше одной проверки за жизнь виджета
    final now = DateTime.now();
    if (!await WeeklyReportStore.isNew(now)) return;
    await WeeklyReportStore.markShown(now);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('Итоги недели готовы. ${r.headlineRu}'),
      duration: const Duration(seconds: 8),
      action: SnackBarAction(label: 'Открыть', onPressed: widget.onOpenProfile),
    ));
  }

  ReportModel _model(WeeklyReport r) {
    final level = PlayerLevelStore.instance.level;
    final a = Account.parse(widget.user);
    return buildReportModel(
      profile: WeaknessProfile.build(widget.games, widget.store),
      weekly: r,
      level: level,
      isPro: proAccess.isPro,
      accountLabel: '${a.name} (${a.siteLabel})',
      now: DateTime.now(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = _get();
    if (r.hasGames && !_reminded) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_reminded) _remind(r);
      });
    }
    String d(DateTime t) => '${t.day.toString().padLeft(2, '0')}.${t.month.toString().padLeft(2, '0')}';
    return GlassCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SectionHeader(
          icon: Icons.calendar_month_rounded,
          title: 'Итоги недели',
          subtitle: '${d(r.from)} — ${d(r.to)}',
        ),
        const SizedBox(height: 12),
        Text(r.headlineRu, style: const TextStyle(fontWeight: FontWeight.w700, height: 1.35)),
        for (final l in r.linesRu.take(2))
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(l, style: const TextStyle(color: kGlassMuted, fontSize: 12.5, height: 1.35)),
          ),
        if (r.hasGames) ...[
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 6, children: [
            OutlinedButton.icon(
              onPressed: () => showShareCard(context, _model(r)),
              icon: const Icon(Icons.share_rounded, size: 16),
              label: const Text('Поделиться'),
            ),
            TextButton(onPressed: widget.onOpenProfile, child: const Text('Профиль слабостей')),
          ]),
        ],
      ]),
    );
  }
}
