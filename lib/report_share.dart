import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:path_provider/path_provider.dart';

import 'report_export.dart';
import 'report_pdf.dart';
import 'weakness_profile.dart' show InsightBar;

Future<Directory> _outDir() async {
  final docs = await getApplicationDocumentsDirectory();
  final dir = Directory('${docs.path}${Platform.pathSeparator}ChessAnalyzer');
  if (!await dir.exists()) await dir.create(recursive: true);
  return dir;
}

String _stamp() {
  final n = DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${n.year}${two(n.month)}${two(n.day)}_${two(n.hour)}${two(n.minute)}${two(n.second)}';
}

/// Открывает проводник Windows с выделенным файлом.
Future<void> revealInExplorer(String path) async {
  if (Platform.isWindows) await Process.run('explorer.exe', ['/select,', path]);
}

void _savedSnack(ScaffoldMessengerState m, String what, String path) => m.showSnackBar(SnackBar(
      content: Text('$what сохранён: $path'),
      action: SnackBarAction(label: 'Показать', onPressed: () => revealInExplorer(path)),
    ));

/// Сохраняет отчёт в PDF в «Документы\ChessAnalyzer».
Future<void> exportReportPdf(BuildContext context, ReportModel model) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    final fonts = await loadReportFonts();
    final bytes = await renderReportPdf(model, regularFont: fonts.$1, boldFont: fonts.$2);
    final file = File('${(await _outDir()).path}${Platform.pathSeparator}weakness_profile_${_stamp()}.pdf');
    await file.writeAsBytes(bytes);
    _savedSnack(messenger, 'PDF', file.path);
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('Не удалось сохранить PDF: ${e.toString().replaceFirst('Exception: ', '')}')));
  }
}

/// Диалог с карточкой для публикации: сохранить PNG или скопировать текст.
Future<void> showShareCard(BuildContext context, ReportModel model) =>
    showDialog<void>(context: context, builder: (_) => _ShareCardDialog(model));

class _ShareCardDialog extends StatefulWidget {
  final ReportModel model;
  const _ShareCardDialog(this.model);

  @override
  State<_ShareCardDialog> createState() => _ShareCardDialogState();
}

class _ShareCardDialogState extends State<_ShareCardDialog> {
  final _key = GlobalKey();
  bool _busy = false;

  Future<void> _savePng() async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      final boundary = _key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 2); // 540×675 -> 1080×1350
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('${(await _outDir()).path}${Platform.pathSeparator}share_${_stamp()}.png');
      await file.writeAsBytes(data!.buffer.asUint8List());
      _savedSnack(messenger, 'Картинка', file.path);
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Не удалось сохранить картинку: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copyText() async {
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: widget.model.shareText));
    messenger.showSnackBar(const SnackBar(content: Text('Текст скопирован')));
  }

  @override
  Widget build(BuildContext context) => Dialog(
        insetPadding: const EdgeInsets.all(16),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Flexible(
              child: FittedBox(
                fit: BoxFit.contain,
                child: RepaintBoundary(key: _key, child: ShareCard(widget.model)),
              ),
            ),
            const SizedBox(height: 14),
            Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
              FilledButton.icon(
                onPressed: _busy ? null : _savePng,
                icon: const Icon(Icons.image_outlined, size: 18),
                label: const Text('Сохранить PNG'),
              ),
              OutlinedButton.icon(
                onPressed: _copyText,
                icon: const Icon(Icons.copy_rounded, size: 18),
                label: const Text('Копировать текст'),
              ),
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Закрыть')),
            ]),
          ]),
        ),
      );
}

/// Карточка 540×675 (4:5), в PNG получается 1080×1350. Только главный вывод: без тарифа и без ника соперников.
class ShareCard extends StatelessWidget {
  final ReportModel model;
  const ShareCard(this.model, {super.key});

  @override
  Widget build(BuildContext context) {
    final main = model.sections.firstWhere(
      (s) => s.heading.startsWith('Главная слабость'),
      orElse: () => model.sections.first,
    );
    final List<InsightBar> bars = main.bars.take(4).toList();
    final maxV = bars.fold<double>(0, (a, b) => b.value > a ? b.value : a);
    return SizedBox(
      width: 540,
      height: 675,
      child: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF14284A), Color(0xFF04070D)],
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(36),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('CHESS ANALYZER',
                style: TextStyle(color: Color(0xFF4A9BFF), fontSize: 13, fontWeight: FontWeight.w800, letterSpacing: 2)),
            const SizedBox(height: 10),
            Text(model.title, style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w800)),
            const SizedBox(height: 28),
            Text(model.headline,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white, fontSize: 32, height: 1.15, fontWeight: FontWeight.w900)),
            const SizedBox(height: 22),
            Text(main.lines.isEmpty ? '' : main.lines.last,
                maxLines: 5,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Color(0xFFB8C4D9), fontSize: 15, height: 1.4)),
            const Spacer(),
            for (final b in bars)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(children: [
                  SizedBox(
                    width: 150,
                    child: Text(b.label,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white70, fontSize: 12)),
                  ),
                  Container(
                    width: maxV <= 0 ? 2 : 230 * (b.value / maxV).clamp(0.02, 1.0),
                    height: 10,
                    decoration: BoxDecoration(
                      color: b.highlight ? const Color(0xFFE5484D) : const Color(0xFF4A9BFF),
                      borderRadius: BorderRadius.circular(5),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(b.valueRu, style: const TextStyle(color: Colors.white54, fontSize: 11)),
                ]),
              ),
            const SizedBox(height: 14),
            Text(model.subtitle, style: const TextStyle(color: Colors.white38, fontSize: 11)),
          ]),
        ),
      ),
    );
  }
}
