import 'package:chess_analyzer/mistake_event.dart';
import 'package:chess_analyzer/settings.dart';
import 'package:chess_analyzer/time_analysis.dart' show troubleLimitSec;
import 'package:chess_analyzer/voice.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TimeTroubleConfig.current = TimeTroubleConfig.defaults;
  });
  tearDown(() => TimeTroubleConfig.current = TimeTroubleConfig.defaults);

  group('режимы разбора', () {
    test('«обычно» — прежние 150 мс, порядок быстро < обычно < глубоко', () {
      expect(kAnalysisMovetimeMs[AnalysisMode.normal], 150);
      expect(kAnalysisMovetimeMs[AnalysisMode.fast]!, lessThan(150));
      expect(kAnalysisMovetimeMs[AnalysisMode.deep]!, greaterThan(150));
      for (final m in AnalysisMode.values) {
        expect(kAnalysisModeRu[m], isNotNull);
        expect(kAnalysisModeHintRu[m], isNotNull);
      }
    });

    test('оценка времени: 40 ходов = 81 позиция', () {
      expect(positionsForMoves(40), 81);
      expect(estimateGameSeconds(AnalysisMode.normal), closeTo(81 * 0.15, 1e-9));
    });

    test('по умолчанию режим «обычно», и он переживает перезапуск', () async {
      final s = AppSettings.forTest();
      await s.load();
      expect(s.mode, AnalysisMode.normal);
      expect(s.movetimeMs, 150);

      await s.setMode(AnalysisMode.deep);
      final again = AppSettings.forTest();
      await again.load();
      expect(again.mode, AnalysisMode.deep);
      expect(again.movetimeMs, kAnalysisMovetimeMs[AnalysisMode.deep]);
    });

    test('неизвестное значение в хранилище -> «обычно»', () async {
      SharedPreferences.setMockInitialValues({'settings_analysis_mode': 'turbo'});
      final s = AppSettings.forTest();
      await s.load();
      expect(s.mode, AnalysisMode.normal);
    });
  });

  group('голос', () {
    test('значения по умолчанию совпадают с прежними из main.dart', () async {
      final s = AppSettings.forTest();
      await s.load();
      expect(s.voiceEnabled, isTrue);
      expect(s.voiceRate, 0.48);
      expect(s.voicePitch, 1.0);
      expect(s.voiceName, isNull);
    });

    test('сохраняется и ограничивается допустимым диапазоном', () async {
      final s = AppSettings.forTest();
      await s.setVoiceEnabled(false);
      await s.setVoiceRate(5);
      await s.setVoicePitch(-1);
      await s.setVoice(name: 'Irina', locale: 'ru-RU');

      final again = AppSettings.forTest();
      await again.load();
      expect(again.voiceEnabled, isFalse);
      expect(again.voiceRate, kVoiceRateMax);
      expect(again.voicePitch, kVoicePitchMin);
      expect(again.voiceName, 'Irina');
      expect(again.voiceLocale, 'ru-RU');

      await again.setVoice(name: null);
      final third = AppSettings.forTest();
      await third.load();
      expect(third.voiceName, isNull);
      expect(third.voiceLocale, isNull);
    });

    test('parseRuVoices: только русские, мусор пропускается, сортировка по имени', () {
      final raw = [
        {'name': 'Pavel', 'locale': 'ru-RU'},
        {'name': 'Zira', 'locale': 'en-US'},
        {'name': 'Irina', 'locale': 'ru_RU'},
        {'name': '', 'locale': 'ru-RU'},
        'не словарь',
        {'locale': 'ru-RU'},
      ];
      final v = parseRuVoices(raw);
      expect(v.map((e) => e.name), ['Irina', 'Pavel']);
      expect(parseRuVoices(null), isEmpty);
      expect(parseRuVoices('x'), isEmpty);
    });
  });

  group('пороги цейтнота', () {
    test('по умолчанию поведение не изменилось (27 с в блице 3+2, 30 с в рапиде, 9/10 с в пуле)', () {
      expect(TimeTroubleConfig.current, TimeTroubleConfig.defaults);
      expect(isTimeTrouble(clockLeftSec: 26, baseSeconds: 180, timeClass: 'blitz'), isTrue);
      expect(isTimeTrouble(clockLeftSec: 27, baseSeconds: 180, timeClass: 'blitz'), isFalse);
      expect(isTimeTrouble(clockLeftSec: 29, baseSeconds: 600, timeClass: 'rapid'), isTrue);
      expect(isTimeTrouble(clockLeftSec: 30, baseSeconds: 600, timeClass: 'rapid'), isFalse);
      expect(isTimeTrouble(clockLeftSec: 8, baseSeconds: 60, timeClass: 'bullet'), isTrue);
      expect(isTimeTrouble(clockLeftSec: 9, baseSeconds: 60, timeClass: 'bullet'), isFalse);
    });

    test('limitSec: min(доля × база, потолок); без базы — потолок', () {
      const c = TimeTroubleConfig(fraction: 0.10, capSec: 45, bulletCapSec: 6);
      expect(c.limitSec(180, 'blitz'), closeTo(18, 1e-9));
      expect(c.limitSec(600, 'rapid'), 45);
      expect(c.limitSec(60, 'bullet'), 6);
      expect(c.limitSec(null, 'blitz'), 45);
      expect(c.limitSec(0, 'bullet'), 6);
    });

    test('isTimeTrouble с явным конфигом не трогает глобальный', () {
      const c = TimeTroubleConfig(capSec: 60);
      expect(isTimeTrouble(clockLeftSec: 45, baseSeconds: 600, timeClass: 'rapid', config: c), isTrue);
      expect(isTimeTrouble(clockLeftSec: 45, baseSeconds: 600, timeClass: 'rapid'), isFalse);
    });

    test('setTimeTrouble сразу меняет isTimeTrouble и troubleLimitSec', () async {
      final s = AppSettings.forTest();
      await s.setTimeTrouble(const TimeTroubleConfig(fraction: 0.20, capSec: 60, bulletCapSec: 15));
      expect(TimeTroubleConfig.current.capSec, 60);
      expect(isTimeTrouble(clockLeftSec: 45, baseSeconds: 600, timeClass: 'rapid'), isTrue);
      expect(troubleLimitSec(600, 'rapid'), 60);
      expect(troubleLimitSec(60, 'bullet'), closeTo(12, 1e-9)); // 20% от 60 с < потолка 15 с
    });

    test('при загрузке сохранённые пороги подставляются в TimeTroubleConfig.current', () async {
      await AppSettings.forTest().setTimeTrouble(const TimeTroubleConfig(fraction: 0.10, capSec: 20, bulletCapSec: 7));
      TimeTroubleConfig.current = TimeTroubleConfig.defaults; // «перезапуск»
      final s = AppSettings.forTest();
      await s.load();
      expect(TimeTroubleConfig.current, const TimeTroubleConfig(fraction: 0.10, capSec: 20, bulletCapSec: 7));
    });

    test('значения вне границ (порча данных, ручная правка) приводятся к допустимым', () async {
      SharedPreferences.setMockInitialValues({
        'settings_trouble_fraction': 5.0,
        'settings_trouble_cap': -3,
        'settings_trouble_bullet_cap': 9999,
      });
      final s = AppSettings.forTest();
      await s.load();
      expect(s.timeTrouble.fraction, kTroubleFractionMax);
      expect(s.timeTrouble.capSec, kTroubleCapMin);
      expect(s.timeTrouble.bulletCapSec, kTroubleBulletCapMax);
    });
  });

  test('resetAll возвращает всё к значениям по умолчанию и чистит хранилище', () async {
    final s = AppSettings.forTest();
    await s.setMode(AnalysisMode.deep);
    await s.setVoiceEnabled(false);
    await s.setVoiceRate(0.7);
    await s.setVoice(name: 'Irina', locale: 'ru-RU');
    await s.setTimeTrouble(const TimeTroubleConfig(fraction: 0.1, capSec: 20, bulletCapSec: 6));

    await s.resetAll();
    expect(s.mode, AnalysisMode.normal);
    expect(s.voiceEnabled, isTrue);
    expect(s.voiceRate, kDefaultVoiceRate);
    expect(s.voiceName, isNull);
    expect(TimeTroubleConfig.current, TimeTroubleConfig.defaults);

    final again = AppSettings.forTest();
    await again.load();
    expect(again.mode, AnalysisMode.normal);
    expect(again.timeTrouble, TimeTroubleConfig.defaults);
    expect((await SharedPreferences.getInstance()).getKeys().where((k) => k.startsWith('settings_')), isEmpty);
  });
}
