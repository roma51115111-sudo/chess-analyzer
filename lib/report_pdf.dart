import 'dart:io';
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'report_export.dart';

/// Кириллицу в PDF выводит встроенный шрифт Windows (Arial, при его отсутствии Segoe UI):
/// шрифт не нужно класть в проект, и лицензия не добавляется к приложению.
Future<(Uint8List, Uint8List?)> loadReportFonts() async {
  const dir = r'C:\Windows\Fonts\';
  for (final names in const [('arial.ttf', 'arialbd.ttf'), ('segoeui.ttf', 'segoeuib.ttf')]) {
    final regular = File('$dir${names.$1}');
    if (!await regular.exists()) continue;
    final bold = File('$dir${names.$2}');
    return (await regular.readAsBytes(), await bold.exists() ? await bold.readAsBytes() : null);
  }
  throw Exception('Не найден шрифт для PDF (Arial или Segoe UI в C:\\Windows\\Fonts)');
}

/// Рисует отчёт в PDF (A4, несколько страниц при необходимости).
Future<Uint8List> renderReportPdf(ReportModel m, {required Uint8List regularFont, Uint8List? boldFont}) async {
  final regular = pw.Font.ttf(ByteData.sublistView(regularFont));
  final bold = boldFont == null ? regular : pw.Font.ttf(ByteData.sublistView(boldFont));
  const blue = PdfColor.fromInt(0xFF4A9BFF);
  const red = PdfColor.fromInt(0xFFE5484D);
  const grey = PdfColor.fromInt(0xFF666666);

  pw.Widget bars(ReportSection s) {
    final maxV = s.bars.fold<double>(0, (a, b) => b.value > a ? b.value : a);
    return pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      for (final b in s.bars)
        pw.Padding(
          padding: const pw.EdgeInsets.only(top: 4),
          child: pw.Row(children: [
            pw.SizedBox(width: 130, child: pw.Text(b.label, style: const pw.TextStyle(fontSize: 9))),
            pw.Container(
              width: maxV <= 0 ? 1 : 220 * (b.value / maxV).clamp(0.02, 1.0),
              height: 8,
              color: b.highlight ? red : blue,
            ),
            pw.SizedBox(width: 6),
            pw.Text(b.valueRu, style: const pw.TextStyle(fontSize: 9, color: grey)),
          ]),
        ),
    ]);
  }

  final doc = pw.Document(title: m.title, author: 'Chess Analyzer');
  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(36),
    theme: pw.ThemeData.withFont(base: regular, bold: bold),
    footer: (ctx) => pw.Align(
      alignment: pw.Alignment.centerRight,
      child: pw.Text('${ctx.pageNumber} / ${ctx.pagesCount}', style: const pw.TextStyle(fontSize: 9, color: grey)),
    ),
    build: (ctx) => [
      pw.Text(m.title, style: pw.TextStyle(fontSize: 24, fontWeight: pw.FontWeight.bold)),
      pw.SizedBox(height: 4),
      pw.Text(m.subtitle, style: const pw.TextStyle(fontSize: 10, color: grey)),
      pw.SizedBox(height: 14),
      for (final s in m.sections) ...[
        pw.Text(s.heading, style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 4),
        for (final l in s.lines) pw.Padding(padding: const pw.EdgeInsets.only(bottom: 3), child: pw.Text(l, style: const pw.TextStyle(fontSize: 11))),
        if (s.bars.isNotEmpty) bars(s),
        pw.SizedBox(height: 12),
      ],
      pw.Divider(color: grey),
      pw.Text(m.footer, style: const pw.TextStyle(fontSize: 9, color: grey)),
    ],
  ));
  return doc.save();
}
