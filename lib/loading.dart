import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_windows/webview_windows.dart';

import 'glass.dart';

/// Файл анимации (assets/loader.html) копируется во временную папку:
/// WebView2 не открывает строки больше 2 МБ, а файл весит ~4,5 МБ.
class LoaderAsset {
  static const _name = 'chess_loader_v4.html';
  static Future<File>? _file;

  /// Последняя ошибка запуска WebView (показывается на экране в режиме отладки).
  static String? lastError;

  static Future<File> _prepare() async {
    final data = await rootBundle.load('assets/loader.html');
    final file = File('${Directory.systemTemp.path}${Platform.pathSeparator}$_name');
    if (!await file.exists() || await file.length() != data.lengthInBytes) {
      await file.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        flush: true,
      );
    }
    return file;
  }

  /// Для Android и iOS: страница передаётся строкой, а режим подставляется
  /// прямо в неё (у строки нет адреса с параметрами).
  static Future<String> html(String mode) async {
    final page = await rootBundle.loadString('assets/loader.html', cache: false);
    return page.replaceAll("new URLSearchParams(location.search).get('mode')", "'$mode'");
  }

  /// [mode]: 'splash' (заставка при запуске) или 'loader' (индикатор анализа).
  static Future<String> url(String mode) async {
    final file = await (_file ??= _prepare());
    return Uri.file(file.path).replace(queryParameters: {'mode': mode}).toString();
  }
}

/// WebView с анимацией. Сообщает [onDone], когда заставка закончилась,
/// и [onFailed], если WebView не удалось запустить.
class AnimWebView extends StatefulWidget {
  final String mode;
  final VoidCallback? onDone;
  final VoidCallback? onFailed;

  /// Вызывается, когда ролик реально начал проигрываться.
  final VoidCallback? onStarted;

  /// Вызывается, когда ролик дошёл до финальной паузы (осталось ~0,5 с).
  final VoidCallback? onHold;

  /// Платформы, на которых ролик можно показать.
  static bool get supported => Platform.isWindows || Platform.isAndroid || Platform.isIOS;

  const AnimWebView({
    super.key,
    required this.mode,
    this.onDone,
    this.onFailed,
    this.onStarted,
    this.onHold,
  });

  @override
  State<AnimWebView> createState() => _AnimWebViewState();
}

class _AnimWebViewState extends State<AnimWebView> {
  WebviewController? _web;
  StreamSubscription? _sub;
  WebViewController? _mobile;
  bool _ready = false;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    if (Platform.isWindows) {
      _init();
    } else {
      _initMobile();
    }
  }

  Future<void> _initMobile() async {
    try {
      final ready = Completer<void>();
      final c = WebViewController();
      await c.setJavaScriptMode(JavaScriptMode.unrestricted);
      await c.setBackgroundColor(widget.mode == 'splash' ? const Color(0xFF050912) : Colors.transparent);
      await c.addJavaScriptChannel('AnimBridge', onMessageReceived: (m) {
        if (_disposed) return;
        if (m.message.contains('ready') && !ready.isCompleted) ready.complete();
        if (m.message.contains('hold')) widget.onHold?.call();
        if (m.message.contains('done')) widget.onDone?.call();
      });
      final page = await LoaderAsset.html(widget.mode);
      if (_disposed) return;
      setState(() => _mobile = c);
      await c.loadHtmlString(page, baseUrl: 'https://anim.local/');
      // телефон грузит модели медленнее компьютера
      await ready.future.timeout(const Duration(seconds: 7), onTimeout: () {});
      if (_disposed) return;
      setState(() => _ready = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_disposed) return;
        c.runJavaScript('window.__go && window.__go()').catchError((_) {});
        widget.onStarted?.call();
      });
    } catch (e) {
      debugPrint('Анимация: WebView недоступен: $e');
      LoaderAsset.lastError = '$e';
      if (!_disposed) widget.onFailed?.call();
    }
  }

  Future<void> _init() async {
    final c = WebviewController();
    try {
      await c.initialize();
      if (_disposed) {
        await c.dispose();
        return;
      }
      _web = c;
      // Заставка рисуется на плотном тёмном фоне (без прозрачности: так дешевле для композитора
      // и нет белой вспышки). Индикатору анализа нужна прозрачность, он лежит на стекле.
      await c.setBackgroundColor(widget.mode == 'splash' ? const Color(0xFF050912) : Colors.transparent);
      await c.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);
      final ready = Completer<void>();
      _sub = c.webMessage.listen((m) {
        final msg = m.toString();
        if (msg.contains('ready') && !ready.isCompleted) ready.complete();
        if (msg.contains('hold')) widget.onHold?.call();
        if (msg.contains('done')) widget.onDone?.call();
      });
      // WebView встраиваем в дерево сразу, но невидимым: размер выставляется до старта ролика,
      // и страница не перерисовывается в момент показа (это и давало «подвисание»).
      if (mounted) setState(() {});
      final loaded = c.loadingState
          .firstWhere((s) => s == LoadingState.navigationCompleted)
          .timeout(const Duration(seconds: 8), onTimeout: () => LoadingState.navigationCompleted);
      await c.loadUrl(await LoaderAsset.url(widget.mode));
      await loaded;
      if (_disposed) return;
      // Страница сама прогревается в темноте (модели, шейдеры, ровные кадры) и шлёт 'ready'.
      // Пока её нет, экран остаётся тёмным; по таймауту стартуем в любом случае.
      await ready.future.timeout(Duration(milliseconds: widget.mode == 'splash' ? 6000 : 4000), onTimeout: () {});
      if (_disposed) return;
      setState(() => _ready = true);
      // запускаем сценарий, когда WebView уже на экране
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_disposed) return;
        c.executeScript('window.__go && window.__go()').catchError((_) {});
        widget.onStarted?.call();
      });
    } catch (e) {
      debugPrint('Анимация: WebView недоступен: $e');
      LoaderAsset.lastError = '$e';
      if (!_disposed) widget.onFailed?.call();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _sub?.cancel();
    _web?.dispose();
    _mobile?.loadHtmlString('').catchError((_) {});
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_web == null && _mobile == null) {
      return widget.mode == 'splash'
          ? const SizedBox.expand()
          : const Center(child: SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)));
    }
    // плавное появление из темноты, когда страница готова
    return Stack(fit: StackFit.expand, children: [
      if (!_ready && widget.mode != 'splash')
        const Center(child: SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2))),
      AnimatedOpacity(
        // при нуле Flutter не рисует виджет, и страница на телефоне может не прогреться
        opacity: _ready ? 1 : (_mobile == null ? 0 : 0.01),
        duration: Duration(milliseconds: widget.mode == 'splash' ? 250 : 700),
        curve: Curves.easeOut,
        child: IgnorePointer(
          child: _mobile != null ? WebViewWidget(controller: _mobile!) : Webview(_web!),
        ),
      ),
    ]);
  }
}

/// Индикатор анализа: первая часть ролика, где конь «думает» и прыгает по кругу.
/// Если WebView недоступен (например, на Windows нет WebView2), показывается запасной
/// вариант — прыгающий конь.
/// [progress] от 0 до 1; если null — полоса бесконечная.
class ChessLoader extends StatefulWidget {
  final String label;
  final double? progress;

  /// true — анимация на весь экран, без полосы прогресса и подписи.
  final bool fullscreen;
  const ChessLoader({super.key, this.label = '', this.progress, this.fullscreen = false});

  @override
  State<ChessLoader> createState() => _ChessLoaderState();
}

class _ChessLoaderState extends State<ChessLoader> {
  bool _failed = !AnimWebView.supported;

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return Center(
        child: _FallbackLoader(label: widget.label, progress: widget.progress, showInfo: !widget.fullscreen),
      );
    }
    if (widget.fullscreen) {
      return SizedBox.expand(
        child: AnimWebView(
          mode: 'loader',
          onFailed: () {
            if (mounted) setState(() => _failed = true);
          },
        ),
      );
    }
    return LayoutBuilder(builder: (context, c) {
      final h = c.maxHeight.isFinite ? (c.maxHeight - 80).clamp(200.0, 520.0) : 520.0;
      final w = (c.maxWidth.isFinite ? c.maxWidth : 460.0).clamp(200.0, 460.0);
      return Column(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(
          width: w,
          height: h,
          child: AnimWebView(
            mode: 'loader',
            onFailed: () {
              if (mounted) setState(() => _failed = true);
            },
          ),
        ),
        const SizedBox(height: 8),
        _ProgressAndLabel(label: widget.label, progress: widget.progress),
      ]);
    });
  }
}

class _ProgressAndLabel extends StatelessWidget {
  final String label;
  final double? progress;
  const _ProgressAndLabel({required this.label, this.progress});

  @override
  Widget build(BuildContext context) => Column(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(
          width: 220,
          child: progress == null
              ? ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: const LinearProgressIndicator(minHeight: 6, color: kWinColor),
                )
              : AnimatedBar(value: progress!, color: kWinColor, height: 6),
        ),
        const SizedBox(height: 10),
        Text(label, style: const TextStyle(color: kGlassMuted)),
      ]);
}

/// Запасной вариант: прыгающий шахматный конь.
class _FallbackLoader extends StatefulWidget {
  final String label;
  final double? progress;
  final bool showInfo;
  const _FallbackLoader({required this.label, this.progress, this.showInfo = true});

  @override
  State<_FallbackLoader> createState() => _FallbackLoaderState();
}

class _FallbackLoaderState extends State<_FallbackLoader> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(
          height: 110,
          child: AnimatedBuilder(
            animation: _c,
            builder: (_, __) {
              final t = Curves.easeInOut.transform(_c.value);
              return Stack(alignment: Alignment.bottomCenter, children: [
                Container(
                  width: 46 - 16 * t,
                  height: 8,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(8),
                    color: Colors.white.withOpacity(0.10 - 0.05 * t),
                  ),
                ),
                Positioned(
                  bottom: 8 + 30 * t,
                  child: Text(
                    '♞',
                    style: TextStyle(
                      fontSize: 64,
                      height: 1,
                      color: Color.lerp(Colors.white70, kWinColor, t),
                      shadows: [Shadow(color: kWinColor.withOpacity(0.6 * t), blurRadius: 24)],
                    ),
                  ),
                ),
              ]);
            },
          ),
        ),
        if (widget.showInfo) ...[
          const SizedBox(height: 14),
          _ProgressAndLabel(label: widget.label, progress: widget.progress),
        ],
        if (kDebugMode && LoaderAsset.lastError != null)
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: SizedBox(
              width: 420,
              child: Text(
                'WebView: ${LoaderAsset.lastError}',
                maxLines: 6,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.redAccent, fontSize: 11),
              ),
            ),
          ),
      ]);
}
