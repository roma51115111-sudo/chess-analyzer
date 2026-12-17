import 'dart:math';

import 'package:chess_analyzer/srs.dart';
import 'package:flutter_test/flutter_test.dart';

const int _t0 = 1800000000000; // произвольный «сейчас», время только параметром

SrsState _run(SrsState s, List<Grade> grades, {String id = 'a#1', int dayStep = 1}) {
  var now = _t0;
  for (final g in grades) {
    s = nextReview(s, g, now, id: id);
    now += dayStep * kDayMs;
  }
  return s;
}

void main() {
  group('gradeAnswer', () {
    test('сдался или не решил: again', () {
      expect(gradeAnswer(failed: true, firstTry: false), Grade.again);
      expect(gradeAnswer(failed: true, firstTry: true, spentMs: 1000), Grade.again);
    });
    test('решено не с первой попытки: hard', () {
      expect(gradeAnswer(failed: false, firstTry: false, spentMs: 1000), Grade.hard);
    });
    test('с первой попытки: граница kEasyMs включительно', () {
      expect(gradeAnswer(failed: false, firstTry: true, spentMs: kEasyMs), Grade.easy);
      expect(gradeAnswer(failed: false, firstTry: true, spentMs: kEasyMs + 1), Grade.good);
      expect(gradeAnswer(failed: false, firstTry: true), Grade.good); // время неизвестно
    });
  });

  group('nextReview: ручные расчёты', () {
    test('good, good, good: 1 -> 3 -> 6.9 дня', () {
      var s = nextReview(const SrsState(), Grade.good, _t0, id: 'a');
      expect(s.intervalDays, 1);
      expect(s.reps, 1);
      expect(s.dueMs, _t0 + kDayMs);

      s = nextReview(s, Grade.good, _t0, id: 'a');
      expect(s.intervalDays, 3);
      expect(s.reps, 2);
      expect(s.dueMs, _t0 + 3 * kDayMs);

      s = nextReview(s, Grade.good, _t0, id: 'a');
      expect(s.intervalDays, closeTo(6.9, 1e-9)); // 3 * 2.3, меньше 7 дней: без разброса
      expect(s.reps, 3);
      expect(s.dueMs, _t0 + (6.9 * kDayMs).round());
      expect(s.ease, 2.3);
      expect(s.mastered, isFalse);
    });

    test('продолжение: 6.9 -> 15.87 -> 36.50, освоена после четвёртого good', () {
      final s3 = _run(const SrsState(), [Grade.good, Grade.good, Grade.good]);
      final s4 = nextReview(s3, Grade.good, _t0, id: 'a');
      expect(s4.intervalDays, closeTo(15.87, 1e-9));
      expect(s4.mastered, isFalse); // 15.87 < 21
      final s5 = nextReview(s4, Grade.good, _t0, id: 'a');
      expect(s5.intervalDays, closeTo(36.501, 1e-9));
      expect(s5.reps, 5);
      expect(s5.mastered, isTrue);
    });

    test('easy: 3 -> 3.9 -> 12.675 дня, ease растёт на 0.1', () {
      var s = nextReview(const SrsState(), Grade.easy, _t0, id: 'a');
      expect(s.intervalDays, 3);
      expect(s.ease, closeTo(2.4, 1e-9));
      s = nextReview(s, Grade.easy, _t0, id: 'a');
      expect(s.intervalDays, closeTo(3.9, 1e-9)); // 3 * 1.3
      expect(s.ease, closeTo(2.5, 1e-9));
      s = nextReview(s, Grade.easy, _t0, id: 'a');
      expect(s.intervalDays, closeTo(3.9 * 2.5 * 1.3, 1e-9)); // 12.675
      expect(s.ease, closeTo(2.6, 1e-9));
    });

    test('hard: ease -0.15, интервал *1.2, но не меньше 1 дня', () {
      var s = nextReview(const SrsState(), Grade.hard, _t0, id: 'a');
      expect(s.intervalDays, 1);
      expect(s.ease, closeTo(2.15, 1e-9));
      expect(s.reps, 0);
      s = nextReview(s, Grade.hard, _t0, id: 'a');
      expect(s.intervalDays, closeTo(1.2, 1e-9));
      expect(s.ease, closeTo(2.0, 1e-9));
      expect(s.dueMs, _t0 + (1.2 * kDayMs).round());
    });

    test('again посреди пути: lapses+1, reps=0, ease-0.2, интервал*0.25, срок сейчас', () {
      var s = _run(const SrsState(), [Grade.good, Grade.good, Grade.good]); // interval 6.9
      s = nextReview(s, Grade.again, _t0, id: 'a');
      expect(s.lapses, 1);
      expect(s.reps, 0);
      expect(s.ease, closeTo(2.1, 1e-9));
      expect(s.intervalDays, 1); // floor(6.9 * 0.25) = 1
      expect(s.relearn, isTrue);
      expect(s.dueMs, _t0);
    });

    test('первая удача после again: интервал не растёт, срок через interval дней', () {
      var s = _run(const SrsState(), [Grade.good, Grade.good, Grade.good]);
      s = nextReview(s, Grade.again, _t0, id: 'a');
      final before = s.intervalDays;
      s = nextReview(s, Grade.easy, _t0 + 1000, id: 'a');
      expect(s.relearn, isFalse);
      expect(s.intervalDays, before);
      expect(s.dueMs, _t0 + 1000 + (before * kDayMs).round());
      expect(s.reps, 0);
      expect(s.ease, closeTo(2.1, 1e-9)); // удача в relearn ease не меняет
    });

    test('again после освоения: 36.5 -> 9 дней, срок с разбросом около 9 суток', () {
      var s = _run(const SrsState(), List.filled(5, Grade.good)); // 36.501, reps 5
      expect(s.mastered, isTrue);
      s = nextReview(s, Grade.again, _t0, id: 'a');
      expect(s.intervalDays, 9); // floor(36.501 * 0.25)
      expect(s.mastered, isFalse);
      expect(s.lapses, 1);
      s = nextReview(s, Grade.good, _t0, id: 'a');
      final days = (s.dueMs - _t0) / kDayMs;
      expect(days, greaterThanOrEqualTo(9 * 0.92));
      expect(days, lessThanOrEqualTo(9 * 1.08));
      // ступени 1 и 3 дня не укорачивают накопленные 9 дней
      final next = nextReview(s, Grade.good, _t0, id: 'a');
      expect(next.intervalDays, 9);
    });

    test('повторный провал в relearn штрафа не добавляет', () {
      var s = nextReview(_run(const SrsState(), List.filled(4, Grade.good)), Grade.again, _t0, id: 'a');
      final again2 = nextReview(s, Grade.again, _t0 + 5000, id: 'a');
      expect(again2.lapses, s.lapses);
      expect(again2.ease, s.ease);
      expect(again2.intervalDays, s.intervalDays);
      expect(again2.relearn, isTrue);
      expect(again2.dueMs, _t0 + 5000);
    });
  });

  group('границы', () {
    test('интервал не выше 90 и не ниже 1', () {
      const big = SrsState(intervalDays: 80, ease: 2.8, reps: 5);
      expect(nextReview(big, Grade.easy, _t0, id: 'a').intervalDays, kMaxIntervalDays);
      expect(nextReview(big, Grade.good, _t0, id: 'a').intervalDays, kMaxIntervalDays);
      const small = SrsState(intervalDays: 1, reps: 3);
      expect(nextReview(small, Grade.again, _t0, id: 'a').intervalDays, 1); // floor(0.25) = 0 -> 1
    });

    test('ease в диапазоне 1.3..2.8', () {
      expect(nextReview(const SrsState(ease: 1.35, reps: 2, intervalDays: 3), Grade.again, _t0).ease, kEaseMin);
      expect(nextReview(const SrsState(ease: 1.3), Grade.hard, _t0).ease, kEaseMin);
      expect(nextReview(const SrsState(ease: 2.75), Grade.easy, _t0).ease, kEaseMax);
      expect(nextReview(const SrsState(ease: 2.8), Grade.easy, _t0).ease, kEaseMax);
    });

    test('освоена: интервал >= 21 и reps >= 3; трудная: lapses >= 3', () {
      expect(const SrsState(intervalDays: 21, reps: 3).mastered, isTrue);
      expect(const SrsState(intervalDays: 20.9, reps: 9).mastered, isFalse);
      expect(const SrsState(intervalDays: 60, reps: 2).mastered, isFalse);
      expect(const SrsState(lapses: 3).leech, isTrue);
      expect(const SrsState(lapses: 2).leech, isFalse);
    });
  });

  group('разброс', () {
    test('детерминирован и в пределах ±8% только от 7 дней', () {
      expect(jitterFactor('x#1', 3, 10), jitterFactor('x#1', 3, 10));
      expect(jitterFactor('x#1', 3, 6.9), 1);
      var lo = 2.0, hi = 0.0;
      for (var i = 0; i < 500; i++) {
        final f = jitterFactor('game$i#$i', i % 5, 20);
        expect(f, greaterThanOrEqualTo(0.92));
        expect(f, lessThanOrEqualTo(1.08));
        lo = min(lo, f);
        hi = max(hi, f);
      }
      expect(lo, lessThan(0.94)); // действительно разбрасывает, а не константа
      expect(hi, greaterThan(1.06));
    });

    test('одинаковый вход даёт одинаковый срок', () {
      final a = _run(const SrsState(), List.filled(5, Grade.good), id: 'same');
      final b = _run(const SrsState(), List.filled(5, Grade.good), id: 'same');
      expect(a, b);
    });
  });

  test('overdueRatio: просрочка в долях интервала', () {
    final s = SrsState(intervalDays: 2, dueMs: _t0);
    expect(overdueRatio(s, _t0 + 3 * kDayMs), closeTo(1.5, 1e-9));
    expect(overdueRatio(s, _t0), 0);
    expect(overdueRatio(s, _t0 - kDayMs), closeTo(-0.5, 1e-9));
  });

  group('миграция коробок', () {
    test('box 0..5 -> интервалы [1,1,3,7,14,30], reps = box, ease 2.3, срок сохраняется', () {
      const days = [1, 1, 3, 7, 14, 30];
      for (var b = 0; b <= 5; b++) {
        final s = migrateLegacyBox(box: b, dueMs: 12345, attempts: 2);
        expect(s.intervalDays, days[b].toDouble());
        expect(s.reps, b);
        expect(s.ease, kEaseStart);
        expect(s.lapses, 0);
        expect(s.relearn, isFalse);
        expect(s.dueMs, 12345);
      }
    });
    test('без попыток задача остаётся новой', () {
      final s = migrateLegacyBox(box: 0, dueMs: 0, attempts: 0);
      expect(s, const SrsState());
    });
    test('производная коробка для старого кода', () {
      expect(legacyBoxFor(const SrsState(), attempts: 0), 0);
      expect(legacyBoxFor(const SrsState(intervalDays: 1, relearn: true), attempts: 2), 0);
      expect(legacyBoxFor(const SrsState(intervalDays: 1), attempts: 1), 1);
      expect(legacyBoxFor(const SrsState(intervalDays: 3), attempts: 1), 2);
      expect(legacyBoxFor(const SrsState(intervalDays: 7), attempts: 1), 3);
      expect(legacyBoxFor(const SrsState(intervalDays: 14), attempts: 1), 4);
      expect(legacyBoxFor(const SrsState(intervalDays: 90), attempts: 1), 5);
    });
  });

  group('симуляция 120 дней', () {
    // Синтетический пользователь: вероятность вспомнить падает с интервалом, exp(-interval / stability).
    // Лёгкая задача (stability 400 дней) помнится почти всегда, трудная (stability 3 дня) часто забывается.
    final result = _simulate();

    test('лёгкие задачи доходят до 60-90 дней', () {
      expect(result.easyMaxMedian, greaterThanOrEqualTo(60));
      expect(result.easyMaxMedian, lessThanOrEqualTo(kMaxIntervalDays));
    });

    test('трудные остаются короткими и становятся трудными (leech)', () {
      expect(result.hardMaxMedian, lessThan(15));
      expect(result.hardLeechShare, greaterThan(0.5));
    });

    test('вне relearn задача не показывается чаще раза в сутки', () {
      expect(result.sameDayRepeatsOutsideRelearn, 0);
    });
  });
}

class _Sim {
  double easyMaxMedian = 0;
  double hardMaxMedian = 0;
  double hardLeechShare = 0;
  int sameDayRepeatsOutsideRelearn = 0;
}

_Sim _simulate() {
  final rng = Random(7);
  const cards = 20; // 10 лёгких, 10 трудных
  final states = List.generate(cards, (_) => const SrsState());
  final stability = List.generate(cards, (i) => i < 10 ? 400.0 : 3.0);
  final maxInterval = List.filled(cards, 0.0);
  final out = _Sim();
  const dayZero = 1800000000000; // полночь не важна: берём границы суток от dayZero

  for (var day = 0; day < 120; day++) {
    final dayStart = dayZero + day * kDayMs;
    final dayEnd = dayStart + kDayMs; // до конца суток карточка доступна
    final shownToday = <int, int>{};
    final now = dayStart + 9 * 3600000; // занимаемся в 9 утра
    final queue = [
      for (var i = 0; i < cards; i++)
        if (states[i].lastMs == 0 || states[i].dueMs < dayEnd) i,
    ];
    for (var qi = 0; qi < queue.length; qi++) {
      final i = queue[qi];
      final p = exp(-(states[i].intervalDays == 0 ? 1 : states[i].intervalDays) / stability[i]);
      final recalled = rng.nextDouble() < p;
      final wasRelearn = states[i].relearn;
      shownToday[i] = (shownToday[i] ?? 0) + 1;
      if (shownToday[i]! > 1 && !wasRelearn) out.sameDayRepeatsOutsideRelearn++;
      states[i] = nextReview(states[i], recalled ? Grade.good : Grade.again, now, id: 'card$i#$i');
      maxInterval[i] = max(maxInterval[i], states[i].intervalDays);
      if (!recalled && !wasRelearn) queue.add(i); // провал возвращается один раз в тот же подход
    }
  }
  double median(List<double> v) {
    final s = [...v]..sort();
    return (s[s.length ~/ 2 - 1] + s[s.length ~/ 2]) / 2;
  }

  out.easyMaxMedian = median(maxInterval.sublist(0, 10));
  out.hardMaxMedian = median(maxInterval.sublist(10));
  out.hardLeechShare = states.sublist(10).where((s) => s.leech).length / 10;
  return out;
}
