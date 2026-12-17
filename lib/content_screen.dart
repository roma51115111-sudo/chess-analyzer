import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'chesscom_api.dart';
import 'content.dart';
import 'glass.dart';
import 'history.dart' show GameTile;
import 'main.dart' show api, AnalysisScreen;
import 'start.dart' show friendlyError;
import 'stats.dart';
import 'training.dart';

/// Раздел «Контент»: выберите партию и отправьте её автору канала для разбора в видео.
class ContentScreen extends StatefulWidget {
  final String user;
  const ContentScreen({super.key, required this.user});

  @override
  State<ContentScreen> createState() => _ContentScreenState();
}

class _ContentScreenState extends State<ContentScreen> {
  final _store = AnalysisStore.instance;

  List<GameInfo> _games = const [];
  int _months = 1;
  bool _onlyAnalyzed = false;
  bool _loading = true;
  String? _error;
  int _req = 0;

  @override
  void initState() {
    super.initState();
    _store.addListener(_onStore);
    _store.load();
    TrainingStore.instance.load();
    _load();
  }

  @override
  void dispose() {
    _store.removeListener(_onStore);
    super.dispose();
  }

  void _onStore() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    final req = ++_req;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final g = await api.fetchGames(widget.user, months: _months);
      if (mounted && req == _req) setState(() => _games = g);
    } catch (e) {
      if (mounted && req == _req) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted && req == _req) setState(() => _loading = false);
    }
  }

  Future<void> _pick(GameInfo g) async {
    await TrainingStore.instance.load();
    if (!mounted) return;
    final analyze = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0B1426),
      constraints: const BoxConstraints(maxWidth: 560),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => _SendSheet(user: widget.user, game: g, summary: _store.of(g.url)),
    );
    if (analyze == true && mounted) {
      await Navigator.push(context, MaterialPageRoute(builder: (_) => AnalysisScreen(game: g)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = _games
        .where((g) => g.url.isNotEmpty && (!_onlyAnalyzed || _store.of(g.url) != null))
        .take(40)
        .toList();
    return GlassBackground(
      maxWidth: 940,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          FadeSlideIn(
            child: GlassCard(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const SectionHeader(
                  icon: Icons.movie_creation_rounded,
                  title: 'Контент',
                  subtitle: 'Отправьте партию на разбор в видео',
                ),
                const SizedBox(height: 12),
                const Text(
                  'Выберите свою партию ниже и отправьте её автору: он может разобрать её в ролике для TikTok. '
                  'Совет: сначала разберите партию на главной, тогда в сообщение попадут точность и ключевые ошибки.',
                  style: TextStyle(color: kGlassMuted),
                ),
              ]),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            SegmentedButton<int>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 1, label: Text('1 мес')),
                ButtonSegment(value: 3, label: Text('3 мес')),
                ButtonSegment(value: 6, label: Text('6 мес')),
              ],
              selected: {_months},
              onSelectionChanged: (s) {
                setState(() => _months = s.first);
                _load();
              },
            ),
            FilterChip(
              label: const Text('Только разобранные'),
              selected: _onlyAnalyzed,
              onSelected: (v) => setState(() => _onlyAnalyzed = v),
            ),
            if (_loading) const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
          ]),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(_error!, style: const TextStyle(color: Colors.redAccent)),
            ),
          const SizedBox(height: 12),
          if (!_loading && _error == null && list.isEmpty)
            GlassCard(
              child: Text(
                _onlyAnalyzed
                    ? 'Среди партий за период нет разобранных. Разберите их на главной или отключите фильтр.'
                    : 'За выбранный период партий не найдено.',
                style: const TextStyle(color: kGlassMuted),
              ),
            )
          else if (list.isNotEmpty)
            GlassCard(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Column(children: [
                for (var i = 0; i < list.length; i++) ...[
                  if (i > 0) Divider(height: 1, color: Colors.white.withOpacity(0.07)),
                  GameTile(game: list[i], summary: _store.of(list[i].url), onTap: () => _pick(list[i])),
                ],
              ]),
            ),
        ]),
      ),
    );
  }
}

// ================= Окно отправки =================

class _SendSheet extends StatefulWidget {
  final String user;
  final GameInfo game;
  final GameSummary? summary;
  const _SendSheet({required this.user, required this.game, required this.summary});

  @override
  State<_SendSheet> createState() => _SendSheetState();
}

class _SendSheetState extends State<_SendSheet> {
  final _comment = TextEditingController();
  String? _status;

  @override
  void dispose() {
    _comment.dispose();
    super.dispose();
  }

  ShareMessage get _msg => buildShareMessage(
        game: widget.game,
        user: widget.user,
        summary: widget.summary,
        comment: _comment.text,
      );

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _msg.full));
    if (mounted) setState(() => _status = 'Текст скопирован. Вставьте его в сообщение автору.');
  }

  Future<void> _open(Uri? uri, String where) async {
    if (uri == null) return;
    final m = _msg;
    bool ok = false;
    try {
      ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
    if (!ok) {
      await Clipboard.setData(ClipboardData(text: m.full));
    }
    if (!mounted) return;
    setState(() => _status = ok
        ? 'Открыли $where. Проверьте текст и нажмите «Отправить» там.'
        : 'Не удалось открыть $where. Текст скопирован: отправьте его вручную.');
  }

  @override
  Widget build(BuildContext context) {
    final msg = _msg;
    final tg = telegramLink(msg.short);
    final mail = mailLink(msg.short);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            const Expanded(
              child: Text('Отправить партию на разбор',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            ),
            IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close_rounded)),
          ]),
          const SizedBox(height: 4),
          TextField(
            controller: _comment,
            maxLength: 300,
            maxLines: 3,
            minLines: 2,
            onChanged: (_) => setState(() => _status = null),
            decoration: const InputDecoration(
              labelText: 'Что разобрать? (необязательно)',
              hintText: 'Например: почему я проиграл в миттельшпиле',
            ),
          ),
          const SizedBox(height: 8),
          const Text('Сообщение', style: TextStyle(color: kGlassMuted, fontSize: 12)),
          const SizedBox(height: 4),
          Container(
            constraints: const BoxConstraints(maxHeight: 190),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white.withOpacity(0.05),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.white.withOpacity(0.1)),
            ),
            child: SingleChildScrollView(child: SelectableText(msg.full, style: const TextStyle(fontSize: 13))),
          ),
          if (msg.isTrimmed)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                'Текст длинный: в Telegram и почту уйдёт сокращённая версия, а кнопка «Скопировать» даёт полную.',
                style: TextStyle(color: kGlassMuted, fontSize: 12),
              ),
            ),
          if (widget.summary == null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: OutlinedButton.icon(
                onPressed: () => Navigator.pop(context, true),
                icon: const Icon(Icons.analytics_rounded, size: 18),
                label: const Text('Сначала разобрать партию'),
              ),
            ),
          const SizedBox(height: 12),
          Text(
            'Будет отправлено: ваш ник, ссылка на партию (в ней виден и ник соперника), '
            'итоги разбора и ваш комментарий. Отправляете вы сами, из мессенджера или почты.',
            style: const TextStyle(color: kGlassMuted, fontSize: 12),
          ),
          const SizedBox(height: 12),
          if (tg != null)
            FilledButton.icon(
              onPressed: () => _open(tg, 'Telegram'),
              icon: const Icon(Icons.send_rounded, size: 18),
              label: const Text('Отправить в Telegram'),
            ),
          if (tg != null) const SizedBox(height: 8),
          if (mail != null)
            OutlinedButton.icon(
              onPressed: () => _open(mail, 'почту'),
              icon: const Icon(Icons.mail_outline_rounded, size: 18),
              label: const Text('Отправить по почте'),
            ),
          if (mail != null) const SizedBox(height: 8),
          if (tg == null && mail == null)
            FilledButton.icon(
              onPressed: _copy,
              icon: const Icon(Icons.copy_rounded, size: 18),
              label: const Text('Скопировать текст'),
            )
          else
            OutlinedButton.icon(
              onPressed: _copy,
              icon: const Icon(Icons.copy_rounded, size: 18),
              label: const Text('Скопировать полный текст'),
            ),
          if (_status != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(_status!, style: const TextStyle(color: kWinColor, fontSize: 13)),
            ),
        ]),
      ),
    );
  }
}
