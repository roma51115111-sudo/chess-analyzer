import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'auth_service.dart';
import 'game_source.dart';
import 'lichess_oauth.dart';
import 'links_backend.dart';
import 'links_service.dart';
import 'start.dart' show GradientBackground, kAccent;

const _kMuted = Color(0xFF9AA8BD);
const _kError = Color(0xFFFF5252);
const _kSoft = Color(0xFFFFC107);

// ================= Вторые ворота: пока нет подтверждённой привязки, показываем только экран привязки =================

/// Стоит внутри [AuthGate]: строится только после входа. Сразу запрашивает /v1/auth/me и до ответа
/// показывает нейтральную загрузку, поэтому основной экран не «мигает».
/// Без входа (Windows, сборка без ключей) сразу показывает [child].
class LinkGate extends StatefulWidget {
  final Widget child;
  final AuthService? auth; // для тестов
  final LinksService? links; // для тестов
  final LichessOAuth? oauth; // для тестов
  const LinkGate({super.key, required this.child, this.auth, this.links, this.oauth});

  @override
  State<LinkGate> createState() => _LinkGateState();
}

class _LinkGateState extends State<LinkGate> {
  late final AuthService _auth = widget.auth ?? AuthService.instance;
  late final LinksService _links = widget.links ?? LinksService.instance;

  @override
  void initState() {
    super.initState();
    if (!_auth.available) return;
    _links.bindUser(_auth.userId); // данные прошлого пользователя не должны пережить смену входа
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _links.refresh();
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_auth.available) return widget.child;
    return ListenableBuilder(
      listenable: _links,
      builder: (context, _) {
        final Widget body;
        if (_links.isReady) {
          body = KeyedSubtree(key: const ValueKey('linked-app'), child: widget.child);
        } else if (_links.phase == LinksPhase.failed) {
          body = _LinkStatusScreen(
            key: const ValueKey('link-failed'),
            message: linkErrorMessage(_links.error ?? const LinkFailure('')),
            onRetry: _links.refresh,
          );
        } else if (_links.me == null) {
          body = const _LinkStatusScreen(key: ValueKey('link-loading'));
        } else {
          body = LinkScreen(key: const ValueKey('link-screen'), links: _links, oauth: widget.oauth);
        }
        return AnimatedSwitcher(duration: const Duration(milliseconds: 250), child: body);
      },
    );
  }
}

/// Загрузка /me (без кнопки) или ошибка загрузки (с кнопкой «Повторить»).
class _LinkStatusScreen extends StatelessWidget {
  final String? message;
  final Future<void> Function()? onRetry;
  const _LinkStatusScreen({super.key, this.message, this.onRetry});

  @override
  Widget build(BuildContext context) => Scaffold(
        body: GradientBackground(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: message == null
                  ? const CircularProgressIndicator()
                  : Column(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.cloud_off_rounded, size: 40, color: _kMuted),
                      const SizedBox(height: 14),
                      Text(message!, textAlign: TextAlign.center, style: const TextStyle(height: 1.4)),
                      const SizedBox(height: 18),
                      OutlinedButton.icon(
                        key: const ValueKey('link-retry'),
                        onPressed: onRetry,
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('Повторить'),
                      ),
                    ]),
            ),
          ),
        ),
      );
}

// ================= Экран привязки =================

class LinkScreen extends StatefulWidget {
  final LinksService? links; // для тестов
  final LichessOAuth? oauth; // для тестов

  /// true: открыт из профиля поверх приложения (с кнопкой «назад»); false: это ворота.
  final bool managing;
  const LinkScreen({super.key, this.links, this.oauth, this.managing = false});

  static Future<void> open(BuildContext context, {LinksService? links, LichessOAuth? oauth}) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => LinkScreen(links: links, oauth: oauth, managing: true)));

  @override
  State<LinkScreen> createState() => _LinkScreenState();
}

class _LinkScreenState extends State<LinkScreen> {
  late final LinksService _links = widget.links ?? LinksService.instance;
  late final LichessOAuth _oauth = widget.oauth ?? const AppAuthLichessOAuth();
  final _ccCtrl = TextEditingController();

  /// Какое действие выполняется (null: никакое). Пока оно идёт, остальные кнопки выключены.
  String? _busy;
  bool _popped = false;

  String? _lichessError;
  String? _ccError;
  bool _ccSoft = false;
  ChesscomChallenge? _challenge;
  String? _challengeFor;
  String? _ccReminder;

  @override
  void initState() {
    super.initState();
    _links.addListener(_onLinks);
  }

  @override
  void dispose() {
    _links.removeListener(_onLinks);
    _ccCtrl.dispose();
    super.dispose();
  }

  /// Открыто из профиля, а привязок больше нет: ворота уже показывают свой экран, этот закрываем.
  void _onLinks() {
    if (widget.managing && !_links.isReady && !_popped && mounted) {
      _popped = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).maybePop();
      });
    }
  }

  // ---------- Lichess ----------

  Future<void> _lichess() async {
    if (_busy != null) return;
    setState(() {
      _busy = 'lichess';
      _lichessError = null;
    });
    try {
      // токен живёт только в этой локальной переменной: сразу на сервер, дальше его нет нигде
      final token = await _oauth.authorize();
      if (token == null) return; // закрыл окно Lichess: не ошибка
      await _links.linkLichess(token);
    } catch (e) {
      if (mounted) setState(() => _lichessError = linkErrorMessage(e, provider: GameSource.lichess));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  // ---------- chess.com ----------

  Future<void> _getCode() async {
    if (_busy != null) return;
    final name = _ccCtrl.text.trim();
    if (name.isEmpty) {
      setState(() {
        _ccError = 'Введите ник на chess.com.';
        _ccSoft = false;
      });
      return;
    }
    setState(() {
      _busy = 'challenge';
      _ccError = null;
      _ccSoft = false;
    });
    try {
      final c = await _links.startChesscom(name);
      if (mounted) {
        setState(() {
          _challenge = c;
          _challengeFor = name;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _ccError = linkErrorMessage(e, provider: GameSource.chesscom);
          _ccSoft = isSoftLinkError(e);
        });
      }
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _verify() async {
    final name = _challengeFor;
    if (_busy != null || name == null) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() {
      _busy = 'verify';
      _ccError = null;
      _ccSoft = false;
    });
    try {
      await _links.verifyChesscom(name);
      const note = 'Готово! Код из поля Location в профиле chess.com теперь можно удалить.';
      messenger.showSnackBar(const SnackBar(content: Text(note), duration: Duration(seconds: 8)));
      if (mounted) {
        setState(() {
          _challenge = null;
          _challengeFor = null;
          _ccReminder = note;
        });
      }
    } catch (e) {
      // code_not_found не фатален: код остаётся на экране, можно повторить через минуту
      if (mounted) {
        setState(() {
          _ccError = linkErrorMessage(e, provider: GameSource.chesscom);
          _ccSoft = isSoftLinkError(e);
        });
      }
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _copy(String code) async {
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: code));
    messenger.showSnackBar(const SnackBar(content: Text('Код скопирован'), duration: Duration(seconds: 2)));
  }

  // ---------- Отвязка ----------

  Future<void> _unlink(GameSource s) async {
    if (_busy != null) return;
    final link = _links.linkFor(s);
    if (link == null) return;
    final last = _links.links.length == 1;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Отвязать аккаунт?'),
        content: Text(
          '«${link.username}» на ${link.account.siteLabel} будет отвязан.\n\n'
          'Отвязывать аккаунты можно не чаще раза в 30 дней, поэтому подумайте, прежде чем подтверждать.'
          '${last ? '\n\nЭто ваш единственный аккаунт: партии и разборы будут недоступны, пока вы не привяжете другой.' : ''}',
        ),
        actions: [
          TextButton(key: const ValueKey('unlink-cancel'), onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          TextButton(key: const ValueKey('unlink-confirm'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Отвязать')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _busy = 'unlink-${s.name}';
      _lichessError = null;
      _ccError = null;
      _ccSoft = false;
    });
    try {
      await _links.unlink(s);
      if (mounted && s == GameSource.chesscom) {
        setState(() {
          _challenge = null;
          _challengeFor = null;
          _ccReminder = null;
        });
      }
    } catch (e) {
      if (mounted) {
        final msg = linkErrorMessage(e, provider: s);
        setState(() {
          if (s == GameSource.lichess) {
            _lichessError = msg;
          } else {
            _ccError = msg;
            _ccSoft = false;
          }
        });
      }
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  // ---------- Вёрстка ----------

  static String _hint(String? required) => required == 'any' || required == null
      ? 'Нужен хотя бы один аккаунт: Lichess или chess.com. Можно привязать оба, по одному на платформу. '
          'Ник принимается только после подтверждения, что он ваш.'
      : 'Привяжите шахматный аккаунт, чтобы продолжить.';

  @override
  Widget build(BuildContext context) {
    final content = ListenableBuilder(
      listenable: _links,
      builder: (context, _) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (!widget.managing) ...[
            const SizedBox(height: 12),
            const Text('Привяжите шахматный аккаунт', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
          ],
          Text(_hint(_links.me?.required), key: const ValueKey('link-hint'), style: const TextStyle(color: _kMuted, height: 1.4)),
          const SizedBox(height: 18),
          _lichessCard(),
          const SizedBox(height: 14),
          _chesscomCard(),
        ]),
      ),
    );
    return Scaffold(
      appBar: widget.managing ? AppBar(title: const Text('Привязанные аккаунты')) : null,
      body: GradientBackground(child: content),
    );
  }

  Widget _cardShell({
    required String id,
    required IconData icon,
    required String title,
    required ChessLink? link,
    required List<Widget> children,
  }) =>
      Container(
        key: ValueKey('link-card-$id'),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.white.withValues(alpha: 0.15)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(icon, color: link == null ? _kMuted : kAccent),
            const SizedBox(width: 10),
            Expanded(child: Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
            Text(
              link == null ? 'не привязан' : 'привязан (${link.username})',
              key: ValueKey('link-status-$id'),
              style: TextStyle(color: link == null ? _kMuted : kAccent, fontWeight: FontWeight.w700, fontSize: 13),
            ),
          ]),
          const SizedBox(height: 12),
          ...children,
        ]),
      );

  Widget _message(String text, {required bool soft, Key? key}) {
    final c = soft ? _kSoft : _kError;
    return Container(
      key: key,
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.withValues(alpha: 0.4)),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(soft ? Icons.hourglass_top_rounded : Icons.error_outline_rounded, color: c, size: 20),
        const SizedBox(width: 10),
        Expanded(child: Text(text, style: const TextStyle(height: 1.35))),
      ]),
    );
  }

  Widget _spinner() => const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.2));

  Widget _unlinkButton(GameSource s) => OutlinedButton.icon(
        key: ValueKey('unlink-${s.name}'),
        onPressed: _busy == null ? () => _unlink(s) : null,
        icon: _busy == 'unlink-${s.name}' ? _spinner() : const Icon(Icons.link_off_rounded, size: 18),
        label: const Text('Отвязать'),
      );

  Widget _lichessCard() {
    final link = _links.linkFor(GameSource.lichess);
    return _cardShell(
      id: 'lichess',
      icon: Icons.sports_esports_rounded,
      title: 'Lichess',
      link: link,
      children: [
        if (link == null) ...[
          const Text(
            'Откроется сайт Lichess. Приложение получит только подтверждение вашего ника, без доступа к аккаунту.',
            style: TextStyle(color: _kMuted, fontSize: 13, height: 1.35),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            key: const ValueKey('lichess-sign-in'),
            onPressed: _busy == null ? _lichess : null,
            icon: _busy == 'lichess' ? _spinner() : const Icon(Icons.login_rounded, size: 18),
            label: const Text('Войти через Lichess'),
          ),
        ] else
          _unlinkButton(GameSource.lichess),
        if (_lichessError != null) _message(_lichessError!, soft: false, key: const ValueKey('lichess-error')),
      ],
    );
  }

  Widget _chesscomCard() {
    final link = _links.linkFor(GameSource.chesscom);
    final c = _challenge;
    return _cardShell(
      id: 'chesscom',
      icon: Icons.castle_rounded,
      title: 'Chess.com',
      link: link,
      children: [
        if (link != null) ...[
          if (_ccReminder != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(_ccReminder!, key: const ValueKey('chesscom-reminder'), style: const TextStyle(color: _kMuted, fontSize: 13, height: 1.35)),
            ),
          _unlinkButton(GameSource.chesscom),
        ] else ...[
          TextField(
            key: const ValueKey('chesscom-username'),
            controller: _ccCtrl,
            enabled: _busy == null,
            autocorrect: false,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(labelText: 'Ник на chess.com'),
            onChanged: (v) {
              // код выдан для конкретного ника: сменили ник, нужен новый код
              if (_challenge != null && v.trim() != _challengeFor) {
                setState(() {
                  _challenge = null;
                  _challengeFor = null;
                  _ccError = null;
                  _ccSoft = false;
                });
              }
            },
            onSubmitted: (_) => c == null ? _getCode() : null,
          ),
          const SizedBox(height: 12),
          if (c == null)
            FilledButton.icon(
              key: const ValueKey('chesscom-get-code'),
              onPressed: _busy == null ? _getCode : null,
              icon: _busy == 'challenge' ? _spinner() : const Icon(Icons.pin_rounded, size: 18),
              label: const Text('Получить код'),
            )
          else ...[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.25), borderRadius: BorderRadius.circular(12)),
              child: Row(children: [
                Expanded(
                  child: SelectableText(
                    c.code,
                    key: const ValueKey('chesscom-code'),
                    style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, letterSpacing: 1.2),
                  ),
                ),
                IconButton(
                  key: const ValueKey('chesscom-copy'),
                  tooltip: 'Скопировать',
                  onPressed: () => _copy(c.code),
                  icon: const Icon(Icons.copy_rounded),
                ),
              ]),
            ),
            const SizedBox(height: 10),
            Text(
              'Впишите код в поле Location вашего профиля на chess.com, сохраните профиль и нажмите «Проверить».'
              '${_expiryNote(c.expiresAt)}',
              style: const TextStyle(color: _kMuted, fontSize: 13, height: 1.35),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              key: const ValueKey('chesscom-verify'),
              onPressed: _busy == null ? _verify : null,
              icon: _busy == 'verify' ? _spinner() : const Icon(Icons.verified_rounded, size: 18),
              label: const Text('Проверить'),
            ),
          ],
        ],
        if (_ccError != null) _message(_ccError!, soft: _ccSoft, key: const ValueKey('chesscom-error')),
      ],
    );
  }

  static String _expiryNote(DateTime? at) {
    if (at == null) return '';
    final t = at.toLocal();
    final hh = t.hour.toString().padLeft(2, '0');
    final mm = t.minute.toString().padLeft(2, '0');
    return ' Код действует до $hh:$mm.';
  }
}

// ================= Блок в профиле: аккаунты и переключатель активного =================

class LinkedAccountsBlock extends StatelessWidget {
  final LinksService? links; // для тестов
  const LinkedAccountsBlock({super.key, this.links});

  @override
  Widget build(BuildContext context) {
    final l = links ?? LinksService.instance;
    return ListenableBuilder(
      listenable: l,
      builder: (context, _) {
        final accounts = l.accounts;
        final active = l.active;
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Шахматные аккаунты', style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          if (accounts.length == 1)
            Text('@${accounts.first.name} на ${accounts.first.siteLabel}', style: const TextStyle(color: _kMuted))
          else if (accounts.length > 1) ...[
            const Text('Активный аккаунт для разборов:', style: TextStyle(color: _kMuted, fontSize: 12)),
            const SizedBox(height: 6),
            Wrap(spacing: 8, runSpacing: 6, children: [
              for (final a in accounts)
                ChoiceChip(
                  key: ValueKey('active-chip-${a.source.name}'),
                  label: Text('${a.name} · ${a.siteLabel}'),
                  selected: active?.stored == a.stored,
                  onSelected: (_) => l.setActive(a),
                ),
            ]),
          ],
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const ValueKey('manage-links'),
            onPressed: () => LinkScreen.open(context, links: links),
            icon: const Icon(Icons.link_rounded, size: 18),
            label: const Text('Привязанные аккаунты'),
          ),
        ]);
      },
    );
  }
}
