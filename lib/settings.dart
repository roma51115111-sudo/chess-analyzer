import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'mistake_event.dart';

/// Режим разбора: сколько времени движок думает над каждой позицией.
enum AnalysisMode { fast, normal, deep }

/// Время Stockfish на позицию, мс. «Обычно» = прежнее значение, зашитое в main.dart (150 мс).
const Map<AnalysisMode, int> kAnalysisMovetimeMs = {
  AnalysisMode.fast: 60,
  AnalysisMode.normal: 150,
  AnalysisMode.deep: 500,
};

const Map<AnalysisMode, String> kAnalysisModeRu = {
  AnalysisMode.fast: 'Быстро',
  AnalysisMode.normal: 'Обычно',
  AnalysisMode.deep: 'Глубоко',
};

const Map<AnalysisMode, String> kAnalysisModeHintRu = {
  AnalysisMode.fast: 'Грубее: подходит, чтобы быстро пройтись по многим партиям.',
  AnalysisMode.normal: 'Баланс скорости и точности (как раньше).',
  AnalysisMode.deep: 'Точнее оценки и объяснения, но заметно дольше.',
};

/// Сколько позиций движок оценивает в партии из [moves] ходов (по две позиции на ход + начальная).
int positionsForMoves(int moves) => moves * 2 + 1;

/// Грубая оценка времени разбора одной партии, сек. Без накладных расходов на запуск движка.
double estimateGameSeconds(AnalysisMode mode, {int moves = 40}) =>
    positionsForMoves(moves) * kAnalysisMovetimeMs[mode]! / 1000.0;

// ---------- Озвучка ----------

const double kDefaultVoiceRate = 0.48;
const double kDefaultVoicePitch = 1.0;
const double kVoiceRateMin = 0.2;
const double kVoiceRateMax = 0.8;
const double kVoicePitchMin = 0.5;
const double kVoicePitchMax = 1.5;

// ---------- Границы порогов цейтнота ----------

const double kTroubleFractionMin = 0.05;
const double kTroubleFractionMax = 0.30;
const int kTroubleCapMin = 10;
const int kTroubleCapMax = 90;
const int kTroubleBulletCapMin = 5;
const int kTroubleBulletCapMax = 30;

/// Приводит пороги к допустимым границам (на случай порченых или старых данных).
TimeTroubleConfig clampTroubleConfig(TimeTroubleConfig c) => TimeTroubleConfig(
      fraction: c.fraction.clamp(kTroubleFractionMin, kTroubleFractionMax).toDouble(),
      capSec: c.capSec.clamp(kTroubleCapMin, kTroubleCapMax).toInt(),
      bulletCapSec: c.bulletCapSec.clamp(kTroubleBulletCapMin, kTroubleBulletCapMax).toInt(),
    );

/// Настройки приложения. Хранятся локально (shared_preferences), как и остальные данные.
///
/// Пороги цейтнота при загрузке и изменении подставляются в [TimeTroubleConfig.current],
/// поэтому весь код, который зовёт isTimeTrouble, использует их без передачи параметров.
class AppSettings extends ChangeNotifier {
  static final AppSettings instance = AppSettings._();
  AppSettings._();
  @visibleForTesting
  AppSettings.forTest();

  static const _modeKey = 'settings_analysis_mode';
  static const _voiceOnKey = 'settings_voice_enabled';
  static const _voiceRateKey = 'settings_voice_rate';
  static const _voicePitchKey = 'settings_voice_pitch';
  static const _voiceNameKey = 'settings_voice_name';
  static const _voiceLocaleKey = 'settings_voice_locale';
  static const _tFractionKey = 'settings_trouble_fraction';
  static const _tCapKey = 'settings_trouble_cap';
  static const _tBulletKey = 'settings_trouble_bullet_cap';

  AnalysisMode mode = AnalysisMode.normal;
  bool voiceEnabled = true;
  double voiceRate = kDefaultVoiceRate;
  double voicePitch = kDefaultVoicePitch;

  /// Имя системного голоса; null — голос по умолчанию для ru-RU.
  String? voiceName;
  String? voiceLocale;

  TimeTroubleConfig timeTrouble = TimeTroubleConfig.defaults;

  bool _loaded = false;

  int get movetimeMs => kAnalysisMovetimeMs[mode]!;

  /// Читает сохранённые значения. Повторный вызов ничего не делает.
  Future<void> load() async {
    if (_loaded) return;
    try {
      final p = await SharedPreferences.getInstance();
      final m = p.getString(_modeKey);
      mode = AnalysisMode.values.where((e) => e.name == m).firstOrNull ?? AnalysisMode.normal;
      voiceEnabled = p.getBool(_voiceOnKey) ?? true;
      voiceRate = (p.getDouble(_voiceRateKey) ?? kDefaultVoiceRate).clamp(kVoiceRateMin, kVoiceRateMax).toDouble();
      voicePitch =
          (p.getDouble(_voicePitchKey) ?? kDefaultVoicePitch).clamp(kVoicePitchMin, kVoicePitchMax).toDouble();
      voiceName = p.getString(_voiceNameKey);
      voiceLocale = p.getString(_voiceLocaleKey);
      timeTrouble = clampTroubleConfig(TimeTroubleConfig(
        fraction: p.getDouble(_tFractionKey) ?? kTimeTroubleFraction,
        capSec: p.getInt(_tCapKey) ?? kTimeTroubleSec,
        bulletCapSec: p.getInt(_tBulletKey) ?? kTimeTroubleSecBullet,
      ));
    } catch (_) {
      // не удалось прочитать хранилище: остаются значения по умолчанию
    }
    TimeTroubleConfig.current = timeTrouble;
    _loaded = true;
    notifyListeners();
  }

  Future<void> setMode(AnalysisMode m) async {
    await load();
    mode = m;
    notifyListeners();
    await _save((p) => p.setString(_modeKey, m.name));
  }

  Future<void> setVoiceEnabled(bool v) async {
    await load();
    voiceEnabled = v;
    notifyListeners();
    await _save((p) => p.setBool(_voiceOnKey, v));
  }

  Future<void> setVoiceRate(double v) async {
    await load();
    voiceRate = v.clamp(kVoiceRateMin, kVoiceRateMax).toDouble();
    notifyListeners();
    await _save((p) => p.setDouble(_voiceRateKey, voiceRate));
  }

  Future<void> setVoicePitch(double v) async {
    await load();
    voicePitch = v.clamp(kVoicePitchMin, kVoicePitchMax).toDouble();
    notifyListeners();
    await _save((p) => p.setDouble(_voicePitchKey, voicePitch));
  }

  /// null — вернуться к голосу по умолчанию.
  Future<void> setVoice({String? name, String? locale}) async {
    await load();
    voiceName = name;
    voiceLocale = name == null ? null : locale;
    notifyListeners();
    await _save((p) async {
      if (name == null) {
        await p.remove(_voiceNameKey);
        await p.remove(_voiceLocaleKey);
      } else {
        await p.setString(_voiceNameKey, name);
        if (locale == null) {
          await p.remove(_voiceLocaleKey);
        } else {
          await p.setString(_voiceLocaleKey, locale);
        }
      }
    });
  }

  /// Новые пороги применяются сразу ко всем последующим расчётам (см. [TimeTroubleConfig.current]).
  Future<void> setTimeTrouble(TimeTroubleConfig c) async {
    await load();
    timeTrouble = clampTroubleConfig(c);
    TimeTroubleConfig.current = timeTrouble;
    notifyListeners();
    await _save((p) async {
      await p.setDouble(_tFractionKey, timeTrouble.fraction);
      await p.setInt(_tCapKey, timeTrouble.capSec);
      await p.setInt(_tBulletKey, timeTrouble.bulletCapSec);
    });
  }

  /// Сбрасывает все настройки на значения по умолчанию.
  Future<void> resetAll() async {
    await load();
    mode = AnalysisMode.normal;
    voiceEnabled = true;
    voiceRate = kDefaultVoiceRate;
    voicePitch = kDefaultVoicePitch;
    voiceName = null;
    voiceLocale = null;
    timeTrouble = TimeTroubleConfig.defaults;
    TimeTroubleConfig.current = timeTrouble;
    notifyListeners();
    await _save((p) async {
      for (final k in [
        _modeKey,
        _voiceOnKey,
        _voiceRateKey,
        _voicePitchKey,
        _voiceNameKey,
        _voiceLocaleKey,
        _tFractionKey,
        _tCapKey,
        _tBulletKey,
      ]) {
        await p.remove(k);
      }
    });
  }

  /// Ошибка записи не должна ломать интерфейс: значение уже применено в памяти.
  Future<void> _save(Future<Object?> Function(SharedPreferences p) write) async {
    try {
      await write(await SharedPreferences.getInstance());
    } catch (e) {
      debugPrint('settings: не удалось сохранить: $e');
    }
  }
}
