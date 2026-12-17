import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_tts/flutter_tts.dart';

import 'settings.dart';

/// Системный голос, доступный для озвучки.
class RuVoice {
  final String name;
  final String locale;
  const RuVoice(this.name, this.locale);

  @override
  bool operator ==(Object other) => other is RuVoice && other.name == name && other.locale == locale;

  @override
  int get hashCode => Object.hash(name, locale);
}

/// Разбирает ответ [FlutterTts.getVoices] и оставляет русские голоса.
/// Платформы возвращают список словарей с полями name и locale; всё остальное пропускаем.
List<RuVoice> parseRuVoices(dynamic raw) {
  if (raw is! List) return const [];
  final out = <RuVoice>[];
  for (final v in raw) {
    if (v is! Map) continue;
    final name = v['name']?.toString();
    final locale = v['locale']?.toString() ?? '';
    if (name == null || name.isEmpty) continue;
    final isRu = locale.toLowerCase().replaceAll('_', '-').startsWith('ru');
    if (isRu) out.add(RuVoice(name, locale));
  }
  out.sort((a, b) => a.name.compareTo(b.name));
  return out;
}

Future<List<RuVoice>> listRussianVoices(FlutterTts tts) async {
  try {
    return parseRuVoices(await tts.getVoices);
  } catch (e) {
    debugPrint('tts: не удалось получить список голосов: $e');
    return const [];
  }
}

/// Применяет настройки озвучки к [tts]. Выбранный голос мог пропасть из системы:
/// тогда остаётся голос по умолчанию для ru-RU.
Future<void> applyVoiceSettings(FlutterTts tts, AppSettings s) async {
  await tts.setLanguage('ru-RU');
  await tts.setSpeechRate(s.voiceRate);
  await tts.setPitch(s.voicePitch);
  await tts.setVolume(1.0);
  final name = s.voiceName;
  if (name != null) {
    try {
      await tts.setVoice({'name': name, 'locale': s.voiceLocale ?? 'ru-RU'});
    } catch (e) {
      debugPrint('tts: голос "$name" недоступен: $e');
    }
  }
}
