import 'dart:async';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'loading.dart';

/// Заставка при запуске: показывается поверх приложения один раз за запуск.
/// Всегда проигрывается целиком, даже если приложение под ней уже загрузилось,
/// затем плавно растворяется и открывает главный экран.
class SplashGate extends StatefulWidget {
  final Widget child;
  const SplashGate({super.key, required this.child});

  /// Можно ли пропустить заставку кликом или клавишей.
  /// Поставьте false, чтобы она всегда доигрывала до конца.
  static const bool allowSkip = true;

  /// Длительность плавного перехода в приложение.
  static const Duration fadeOut = Duration(milliseconds: 800);

  /// Живёт, пока работает процесс приложения.
  static bool _shown = false;

  @override
  State<SplashGate> createState() => _SplashGateState();
}

class _SplashGateState extends State<SplashGate> {
  late bool _done = SplashGate._shown || !AnimWebView.supported;
  // Приложение строится не сразу, а в конце ролика: пока идёт заставка,
  // оно не занимает процессор и не мешает анимации.
  late bool _appReady = _done;
  Timer? _safety;
  String? _error;
  DateTime? _startedAt;

  @override
  void initState() {
    super.initState();
    if (!_done) {
      SplashGate._shown = true;
      HardwareKeyboard.instance.addHandler(_onKey);
      // страховка на случай, если WebView завис ещё до старта ролика
      _safety = Timer(const Duration(seconds: 15), _finish);
    }
  }

  // ролик пошёл: теперь ждём его конца (страховка — 10 секунд от старта)
  void _onStarted() {
    _startedAt = DateTime.now();
    _safety?.cancel();
    _safety = Timer(const Duration(seconds: 10), _finish);
  }

  // пропуск разрешаем не раньше чем через 0,8 с после старта, чтобы не сбить случайным нажатием
  bool get _canSkip =>
      SplashGate.allowSkip &&
      _startedAt != null &&
      DateTime.now().difference(_startedAt!) > const Duration(milliseconds: 800);

  bool _onKey(KeyEvent e) {
    if (_done) return false;
    if (e is KeyDownEvent) {
      if (_canSkip) _finish();
      return true; // клавиши во время заставки не проходят в приложение
    }
    return false;
  }

  void _mountApp() {
    if (!_appReady && mounted) setState(() => _appReady = true);
  }

  // WebView не запустился: в режиме отладки показываем причину на экране
  void _fail() {
    if (kDebugMode && LoaderAsset.lastError != null && !_done && mounted) {
      _safety?.cancel();
      _safety = Timer(const Duration(seconds: 10), _finish);
      setState(() => _error = LoaderAsset.lastError);
    } else {
      _finish();
    }
  }

  void _finish() {
    if (_done || !mounted) return;
    _safety?.cancel();
    HardwareKeyboard.instance.removeHandler(_onKey);
    setState(() {
      _done = true;
      _appReady = true;
    });
  }

  @override
  void dispose() {
    _safety?.cancel();
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(children: [
        _appReady ? widget.child : const SizedBox.shrink(),
        Positioned.fill(
          child: AnimatedSwitcher(
            duration: SplashGate.fadeOut,
            switchOutCurve: Curves.easeInOut,
            transitionBuilder: (child, animation) => FadeTransition(opacity: animation, child: child),
            child: _done
                ? const SizedBox.shrink(key: ValueKey('splash-off'))
                : Listener(
                    key: const ValueKey('splash-on'),
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: (_) {
                      if (_canSkip || _error != null) _finish();
                    },
                    child: ColoredBox(
                      color: const Color(0xFF050912),
                      child: _error != null
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Text(
                                  'Заставка не запустилась (WebView):\n$_error\n\nКлик — пропустить',
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(color: Colors.redAccent, fontSize: 13),
                                ),
                              ),
                            )
                          : AnimWebView(
                              mode: 'splash',
                              onStarted: _onStarted,
                              onHold: _mountApp,
                              onDone: _finish,
                              onFailed: _fail,
                            ),
                    ),
                  ),
          ),
        ),
      ]);
}
