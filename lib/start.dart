import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'auth_service.dart' show AuthService;
import 'chesscom_api.dart';
import 'game_source.dart';
import 'link_screen.dart' show LinkScreen;
import 'links_service.dart' show LinksService;
import 'shell.dart' show AppShell;
import 'main.dart' show api;

// ================= Дизайн =================

const kAccent = Color(0xFF4A9BFF); // основной синий акцент
const _kBgTop = Color(0xFF0F1B33);
const _kBgBottom = Color(0xFF04070D);
const _kSurface = Color(0x14FFFFFF);
const _kSurfaceStrong = Color(0x1FFFFFFF);
const _kBorder = Color(0x26FFFFFF);
const _kMuted = Color(0xFF9AA8BD);

ThemeData buildAppTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: kAccent,
    brightness: Brightness.dark,
  );
  final radius = BorderRadius.circular(14);
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: _kBgBottom,
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: _kSurface,
      border: OutlineInputBorder(borderRadius: radius, borderSide: BorderSide.none),
      enabledBorder: OutlineInputBorder(borderRadius: radius, borderSide: const BorderSide(color: _kBorder)),
      focusedBorder: OutlineInputBorder(borderRadius: radius, borderSide: const BorderSide(color: kAccent, width: 1.6)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: kAccent,
        foregroundColor: const Color(0xFF06122B),
        minimumSize: const Size.fromHeight(54),
        shape: RoundedRectangleBorder(borderRadius: radius),
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
      ),
    ),
  );
}

class GradientBackground extends StatelessWidget {
  final Widget child;
  const GradientBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) => Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [_kBgTop, _kBgBottom],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: child,
            ),
          ),
        ),
      );
}

// ================= Хранение аккаунта =================

class ProfileStore {
  static const _key = 'chesscom_username';

  static Future<String?> load() async =>
      (await SharedPreferences.getInstance()).getString(_key);

  static Future<void> save(String username) async =>
      (await SharedPreferences.getInstance()).setString(_key, username);

  static Future<void> clear() async =>
      (await SharedPreferences.getInstance()).remove(_key);
}

String friendlyError(Object e) {
  if (e is SocketException || e is http.ClientException) {
    return 'Нет соединения с сервером партий. Проверьте интернет';
  }
  return e.toString().replaceFirst('Exception: ', '');
}

// ================= Корневой экран: регистрация или главная =================

class AppRoot extends StatefulWidget {
  final AuthService? auth; // для тестов
  final LinksService? links; // для тестов

  /// Для тестов: что показать вместо AppShell для активного аккаунта.
  final Widget Function(Account active)? shellBuilder;
  const AppRoot({super.key, this.auth, this.links, this.shellBuilder});
  @override
  State<AppRoot> createState() => _AppRootState();
}

class _AppRootState extends State<AppRoot> {
  String? _user;
  bool _ready = false;

  /// Вход в аккаунт включён: ники берутся только из привязок на сервере (после LinkGate).
  /// Иначе (Windows, сборка без ключей) всё как раньше: ник вводится вручную и лежит в ProfileStore.
  late final bool _linked = (widget.auth ?? AuthService.instance).available;
  late final LinksService _links = widget.links ?? LinksService.instance;

  @override
  void initState() {
    super.initState();
    if (_linked) return; // старое значение chesscom_username не читаем и не переносим
    ProfileStore.load().then((u) {
      if (mounted) setState(() {
        _user = u;
        _ready = true;
      });
    });
  }

  Future<void> _register(String username) async {
    await ProfileStore.save(username);
    if (mounted) setState(() => _user = username);
  }

  Future<void> _logout() async {
    await ProfileStore.clear();
    if (mounted) setState(() => _user = null);
  }

  Widget _buildLinked() => ListenableBuilder(
        listenable: _links,
        builder: (context, _) {
          final a = _links.active;
          if (a == null) return const Scaffold(body: Center(child: CircularProgressIndicator()));
          return widget.shellBuilder?.call(a) ??
              AppShell(
                key: ValueKey(a.stored),
                user: a.stored,
                onSwitchAccount: () => LinkScreen.open(context, links: widget.links),
              );
        },
      );

  @override
  Widget build(BuildContext context) {
    if (_linked) return _buildLinked();
    if (!_ready) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 300),
      child: _user == null
          ? WelcomeScreen(key: const ValueKey('welcome'), onRegistered: _register)
          : AppShell(key: ValueKey(_user), user: _user!, onSwitchAccount: _logout),
    );
  }
}

// ================= Регистрация =================

class WelcomeScreen extends StatefulWidget {
  final Future<void> Function(String username) onRegistered;
  const WelcomeScreen({super.key, required this.onRegistered});
  @override
  State<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends State<WelcomeScreen> {
  final _ctrl = TextEditingController();
  PlayerProfile? _profile;
  GameSource _source = GameSource.chesscom;
  bool _loading = false;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _find() async {
    final name = _ctrl.text.trim();
    if (name.isEmpty || _loading) return;
    setState(() {
      _loading = true;
      _error = null;
      _profile = null;
    });
    try {
      final p = await api.fetchProfile(Account(_source, name).stored);
      if (mounted) setState(() => _profile = p);
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _confirm() async {
    setState(() => _saving = true);
    await widget.onRegistered(Account(_source, _profile!.username).stored);
    if (mounted) setState(() => _saving = false);
  }

  @override
  Widget build(BuildContext context) {
    final p = _profile;
    return Scaffold(
      body: GradientBackground(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const _Logo(),
            const SizedBox(height: 28),
            const Text(
              'Chess Analyzer',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 30, fontWeight: FontWeight.w800, letterSpacing: -0.5),
            ),
            const SizedBox(height: 8),
            const Text(
              'Разбор ваших партий с chess.com и lichess.org движком Stockfish: ошибки, зевки и лучшие ходы.',
              textAlign: TextAlign.center,
              style: TextStyle(color: _kMuted, fontSize: 15, height: 1.4),
            ),
            const SizedBox(height: 32),
            const Text('Создайте профиль', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            const Text(
              'Выберите сайт и введите свой ник, мы найдём ваш аккаунт.',
              style: TextStyle(color: _kMuted),
            ),
            const SizedBox(height: 16),
            SegmentedButton<GameSource>(
              segments: const [
                ButtonSegment(value: GameSource.chesscom, label: Text('chess.com')),
                ButtonSegment(value: GameSource.lichess, label: Text('lichess.org')),
              ],
              selected: {_source},
              onSelectionChanged: _loading
                  ? null
                  : (s) => setState(() {
                        _source = s.first;
                        _profile = null;
                        _error = null;
                      }),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _ctrl,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: _source == GameSource.lichess ? 'Ник на lichess.org' : 'Ник на chess.com',
                prefixIcon: const Icon(Icons.person_outline_rounded),
                suffixIcon: _loading
                    ? const Padding(
                        padding: EdgeInsets.all(14),
                        child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                      )
                    : IconButton(icon: const Icon(Icons.search_rounded), onPressed: _find),
              ),
              onChanged: (_) {
                if (_profile != null || _error != null) {
                  setState(() {
                    _profile = null;
                    _error = null;
                  });
                }
              },
              onSubmitted: (_) => _find(),
            ),
            if (_error != null) _ErrorBox(_error!),
            if (p != null) ...[
              const SizedBox(height: 20),
              ProfileCard(p),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _saving ? null : _confirm,
                icon: const Icon(Icons.check_rounded),
                label: const Text('Это мой аккаунт'),
              ),
            ] else ...[
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _loading ? null : _find,
                child: const Text('Найти аккаунт'),
              ),
            ],
          ]),
        ),
      ),
    );
  }
}

// ================= Карточка профиля =================

class ProfileCard extends StatelessWidget {
  final PlayerProfile p;
  const ProfileCard(this.p, {super.key});

  static const _modes = {
    'bullet': ('Пуля', Icons.bolt_rounded),
    'blitz': ('Блиц', Icons.local_fire_department_rounded),
    'rapid': ('Рапид', Icons.timer_rounded),
  };

  @override
  Widget build(BuildContext context) {
    final tiles = <Widget>[];
    for (final e in p.ratings.entries) {
      final meta = _modes[e.key];
      if (meta == null) continue;
      if (tiles.isNotEmpty) tiles.add(const SizedBox(width: 10));
      tiles.add(Expanded(child: _RatingTile(meta.$1, meta.$2, e.value)));
    }

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: _kSurface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: _kBorder),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          _Avatar(url: p.avatarUrl, name: p.displayName, size: 64),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Flexible(
                  child: Text(p.displayName,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                ),
                if (p.title != null) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFFB33430),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(p.title!, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                  ),
                ],
              ]),
              const SizedBox(height: 2),
              Text('@${p.username}', style: const TextStyle(color: _kMuted)),
              if (p.joined != null)
                Text('Играет с ${p.joined!.year}',
                    style: const TextStyle(color: _kMuted, fontSize: 12)),
            ]),
          ),
        ]),
        if (tiles.isNotEmpty) ...[
          const SizedBox(height: 16),
          Row(children: tiles),
        ],
      ]),
    );
  }
}

class _RatingTile extends StatelessWidget {
  final String label;
  final IconData icon;
  final RatingInfo info;
  const _RatingTile(this.label, this.icon, this.info);

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: _kSurface,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(children: [
          Icon(icon, size: 20, color: kAccent),
          const SizedBox(height: 4),
          Text('${info.rating}', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
          Text(label, style: const TextStyle(color: _kMuted, fontSize: 12)),
          Text('${info.games} игр', style: const TextStyle(color: _kMuted, fontSize: 11)),
        ]),
      );
}

class _Avatar extends StatelessWidget {
  final String? url;
  final String name;
  final double size;
  const _Avatar({required this.url, required this.name, required this.size});

  @override
  Widget build(BuildContext context) {
    final fallback = Container(
      color: _kSurfaceStrong,
      alignment: Alignment.center,
      child: Text(
        name.isEmpty ? '?' : name[0].toUpperCase(),
        style: TextStyle(fontSize: size * 0.45, fontWeight: FontWeight.w800, color: kAccent),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.28),
      child: SizedBox(
        width: size,
        height: size,
        child: url == null
            ? fallback
            : Image.network(url!, fit: BoxFit.cover, errorBuilder: (_, __, ___) => fallback),
      ),
    );
  }
}

// ================= Мелкие элементы =================

class _Logo extends StatelessWidget {
  final double size;
  const _Logo({this.size = 72});

  @override
  Widget build(BuildContext context) => Center(
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(size * 0.28),
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF4A9BFF), Color(0xFF1E5FD0)],
            ),
          ),
          child: Icon(Icons.analytics_rounded, size: size * 0.55, color: Colors.white),
        ),
      );
}

class _ErrorBox extends StatelessWidget {
  final String text;
  final Widget? action;
  const _ErrorBox(this.text, {this.action});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 16),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: const Color(0x26FF5252),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0x66FF5252)),
          ),
          child: Row(children: [
            const Icon(Icons.error_outline_rounded, color: Colors.redAccent),
            const SizedBox(width: 10),
            Expanded(child: Text(text)),
            if (action != null) action!,
          ]),
        ),
      );
}
