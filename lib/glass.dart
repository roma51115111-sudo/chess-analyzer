import 'dart:ui';

import 'package:flutter/material.dart';

// Общие «стеклянные» элементы для главного экрана, истории и достижений.

const kGlassMuted = Color(0xFF9AA8BD);
const kWinColor = Color(0xFF4A9BFF);
const kLossColor = Color(0xFFE57373);
const kDrawColor = Color(0xFF90A4AE);

/// Фон: тёмный градиент и два мягких световых пятна (даёт эффект «жидкого стекла»).
class GlassBackground extends StatelessWidget {
  final Widget child;
  final double maxWidth;
  const GlassBackground({super.key, required this.child, this.maxWidth = 1100});

  @override
  Widget build(BuildContext context) {
    // Внутри оболочки с навигацией фон уже нарисован, страница только центрирует контент.
    if (GlassHost.isHosted(context)) {
      return Center(child: ConstrainedBox(constraints: BoxConstraints(maxWidth: maxWidth), child: child));
    }
    return _paint();
  }

  Widget _paint() => Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF0F1B33), Color(0xFF04070D)],
          ),
        ),
        child: Stack(children: [
          const Positioned(top: -120, left: -100, child: _Glow(Color(0xFF4A9BFF), 360)),
          const Positioned(bottom: -140, right: -120, child: _Glow(Color(0xFF1E5FD0), 380)),
          SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxWidth),
                child: child,
              ),
            ),
          ),
        ]),
      );
}

/// Ставится в оболочке приложения: страницы внутри неё не рисуют свой фон.
class GlassHost extends InheritedWidget {
  const GlassHost({super.key, required super.child});

  static bool isHosted(BuildContext context) =>
      context.getInheritedWidgetOfExactType<GlassHost>() != null;

  @override
  bool updateShouldNotify(GlassHost oldWidget) => false;
}

class _Glow extends StatelessWidget {
  final Color color;
  final double size;
  const _Glow(this.color, this.size);

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(colors: [color.withOpacity(0.22), color.withOpacity(0)]),
          ),
        ),
      );
}

/// Полупрозрачная карточка с размытием фона.
/// Для длинных списков ставьте blur: false, чтобы не нагружать видеокарту.
class GlassCard extends StatelessWidget {
  final Widget child;
  final EdgeInsets padding;
  final VoidCallback? onTap;
  final Color? tint;
  final bool blur;
  final double radius;

  const GlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(18),
    this.onTap,
    this.tint,
    this.blur = true,
    this.radius = 24,
  });

  @override
  Widget build(BuildContext context) {
    final br = BorderRadius.circular(radius);
    final base = tint ?? Colors.white;
    final body = Padding(padding: padding, child: child);
    final inner = onTap == null
        ? body
        : Material(
            color: Colors.transparent,
            child: InkWell(borderRadius: br, onTap: onTap, child: body),
          );
    Widget card = Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [base.withOpacity(0.12), base.withOpacity(0.035)],
        ),
        borderRadius: br,
        border: Border.all(color: Colors.white.withOpacity(0.13)),
      ),
      child: inner,
    );
    card = ClipRRect(
      borderRadius: br,
      child: blur ? BackdropFilter(filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16), child: card) : card,
    );
    return card;
  }
}

/// Плавное появление снизу. Чем больше index, тем дольше «долетает» блок.
class FadeSlideIn extends StatelessWidget {
  final int index;
  final Widget child;
  const FadeSlideIn({super.key, this.index = 0, required this.child});

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: Duration(milliseconds: 380 + index * 90),
        curve: Curves.easeOutCubic,
        builder: (_, v, c) => Opacity(
          opacity: v,
          child: Transform.translate(offset: Offset(0, (1 - v) * 22), child: c),
        ),
        child: child,
      );
}

class SectionHeader extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  const SectionHeader({super.key, required this.icon, required this.title, this.subtitle, this.trailing});

  @override
  Widget build(BuildContext context) => Row(children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            color: kWinColor.withOpacity(0.16),
            border: Border.all(color: kWinColor.withOpacity(0.3)),
          ),
          child: Icon(icon, size: 20, color: const Color(0xFF8EC5FF)),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            if (subtitle != null)
              Text(subtitle!, style: const TextStyle(color: kGlassMuted, fontSize: 12)),
          ]),
        ),
        if (trailing != null) trailing!,
      ]);
}

/// Тонкая полоска прогресса с анимацией.
class AnimatedBar extends StatelessWidget {
  final double value; // 0..1
  final Color color;
  final double height;
  const AnimatedBar({super.key, required this.value, required this.color, this.height = 8});

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: value.clamp(0.0, 1.0)),
        duration: const Duration(milliseconds: 700),
        curve: Curves.easeOutCubic,
        builder: (_, v, __) => ClipRRect(
          borderRadius: BorderRadius.circular(height),
          child: LinearProgressIndicator(
            value: v,
            minHeight: height,
            backgroundColor: Colors.white.withOpacity(0.08),
            valueColor: AlwaysStoppedAnimation(color),
          ),
        ),
      );
}

String fmtDate(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}';
