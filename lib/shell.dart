import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';

import 'auth_screen.dart' show AccountSection;
import 'auth_service.dart' show AuthService;
import 'dashboard.dart' show HomeScreen;
import 'glass.dart';
import 'link_screen.dart' show LinkedAccountsBlock;
import 'history.dart' show HistoryScreen;
import 'content_screen.dart' show ContentScreen;
import 'entitlement.dart';
import 'game_source.dart';
import 'player_level.dart';
import 'settings_screen.dart' show SettingsScreen;
import 'openings_screen.dart' show OpeningsScreen;
import 'training_screen.dart' show TrainingScreen;
import 'scout_screen.dart' show ScoutScreen;
import 'time_screen.dart' show TimeProfileScreen;
import 'weakness_screen.dart' show WeaknessScreen;

// ================= Оболочка приложения: меню разделов (вверху на ПК, внизу на телефоне) =================

class _NavItem {
  final String label;
  final IconData icon;
  const _NavItem(this.label, this.icon);
}

const _items = [
  _NavItem('Главная', Icons.home_rounded), // 0
  _NavItem('Партии', Icons.history_rounded), // 1
  _NavItem('Тренировка', Icons.fitness_center_rounded), // 2
  _NavItem('Дебюты', Icons.menu_book_rounded), // 3
  _NavItem('Контент', Icons.movie_creation_rounded), // 4
  _NavItem('Профиль', Icons.person_rounded), // 5
  _NavItem('Слабости', Icons.troubleshoot_rounded), // 6 (в конец, чтобы не сдвигать индексы 0–5)
  _NavItem('Время', Icons.timer_rounded), // 7
  _NavItem('Соперник', Icons.travel_explore_rounded), // 8
];

/// Какие разделы дублируются в нижней панели (три основных).
const _bottomItems = [0, 1, 2];

/// Разделы, которые открываются через кнопку «Ещё» (всё, чего нет в трёх основных).
const _moreItems = [3, 4, 5, 6, 7, 8];

/// Кнопка «Ещё» в узком верхнем меню (отдельного раздела с индексом у неё нет).
const _moreNavItem = _NavItem('Ещё', Icons.apps_rounded);

/// Ширина экрана, меньше которой включается телефонный вид (4 кнопки + «Ещё», закреплены внизу).
const _kNarrowWidth = 760.0;

const _kNavLight = Color(0xFFDCEBFF);

class AppShell extends StatefulWidget {
  final String user;
  final VoidCallback onSwitchAccount;
  const AppShell({super.key, required this.user, required this.onSwitchAccount});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  int _index = 0;
  // Страницы создаются при первом открытии и дальше живут, сохраняя своё состояние.
  final _visited = <int>{0};

  void _select(int i) {
    if (i == _index) return;
    setState(() {
      _index = i;
      _visited.add(i);
    });
  }

  Widget _page(int i) {
    if (!_visited.contains(i)) return const SizedBox.shrink();
    switch (i) {
      case 0:
        return HomeScreen(user: widget.user, onNavigate: _select);
      case 1:
        return HistoryScreen(
          user: widget.user,
          initialGames: const [],
          initialMonths: 3,
          embedded: true,
        );
      case 2:
        return TrainingScreen(onGoHome: () => _select(0));
      case 3:
        return OpeningsScreen(user: widget.user);
      case 4:
        return ContentScreen(user: widget.user);
      case 6:
        return WeaknessScreen(user: widget.user);
      case 7:
        return TimeProfileScreen(user: widget.user);
      case 8:
        return ScoutScreen(user: widget.user);
      default:
        return HistoryScreen(
          user: widget.user,
          initialGames: const [],
          initialMonths: 12,
          initialTab: 1,
          embedded: true,
          header: _AccountCard(user: widget.user, onSwitch: widget.onSwitchAccount),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: GlassBackground(
        maxWidth: double.infinity,
        child: GlassHost(
          child: LayoutBuilder(builder: (context, c) {
            final narrow = c.maxWidth < _kNarrowWidth;
            return Column(children: [
              // Логотип только на главной. Слот есть всегда, чтобы страницы не пересоздавались.
              _HomeLogo(show: _index == 0, maxWidth: c.maxWidth, maxHeight: c.maxHeight),
              // Широкий экран: меню вверху. Телефон: меню закреплено внизу (см. ниже).
              if (!narrow) GlassTopNav(selected: _index, onSelect: _select),
              Expanded(
                key: const ValueKey('shell-pages'),
                child: IndexedStack(
                  index: _index,
                  children: [for (var i = 0; i < _items.length; i++) _page(i)],
                ),
              ),
              if (narrow)
                // Отступ снизу, чтобы меню не оказалось под жестовой полосой Android/iOS.
                Padding(
                  padding: EdgeInsets.only(bottom: MediaQuery.viewPaddingOf(context).bottom),
                  child: GlassTopNav(selected: _index, onSelect: _select, atBottom: true),
                )
              else
                GlassBottomNav(selected: _index, onSelect: _select),
            ]);
          }),
        ),
      ),
    );
  }
}

// ================= Логотип (только на главной) =================

class _HomeLogo extends StatelessWidget {
  final bool show;
  final double maxWidth;
  final double maxHeight;
  const _HomeLogo({required this.show, required this.maxWidth, required this.maxHeight});

  @override
  Widget build(BuildContext context) {
    if (!show) return const SizedBox.shrink();
    // 75% ширины экрана, но не больше 420; по высоте не больше ~22% (для альбомной ориентации).
    final w = math.min(maxWidth * 0.75, 420.0);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight * 0.22),
          child: Image.asset(
            'assets/logo.png',
            width: w,
            fit: BoxFit.contain,
            filterQuality: FilterQuality.high,
            semanticLabel: 'Dark Knight Chess',
            errorBuilder: (_, __, ___) => const SizedBox.shrink(),
          ),
        ),
      ),
    );
  }
}

// ================= Верхнее меню =================

/// Стеклянная панель разделов. На широком экране стоит вверху на всю ширину.
/// На узком (телефон, < 760) закреплена внизу: четыре кнопки равной ширины
/// «Главная», «Партии», «Тренировка», «Ещё» (остальные разделы открываются в панели «Ещё»).
class GlassTopNav extends StatelessWidget {
  final int selected;
  final ValueChanged<int> onSelect;

  /// true: панель стоит у нижнего края (телефон), отступы зеркальны верхнему варианту.
  final bool atBottom;
  const GlassTopNav({super.key, required this.selected, required this.onSelect, this.atBottom = false});

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, outer) => Padding(
          padding: atBottom ? const EdgeInsets.fromLTRB(12, 4, 12, 8) : const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: GlassCard(
            radius: 20,
            padding: const EdgeInsets.all(5),
            child: outer.maxWidth < _kNarrowWidth ? _narrow(context) : _regular(),
          ),
        ),
      );

  Widget _narrow(BuildContext context) {
    final moreSelected = _moreItems.contains(selected);
    // Крупный системный шрифт не раздувает кнопки больше чем на 30%.
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: Row(children: [
        for (final i in _bottomItems)
          Expanded(
            child: _CompactNavButton(item: _items[i], selected: selected == i, onTap: () => onSelect(i)),
          ),
        Expanded(
          child: _CompactNavButton(
            item: _moreNavItem,
            selected: moreSelected,
            onTap: () => _showMoreSheet(context, selected, onSelect),
          ),
        ),
      ]),
    );
  }

  Widget _regular() => LayoutBuilder(builder: (context, c) {
            final wide = c.maxWidth >= 760;
            final buttons = [
              for (var i = 0; i < _items.length; i++)
                _TopButton(item: _items[i], selected: selected == i, onTap: () => onSelect(i)),
            ];
            if (wide) {
              return Row(children: [for (final b in buttons) Expanded(child: b)]);
            }
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: buttons),
            );
          });
}

class _TopButton extends StatelessWidget {
  final _NavItem item;
  final bool selected;
  final VoidCallback onTap;
  const _TopButton({required this.item, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) => MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            margin: const EdgeInsets.symmetric(horizontal: 2),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(15),
              gradient: selected
                  ? LinearGradient(colors: [
                      const Color(0xFF8EC5FF).withOpacity(0.24),
                      const Color(0xFF4A97F5).withOpacity(0.10),
                    ])
                  : null,
              border: Border.all(
                  color: selected ? const Color(0xFF8EC5FF).withOpacity(0.30) : Colors.transparent),
            ),
            child: Center(
              widthFactor: 1,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(item.icon, size: 18, color: selected ? const Color(0xFF8EC5FF) : Colors.white54),
                const SizedBox(width: 8),
                Flexible(
                    child: Text(item.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: selected ? _kNavLight : Colors.white54))),
              ]),
            ),
          ),
        ),
      );
}

// ================= Узкая верхняя панель: кнопка «значок над подписью» =================

class _CompactNavButton extends StatelessWidget {
  final _NavItem item;
  final bool selected;
  final VoidCallback onTap;
  const _CompactNavButton({required this.item, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) => MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            margin: const EdgeInsets.symmetric(horizontal: 2),
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(15),
              gradient: selected
                  ? LinearGradient(colors: [
                      const Color(0xFF8EC5FF).withOpacity(0.24),
                      const Color(0xFF4A97F5).withOpacity(0.10),
                    ])
                  : null,
              border: Border.all(
                  color: selected ? const Color(0xFF8EC5FF).withOpacity(0.30) : Colors.transparent),
            ),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(item.icon, size: 22, color: selected ? const Color(0xFF8EC5FF) : Colors.white54),
              const SizedBox(height: 3),
              // FittedBox: если подпись не помещается по ширине, она чуть уменьшается, а не переполняет.
              SizedBox(
                width: double.infinity,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(item.label,
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          color: selected ? _kNavLight : Colors.white54)),
                ),
              ),
            ]),
          ),
        ),
      );
}

// ================= «Ещё»: нижняя панель с остальными разделами =================

Future<void> _showMoreSheet(BuildContext context, int selected, ValueChanged<int> onSelect) =>
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black54,
      elevation: 0,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (sheetContext) => _MoreSheet(
        selected: selected,
        onPick: (i) {
          Navigator.of(sheetContext).pop();
          onSelect(i);
        },
      ),
    );

class _MoreSheet extends StatelessWidget {
  final int selected;
  final ValueChanged<int> onPick;
  const _MoreSheet({required this.selected, required this.onPick});

  @override
  Widget build(BuildContext context) {
    // Отступ под жестовую полосу / вырез снизу (useSafeArea учитывает только верх и бока).
    final bottom = MediaQuery.viewPaddingOf(context).bottom;
    const perRow = 3;
    final rows = <Widget>[];
    for (var start = 0; start < _moreItems.length; start += perRow) {
      final chunk = _moreItems.skip(start).take(perRow).toList();
      if (rows.isNotEmpty) rows.add(const SizedBox(height: 8));
      rows.add(Row(children: [
        for (var k = 0; k < perRow; k++) ...[
          if (k > 0) const SizedBox(width: 8),
          Expanded(
            child: k < chunk.length
                ? _MoreTile(item: _items[chunk[k]], selected: selected == chunk[k], onTap: () => onPick(chunk[k]))
                : const SizedBox.shrink(),
          ),
        ],
      ]));
    }
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: Padding(
        padding: EdgeInsets.fromLTRB(12, 0, 12, 10 + bottom),
        child: GlassCard(
          radius: 26,
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 14),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: 14),
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
              ...rows,
            ]),
          ),
        ),
      ),
    );
  }
}

class _MoreTile extends StatelessWidget {
  final _NavItem item;
  final bool selected;
  final VoidCallback onTap;
  const _MoreTile({required this.item, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) => MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 16),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              color: selected ? null : Colors.white.withOpacity(0.04),
              gradient: selected
                  ? LinearGradient(colors: [
                      const Color(0xFF8EC5FF).withOpacity(0.24),
                      const Color(0xFF4A97F5).withOpacity(0.10),
                    ])
                  : null,
              border: Border.all(
                  color: selected ? const Color(0xFF8EC5FF).withOpacity(0.30) : Colors.white.withOpacity(0.10)),
            ),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(item.icon, size: 32, color: selected ? const Color(0xFF8EC5FF) : Colors.white70),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(item.label,
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: selected ? _kNavLight : Colors.white70)),
                ),
              ),
            ]),
          ),
        ),
      );
}

// ================= Нижняя панель (три основных раздела) =================

class GlassBottomNav extends StatelessWidget {
  final int selected;
  final ValueChanged<int> onSelect;
  const GlassBottomNav({super.key, required this.selected, required this.onSelect});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: GlassCard(
              radius: 22,
              padding: const EdgeInsets.all(5),
              child: Row(children: [
                for (final i in _bottomItems)
                  Expanded(
                    child: _BottomButton(item: _items[i], selected: selected == i, onTap: () => onSelect(i)),
                  ),
              ]),
            ),
          ),
        ),
      );
}

class _BottomButton extends StatelessWidget {
  final _NavItem item;
  final bool selected;
  final VoidCallback onTap;
  const _BottomButton({required this.item, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) => MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            margin: const EdgeInsets.symmetric(horizontal: 2),
            padding: const EdgeInsets.symmetric(vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(17),
              gradient: selected
                  ? LinearGradient(colors: [
                      const Color(0xFF8EC5FF).withOpacity(0.24),
                      const Color(0xFF4A97F5).withOpacity(0.10),
                    ])
                  : null,
              border: Border.all(
                  color: selected ? const Color(0xFF8EC5FF).withOpacity(0.30) : Colors.transparent),
            ),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(item.icon, size: 22, color: selected ? const Color(0xFF8EC5FF) : Colors.white54),
              const SizedBox(height: 3),
              Text(item.label,
                  maxLines: 1,
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: selected ? _kNavLight : Colors.white54)),
            ]),
          ),
        ),
      );
}

// ================= Профиль: настройки аккаунта =================

class _AccountCard extends StatelessWidget {
  final String user;
  final VoidCallback onSwitch;
  const _AccountCard({required this.user, required this.onSwitch});

  @override
  Widget build(BuildContext context) => GlassCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SectionHeader(
            icon: Icons.manage_accounts_rounded,
            title: 'Аккаунт',
            subtitle: '@${Account.parse(user).name} на ${Account.parse(user).siteLabel}',
          ),
          const SizedBox(height: 14),
          Wrap(spacing: 10, runSpacing: 10, children: [
            // со входом ники берутся только из привязок на сервере (блок ниже), ручной смены нет
            if (!AuthService.instance.available)
              OutlinedButton.icon(
                onPressed: onSwitch,
                icon: const Icon(Icons.logout_rounded, size: 18),
                label: const Text('Сменить шахматный ник'),
              ),
            OutlinedButton.icon(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const SettingsScreen()),
              ),
              icon: const Icon(Icons.tune_rounded, size: 18),
              label: const Text('Настройки'),
            ),
          ]),
          if (AuthService.instance.available) ...[
            const SizedBox(height: 14),
            const LinkedAccountsBlock(),
            const SizedBox(height: 14),
            const AccountSection(),
          ],
          const SizedBox(height: 14),
          const _LevelPicker(),
          if (kDebugMode) const _DebugProSwitch(),
        ]),
      );
}

/// Переключатель Pro для отладки (только в debug-сборке). Настоящая оплата подключается
/// подменой [proAccess] в entitlement.dart.
class _DebugProSwitch extends StatelessWidget {
  const _DebugProSwitch();

  @override
  Widget build(BuildContext context) {
    final access = proAccess;
    if (access is! DebugProAccess) return const SizedBox.shrink();
    return StreamBuilder<bool>(
      stream: access.changes,
      initialData: access.isPro,
      builder: (context, snap) => SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Pro (отладка)'),
        subtitle: const Text('Открывает платные функции без оплаты'),
        value: snap.data ?? access.isPro,
        onChanged: access.set,
      ),
    );
  }
}

/// Подробность разбора: автоматически по рейтингу или вручную.
class _LevelPicker extends StatefulWidget {
  const _LevelPicker();

  @override
  State<_LevelPicker> createState() => _LevelPickerState();
}

class _LevelPickerState extends State<_LevelPicker> {
  final _store = PlayerLevelStore.instance;

  @override
  void initState() {
    super.initState();
    _store.addListener(_changed);
    _store.load();
  }

  @override
  void dispose() {
    _store.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final r = _store.rating;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(
        'Подробность разбора: ${kLevelNameRu[_store.level]}'
        '${r == null ? '' : ' (рейтинг около $r)'}',
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 4),
      const Text(
        'Новичку показываем простые объяснения, продвинутому — линию движка и числа.',
        style: TextStyle(color: kGlassMuted, fontSize: 12),
      ),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 6, children: [
        ChoiceChip(label: const Text('Авто'), selected: _store.manual == null, onSelected: (_) => _store.setManual(null)),
        for (final l in PlayerLevel.values)
          ChoiceChip(
            label: Text(kLevelNameRu[l]!),
            selected: _store.manual == l,
            onSelected: (_) => _store.setManual(l),
          ),
      ]),
    ]);
  }
}
