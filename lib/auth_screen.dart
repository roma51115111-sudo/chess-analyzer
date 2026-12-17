import 'dart:async';

import 'package:flutter/material.dart';

import 'auth_service.dart';
import 'start.dart' show GradientBackground, kAccent, ProfileStore;
import 'stats.dart' show AnalysisStore;
import 'sync_service.dart';
import 'training.dart' show TrainingStore;

const _kMuted = Color(0xFF9AA8BD);

// ================= Шлюз: пока человек не вошёл, показываем вход =================

/// Требует вход только на Android/iOS и только если заданы ключи (GOOGLE_WEB_CLIENT_ID).
/// На Windows и без ключей сразу показывает [child], как до появления аккаунтов.
class AuthGate extends StatefulWidget {
  final Widget child;
  final AuthService? auth; // для тестов
  const AuthGate({super.key, required this.child, this.auth});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  late final AuthService _auth = widget.auth ?? AuthService.instance;
  late bool _signedIn = _auth.isSignedIn;
  StreamSubscription<bool>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = _auth.signedInChanges.listen((v) {
      if (mounted && v != _signedIn) setState(() => _signedIn = v);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_auth.available) return widget.child;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 300),
      child: _signedIn
          ? KeyedSubtree(key: const ValueKey('app'), child: widget.child)
          : AuthScreen(key: const ValueKey('auth'), auth: _auth),
    );
  }
}

// ================= Экран входа =================

class AuthScreen extends StatefulWidget {
  final AuthService? auth; // для тестов
  const AuthScreen({super.key, this.auth});

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  late final AuthService _auth = widget.auth ?? AuthService.instance;
  bool _busy = false;
  String? _error;

  Future<void> _google() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _auth.signInWithGoogle(); // false = закрыл окно, это не ошибка
    } on AuthFailure catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: GradientBackground(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Center(
              child: Image.asset(
                'assets/logo.png',
                width: 240,
                fit: BoxFit.contain,
                filterQuality: FilterQuality.high,
                semanticLabel: 'Dark Knight Chess',
                errorBuilder: (_, __, ___) => const SizedBox(height: 24),
              ),
            ),
            const SizedBox(height: 24),
            const Text('Вход', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            const Text(
              'Аккаунт нужен, чтобы ваши разборы и подписка сохранялись при смене телефона.',
              style: TextStyle(color: _kMuted, height: 1.4),
            ),
            if (_error != null) ...[
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFFFF5252).withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFFF5252).withValues(alpha: 0.4)),
                ),
                child: Row(children: [
                  const Icon(Icons.error_outline_rounded, color: Color(0xFFFF5252)),
                  const SizedBox(width: 10),
                  Expanded(child: Text(_error!)),
                ]),
              ),
            ],
            const SizedBox(height: 24),
            OutlinedButton.icon(
              key: const ValueKey('google-sign-in'),
              onPressed: _busy ? null : _google,
              icon: _busy
                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2))
                  : const Icon(Icons.g_mobiledata_rounded, size: 30),
              label: const Text('Войти через Google'),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(54),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                side: BorderSide(color: kAccent.withValues(alpha: 0.6)),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

// ================= Блок «Аккаунт Dark Knight» в профиле =================

class AccountSection extends StatefulWidget {
  final AuthService? auth; // для тестов
  final SyncService? sync;
  const AccountSection({super.key, this.auth, this.sync});

  @override
  State<AccountSection> createState() => _AccountSectionState();
}

class _AccountSectionState extends State<AccountSection> {
  late final AuthService _auth = widget.auth ?? AuthService.instance;
  late final SyncService _sync = widget.sync ?? SyncService.instance;
  bool _busy = false;

  void _snack(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  /// Выход: сначала пробуем отправить несохранённое (до 10 с), при остатке спрашиваем, затем чистим устройство.
  Future<void> _signOut() async {
    setState(() => _busy = true);
    try {
      final left = await _sync.flush(timeout: const Duration(seconds: 10));
      if (left > 0) {
        if (!mounted) return;
        final go = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Есть несохранённые данные'),
            content: const Text('Часть разборов не успела отправиться на сервер. Если выйти сейчас, они пропадут.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Остаться')),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                style: TextButton.styleFrom(foregroundColor: Colors.redAccent),
                child: const Text('Выйти, данные пропадут'),
              ),
            ],
          ),
        );
        if (go != true) return;
      }
      await _auth.signOut();
      await clearLocalAccountData(analyses: true, training: false);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    var alsoLocal = true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Удалить аккаунт?'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text(
                'Аккаунт Dark Knight и все данные на сервере будут удалены без возможности восстановления. '
                'Для подтверждения нужно будет ещё раз войти через Google.'),
            const SizedBox(height: 8),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: alsoLocal,
              onChanged: (v) => setLocal(() => alsoLocal = v ?? true),
              title: const Text('Удалить и данные на этом устройстве (разборы и тренировки)'),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: TextButton.styleFrom(foregroundColor: Colors.redAccent),
              child: const Text('Удалить'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final deleted = await _auth.deleteAccount();
      if (!deleted) {
        _snack('Удаление отменено: вход через Google не подтверждён.');
        return;
      }
      // как выбрал человек: оставить данные на устройстве или убрать вместе с аккаунтом
      if (alsoLocal) await clearLocalAccountData(analyses: true, training: true);
      if (!alsoLocal) {
        // данные остались на устройстве: удалённый пользователь больше не владелец, они становятся ничьими
        // и при следующем входе (даже под другим id) загрузятся в новый аккаунт, а не сотрутся
        await SyncService.instance.forgetLocalOwner();
        _snack('Аккаунт удалён. Данные на этом устройстве сохранены.');
      }
    } on AuthFailure catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _label(SyncStatus s) => switch (s) {
        SyncStatus.syncing => 'Синхронизация…',
        SyncStatus.synced => 'Синхронизировано',
        SyncStatus.failed => 'Не удалось синхронизировать, повторим позже',
        SyncStatus.off => 'Синхронизация выключена',
      };

  @override
  Widget build(BuildContext context) {
    if (!_auth.available || !_auth.isSignedIn) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Text('Аккаунт Dark Knight', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
      const SizedBox(height: 4),
      Text(_auth.email ?? 'Вы вошли', style: const TextStyle(color: _kMuted)),
      const SizedBox(height: 4),
      ValueListenableBuilder<SyncStatus>(
        valueListenable: _sync.status,
        builder: (_, s, __) => Row(children: [
          Icon(
            switch (s) {
              SyncStatus.synced => Icons.cloud_done_outlined,
              SyncStatus.syncing => Icons.cloud_sync_outlined,
              SyncStatus.failed => Icons.cloud_off_outlined,
              SyncStatus.off => Icons.cloud_outlined,
            },
            size: 16,
            color: s == SyncStatus.failed ? Colors.amberAccent : _kMuted,
          ),
          const SizedBox(width: 6),
          Expanded(child: Text(_label(s), style: const TextStyle(color: _kMuted, fontSize: 12))),
        ]),
      ),
      const SizedBox(height: 10),
      Wrap(spacing: 10, runSpacing: 10, children: [
        OutlinedButton.icon(
          onPressed: _busy ? null : _signOut,
          icon: const Icon(Icons.logout_rounded, size: 18),
          label: const Text('Выйти'),
        ),
        TextButton.icon(
          onPressed: _busy ? null : _delete,
          style: TextButton.styleFrom(foregroundColor: Colors.redAccent),
          icon: const Icon(Icons.delete_outline_rounded, size: 18),
          label: const Text('Удалить аккаунт'),
        ),
      ]),
    ]);
  }
}

/// Очищает данные предыдущего пользователя на устройстве: результаты разборов и шахматный ник
/// (чтобы следующий человек их не увидел); при [training] ещё и тренировки. В облаке данные остаются.
Future<void> clearLocalAccountData({required bool analyses, required bool training}) async {
  if (analyses) {
    await AnalysisStore.instance.clearAll();
    await ProfileStore.clear();
    await SyncService.instance.forgetLocalOwner();
  }
  if (training) await TrainingStore.instance.clearAll();
}
