import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../core/dates.dart';
import '../core/money.dart';
import '../domain/models.dart';
import 'analytics_service.dart';

/// Builds the PDF report for one period on the phone.
class ReportService {
  const ReportService({required this.regular, required this.bold, required this.arabic});

  /// TrueType fonts. [arabic] covers Urdu text in names and descriptions.
  final ByteData regular, bold, arabic;

  Future<Uint8List> build({
    required PeriodSummary summary,
    required List<CategoryTotal> spending,
    required List<SeriesPoint> steps,
    required List<Tx> transactions,
    required Map<int, Category> categories,
    required Map<int, Account> accounts,
    required DateTime now,
  }) {
    final doc = pw.Document(
      title: 'SpendWise report, ${summary.span.label}',
      theme: pw.ThemeData.withFont(base: pw.Font.ttf(regular), bold: pw.Font.ttf(bold), fontFallback: [pw.Font.ttf(arabic)]),
    );
    const green = PdfColor.fromInt(0xFF0A7D69), red = PdfColor.fromInt(0xFFD8463E), grey = PdfColor.fromInt(0xFF5E6B7E), line = PdfColor.fromInt(0xFFE4E8EC);
    const muted = pw.TextStyle(color: grey, fontSize: 9);
    pw.TextDirection dir(String s) => RegExp('[\u0600-\u06FF]').hasMatch(s) ? pw.TextDirection.rtl : pw.TextDirection.ltr;
    pw.Widget stat(String k, String v, [PdfColor? c]) => pw.Expanded(
        child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.Text(k, style: muted),
          pw.SizedBox(height: 3),
          pw.Text(v, style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold, color: c)),
        ]));
    pw.Widget heading(String s) => pw.Padding(padding: const pw.EdgeInsets.only(top: 22, bottom: 8), child: pw.Text(s, style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold)));
    final most = steps.fold<int>(1, (a, p) => [a, p.incomeMinor, p.expenseMinor].reduce((x, y) => x > y ? x : y));

    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4, margin: const pw.EdgeInsets.all(40), maxPages: 400,
      footer: (c) => pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
        pw.Text('Created on ${toDay(now)} from your own records', style: muted),
        pw.Text('Page ${c.pageNumber} of ${c.pagesCount}', style: muted),
      ]),
      build: (_) => [
        pw.Text('SpendWise AI', style: pw.TextStyle(color: green, fontWeight: pw.FontWeight.bold, fontSize: 11)),
        pw.SizedBox(height: 4),
        pw.Text('Financial report', style: pw.TextStyle(fontSize: 22, fontWeight: pw.FontWeight.bold)),
        pw.Text(summary.span.label, style: const pw.TextStyle(color: grey, fontSize: 12)),
        pw.SizedBox(height: 18),
        pw.Container(
          padding: const pw.EdgeInsets.all(14), decoration: pw.BoxDecoration(border: pw.Border.all(color: line), borderRadius: pw.BorderRadius.circular(8)),
          child: pw.Row(children: [
            stat('Income', formatMoney(summary.incomeMinor), green), stat('Expenses', formatMoney(summary.expenseMinor), red),
            stat('Net savings', formatMoney(summary.netMinor)), stat('Savings rate', formatPercent(summary.savingsRate)),
          ]),
        ),
        heading('Income and expenses'),
        pw.SizedBox(
          height: 96,
          child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
            for (final p in steps)
              pw.Expanded(child: pw.Column(mainAxisAlignment: pw.MainAxisAlignment.end, children: [
                pw.Row(mainAxisAlignment: pw.MainAxisAlignment.center, crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
                  for (final (v, c) in [(p.incomeMinor, green), (p.expenseMinor, red)])
                    pw.Container(width: steps.length > 14 ? 5 : 11, height: v <= 0 ? 0 : 78 * v / most, margin: const pw.EdgeInsets.symmetric(horizontal: 0.7), color: c),
                ]),
                pw.SizedBox(height: 4),
                pw.Text(p.label, style: const pw.TextStyle(fontSize: 6.5, color: grey)),
              ])),
          ]),
        ),
        pw.SizedBox(height: 6),
        pw.Row(children: [
          for (final (n, c) in [('Income', green), ('Expenses', red)]) ...[
            pw.Container(width: 7, height: 7, color: c), pw.SizedBox(width: 4), pw.Text(n, style: muted), pw.SizedBox(width: 12),
          ],
          pw.Text('Highest: ${formatMoney(most)}', style: muted),
        ]),
        if (spending.isNotEmpty) ...[
          heading('Spending by category'),
          pw.TableHelper.fromTextArray(
            headers: ['Category', 'Transactions', 'Share', 'Amount'],
            data: [
              for (final c in spending)
                [categories[c.categoryId]?.name ?? 'Uncategorised', '${c.count}', summary.expenseMinor <= 0 ? '' : formatPercent(c.totalMinor / summary.expenseMinor * 100, digits: 1), formatMoney(c.totalMinor)],
            ],
            border: const pw.TableBorder(horizontalInside: pw.BorderSide(color: line)), headerAlignments: {0: pw.Alignment.centerLeft, 1: pw.Alignment.centerRight, 2: pw.Alignment.centerRight, 3: pw.Alignment.centerRight}, headerStyle: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold, color: grey),
            cellStyle: const pw.TextStyle(fontSize: 9.5), cellAlignments: {1: pw.Alignment.centerRight, 2: pw.Alignment.centerRight, 3: pw.Alignment.centerRight},
          ),
        ],
        heading('Transactions (${transactions.length})'),
        pw.Table(
          columnWidths: {0: const pw.FixedColumnWidth(56), 1: const pw.FlexColumnWidth(3), 2: const pw.FlexColumnWidth(2), 3: const pw.FlexColumnWidth(2), 4: const pw.FixedColumnWidth(84)},
          border: const pw.TableBorder(horizontalInside: pw.BorderSide(color: line)),
          children: [
            pw.TableRow(repeat: true, children: [
              for (final h in ['Date', 'Description', 'Category', 'Account', 'Amount'])
                pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 4), child: pw.Text(h, textAlign: h == 'Amount' ? pw.TextAlign.right : null, style: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: grey))),
            ]),
            for (final t in transactions)
              pw.TableRow(children: [
                for (final (i, s) in [
                  toDay(t.at), t.description.isEmpty ? t.type.label : t.description,
                  t.type == TxType.transfer ? 'Transfer' : categories[t.categoryId]?.name ?? '', accounts[t.accountId]?.name ?? '',
                  '${t.type == TxType.expense ? '-' : t.type == TxType.transfer ? '' : '+'}${formatMoney(t.amountMinor, currency: accounts[t.accountId]?.currency ?? kDefaultCurrency)}',
                ].indexed)
                  pw.Padding(padding: const pw.EdgeInsets.symmetric(vertical: 4), child: pw.Text(s, textDirection: dir(s), textAlign: i == 4 ? pw.TextAlign.right : pw.TextAlign.left, style: const pw.TextStyle(fontSize: 8.5))),
              ]),
          ],
        ),
      ],
    ));
    return doc.save();
  }
}
