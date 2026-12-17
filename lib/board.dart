import 'package:flutter/material.dart';

/// Стрелка на доске: ход в формате UCI (например, e2e4) и цвет.
class BoardArrow {
  final String uci;
  final Color color;
  const BoardArrow(this.uci, this.color);
}

/// Шахматная доска, нарисованная по FEN. Не требует сторонних пакетов.
class ChessBoardView extends StatelessWidget {
  final String fen;
  final bool flipped; // true = смотрим со стороны чёрных
  final String? lastFrom;
  final String? lastTo;
  final List<BoardArrow> arrows;
  final String? selected; // выбранная клетка (например, e2)
  final List<String> hints; // клетки, куда можно пойти выбранной фигурой
  final ValueChanged<String>? onSquareTap; // null = доска только для просмотра

  const ChessBoardView({
    super.key,
    required this.fen,
    this.flipped = false,
    this.lastFrom,
    this.lastTo,
    this.arrows = const [],
    this.selected,
    this.hints = const [],
    this.onSquareTap,
  });

  @override
  Widget build(BuildContext context) => AspectRatio(
        aspectRatio: 1,
        child: LayoutBuilder(builder: (context, c) {
          final paint = CustomPaint(
            painter: _BoardPainter(fen, flipped, lastFrom, lastTo, arrows, selected, hints),
          );
          final tap = onSquareTap;
          if (tap == null) return paint;
          final sq = c.maxWidth / 8;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) {
              final col = (d.localPosition.dx / sq).floor().clamp(0, 7).toInt();
              final row = (d.localPosition.dy / sq).floor().clamp(0, 7).toInt();
              final file = flipped ? 7 - col : col;
              final rank = flipped ? row : 7 - row;
              tap('${String.fromCharCode(97 + file)}${rank + 1}');
            },
            child: paint,
          );
        }),
      );
}

class _BoardPainter extends CustomPainter {
  final String fen;
  final bool flipped;
  final String? lastFrom;
  final String? lastTo;
  final List<BoardArrow> arrows;
  final String? selected;
  final List<String> hints;

  _BoardPainter(this.fen, this.flipped, this.lastFrom, this.lastTo, this.arrows, this.selected, this.hints);

  static const _light = Color(0xFFDDE7F5);
  static const _dark = Color(0xFF5F86B8);

  // Закрашенные символы для обеих сторон; \uFE0E просит рисовать как текст, а не как эмодзи
  static const _glyphs = {
    'k': '\u265A\uFE0E',
    'q': '\u265B\uFE0E',
    'r': '\u265C\uFE0E',
    'b': '\u265D\uFE0E',
    'n': '\u265E\uFE0E',
    'p': '\u265F\uFE0E',
  };

  // file: 0..7 (a..h), rank: 0..7 (1..8) -> центр клетки на экране
  Offset _center(int file, int rank, double sq) {
    final col = flipped ? 7 - file : file;
    final row = flipped ? rank : 7 - rank;
    return Offset((col + 0.5) * sq, (row + 0.5) * sq);
  }

  (int, int)? _square(String? s) {
    if (s == null || s.length < 2) return null;
    final f = s.codeUnitAt(0) - 97;
    final r = (int.tryParse(s[1]) ?? 0) - 1;
    if (f < 0 || f > 7 || r < 0 || r > 7) return null;
    return (f, r);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final sq = size.width / 8;

    // 1. Клетки
    for (var file = 0; file < 8; file++) {
      for (var rank = 0; rank < 8; rank++) {
        final c = _center(file, rank, sq);
        final isLight = (file + rank) % 2 == 1;
        canvas.drawRect(
          Rect.fromCenter(center: c, width: sq, height: sq),
          Paint()..color = isLight ? _light : _dark,
        );
      }
    }

    // 2. Подсветка последнего хода
    for (final s in [_square(lastFrom), _square(lastTo)]) {
      if (s == null) continue;
      final c = _center(s.$1, s.$2, sq);
      canvas.drawRect(
        Rect.fromCenter(center: c, width: sq, height: sq),
        Paint()..color = const Color(0x66FFEB3B),
      );
    }

    // 2б. Выбранная клетка
    final sel = _square(selected);
    if (sel != null) {
      final c = _center(sel.$1, sel.$2, sq);
      canvas.drawRect(
        Rect.fromCenter(center: c, width: sq, height: sq),
        Paint()..color = const Color(0x994A9BFF),
      );
    }

    // 3. Подписи координат
    for (var i = 0; i < 8; i++) {
      final fileIdx = flipped ? 7 - i : i;
      final rankIdx = flipped ? i : 7 - i;
      final fileLetter = String.fromCharCode(97 + fileIdx);
      final rankDigit = '${rankIdx + 1}';
      final onLightFile = (fileIdx + (flipped ? 7 : 0)) % 2 == 1;
      _text(canvas, fileLetter, Offset((i + 1) * sq - 3, 8 * sq - 3),
          sq * 0.17, onLightFile ? _dark : _light, anchorRight: true, anchorBottom: true);
      final onLightRank = (rankIdx + 0) % 2 == 0;
      _text(canvas, rankDigit, Offset(3, i * sq + 2), sq * 0.17,
          onLightRank ? _dark : _light);
    }

    // 4. Фигуры
    final occupied = <String>{};
    final rows = fen.split(' ').first.split('/');
    for (var i = 0; i < rows.length && i < 8; i++) {
      final rank = 7 - i;
      var file = 0;
      for (final ch in rows[i].split('')) {
        final n = int.tryParse(ch);
        if (n != null) {
          file += n;
          continue;
        }
        final isWhite = ch == ch.toUpperCase();
        final glyph = _glyphs[ch.toLowerCase()];
        if (glyph != null && file < 8) {
          _piece(canvas, glyph, isWhite, _center(file, rank, sq), sq);
          occupied.add('${String.fromCharCode(97 + file)}${rank + 1}');
        }
        file++;
      }
    }

    // 4б. Подсказки возможных ходов: точка на пустой клетке, кольцо на занятой
    for (final h in hints) {
      final s = _square(h);
      if (s == null) continue;
      final c = _center(s.$1, s.$2, sq);
      if (occupied.contains(h)) {
        canvas.drawCircle(
          c,
          sq * 0.44,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = sq * 0.08
            ..color = const Color(0x990B1426),
        );
      } else {
        canvas.drawCircle(c, sq * 0.16, Paint()..color = const Color(0x880B1426));
      }
    }

    // 5. Стрелки
    for (final a in arrows) {
      _arrow(canvas, a, sq);
    }
  }

  void _piece(Canvas canvas, String glyph, bool white, Offset c, double sq) {
    const family = 'Segoe UI Symbol';
    const fallback = ['Noto Sans Symbols 2', 'Arial Unicode MS', 'DejaVu Sans'];
    final fs = sq * 0.78;

    final outline = TextPainter(
      text: TextSpan(
        text: glyph,
        style: TextStyle(
          fontSize: fs,
          fontFamily: family,
          fontFamilyFallback: fallback,
          foreground: Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = white ? sq * 0.05 : sq * 0.03
            ..color = white ? Colors.black : Colors.white70,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final fill = TextPainter(
      text: TextSpan(
        text: glyph,
        style: TextStyle(
          fontSize: fs,
          fontFamily: family,
          fontFamilyFallback: fallback,
          color: white ? Colors.white : const Color(0xFF1A1A1A),
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

    final pos = c - Offset(fill.width / 2, fill.height / 2);
    outline.paint(canvas, pos);
    fill.paint(canvas, pos);
  }

  void _text(Canvas canvas, String s, Offset p, double fs, Color color,
      {bool anchorRight = false, bool anchorBottom = false}) {
    final tp = TextPainter(
      text: TextSpan(
          text: s,
          style: TextStyle(fontSize: fs, color: color, fontWeight: FontWeight.bold)),
      textDirection: TextDirection.ltr,
    )..layout();
    final pos = Offset(
      anchorRight ? p.dx - tp.width : p.dx,
      anchorBottom ? p.dy - tp.height : p.dy,
    );
    tp.paint(canvas, pos);
  }

  void _arrow(Canvas canvas, BoardArrow a, double sq) {
    if (a.uci.length < 4) return;
    final from = _square(a.uci.substring(0, 2));
    final to = _square(a.uci.substring(2, 4));
    if (from == null || to == null) return;

    final p1 = _center(from.$1, from.$2, sq);
    final p2 = _center(to.$1, to.$2, sq);
    final dir = p2 - p1;
    final len = dir.distance;
    if (len < 1) return;
    final u = dir / len;
    final normal = Offset(-u.dy, u.dx);

    final width = sq * 0.16;
    final headLen = sq * 0.36;
    final headHalf = sq * 0.24;
    final start = p1 + u * (sq * 0.2);
    final headBase = p2 - u * headLen;

    final color = a.color.withOpacity(0.85);
    final path = Path()
      ..moveTo((start + normal * (width / 2)).dx, (start + normal * (width / 2)).dy)
      ..lineTo((headBase + normal * (width / 2)).dx, (headBase + normal * (width / 2)).dy)
      ..lineTo((headBase + normal * headHalf).dx, (headBase + normal * headHalf).dy)
      ..lineTo(p2.dx, p2.dy)
      ..lineTo((headBase - normal * headHalf).dx, (headBase - normal * headHalf).dy)
      ..lineTo((headBase - normal * (width / 2)).dx, (headBase - normal * (width / 2)).dy)
      ..lineTo((start - normal * (width / 2)).dx, (start - normal * (width / 2)).dy)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _BoardPainter old) => true;
}