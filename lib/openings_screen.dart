import 'package:chess/chess.dart' as ch;
import 'package:flutter/material.dart';

import 'board.dart';
import 'chesscom_api.dart';
import 'glass.dart';
import 'main.dart' show api, AnalysisScreen;
import 'openings.dart';
import 'start.dart' show friendlyError;
import 'stats.dart';

String _partiesWord(int n) {
  final m10 = n % 10, m100 = n % 100;
  if (m10 == 1 && m100 != 11) return 'партия';
  if (m10 >= 2 && m10 <= 4 && (m100 < 12 || m100 > 14)) return 'партии';
  return 'партий';
}

String _pct(double v) => '${(v * 100).round()}%';

Color _scoreColor(double s) => s >= 0.55 ? kWinColor : (s <= 0.45 ? kLossColor : Colors.white70);

/// Раздел «Дебюты»: статистика по дебютам и ловушки.
class OpeningsScreen extends StatefulWidget {
  final String user;
  const OpeningsScreen({super.key, required this.user});

  @override
  State<OpeningsScreen> createState() => _OpeningsScreenState();
}

class _OpeningsScreenState extends State<OpeningsScreen> {
  final _store = AnalysisStore.instance;

  List<GameInfo> _games = const [];
  int _months = 3;
  int _color = 0; // 0 = все, 1 = белые, 2 = чёрные
  bool _loading = true;
  String? _error;
  int _req = 0;
  OpeningsReport _report = OpeningsReport.empty;
  final _openFamilies = <String>{};
  final _openTraps = <String>{};

  @override
  void initState() {
    super.initState();
    _store.addListener(_onStore);
    _store.load();
    _load();
  }

  @override
  void dispose() {
    _store.removeListener(_onStore);
    super.dispose();
  }

  void _onStore() {
    if (mounted) setState(_recompute);
  }

  void _recompute() {
    _report = OpeningsReport.build(_games, _store, white: _color == 0 ? null : _color == 1);
  }

  Future<void> _load() async {
    final req = ++_req;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final g = await api.fetchGames(widget.user, months: _months);
      if (mounted && req == _req) {
        setState(() {
          _games = g;
          _recompute();
        });
      }
    } catch (e) {
      if (mounted && req == _req) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted && req == _req) setState(() => _loading = false);
    }
  }

  void _openGame(GameInfo g) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => AnalysisScreen(game: g)));

  @override
  Widget build(BuildContext context) {
    final r = _report;
    final best = r.best;
    final worst = r.worst;
    return GlassBackground(
      maxWidth: 940,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SectionHeader(
            icon: Icons.menu_book_rounded,
            title: 'Дебюты',
            subtitle: _loading
                ? 'Загружаем партии…'
                : (r.known == 0 ? 'нет данных за период' : 'по ${r.known} ${_partiesWord(r.known)}'),
            trailing: _loading
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : null,
          ),
          const SizedBox(height: 12),
          Wrap(spacing: 12, runSpacing: 8, children: [
            SegmentedButton<int>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 1, label: Text('1 мес')),
                ButtonSegment(value: 3, label: Text('3 мес')),
                ButtonSegment(value: 6, label: Text('6 мес')),
                ButtonSegment(value: 12, label: Text('12 мес')),
              ],
              selected: {_months},
              onSelectionChanged: (s) {
                setState(() => _months = s.first);
                _load();
              },
            ),
            SegmentedButton<int>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 0, label: Text('Все')),
                ButtonSegment(value: 1, label: Text('Белые')),
                ButtonSegment(value: 2, label: Text('Чёрные')),
              ],
              selected: {_color},
              onSelectionChanged: (s) => setState(() {
                _color = s.first;
                _openFamilies.clear();
                _recompute();
              }),
            ),
          ]),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(_error!, style: const TextStyle(color: Colors.redAccent)),
            ),
          const SizedBox(height: 14),
          if (_loading && _games.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 60),
              child: Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 14),
                  Text('Загружаем партии…', style: TextStyle(color: kGlassMuted)),
                ]),
              ),
            ),
          if (!_loading && _error == null && r.families.isEmpty)
            const GlassCard(
              child: Text(
                'За выбранный период нет партий с известным дебютом. Попробуйте увеличить период.',
                style: TextStyle(color: kGlassMuted),
              ),
            ),
          if (best != null && worst != null && best != worst) ...[
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(child: _Highlight('Лучший дебют', best, kWinColor, Icons.trending_up_rounded)),
              const SizedBox(width: 10),
              Expanded(child: _Highlight('Проблемный дебют', worst, kLossColor, Icons.trending_down_rounded)),
            ]),
            const SizedBox(height: 14),
          ],
          for (var i = 0; i < r.families.length; i++) ...[
            _FamilyCard(
              stat: r.families[i],
              open: _openFamilies.contains(r.families[i].name),
              onTap: () => setState(() {
                final n = r.families[i].name;
                if (!_openFamilies.remove(n)) _openFamilies.add(n);
              }),
            ),
            const SizedBox(height: 8),
          ],
          if (r.unknown > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
              child: Text('У ${r.unknown} ${_partiesWord(r.unknown)} в данных нет названия дебюта.',
                  style: const TextStyle(color: kGlassMuted, fontSize: 12)),
            ),
          const SizedBox(height: 10),
          _trapsFound(r),
          const SizedBox(height: 14),
          _trapsGuide(),
        ]),
      ),
    );
  }

  // ---------- Ловушки ----------

  Widget _trapsFound(OpeningsReport r) {
    final fell = r.traps.where((h) => h.userFell).length;
    final used = r.traps.length - fell;
    return GlassCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SectionHeader(
          icon: Icons.warning_amber_rounded,
          title: 'Ловушки в ваших партиях',
          subtitle: r.traps.isEmpty ? 'за период не встретились' : 'попались: $fell · применили: $used',
        ),
        if (r.traps.isNotEmpty) const SizedBox(height: 12),
        for (final h in r.traps)
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => _openGame(h.game),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
              child: Row(children: [
                Icon(h.userFell ? Icons.error_outline_rounded : Icons.check_circle_outline_rounded,
                    size: 20, color: h.userFell ? kLossColor : kWinColor),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(h.trap.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                    Text(
                      '${h.userFell ? 'Вы попались' : 'Вы применили ловушку'} · против ${h.game.opponent} · ${_date(h.game.date)}',
                      style: const TextStyle(color: kGlassMuted, fontSize: 12),
                    ),
                  ]),
                ),
                const Icon(Icons.chevron_right_rounded, color: Colors.white38),
              ]),
            ),
          ),
      ]),
    );
  }

  Widget _trapsGuide() => GlassCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SectionHeader(
            icon: Icons.lightbulb_outline_rounded,
            title: 'Справочник ловушек',
            subtitle: 'как их ставить и как не попадаться',
          ),
          const SizedBox(height: 10),
          for (final t in kTraps)
            _TrapTile(
              trap: t,
              open: _openTraps.contains(t.id),
              onTap: () => setState(() {
                if (!_openTraps.remove(t.id)) _openTraps.add(t.id);
              }),
            ),
        ]),
      );

  String _date(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}';
}

// ================= Карточки =================

class _Highlight extends StatelessWidget {
  final String title;
  final OpeningStat stat;
  final Color color;
  final IconData icon;
  const _Highlight(this.title, this.stat, this.color, this.icon);

  @override
  Widget build(BuildContext context) => GlassCard(
        blur: false,
        tint: color,
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 6),
            Expanded(child: Text(title, style: const TextStyle(color: kGlassMuted, fontSize: 12))),
          ]),
          const SizedBox(height: 6),
          Text(stat.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800)),
          if (stat.ru != null)
            Text(stat.ru!, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kGlassMuted, fontSize: 12)),
          const SizedBox(height: 6),
          Text('${_pct(stat.score)} очков · ${stat.games} ${_partiesWord(stat.games)}',
              style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 13)),
        ]),
      );
}

class _WdlBar extends StatelessWidget {
  final OpeningStat s;
  const _WdlBar(this.s);

  @override
  Widget build(BuildContext context) {
    final parts = <(int, Color)>[
      (s.wins, kWinColor),
      (s.draws, kDrawColor),
      (s.losses, kLossColor),
    ].where((p) => p.$1 > 0).toList();
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: SizedBox(
        height: 8,
        child: Row(children: [
          for (final p in parts) Expanded(flex: p.$1, child: Container(color: p.$2)),
        ]),
      ),
    );
  }
}

class _FamilyCard extends StatelessWidget {
  final OpeningStat stat;
  final bool open;
  final VoidCallback onTap;
  const _FamilyCard({required this.stat, required this.open, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final vars = stat.variations.values.toList()..sort((a, b) => b.games.compareTo(a.games));
    final epg = stat.errorsPerGame;
    return GlassCard(
      blur: false,
      radius: 20,
      padding: const EdgeInsets.all(14),
      onTap: onTap,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(stat.name, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800)),
              if (stat.ru != null)
                Text(stat.ru!, style: const TextStyle(color: kGlassMuted, fontSize: 12)),
            ]),
          ),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text(_pct(stat.score),
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: _scoreColor(stat.score))),
            Text('${stat.games} ${_partiesWord(stat.games)}',
                style: const TextStyle(color: kGlassMuted, fontSize: 12)),
          ]),
          const SizedBox(width: 6),
          Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: Colors.white54),
        ]),
        const SizedBox(height: 10),
        _WdlBar(stat),
        const SizedBox(height: 6),
        Text('Победы ${stat.wins} · ничьи ${stat.draws} · поражения ${stat.losses}',
            style: const TextStyle(color: kGlassMuted, fontSize: 12)),
        if (epg != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              'Ошибок в дебюте на партию: ${epg.toStringAsFixed(1)} (разобрано ${stat.analyzed} из ${stat.games})',
              style: const TextStyle(color: kGlassMuted, fontSize: 12),
            ),
          ),
        if (open) ...[
          const SizedBox(height: 10),
          Divider(height: 1, color: Colors.white.withOpacity(0.1)),
          const SizedBox(height: 6),
          for (final v in vars.take(10))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(children: [
                Expanded(child: Text(v.name, style: const TextStyle(fontSize: 13))),
                Text('${v.wins}-${v.draws}-${v.losses}', style: const TextStyle(color: kGlassMuted, fontSize: 12)),
                const SizedBox(width: 10),
                SizedBox(
                  width: 44,
                  child: Text(_pct(v.score),
                      textAlign: TextAlign.right,
                      style: TextStyle(fontWeight: FontWeight.w700, color: _scoreColor(v.score))),
                ),
              ]),
            ),
          if (vars.length > 10)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('и ещё ${vars.length - 10}…', style: const TextStyle(color: kGlassMuted, fontSize: 12)),
            ),
        ],
      ]),
    );
  }
}

class _TrapTile extends StatelessWidget {
  final Trap trap;
  final bool open;
  final VoidCallback onTap;
  const _TrapTile({required this.trap, required this.open, required this.onTap});

  static String _movesText(List<String> moves) {
    final b = StringBuffer();
    for (var i = 0; i < moves.length; i++) {
      if (i % 2 == 0) b.write('${i ~/ 2 + 1}.');
      b.write('${moves[i]} ');
    }
    return b.toString().trim();
  }

  static String _fen(Trap t) {
    final g = ch.Chess();
    for (final m in t.moves) {
      g.move(m);
    }
    return g.fen;
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: GlassCard(
          blur: false,
          radius: 16,
          padding: const EdgeInsets.all(12),
          onTap: onTap,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(child: Text(trap.name, style: const TextStyle(fontWeight: FontWeight.w800))),
              Text(trap.victimIsWhite ? 'ловят белых' : 'ловят чёрных',
                  style: const TextStyle(color: kGlassMuted, fontSize: 12)),
              const SizedBox(width: 6),
              Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: Colors.white54),
            ]),
            const SizedBox(height: 4),
            Text(trap.desc, style: const TextStyle(color: kGlassMuted, fontSize: 13)),
            if (open) ...[
              const SizedBox(height: 10),
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 300),
                  child: ChessBoardView(fen: _fen(trap), flipped: trap.victimIsWhite),
                ),
              ),
              const SizedBox(height: 8),
              Text(_movesText(trap.moves), style: const TextStyle(fontWeight: FontWeight.w600)),
            ],
          ]),
        ),
      );
}
