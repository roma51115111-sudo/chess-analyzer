import 'dart:convert';

import 'package:chess_analyzer/training_log.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Журнал, где перечисленные дни выполнены на цель (done = 5), остальные не записаны.
Map<String, DayEntry> _log(Iterable<String> doneDays, {int done = 5}) =>
    {for (final k in doneDays) k: DayEntry(done: done)};

/// Цепочка дней [from] .. [to] включительно.
List<String> _range(String from, String to) {
  final out = <String>[];
  for (var k = from; k.compareTo(to) <= 0; k = addDays(k, 1)) {
    out.add(k);
  }
  return out;
}

DateTime _d(String key) => DateTime(int.parse(key.substring(0, 4)), int.parse(key.substring(5, 7)), int.parse(key.substring(8, 10)), 15);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('календарные даты', () {
    test('граница месяца и года', () {
      expect(addDays('2026-12-31', 1), '2027-01-01');
      expect(addDays('2026-01-01', -1), '2025-12-31');
      expect(addDays('2024-02-28', 2), '2024-03-01'); // високосный год
      expect(addDays('2026-02-28', 1), '2026-03-01');
      expect(addDays('2026-03-31', 1), '2026-04-01');
      expect(daysBetween('2026-12-30', '2027-01-02'), 3);
    });
    test('переход на летнее время: сутки считаются календарём, а не 24 часами', () {
      // Европа: 29.03.2026 (23 часа) и 25.10.2026 (25 часов); в США 8.03 и 1.11
      expect(addDays('2026-03-28', 1), '2026-03-29');
      expect(addDays('2026-03-28', 2), '2026-03-30');
      expect(addDays('2026-10-24', 2), '2026-10-26');
      expect(addDays('2026-03-07', 2), '2026-03-09');
      expect(addDays('2026-10-31', 2), '2026-11-02');
      expect(daysBetween('2026-10-24', '2026-10-26'), 2);
      expect(dayKey(DateTime(2026, 3, 29, 23, 59)), '2026-03-29');
    });
    test('неделя начинается с понедельника', () {
      expect(weekStartKey('2026-12-11'), '2026-12-07'); // пятница
      expect(weekStartKey('2026-12-07'), '2026-12-07');
      expect(weekStartKey('2026-12-13'), '2026-12-07'); // воскресенье
    });
    test('isDayKey отсекает несуществующие даты', () {
      expect(isDayKey('2026-02-28'), isTrue);
      expect(isDayKey('2026-02-31'), isFalse);
      expect(isDayKey('26-1-1'), isFalse);
    });
    test('сетка календаря: 5 недель, последняя содержит сегодня, заканчивается воскресеньем', () {
      final keys = calendarKeys(_d('2026-12-11'));
      expect(keys.length, 35);
      expect(keys.first, '2026-11-09');
      expect(keys.last, '2026-12-13');
      expect(keys.contains('2026-12-11'), isTrue);
    });
  });

  group('серия', () {
    const goal = 5;

    test('подряд засчитанные дни до сегодня', () {
      final r = computeStreak(_log(_range('2026-12-07', '2026-12-11')), _d('2026-12-11'), goal);
      expect(r.current, 5);
      expect(r.best, 5);
      expect(r.todayDone, isTrue);
    });

    test('сегодня ещё не засчитан: серия считается до вчера и не обнуляется', () {
      final log = _log(_range('2026-12-07', '2026-12-10'));
      var r = computeStreak(log, _d('2026-12-11'), goal);
      expect(r.current, 4);
      expect(r.todayDone, isFalse);
      // сегодня сделано меньше цели: всё равно не обнуляется
      log['2026-12-11'] = DayEntry(done: 2);
      r = computeStreak(log, _d('2026-12-11'), goal);
      expect(r.current, 4);
      // цель выполнена: серия растёт
      log['2026-12-11'] = DayEntry(done: 5);
      r = computeStreak(log, _d('2026-12-11'), goal);
      expect(r.current, 5);
    });

    test('цель не выполнена в прошлом дне: серия обрывается, лучшая сохраняется', () {
      final log = _log([..._range('2026-12-01', '2026-12-05'), '2026-12-07', '2026-12-08']);
      log['2026-12-06'] = DayEntry(done: 4); // на один меньше цели
      final r = computeStreak(log, _d('2026-12-08'), goal);
      expect(r.current, 2);
      expect(r.best, 5);
    });

    test('пропущенный вчерашний день и пустое сегодня: серия 0', () {
      final r = computeStreak(_log(['2026-12-08', '2026-12-09']), _d('2026-12-11'), goal);
      expect(r.current, 0);
      expect(r.best, 2);
    });

    test('пустой журнал', () {
      final r = computeStreak({}, _d('2026-12-11'), goal);
      expect(r.current, 0);
      expect(r.best, 0);
      expect(r.frozenDays, isEmpty);
    });

    test('граница месяца и года не рвёт серию', () {
      final r = computeStreak(_log(_range('2026-12-29', '2027-01-03')), _d('2027-01-03'), goal);
      expect(r.current, 6);
    });

    test('переход на летнее время не рвёт серию', () {
      for (final span in [
        ['2026-03-25', '2026-04-02'], // весна в Европе
        ['2026-10-21', '2026-10-29'], // осень в Европе
        ['2026-03-05', '2026-03-12'], // весна в США
      ]) {
        final r = computeStreak(_log(_range(span[0], span[1])), _d(span[1]), goal);
        expect(r.current, daysBetween(span[0], span[1]) + 1);
      }
    });

    test('у дня своя цель: смена цели не переписывает прошлое', () {
      final log = {
        '2026-12-09': DayEntry(done: 3, goal: 3),
        '2026-12-10': DayEntry(done: 3, goal: 3),
        '2026-12-11': DayEntry(done: 5, goal: 5),
      };
      expect(computeStreak(log, _d('2026-12-11'), 5).current, 3);
      // запись без своей цели считается по переданной
      expect(computeStreak({'2026-12-11': DayEntry(done: 3)}, _d('2026-12-11'), 5).current, 0);
      expect(computeStreak({'2026-12-11': DayEntry(done: 3)}, _d('2026-12-11'), 3).current, 1);
    });

    test('системная дата ушла назад: будущие записи не мешают и не удаляются', () {
      final log = _log(_range('2026-12-01', '2026-12-10'));
      final r = computeStreak(log, _d('2026-12-05'), goal);
      expect(r.current, 5);
      expect(log.length, 10); // журнал не тронут

      final store = TrainingLog()..days.addAll(log);
      store.addResult(_d('2026-12-05'), firstTry: true, failed: false, wasNew: false, spentMs: 1000, mastered: 0, total: 1);
      expect(store.days.length, 10);
      expect(store.days['2026-12-05']!.done, 6); // только добавилось, ничего не заменилось
      expect(store.days['2026-12-10']!.done, 5);
    });

    test('лучшая серия: берётся максимум за всю историю', () {
      final log = _log([
        ..._range('2026-11-01', '2026-11-04'), // 4
        ..._range('2026-11-10', '2026-11-16'), // 7
        ..._range('2026-12-01', '2026-12-02'), // 2
      ]);
      final r = computeStreak(log, _d('2026-12-02'), goal);
      expect(r.best, 7);
      expect(r.current, 2);
    });
  });

  group('заморозка', () {
    const goal = 5;

    test('один пропущенный день закрывается заморозкой и не добавляет к серии', () {
      final log = _log(['2026-12-05', '2026-12-06', '2026-12-08', '2026-12-09']);
      final r = computeStreak(log, _d('2026-12-09'), goal, freezesPerMonth: 2);
      expect(r.current, 4);
      expect(r.frozenDays, ['2026-12-07']);
      // без Pro (0 заморозок) серия рвётся
      final free = computeStreak(log, _d('2026-12-09'), goal);
      expect(free.current, 2);
      expect(free.frozenDays, isEmpty);
    });

    test('вчера пропущен, сегодня ещё не сделано: заморозка держит серию', () {
      final log = _log(['2026-12-07', '2026-12-08', '2026-12-10']);
      final r = computeStreak(log, _d('2026-12-11'), goal, freezesPerMonth: 2);
      expect(r.current, 3);
      expect(r.frozenDays, ['2026-12-09']);
    });

    test('два пропущенных подряд заморозкой не закрываются', () {
      final log = _log(['2026-12-05', '2026-12-06', '2026-12-09', '2026-12-10']);
      final r = computeStreak(log, _d('2026-12-10'), goal, freezesPerMonth: 2);
      expect(r.current, 2);
      expect(r.frozenDays, isEmpty);
    });

    test('2 заморозки в месяц: третий одиночный пропуск рвёт серию', () {
      // март: 1 да, 2 нет, 3 да, 4 нет, 5 да, 6 нет, 7 да
      final log = _log(['2026-03-01', '2026-03-03', '2026-03-05', '2026-03-07']);
      final r = computeStreak(log, _d('2026-03-07'), goal, freezesPerMonth: 2);
      expect(r.frozenDays, ['2026-03-02', '2026-03-04']);
      expect(r.best, 3);
      expect(r.current, 1);
    });

    test('лимит считается в календарном месяце, на границе месяцев счётчик новый', () {
      final log = _log(['2026-01-30', '2026-02-01', '2026-02-03']);
      final r = computeStreak(log, _d('2026-02-03'), goal, freezesPerMonth: 1);
      expect(r.frozenDays, ['2026-01-31', '2026-02-02']);
      expect(r.current, 3);
    });

    test('заморозка через границу года', () {
      final log = _log(['2026-12-30', '2027-01-01']);
      final r = computeStreak(log, _d('2027-01-01'), goal, freezesPerMonth: 2);
      expect(r.frozenDays, ['2026-12-31']);
      expect(r.current, 2);
    });
  });

  group('пауза', () {
    const goal = 5;

    test('дни паузы не прерывают серию и не прибавляют к ней', () {
      final log = _log(['2026-12-01', '2026-12-05']);
      final paused = {'2026-12-02', '2026-12-03', '2026-12-04'};
      expect(computeStreak(log, _d('2026-12-05'), goal, pausedDays: paused).current, 2);
      expect(computeStreak(log, _d('2026-12-05'), goal).current, 1); // без паузы рвётся
    });

    test('сегодня на паузе: серия продолжается', () {
      final log = _log(['2026-12-09', '2026-12-10']);
      final r = computeStreak(log, _d('2026-12-12'), goal, pausedDays: {'2026-12-11', '2026-12-12'});
      expect(r.current, 2);
    });

    test('бюджет паузы: не больше 14 дней в календарный год', () {
      final log = TrainingLog();
      expect(log.startPause(_d('2026-06-01'), 10), 10);
      expect(log.startPause(_d('2026-07-01'), 10), 4); // осталось 4 из 14
      expect(pauseDaysInYear(log.pausedDays, '2026'), kPauseDaysPerYear);
      expect(log.startPause(_d('2026-08-01'), 3), 0);
      expect(log.startPause(_d('2027-01-01'), 3), 3); // новый год, новый бюджет
    });

    test('endPause снимает сегодняшний и будущие дни, прошлые остаются', () {
      final log = TrainingLog()..startPause(_d('2026-12-09'), 5); // 9..13
      log.endPause(_d('2026-12-11'));
      expect(log.pausedDays, {'2026-12-09', '2026-12-10'});
    });
  });

  group('недели и точность', () {
    test('weeklyStats группирует по неделям с понедельника', () {
      final log = {
        '2026-12-07': DayEntry(done: 10, firstTry: 5),
        '2026-12-09': DayEntry(done: 10, firstTry: 8),
        '2026-12-01': DayEntry(done: 4, firstTry: 1),
      };
      final w = weeklyStats(log, _d('2026-12-11'));
      expect(w.length, 2);
      expect(w[0].weekStart, '2026-11-30');
      expect(w[0].accuracy, 0.25);
      expect(w[1].weekStart, '2026-12-07');
      expect(w[1].done, 20);
      expect(w[1].accuracy, 0.65);
    });
  });

  group('хранение', () {
    test('сохранение и загрузка, лимит 400 дней, поле goal дня сохраняется', () async {
      SharedPreferences.setMockInitialValues({});
      final a = TrainingLog();
      await a.load();
      a.setGoal(10, _d('2026-12-11'));
      var k = '2025-01-01';
      for (var i = 0; i < 420; i++) {
        a.days[k] = DayEntry(done: i, goal: 5);
        k = addDays(k, 1);
      }
      await a.save();
      expect(a.days.length, kLogMaxDays);
      expect(a.days.containsKey('2025-01-01'), isFalse); // старые удалены первыми
      expect(a.days.containsKey(addDays('2025-01-01', 419)), isTrue);

      final b = TrainingLog();
      await b.load();
      expect(b.days.length, kLogMaxDays);
      expect(b.goal, 10);
      expect(b.days[addDays('2025-01-01', 419)]!.goal, 5);
    });

    test('повреждённый журнал не роняет загрузку', () async {
      SharedPreferences.setMockInitialValues({kTrainingLogKey: '{не json'});
      final a = TrainingLog();
      await a.load();
      expect(a.days, isEmpty);
      expect(a.goal, kDailyGoal);
    });

    test('цель допускает только 3, 5, 10; смена цели меняет сегодня, но не прошлое', () {
      final a = TrainingLog();
      a.addResult(_d('2026-12-10'), firstTry: true, failed: false, wasNew: false, spentMs: 0, mastered: 0, total: 0);
      a.addResult(_d('2026-12-11'), firstTry: true, failed: false, wasNew: false, spentMs: 0, mastered: 0, total: 0);
      a.setGoal(7, _d('2026-12-11'));
      expect(a.goal, kDailyGoal); // 7 не допускается
      a.setGoal(3, _d('2026-12-11'));
      expect(a.days['2026-12-11']!.goal, 3);
      expect(a.days['2026-12-10']!.goal, kDailyGoal);
    });

    test('addResult считает done, firstTry, failed, newSeen, ms и снимки', () {
      final a = TrainingLog();
      final now = _d('2026-12-11');
      a.addResult(now, firstTry: true, failed: false, wasNew: true, spentMs: 4000, mastered: 1, total: 10);
      a.addResult(now, firstTry: false, failed: false, wasNew: false, spentMs: 9000, mastered: 1, total: 10);
      a.addResult(now, firstTry: false, failed: true, wasNew: true, spentMs: 2000, mastered: 2, total: 11);
      final e = a.days['2026-12-11']!;
      expect(e.done, 3);
      expect(e.firstTry, 1);
      expect(e.failed, 1);
      expect(e.newSeen, 2);
      expect(e.ms, 15000);
      expect(e.masteredSnapshot, 2);
      expect(e.totalSnapshot, 11);
    });
  });

  group('экспорт и импорт', () {
    test('круг: экспорт, импорт в пустой журнал даёт то же самое', () {
      final a = TrainingLog()..goal = 10;
      a.days['2026-12-10'] = DayEntry(done: 7, firstTry: 4, failed: 1, newSeen: 2, ms: 5000, goal: 10);
      a.startPause(_d('2026-12-11'), 2);
      final b = TrainingLog();
      expect(b.importJson(a.exportJson()), 1);
      expect(b.goal, 10);
      expect(b.days['2026-12-10']!.done, 7);
      expect(b.days['2026-12-10']!.firstTry, 4);
      expect(b.pausedDays, {'2026-12-11', '2026-12-12'});
    });

    test('импорт объединяет и ничего не удаляет; для дня берётся запись с большим done', () {
      final a = TrainingLog();
      a.days['2026-12-09'] = DayEntry(done: 9);
      a.days['2026-12-10'] = DayEntry(done: 2);
      final incoming = jsonEncode({
        'v': 1,
        'days': {
          '2026-12-10': {'done': 6},
          '2026-12-09': {'done': 1},
          '2026-12-08': {'done': 5},
          '2026-13-45': {'done': 99}, // неверная дата отбрасывается
        },
      });
      expect(a.importJson(incoming), 2);
      expect(a.days['2026-12-09']!.done, 9);
      expect(a.days['2026-12-10']!.done, 6);
      expect(a.days['2026-12-08']!.done, 5);
      expect(a.days.containsKey('2026-13-45'), isFalse);
    });

    test('не журнал: FormatException и журнал не меняется', () {
      final a = TrainingLog()..days['2026-12-09'] = DayEntry(done: 3);
      expect(() => a.importJson('не json'), throwsFormatException);
      expect(() => a.importJson('{"x":1}'), throwsFormatException);
      expect(() => a.importJson('[1,2]'), throwsFormatException);
      expect(a.days.length, 1);
    });
  });
}
