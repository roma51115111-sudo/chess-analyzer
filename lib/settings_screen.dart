import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';

import 'glass.dart';
import 'mistake_event.dart';
import 'settings.dart';
import 'voice.dart';

/// Экран настроек: глубина разбора, озвучка, пороги цейтнота.
/// Значения сохраняются сразу, отдельной кнопки «Сохранить» нет.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _s = AppSettings.instance;
  final FlutterTts _tts = FlutterTts();

  // Значения во время перетаскивания ползунка: в хранилище пишем только в конце жеста.
  late double _rate = _s.voiceRate;
  late double _pitch = _s.voicePitch;
  late TimeTroubleConfig _tt = _s.timeTrouble;

  List<RuVoice> _voices = const [];
  bool _voicesLoaded = false;

  @override
  void initState() {
    super.initState();
    _s.addListener(_sync);
    _s.load().then((_) => _sync());
    _loadVoices();
  }

  @override
  void dispose() {
    _s.removeListener(_sync);
    _tts.stop();
    super.dispose();
  }

  void _sync() {
    if (!mounted) return;
    setState(() {
      _rate = _s.voiceRate;
      _pitch = _s.voicePitch;
      _tt = _s.timeTrouble;
    });
  }

  Future<void> _loadVoices() async {
    final v = await listRussianVoices(_tts);
    if (!mounted) return;
    setState(() {
      _voices = v;
      _voicesLoaded = true;
    });
  }

  Future<void> _preview() async {
    await _tts.stop();
    await applyVoiceSettings(_tts, _s);
    await _tts.speak('Так звучит комментатор. Ход конём на эф три был сильным, а вот ладью вы оставили без защиты.');
  }

  Future<void> _confirmReset() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Сбросить настройки?'),
        content: const Text('Режим разбора, голос и пороги цейтнота вернутся к значениям по умолчанию.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(110, 44)),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Сбросить'),
          ),
        ],
      ),
    );
    if (ok == true) await _s.resetAll();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Настройки')),
      body: GlassBackground(
        maxWidth: 760,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            _analysisCard(),
            const SizedBox(height: 14),
            _voiceCard(),
            const SizedBox(height: 14),
            _troubleCard(),
            const SizedBox(height: 18),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _confirmReset,
                icon: const Icon(Icons.restart_alt_rounded, size: 18),
                label: const Text('Сбросить все настройки'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------- Глубина разбора ----------

  Widget _analysisCard() {
    final mode = _s.mode;
    final one = estimateGameSeconds(mode);
    return GlassCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SectionHeader(
          icon: Icons.speed_rounded,
          title: 'Глубина разбора',
          subtitle: 'Сколько времени Stockfish думает над каждой позицией',
        ),
        const SizedBox(height: 14),
        SegmentedButton<AnalysisMode>(
          showSelectedIcon: false,
          segments: [
            for (final m in AnalysisMode.values)
              ButtonSegment(
                value: m,
                label: Text(kAnalysisModeRu[m]!),
                tooltip: '${kAnalysisMovetimeMs[m]} мс на позицию',
              ),
          ],
          selected: {mode},
          onSelectionChanged: (v) => _s.setMode(v.first),
        ),
        const SizedBox(height: 10),
        Text(kAnalysisModeHintRu[mode]!, style: const TextStyle(color: kGlassMuted, fontSize: 13)),
        const SizedBox(height: 6),
        Text(
          '${kAnalysisMovetimeMs[mode]} мс на позицию · партия в 40 ходов ≈ ${_fmtDuration(one)}, '
          '50 партий ≈ ${_fmtDuration(one * 50)}',
          style: const TextStyle(fontSize: 13),
        ),
        const SizedBox(height: 6),
        const Text(
          'Действует на новые разборы. Уже разобранные партии не пересчитываются. '
          'Время зависит от компьютера, цифры примерные.',
          style: TextStyle(color: kGlassMuted, fontSize: 12),
        ),
      ]),
    );
  }

  // ---------- Голос ----------

  Widget _voiceCard() {
    final on = _s.voiceEnabled;
    final current = _voices.any((v) => v.name == _s.voiceName) ? _s.voiceName : null;
    return GlassCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SectionHeader(
          icon: Icons.record_voice_over_rounded,
          title: 'Голос комментатора',
          subtitle: 'Озвучка комментариев при переключении ходов',
        ),
        const SizedBox(height: 6),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Озвучивать комментарии'),
          value: on,
          onChanged: _s.setVoiceEnabled,
        ),
        Opacity(
          opacity: on ? 1 : 0.45,
          child: IgnorePointer(
            ignoring: !on,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _SliderRow(
                label: 'Скорость',
                valueText: '${(_rate / kDefaultVoiceRate * 100).round()}%',
                value: _rate,
                min: kVoiceRateMin,
                max: kVoiceRateMax,
                divisions: 30,
                onChanged: (v) => setState(() => _rate = v),
                onChangeEnd: _s.setVoiceRate,
              ),
              _SliderRow(
                label: 'Высота',
                valueText: _pitch.toStringAsFixed(2).replaceAll('.', ','),
                value: _pitch,
                min: kVoicePitchMin,
                max: kVoicePitchMax,
                divisions: 20,
                onChanged: (v) => setState(() => _pitch = v),
                onChangeEnd: _s.setVoicePitch,
              ),
              const SizedBox(height: 6),
              Row(children: [
                const Text('Голос', style: TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(width: 16),
                Expanded(
                  child: DropdownButton<String?>(
                    isExpanded: true,
                    value: current,
                    items: [
                      const DropdownMenuItem<String?>(value: null, child: Text('По умолчанию')),
                      for (final v in _voices)
                        DropdownMenuItem<String?>(value: v.name, child: Text(v.name, overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: (name) {
                      final v = _voices.where((e) => e.name == name).firstOrNull;
                      _s.setVoice(name: name, locale: v?.locale);
                    },
                  ),
                ),
              ]),
              if (_voicesLoaded && _voices.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: Text(
                    'Русские голоса не найдены. Установите русский голос в настройках синтеза речи системы.',
                    style: TextStyle(color: Colors.amberAccent, fontSize: 12),
                  ),
                ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: _preview,
                  icon: const Icon(Icons.volume_up_rounded, size: 18),
                  label: const Text('Прослушать пример'),
                ),
              ),
            ]),
          ),
        ),
      ]),
    );
  }

  // ---------- Цейтнот ----------

  Widget _troubleCard() {
    final pct = (_tt.fraction * 100).round();
    return GlassCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SectionHeader(
          icon: Icons.timer_rounded,
          title: 'Пороги цейтнота',
          subtitle: 'Остаток на часах меньше порога — ход сделан в цейтноте',
        ),
        const SizedBox(height: 10),
        const Text(
          'Порог = меньшее из двух: доля базового времени партии и потолок в секундах.',
          style: TextStyle(color: kGlassMuted, fontSize: 12),
        ),
        const SizedBox(height: 4),
        _SliderRow(
          label: 'Доля базового времени',
          valueText: '$pct%',
          value: _tt.fraction,
          min: kTroubleFractionMin,
          max: kTroubleFractionMax,
          divisions: 25,
          onChanged: (v) => setState(() => _tt = _tt.copyWith(fraction: _round2(v))),
          onChangeEnd: (v) => _s.setTimeTrouble(_tt.copyWith(fraction: _round2(v))),
        ),
        _SliderRow(
          label: 'Потолок (блиц, рапид)',
          valueText: '${_tt.capSec} с',
          value: _tt.capSec.toDouble(),
          min: kTroubleCapMin.toDouble(),
          max: kTroubleCapMax.toDouble(),
          divisions: (kTroubleCapMax - kTroubleCapMin) ~/ 5,
          onChanged: (v) => setState(() => _tt = _tt.copyWith(capSec: v.round())),
          onChangeEnd: (v) => _s.setTimeTrouble(_tt.copyWith(capSec: v.round())),
        ),
        _SliderRow(
          label: 'Потолок для пули',
          valueText: '${_tt.bulletCapSec} с',
          value: _tt.bulletCapSec.toDouble(),
          min: kTroubleBulletCapMin.toDouble(),
          max: kTroubleBulletCapMax.toDouble(),
          divisions: kTroubleBulletCapMax - kTroubleBulletCapMin,
          onChanged: (v) => setState(() => _tt = _tt.copyWith(bulletCapSec: v.round())),
          onChangeEnd: (v) => _s.setTimeTrouble(_tt.copyWith(bulletCapSec: v.round())),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.white.withOpacity(0.06),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Что это значит', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
            const SizedBox(height: 6),
            _example('Пуля 1+0', _tt.limitSec(60, 'bullet')),
            _example('Блиц 3+2', _tt.limitSec(180, 'blitz')),
            _example('Рапид 10+0', _tt.limitSec(600, 'rapid')),
          ]),
        ),
        const SizedBox(height: 8),
        const Text(
          'Пороги применяются к новым разборам и к экрану «Время». В уже сохранённых итогах '
          '(слабости, статистика) цейтнот остаётся посчитанным по прежним порогам.',
          style: TextStyle(color: kGlassMuted, fontSize: 12),
        ),
        const SizedBox(height: 6),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _tt == TimeTroubleConfig.defaults ? null : () => _s.setTimeTrouble(TimeTroubleConfig.defaults),
            icon: const Icon(Icons.restart_alt_rounded, size: 18),
            label: const Text('Пороги по умолчанию'),
          ),
        ),
      ]),
    );
  }

  Widget _example(String name, double sec) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 1),
        child: Text('$name: цейтнот, когда на часах меньше ${_fmtSec(sec)}', style: const TextStyle(fontSize: 13)),
      );
}

double _round2(double v) => (v * 100).roundToDouble() / 100;

/// «27 с» или «9,5 с».
String _fmtSec(double v) {
  final r = v.roundToDouble();
  return r == v ? '${r.toInt()} с' : '${v.toStringAsFixed(1).replaceAll('.', ',')} с';
}

/// «12 с», «3 мин», «1 ч 20 мин».
String _fmtDuration(double sec) {
  if (sec < 90) return '${sec.round()} с';
  final min = (sec / 60).round();
  if (min < 90) return '$min мин';
  return '${min ~/ 60} ч ${min % 60} мин';
}

class _SliderRow extends StatelessWidget {
  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  const _SliderRow({
    required this.label,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.onChanged,
    required this.onChangeEnd,
  });

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(children: [
            Expanded(child: Text(label, style: const TextStyle(fontWeight: FontWeight.w700))),
            Text(valueText, style: const TextStyle(color: kGlassMuted)),
          ]),
        ),
        Slider(
          value: value.clamp(min, max).toDouble(),
          min: min,
          max: max,
          divisions: divisions,
          onChanged: onChanged,
          onChangeEnd: onChangeEnd,
        ),
      ]);
}
