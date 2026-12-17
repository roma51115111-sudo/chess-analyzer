// Тесты текста тактического объяснения (шаг 3.3) и подключения к coachComment (шаг 3.4).
// FEN и линии проверены python-chess (см. tactics_test.dart).
import 'package:chess_analyzer/analyzer.dart';
import 'package:chess_analyzer/coach.dart';
import 'package:chess_analyzer/tactic_text.dart';
import 'package:chess_analyzer/tactics.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/tactic_fixtures.dart';

class _C {
  final String name, fen, user;
  final List<String> pv;
  final TacticRole role;
  const _C(this.name, this.fen, this.user, this.pv, this.role);
}

const _cases = <_C>[
  _C('вилка allowed', '4k3/pp3ppp/8/1N1b4/8/8/PPP2PPP/6K1 b - - 0 1', 'd5c4', ['b5d6', 'e8e7', 'd6c4', 'b7b6'], TacticRole.allowed),
  _C('вилка missed', '3r3k/6pp/8/4N3/8/8/PPP2PPP/6K1 w - - 0 1', 'g1h1', ['e5f7', 'h8g8', 'f7d8', 'g7g6'], TacticRole.missed),
  _C('висящая allowed', '3r2k1/5ppp/8/3B4/8/2N5/PPP2PPP/6K1 w - - 0 1', 'c3b5', ['d8d5', 'b5c7'], TacticRole.allowed),
  _C('висящая missed', '4k3/8/8/3n4/8/8/8/3RK3 w - - 0 1', 'e1e2', ['d1d5', 'e8e7'], TacticRole.missed),
  _C('связка allowed', '4kb2/8/8/8/8/2N5/P5PP/4K3 w - - 0 1', 'h2h3', ['f8b4', 'g2g3', 'b4c3', 'e1e2'], TacticRole.allowed),
  _C('связка missed', '4k3/5ppp/2n5/8/8/8/PPP2PPP/4KB2 w - - 0 1', 'a2a3', ['f1b5', 'h7h6', 'b5c6', 'e8e7'], TacticRole.missed),
  _C('сквозной allowed', 'r5k1/8/8/8/4K2Q/8/P7/8 w - - 0 1', 'a2a3', ['a8a4', 'e4e3', 'a4h4', 'e3d3'], TacticRole.allowed),
  _C('сквозной missed', 'r7/7p/8/3k4/8/8/5PPP/3B2K1 w - - 0 1', 'g1h1', ['d1f3', 'd5c5', 'f3a8', 'h7h6'], TacticRole.missed),
  _C('вскрытое allowed', '3qk3/7p/8/4N3/8/8/8/4R1K1 b - - 0 1', 'h7h6', ['e5c6', 'd8e7', 'c6e7', 'h6h5'], TacticRole.allowed),
  _C('вскрытое missed', '6kq/pppp1p1p/8/4N3/8/8/PB3PPP/1R4K1 w - - 0 1', 'g1h1', ['e5d7', 'h8b2', 'b1b2', 'f7f6'], TacticRole.missed),
  _C('двойной шах', '4k2r/5ppp/2R5/8/B7/8/5PPP/6K1 w - - 0 1', 'g1h1', ['c6c8', 'e8e7', 'c8h8', 'f7f6'], TacticRole.missed),
  _C('мат allowed', '3r2k1/5ppp/8/8/8/8/5PPP/R5K1 w - - 0 1', 'a1a7', ['d8d1'], TacticRole.allowed),
  _C('мат allowed форточка', '3r2k1/5ppp/8/8/8/8/P4PPP/6K1 w - - 0 1', 'a2a3', ['d8d1'], TacticRole.allowed),
  _C('мат missed', '6k1/5ppp/8/8/8/8/5PPP/3R2K1 w - - 0 1', 'h2h3', ['d1d8'], TacticRole.missed),
  _C('medium allowed', '4k3/5ppp/4p3/3r4/2B5/8/5PPP/6K1 b - - 0 1', 'h7h6', ['c4d5', 'e6d5'], TacticRole.allowed),
  _C('medium missed', '4k3/5ppp/4p3/3r4/2B5/8/5PPP/6K1 w - - 0 1', 'g1h1', ['c4d5', 'e6d5'], TacticRole.missed),
];

const _forbidden = ['невнимател', 'ужас', 'заспеш', 'глупо', 'обязательно проигр', 'ты ', 'ваш'];

TacticFinding _find(_C c) {
  final f = runTactic(c.fen, c.user, c.pv, c.role);
  expect(f, isNotNull, reason: c.name);
  return f!;
}

void main() {
  test('все тексты: заголовок, тело, озвучка; нет запрещённых слов; длина в пределах', () {
    for (final c in _cases) {
      final f = _find(c);
      final t = tacticText(f, seed: 's');
      expect(t, isNotNull, reason: c.name);
      for (final s in [t!.title, t.body, t.spoken]) {
        expect(s.isNotEmpty, true, reason: c.name);
        final low = s.toLowerCase();
        for (final w in _forbidden) {
          expect(low.contains(w), false, reason: '${c.name}: «$w» в «$s»');
        }
      }
      expect(t.body.length <= 240, true, reason: '${c.name}: ${t.body.length} символов');
      expect(t.body.endsWith('.'), true, reason: c.name);
    }
  });

  test('одинаковый seed даёт одинаковый текст', () {
    for (final c in _cases) {
      final f = _find(c);
      final a = tacticText(f, seed: 'game-1')!;
      final b = tacticText(f, seed: 'game-1')!;
      expect(a.body, b.body);
      expect(a.spoken, b.spoken);
      expect(a.title, b.title);
    }
  });

  test('в тексте есть SAN ключевого хода и поля, в озвучке SAN нет', () {
    for (final c in _cases) {
      final f = _find(c);
      final t = tacticText(f, seed: 'x')!;
      // SAN ключевого хода: либо в самом тексте, либо (missed) в начале фразы
      expect(t.body.contains(f.keyMoveSan), true, reason: '${c.name}: нет ${f.keyMoveSan} в «${t.body}»');
      // озвучка без шахматной нотации
      expect(t.spoken.contains(f.keyMoveSan), false, reason: '${c.name}: SAN в озвучке «${t.spoken}»');
      expect(t.spoken.contains('+'), false, reason: c.name);
      expect(t.spoken.contains('#'), false, reason: c.name);
      // хотя бы одна цель названа по полю
      if (f.targets.isNotEmpty && f.theme != TacticTheme.backRankMate) {
        expect(f.targets.any((x) => t.body.contains(x.square)), true, reason: c.name);
      }
    }
  });

  test('падежи: вилка конём на короля и слона; связка коня с королём; вскрытое: слон бьёт ферзя', () {
    final fork = tacticText(_find(_cases[0]), seed: 's')!;
    expect(fork.body.contains('вилка конём на короля e8 и слона c4'), true, reason: fork.body);
    expect(fork.body.contains('Bc4'), true);
    expect(fork.body.contains('Nd6+'), true);
    expect(fork.title, 'Королевская вилка');

    final pin = tacticText(_find(_cases[4]), seed: 's')!;
    expect(pin.body.contains('связывает коня c3 с королём e1'), true, reason: pin.body);
    expect(pin.body.contains('не может ходить'), true);

    final disc = tacticText(_find(_cases[9]), seed: 's')!;
    expect(disc.body.contains('слон b2 открывается и бьёт ферзя h8'), true, reason: disc.body);
    expect(disc.body.contains('конь забирает пешку'), true);
    expect(disc.title, 'Вскрытое нападение');

    final dbl = tacticText(_find(_cases[10]), seed: 's')!;
    expect(dbl.title, 'Двойной шах');

    final mate = tacticText(_find(_cases[11]), seed: 's')!;
    expect(mate.body.contains('собственными пешками f2, g2, h2'), true, reason: mate.body);
    expect(mate.body.contains('Rd1#'), true);
    expect(mate.body.contains('по первой горизонтали'), true);
    expect(mate.title, 'Мат по последней горизонтали');

    final mate8 = tacticText(_find(_cases[13]), seed: 's')!;
    expect(mate8.body.contains('по восьмой горизонтали'), true, reason: mate8.body);
  });

  test('форточка называется только в проверенном случае (мат в 1 и угроза была до хода)', () {
    final withLuft = tacticText(_find(_cases[12]), seed: 's')!;
    expect(withLuft.body.contains('давал королю поле'), true, reason: withLuft.body);
    final noLuft = tacticText(_find(_cases[11]), seed: 's')!;
    expect(noLuft.body.contains('давал королю поле'), false, reason: noLuft.body);
  });

  test('уверенность: high допускает «теряется», medium говорит «мог»', () {
    final high = tacticText(_find(_cases[0]), seed: 's')!;
    expect(high.confidence, TacticConfidence.high);
    expect(high.body.contains('теряется'), true);

    final med = _find(_cases[14]);
    expect(med.confidence, TacticConfidence.medium);
    final t = tacticText(med, seed: 's')!;
    expect(t.body.contains('мог'), true, reason: t.body);
    expect(t.body.contains('теряется'), false, reason: t.body);
  });

  test('low и «упущенная тактика» без шаблона не объясняются', () {
    final low = runTactic('4k3/1p3pp1/2b1b3/8/8/1N6/8/4K3 b - - 0 1', 'g7g6', ['b3d4', 'g6g5', 'd4c6', 'b7c6'], TacticRole.allowed);
    expect(low, isNotNull);
    expect(low!.confidence, TacticConfidence.low);
    expect(tacticText(low), isNull);

    final reserve = runTactic('6k1/P4ppp/8/8/8/8/5PPP/6K1 w - - 0 1', 'g1h1', ['a7a8q'], TacticRole.missed);
    expect(reserve!.theme, TacticTheme.missedTactic);
    expect(tacticText(reserve), isNull);
  });

  test('формулировка зависит от seed, но всегда из набора (вилка allowed без причины и missed)', () {
    final texts = <String>{};
    final f = _find(_cases[1]); // missed: три варианта начала
    for (var i = 0; i < 30; i++) {
      texts.add(tacticText(f, seed: 'seed$i')!.body);
    }
    expect(texts.length >= 2, true, reason: 'варианты не меняются: $texts');
    expect(texts.length <= 3, true);
  });

  // ---------------------------------------------------------------- coachComment

  group('coachComment и TacticMode', () {
    final c = _cases[0];
    final white = c.fen.split(' ')[1] == 'w';
    final fenAfter = afterUci(c.fen, c.user);
    final user = mkMove(
      ply: 0,
      white: white,
      san: sanOf(c.fen, c.user),
      from: c.user.substring(0, 2),
      to: c.user.substring(2, 4),
    );
    final opp = mkMove(ply: 1, white: !white, san: 'Nd6+', bestUci: c.pv.first, bestPv: c.pv, cls: MoveClass.best);
    final moves = [user, opp];
    final fens = [c.fen, fenAfter, fenAfter];

    String comment(TacticMode? mode, {bool? userIsWhite}) => mode == null
        ? coachComment(user, moves: moves, fens: fens, userIsWhite: userIsWhite ?? white, seedText: 'g')
        : coachComment(user, moves: moves, fens: fens, userIsWhite: userIsWhite ?? white, seedText: 'g', tactics: mode);

    test('off даёт ровно прежний текст', () {
      expect(comment(TacticMode.off), comment(null));
    });

    test('full: после прежнего текста идёт блок «Тактика: <название>. <тело>»', () {
      final base = comment(null);
      final full = comment(TacticMode.full);
      expect(full.startsWith('$base Тактика: Королевская вилка. '), true, reason: full);
      expect(full.contains('вилка конём на короля e8 и слона c4'), true);
    });

    test('teaser: одна строка, без цифр и деталей', () {
      final base = comment(null);
      final t = comment(TacticMode.teaser);
      expect(t, '$base Найден тактический мотив: вилка. Подробное объяснение: в Pro.');
      final line = t.substring(base.length);
      expect(RegExp(r'\d').hasMatch(line), false);
      expect(line.contains('c4'), false);
    });

    test('для хода соперника тактика не добавляется', () {
      expect(comment(TacticMode.full, userIsWhite: !white), comment(null, userIsWhite: !white));
    });

    test('готовое объяснение из кеша используется как есть', () {
      final e = tacticText(_find(c), seed: 'кеш')!;
      final s = coachComment(user,
          moves: moves, fens: fens, userIsWhite: white, seedText: 'g', tactics: TacticMode.full, tacticExplanation: e);
      expect(s.endsWith(e.fullBlock), true);
    });

    test('ход без тактики и low не меняют текст ни в одном режиме', () {
      final fen = '4k3/8/8/8/8/8/4P3/4K3 w - - 0 1';
      final u = mkMove(ply: 0, white: true, san: 'e3', from: 'e2', to: 'e3');
      final fs = [fen, afterUci(fen, 'e2e3')];
      final base = coachComment(u, moves: [u], fens: fs, userIsWhite: true, seedText: 'g');
      for (final m in TacticMode.values) {
        expect(coachComment(u, moves: [u], fens: fs, userIsWhite: true, seedText: 'g', tactics: m), base);
      }
    });
  });
}
