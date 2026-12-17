// lib/intro_animation.dart
//
// Две анимации из ролика «Dark Night Chess», перенесённые на Flutter без
// внешних зависимостей (только CustomPainter):
//
//   • IntroSplash    — заставка при запуске (~2.6 с): конь прыгает, слон берёт
//                      его, проявляется название. Пропускается кликом/клавишей.
//   • KnightThinking — индикатор анализа: только первая часть ролика
//                      («конь думает»), зациклена, без слона.
//
// Звук из HTML-версии не переносился, 3D-модели (GLB) тоже: фигуры нарисованы
// теми же векторными контурами, что в запасном SVG-варианте ролика.

import 'dart:math' as math;
import 'dart:ui' show FontFeature, ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Ставится в true после показа заставки: она идёт один раз за запуск процесса,
/// а не при каждом пересоздании окна/корневого виджета.
bool introShownThisLaunch = false;

// ===================== Палитра (как в ролике) =====================

const _bg = Color(0xFF050912);
const _lightSq = Color(0xFF30548A);
const _darkSq = Color(0xFF0D1D3A);
const _dotColor = Color(0x55CFE6FF);
const _hotColor = Color(0x9E6FAEFF);
const _pickColor = Color(0xD174BEFF);
const _lastColor = Color(0x616F97DA);
const _cyan = Color(0xFF4CD0FF);
const _muted = Color(0xFF91A5C9);

// ===================== Векторные контуры фигур (100×100) =====================

Path _svg(String d) {
  final path = Path();
  final tokens =
      RegExp(r'[A-Za-z]|-?\d*\.?\d+').allMatches(d).map((m) => m.group(0)!).toList();
  var i = 0;
  var cmd = 'M';
  var cx = 0.0, cy = 0.0;
  double n() => double.parse(tokens[i++]);
  bool isCmd(String s) => RegExp(r'^[A-Za-z]$').hasMatch(s);
  while (i < tokens.length) {
    if (isCmd(tokens[i])) cmd = tokens[i++];
    switch (cmd) {
      case 'M':
        cx = n();
        cy = n();
        path.moveTo(cx, cy);
        cmd = 'L';
        break;
      case 'L':
        cx = n();
        cy = n();
        path.lineTo(cx, cy);
        break;
      case 'H':
        cx = n();
        path.lineTo(cx, cy);
        break;
      case 'V':
        cy = n();
        path.lineTo(cx, cy);
        break;
      case 'Q':
        final x1 = n(), y1 = n();
        cx = n();
        cy = n();
        path.quadraticBezierTo(x1, y1, cx, cy);
        break;
      case 'C':
        final x1 = n(), y1 = n(), x2 = n(), y2 = n();
        cx = n();
        cy = n();
        path.cubicTo(x1, y1, x2, y2, cx, cy);
        break;
      case 'Z':
        path.close();
        break;
      default:
        i++; // неизвестная команда: пропускаем
    }
  }
  return path;
}

class _P {
  // конь
  static final kSide = _svg(
      'M22 86 Q24 81 31 80 L34 73 Q29 67 31 59 Q33 51 43 43 Q34 42 25 46 Q20 42 25 34 L38 20 L43 9 L54 19 Q70 25 75 43 Q79 58 70 72 L73 80 Q80 82 81 86 L78 91 L22 91 Z');
  static final kFace = _svg(
      'M43 13 L49 23 Q64 27 68 43 Q72 57 62 69 L66 81 L39 81 Q38 72 42 64 Q47 55 42 49 Q34 48 28 44 L40 31 Z');
  static final kMane =
      _svg('M28 43 Q38 39 48 43 Q53 46 55 53 Q45 50 39 55 Q34 59 34 68');
  static final kEar = _svg('M39 21 L43 9 L55 20 L50 27 Z');
  static final kHl1 = _svg('M26 43 Q34 40 43 43');
  static final kHl2 = _svg('M46 30 Q55 34 60 43');
  static final kNose = _svg('M32 57 Q39 62 47 59');
  static final kLine = _svg('M27 83 H73');
  static final kBase = _svg('M23 86 Q50 82 78 86 L80 91 Q50 96 20 91 Z');
  static final kBaseHl = _svg('M28 88 Q50 85 73 88');
  // слон
  static final bBody = _svg(
      'M50 10 C58 17 65 24 67 35 Q70 46 61 55 Q63 66 70 81 L77 85 L74 91 H26 L23 85 L30 81 Q37 66 39 55 Q30 46 33 35 Q35 22 50 10 Z');
  static final bInner = _svg(
      'M50 15 Q61 26 61 37 Q62 47 53 54 Q55 68 63 81 H38 Q46 66 47 54 Q37 46 40 35 Q42 23 50 15 Z');
  static final bSpine = _svg('M50 14 L50 51');
  static final bSlit = _svg('M42 31 L58 31');
  static final bSlit2 = _svg('M43 33 L57 33');
  static final bCollar = _svg('M35 61 Q50 67 65 61');
  static final bBase = _svg('M30 81 Q50 76 70 81 L77 86 Q50 93 23 86 Z');
  static final bBaseHl = _svg('M27 85 Q50 81 73 85');
  static final bBaseLo = _svg('M31 89 Q50 92 69 89');
}

enum _Piece { knight, bishop }

const _box = Rect.fromLTWH(0, 0, 100, 100);

Paint _stroke(Color color, double w) => Paint()
  ..style = PaintingStyle.stroke
  ..strokeWidth = w
  ..strokeJoin = StrokeJoin.round
  ..strokeCap = StrokeCap.round
  ..color = color;

Paint _grad(Alignment a, Alignment b, List<Color> colors, [List<double>? stops]) =>
    Paint()
      ..style = PaintingStyle.fill
      ..shader = LinearGradient(begin: a, end: b, colors: colors, stops: stops)
          .createShader(_box);

/// Рисует фигуру в клетке: center — центр клетки, s — размер клетки.
void _drawPiece(Canvas c, _Piece piece, Offset center, double s,
    {double alpha = 1, double scale = 1, double rot = 0, double glow = 0}) {
  if (alpha <= 0) return;
  c.save();
  c.translate(center.dx, center.dy);
  if (rot != 0) c.rotate(rot);
  c.scale(s * 0.84 * scale / 100);
  c.translate(-50, -50);
  if (alpha < 1) {
    c.saveLayer(const Rect.fromLTWH(-30, -30, 160, 160),
        Paint()..color = Color.fromRGBO(0, 0, 0, alpha));
  }

  if (piece == _Piece.knight) {
    c.drawPath(
        _P.kSide,
        _grad(Alignment.centerLeft, Alignment.centerRight,
            const [Color(0xFF6E8FBE), Color(0xFFF8FBFF), Color(0xFF9BB9E8)], const [0, .5, 1]));
    c.drawPath(_P.kSide, _stroke(const Color(0xFF263E68), 2.2));
    c.drawPath(
        _P.kFace,
        _grad(Alignment.topLeft, Alignment.bottomRight,
            const [Color(0xFFFFFFFF), Color(0xFFDCEAFF), Color(0xFF789ACB)], const [0, .48, 1]));
    c.drawPath(_P.kMane, _stroke(const Color(0xFF8AA9D7), 2.2));
    c.drawPath(_P.kEar, Paint()..color = const Color(0xFFFAFDFF));
    c.drawPath(_P.kEar, _stroke(const Color(0xFF7895C2), 1.5));
    c.drawPath(_P.kHl1, _stroke(const Color(0xCCFFFFFF), 2));
    c.drawPath(_P.kHl2, _stroke(const Color(0xA6FFFFFF), 2));
    c.drawCircle(const Offset(43, 32), 2.7, Paint()..color = const Color(0xFF071329));
    c.drawCircle(const Offset(42.3, 31.2), .8, Paint()..color = Colors.white);
    c.drawPath(_P.kNose, _stroke(const Color(0xFF6E8EBD), 1.7));
    c.drawPath(_P.kLine, _stroke(const Color(0xB3FFFFFF), 1.5));
    c.drawPath(
        _P.kBase,
        _grad(Alignment.topCenter, Alignment.bottomCenter,
            const [Color(0xFFF9FCFF), Color(0xFFA9C5ED), Color(0xFF496A9D)], const [0, .5, 1]));
    c.drawPath(_P.kBase, _stroke(const Color(0xFF263E68), 1.8));
    c.drawPath(_P.kBaseHl, _stroke(const Color(0xCCFFFFFF), 1.3));
  } else {
    if (glow > 0) {
      c.drawPath(
          _P.bBody,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 7
            ..color = const Color(0xFF50A0FF).withOpacity(.7 * glow)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7));
    }
    c.drawPath(
        _P.bBody,
        _grad(Alignment.topLeft, Alignment.bottomRight,
            const [Color(0xFF263D68), Color(0xFF0C1932), Color(0xFF030813)], const [0, .48, 1]));
    c.drawPath(
        _P.bBody,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5
          ..strokeJoin = StrokeJoin.round
          ..shader = const LinearGradient(
              colors: [Color(0xFF426DA9), Color(0xFFB9DCFF), Color(0xFF315789)],
              stops: [0, .5, 1]).createShader(_box));
    c.drawPath(_P.bInner, Paint()..color = const Color(0xE6172C4E));
    c.drawPath(_P.bSpine, _stroke(const Color(0xA69BCAFF), 1.8));
    c.drawPath(_P.bSlit, _stroke(const Color(0xFFC9E6FF), 2.2));
    c.drawPath(_P.bSlit2, _stroke(const Color(0xFF050D1C), 1));
    c.drawPath(_P.bCollar, _stroke(const Color(0xA66FA7E9), 1.5));
    c.drawPath(
        _P.bBase,
        _grad(Alignment.topCenter, Alignment.bottomCenter,
            const [Color(0xFF6F9EDB), Color(0xFF18345F), Color(0xFF050B18)], const [0, .35, 1]));
    c.drawPath(_P.bBase, _stroke(const Color(0xFF82BAFF), 1.8));
    c.drawPath(_P.bBaseHl, _stroke(const Color(0xCCD5EDFF), 1.4));
    c.drawPath(_P.bBaseLo, _stroke(const Color(0xFF4B80C0), 1.2));
  }

  if (alpha < 1) c.restore();
  c.restore();
}

// ===================== Общие функции сцены =====================

double _ease(double p) => p < .5 ? 2 * p * p : 1 - math.pow(-2 * p + 2, 2) / 2;
double _lerp(double a, double b, double t) => a + (b - a) * t;
bool _onB(int x, int y) => x >= 0 && x < 8 && y >= 0 && y < 8;

const _kD = [(1, 2), (2, 1), (2, -1), (1, -2), (-1, -2), (-2, -1), (-2, 1), (-1, 2)];

/// Центр клетки окна 5×5; x, y — смещение от центра окна в клетках (y вверх).
Offset _cellC(double s, double x, double y) =>
    Offset((2 + x) * s + s / 2, (2 - y) * s + s / 2);

/// Доска. (cx, cy) — абсолютные координаты центральной клетки окна (0..7).
void _drawBoard(Canvas c, double s, int cx, int cy,
    {Offset shift = Offset.zero,
    Map<(int, int), Color> fills = const {},
    Set<(int, int)> dots = const {}}) {
  final p = Paint();
  for (var dy = -4; dy <= 4; dy++) {
    for (var dx = -4; dx <= 4; dx++) {
      final ax = cx + dx, ay = cy + dy;
      if (!_onB(ax, ay)) continue;
      final r = Rect.fromLTWH((2 + dx) * s + shift.dx, (2 - dy) * s + shift.dy, s + .6, s + .6);
      c.drawRect(r, p..color = (ax + ay) % 2 == 1 ? _lightSq : _darkSq);
      final f = fills[(dx, dy)];
      if (f != null) c.drawRect(r, p..color = f);
      if (dots.contains((dx, dy))) {
        c.drawCircle(r.center, s * .14, p..color = _dotColor);
      }
    }
  }
}

void _drawArrow(Canvas c, double s, int dx, int dy) {
  const p1 = Offset(2.5, 2.5);
  final p2 = Offset(2.5 + dx, 2.5 - dy);
  final v = p2 - p1;
  final u = v / v.distance;
  final nrm = Offset(-u.dy, u.dx);
  const w = .07, hl = .32, hh = .21;
  final st = p1 + u * .3;
  final hb = p2 - u * hl;
  Offset pt(Offset o, double k) => (o + nrm * k) * s;
  final pts = [pt(st, w), pt(hb, w), pt(hb, hh), p2 * s, pt(hb, -hh), pt(hb, -w), pt(st, -w)];
  final path = Path()..moveTo(pts[0].dx, pts[0].dy);
  for (final q in pts.skip(1)) {
    path.lineTo(q.dx, q.dy);
  }
  path.close();
  c.drawPath(
      path,
      Paint()
        ..color = _cyan.withOpacity(.8)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5));
  c.drawPath(path, Paint()..color = _cyan.withOpacity(.92));
}

void _shadow(Canvas c, double s, Offset center, double alpha) {
  if (alpha <= 0) return;
  c.drawOval(
      Rect.fromCenter(center: center + Offset(0, s * .3), width: s * .58, height: s * .1),
      Paint()
        ..color = Color.fromRGBO(0, 0, 0, .55 * alpha)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2));
}

/// Конь в клетке rel (в клетках, y вверх). lift — высота прыжка 0..1.
void _knight(Canvas c, double s, Offset rel,
    {double lift = 0, double alpha = 1, double scale = 1, double rot = 0}) {
  final center = _cellC(s, rel.dx, rel.dy);
  _shadow(c, s, center, alpha * (1 - lift * .55));
  _drawPiece(c, _Piece.knight, center + Offset(0, -lift * .7 * s), s,
      alpha: alpha, scale: scale * (1 + lift * .3), rot: rot);
}

class _TS {
  final Set<(int, int)> dots;
  final (int, int)? hot;
  final bool pick;
  const _TS(this.dots, this.hot, this.pick);
}

/// Фаза «конь думает»: точки на клетках-кандидатах, мигание, выбор лучшего хода.
_TS _thinkState(double ms, int cx, int cy, (int, int) target,
    {required int flashes, required double flashMs, required double pickMs, required int seed}) {
  final cands = [
    for (final d in _kD)
      if (_onB(cx + d.$1, cy + d.$2)) d
  ];
  final shown = (ms / 22).floor().clamp(0, cands.length);
  final dots = <(int, int)>{...cands.take(shown)};
  (int, int)? hot;
  var pick = false;
  final tf = ms - 100;
  if (tf >= 0) {
    final i = (tf / flashMs).floor();
    if (i < flashes) {
      hot = i == flashes - 1 ? target : cands[(seed + i * 3) % cands.length];
    } else if (tf < flashes * flashMs + pickMs) {
      pick = true;
    }
  }
  return _TS(dots, hot, pick);
}

// ===================== Заставка =====================

// Таймлайн в миллисекундах.
const _introMs = 2400.0;
const _tJump = 620.0, _dJump = 300.0; // прыжок коня
const _tB0 = 920.0; // слон начинает разгон
const _tHit = 1210.0; // удар
const _tZ0 = 1300.0, _tZ1 = 1900.0; // наезд камеры на слона
const _title = 'Chess Analyzer';
const _slogan = 'КАЖДЫЙ ХОД — УДАР ИЗ ТЕМНОТЫ';

class IntroSplash extends StatefulWidget {
  final VoidCallback onFinished;
  final String title;
  final String slogan;
  const IntroSplash({
    super.key,
    required this.onFinished,
    this.title = _title,
    this.slogan = _slogan,
  });

  @override
  State<IntroSplash> createState() => _IntroSplashState();
}

class _IntroSplashState extends State<IntroSplash> with TickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final AnimationController _out;
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 2400))
      ..addStatusListener((s) {
        if (s == AnimationStatus.completed) _finish();
      })
      ..forward();
    _out = AnimationController(vsync: this, duration: const Duration(milliseconds: 250))
      ..addStatusListener((s) {
        if (s == AnimationStatus.completed) widget.onFinished();
      });
  }

  /// Пропуск (клик/клавиша) или естественный конец: плавное растворение.
  void _finish() {
    if (_leaving) return;
    _leaving = true;
    _out.forward();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _out.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent) {
          _finish();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _finish,
        child: Material(
          color: _bg,
          child: AnimatedBuilder(
            animation: Listenable.merge([_ctrl, _out]),
            builder: (context, _) {
              final ms = _ctrl.value * _introMs;
              return Opacity(
                opacity: 1 - _out.value,
                child: DecoratedBox(
                  decoration: const BoxDecoration(
                    gradient: RadialGradient(
                      center: Alignment(0, -.3),
                      radius: 1.1,
                      colors: [Color(0xFF14284B), Color(0xFF080F20), Color(0xFF03060D)],
                      stops: [0, .5, 1],
                    ),
                  ),
                  child: SafeArea(
                    child: LayoutBuilder(builder: (context, box) {
                      final b = math.min(math.min(box.maxWidth * .8, box.maxHeight * .42), 400.0);
                      return Stack(children: [
                        Center(
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            Opacity(
                              opacity: (ms / 120).clamp(0.0, 1.0),
                              child: Container(
                                width: b,
                                height: b,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(13),
                                  border: Border.all(color: const Color(0x4782B4FF)),
                                  boxShadow: const [
                                    BoxShadow(color: Color(0x94000000), blurRadius: 60, offset: Offset(0, 20)),
                                    BoxShadow(color: Color(0x1E1E69CD), blurRadius: 34),
                                  ],
                                ),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(12),
                                  child: CustomPaint(painter: _IntroPainter(ms)),
                                ),
                              ),
                            ),
                            const SizedBox(height: 26),
                            _TitleReveal(ms: ms, title: widget.title, slogan: widget.slogan),
                          ]),
                        ),
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 18,
                          child: Opacity(
                            opacity: (ms / 600).clamp(0.0, 1.0) * .55,
                            child: const Text('Нажмите, чтобы пропустить',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: _muted, fontSize: 11, letterSpacing: .6)),
                          ),
                        ),
                      ]);
                    }),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Название по буквам (проявление из размытия) + линия + слоган.
class _TitleReveal extends StatelessWidget {
  final double ms;
  final String title;
  final String slogan;
  const _TitleReveal({required this.ms, required this.title, required this.slogan});

  @override
  Widget build(BuildContext context) {
    final letters = <Widget>[];
    final chars = title.characters.toList();
    for (var i = 0; i < chars.length; i++) {
      final q = ((ms - (1380 + i * 45)) / 450).clamp(0.0, 1.0);
      Widget t = Transform.translate(
        offset: Offset(0, (1 - q) * 6),
        child: Text(
          chars[i] == ' ' ? '\u00A0' : chars[i],
          style: TextStyle(
            fontSize: 30,
            fontWeight: FontWeight.w700,
            letterSpacing: 3.2,
            color: const Color(0xFFEAF2FF),
            decoration: TextDecoration.none,
            shadows: [Shadow(color: _cyan.withOpacity(.55 * q), blurRadius: 22)],
          ),
        ),
      );
      if (q < 1) {
        t = ImageFiltered(
            imageFilter: ImageFilter.blur(sigmaX: (1 - q) * 8, sigmaY: (1 - q) * 8), child: t);
      }
      letters.add(Opacity(opacity: q, child: t));
    }
    final lineP = ((ms - 1750) / 500).clamp(0.0, 1.0);
    final sloganP = ((ms - 1900) / 500).clamp(0.0, 1.0);
    return Column(mainAxisSize: MainAxisSize.min, children: [
      FittedBox(fit: BoxFit.scaleDown, child: Row(mainAxisSize: MainAxisSize.min, children: letters)),
      const SizedBox(height: 10),
      Container(
        height: 2,
        width: 220 * lineP,
        decoration: const BoxDecoration(
          gradient: LinearGradient(colors: [Colors.transparent, _cyan, Colors.transparent]),
        ),
      ),
      const SizedBox(height: 10),
      Opacity(
        opacity: sloganP,
        child: Text(slogan,
            style: const TextStyle(
                color: _muted, fontSize: 11, letterSpacing: 2.2, decoration: TextDecoration.none)),
      ),
    ]);
  }
}

class _IntroPainter extends CustomPainter {
  final double ms;
  _IntroPainter(this.ms);

  // Искры: фиксированные углы/скорости, чтобы кадры были воспроизводимы.
  static final _sparks = () {
    final r = math.Random(7);
    return List.generate(14, (_) => (r.nextDouble() * 6.28, 1 + r.nextDouble() * 2.2, r.nextDouble() * 360));
  }();

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 5;
    final tc = _cellC(s, 1, 2); // клетка, куда прыгает конь и где его берут

    // ---- состояние коня ----
    var kRel = Offset.zero;
    var kLift = 0.0;
    if (ms >= _tJump) {
      final p = ((ms - _tJump) / _dJump).clamp(0.0, 1.0);
      kRel = const Offset(1, 2) * _ease(p);
      kLift = math.sin(math.pi * p);
    }
    final hitQ = ((ms - _tHit) / 260).clamp(0.0, 1.0);

    // ---- подсветки и точки ----
    final fills = <(int, int), Color>{};
    var dots = const <(int, int)>{};
    var arrow = false;
    if (ms < _tJump) {
      final ts = _thinkState(ms, 3, 3, (1, 2), flashes: 5, flashMs: 80, pickMs: 120, seed: 2);
      dots = ts.dots;
      if (ts.hot != null) fills[ts.hot!] = _hotColor;
      if (ts.pick) {
        fills[(1, 2)] = _pickColor;
        arrow = true;
      }
    } else if (ms >= _tJump + _dJump) {
      fills[(0, 0)] = _lastColor;
      fills[(1, 2)] = ms < _tHit + 260 && ms >= _tHit ? _hotColor : _lastColor;
    }

    // ---- слон ----
    var k = 4.5;
    double trail = 0;
    if (ms >= _tB0) {
      if (ms < _tB0 + 160) {
        final p = (ms - _tB0) / 160;
        k = _lerp(4.5, .9, p * p);
        trail = p;
      } else if (ms < _tB0 + 250) {
        final p = (ms - _tB0 - 160) / 90;
        k = _lerp(.9, .25, p);
        trail = 1 - p * .6;
      } else if (ms < _tHit) {
        final p = (ms - _tB0 - 250) / (_tHit - _tB0 - 250);
        k = _lerp(.25, 0, p * p);
        trail = .8 * (1 - p) + .3;
      } else {
        k = 0;
      }
    }
    final bRel = Offset(1 - k, 2 - k);
    final bc = _cellC(s, bRel.dx, bRel.dy);

    // ---- камера: тряска и наезд на слона ----
    final z = ms < _tZ0 ? 0.0 : _ease(((ms - _tZ0) / (_tZ1 - _tZ0)).clamp(0.0, 1.0));
    canvas.save();
    if (ms >= _tHit && ms < _tHit + 260) {
      final p = (ms - _tHit) / 260;
      final a = (1 - p) * 4;
      canvas.translate(math.sin(p * 40) * a, math.cos(p * 33) * a);
    }
    if (z > 0) {
      final toCenter = Offset(size.width / 2, size.height * .52) - tc;
      canvas.translate(toCenter.dx * z * .8, toCenter.dy * z * .8);
      canvas.translate(tc.dx, tc.dy);
      canvas.scale(1 + 1.1 * z);
      canvas.translate(-tc.dx, -tc.dy);
    }

    _drawBoard(canvas, s, 3, 3, fills: fills, dots: dots);
    if (arrow) _drawArrow(canvas, s, 1, 2);

    if (hitQ < 1) {
      _knight(canvas, s, kRel + Offset(0, hitQ * .55),
          lift: kLift, alpha: 1 - hitQ, scale: 1 - hitQ * .6, rot: hitQ * 2.8);
    }

    // затемнение доски при наезде (слон остаётся поверх)
    if (z > 0) {
      canvas.drawRect(Rect.fromLTWH(-size.width * 2, -size.height * 2, size.width * 5, size.height * 5),
          Paint()..color = Color.fromRGBO(2, 5, 12, .55 * z));
      canvas.drawCircle(
          bc,
          s * 1.5,
          Paint()
            ..shader = RadialGradient(colors: [
              const Color(0xFF4CA8FF).withOpacity(.4 * z),
              Colors.transparent,
            ]).createShader(Rect.fromCircle(center: bc, radius: s * 1.5)));
    }

    if (ms >= _tB0) {
      // след скорости (уходит от слона назад по диагонали)
      if (trail > 0 && ms < _tHit) {
        final tail = bc + Offset(-1, 1) / math.sqrt2 * (s * 2.2 * trail);
        canvas.drawLine(
            bc,
            tail,
            Paint()
              ..strokeWidth = s * .12
              ..strokeCap = StrokeCap.round
              ..shader = LinearGradient(colors: [
                const Color(0xE696CDFF).withOpacity(math.min(1, trail * 1.3) * .9),
                Colors.transparent
              ]).createShader(Rect.fromPoints(bc, tail)));
      }
      _shadow(canvas, s, bc, 1);
      _drawPiece(canvas, _Piece.bishop, bc, s, glow: .45 + .55 * z);
    }

    // вспышка и искры в момент удара
    if (ms >= _tHit && ms < _tHit + 220) {
      final a = .9 * (1 - (ms - _tHit) / 220);
      canvas.drawCircle(
          tc,
          s * 2.4,
          Paint()
            ..shader = RadialGradient(colors: [
              const Color(0xFFE1F2FF).withOpacity(a),
              const Color(0xFF64AAFF).withOpacity(a * .3),
              Colors.transparent,
            ], stops: const [0, .55, 1])
                .createShader(Rect.fromCircle(center: tc, radius: s * 2.4)));
    }
    if (ms >= _tHit && ms < _tHit + 550) {
      final p = (ms - _tHit) / 550;
      final e = 1 - (1 - p) * (1 - p);
      for (final (a, v, rot) in _sparks) {
        final pos = tc + Offset(math.cos(a) * v * s * e, math.sin(a) * v * s * e + s * 1.2 * p * p);
        canvas.save();
        canvas.translate(pos.dx, pos.dy);
        canvas.rotate((rot + p * 300) * math.pi / 180);
        final r = s * .16;
        final tri = Path()
          ..moveTo(0, -r)
          ..lineTo(r * .8, r * .8)
          ..lineTo(-r * .8, r);
        canvas.drawPath(tri, Paint()..color = const Color(0xFFDFF0FF).withOpacity(1 - p));
        canvas.restore();
      }
    }
    canvas.restore();

    // виньетка
    if (z > 0) {
      final rect = Offset.zero & size;
      canvas.drawRect(
          rect,
          Paint()
            ..shader = RadialGradient(
                    center: const Alignment(0, .1),
                    radius: .8,
                    colors: [Colors.transparent, _bg.withOpacity(.9 * z)],
                    stops: const [.45, 1])
                .createShader(rect));
    }
  }

  @override
  bool shouldRepaint(_IntroPainter old) => old.ms != ms;
}

// ===================== Индикатор анализа: «конь думает» =====================

class KnightThinking extends StatefulWidget {
  /// Подпись под доской, например «Stockfish анализирует… 42%».
  final String? label;

  /// Сторона доски в логических пикселях.
  final double size;
  const KnightThinking({super.key, this.label, this.size = 200});

  @override
  State<KnightThinking> createState() => _KnightThinkingState();
}

class _KnightThinkingState extends State<KnightThinking> with SingleTickerProviderStateMixin {
  // 4 цикла × 2100 мс × 400 повторов: целое число циклов, шов незаметен.
  static const _totalMs = 2100 * 4 * 400;
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: const Duration(milliseconds: _totalMs))
      ..repeat();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Container(
        width: widget.size,
        height: widget.size,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(13),
          border: Border.all(color: const Color(0x4782B4FF)),
          boxShadow: const [
            BoxShadow(color: Color(0x73000000), blurRadius: 36, offset: Offset(0, 12)),
            BoxShadow(color: Color(0x1E1E69CD), blurRadius: 24),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: RepaintBoundary(
            child: AnimatedBuilder(
              animation: _ctrl,
              builder: (_, __) => CustomPaint(painter: _ThinkPainter(_ctrl.value * _totalMs)),
            ),
          ),
        ),
      ),
      if (widget.label != null) ...[
        const SizedBox(height: 16),
        Text(widget.label!,
            style: const TextStyle(
                color: _muted, fontSize: 13, fontFeatures: [FontFeature.tabularFigures()])),
      ],
    ]);
  }
}

class _ThinkPainter extends CustomPainter {
  final double ms;
  _ThinkPainter(this.ms);

  // Четыре хода коня, возвращающие его на старт: доска не уходит за край.
  static const _moves = [(1, 2), (2, -1), (-1, -2), (-2, 1)];
  static const _cycle = 2100.0;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 5;
    final cyc = (ms / _cycle).floor();
    final t = ms - cyc * _cycle;
    var cx = 3, cy = 3;
    for (var i = 0; i < cyc % 4; i++) {
      cx += _moves[i].$1;
      cy += _moves[i].$2;
    }
    final mv = _moves[cyc % 4];
    final prev = _moves[(cyc + 3) % 4];

    const nFl = 7;
    const dFl = 120.0;
    const pickMs = 240.0;
    const tJump = 100 + nFl * dFl + pickMs; // 1180
    const dJump = 420.0;
    const tPan = tJump + dJump; // 1600
    const dPan = 300.0;
    const tRest = tPan + dPan; // 1900

    final bob = (math.sin(ms / 220) * .5 + .5) * .05;
    final fills = <(int, int), Color>{};
    var dots = const <(int, int)>{};
    var arrow = false;
    var kRel = Offset.zero;
    var kLift = bob;
    var shift = Offset.zero;
    var ccx = cx, ccy = cy;

    if (t < tJump) {
      if (cyc > 0) {
        fills[(-prev.$1, -prev.$2)] = _lastColor;
        fills[(0, 0)] = _lastColor;
      }
      final ts = _thinkState(t, cx, cy, mv, flashes: nFl, flashMs: dFl, pickMs: pickMs, seed: cyc);
      dots = ts.dots;
      if (ts.hot != null) fills[ts.hot!] = _hotColor;
      if (ts.pick) {
        fills[mv] = _pickColor;
        arrow = true;
      }
    } else if (t < tPan) {
      final p = (t - tJump) / dJump;
      kRel = Offset(mv.$1.toDouble(), mv.$2.toDouble()) * _ease(p);
      kLift = math.sin(math.pi * p);
    } else if (t < tRest) {
      final e = _ease((t - tPan) / dPan);
      fills[(0, 0)] = _lastColor;
      fills[mv] = _lastColor;
      kRel = Offset(mv.$1.toDouble(), mv.$2.toDouble()) * (1 - e);
      shift = Offset(-mv.$1 * e * s, mv.$2 * e * s);
      kLift = 0;
    } else {
      // конь снова в центре нового окна
      ccx = cx + mv.$1;
      ccy = cy + mv.$2;
      fills[(-mv.$1, -mv.$2)] = _lastColor;
      fills[(0, 0)] = _lastColor;
    }

    _drawBoard(canvas, s, ccx, ccy, shift: shift, fills: fills, dots: dots);
    if (arrow) _drawArrow(canvas, s, mv.$1, mv.$2);
    canvas.save();
    canvas.translate(shift.dx, shift.dy);
    // при сдвиге доски конь едет вместе с ней, поэтому его позиция задана в её координатах
    canvas.translate(-shift.dx, -shift.dy);
    _knight(canvas, s, kRel, lift: kLift);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ThinkPainter old) => old.ms != ms;
}
