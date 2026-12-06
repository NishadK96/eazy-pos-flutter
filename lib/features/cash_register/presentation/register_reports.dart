import 'dart:typed_data';

import 'package:flutter/material.dart' hide Text;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../../core/utils/money.dart';
import '../../../core/utils/pdf_fonts.dart';
import '../../../shared/widgets/localized_text.dart';
import '../domain/cash_register_entities.dart';
import 'cash_register_controller.dart';

String _amount(double value) => money((value * 100).round());

class RegisterReport extends StatelessWidget {
  const RegisterReport({
    super.key,
    required this.summary,
    this.note = '',
    this.draft = false,
    this.labels = const {},
    this.location = '',
    this.closedAt,
  });

  final CashRegisterSummary summary;
  final String note;
  final bool draft;
  final Map<String, String> labels;
  final String location;
  final DateTime? closedAt;

  String _dateLabel(BuildContext context) {
    final date = closedAt?.toLocal();
    final locale = MaterialLocalizations.of(context);
    return [
      if (date != null) locale.formatMediumDate(date),
      if (date != null) locale.formatTimeOfDay(TimeOfDay.fromDateTime(date)),
    ].join(' • ');
  }

  List<List<String>> _rows(BuildContext context) {
    final methods = {
      ...summary.expectedTotals.keys,
      ...summary.actualTotals.keys,
      ...summary.variance.keys,
    };
    return [
      for (final method in methods)
        [
          context.tr(
            labels[method] ??
                switch (method) {
                  'cash' => 'Cash',
                  'card' => 'Card',
                  'cheque' => 'Cheque',
                  'bank_transfer' => 'Bank transfer',
                  _ => method.replaceAll('_', ' '),
                },
          ),
          _amount(summary.expectedTotals[method] ?? 0),
          if (summary.actualTotals[method] case final amount?)
            _amount(amount)
          else
            '—',
          if (summary.actualTotals[method] case final actual?)
            _amount(
              summary.variance[method] ??
                  actual - (summary.expectedTotals[method] ?? 0),
            )
          else
            '—',
        ],
      [
        context.tr('Total'),
        _amount(summary.expectedTotal),
        if (summary.actualTotal case final total?) _amount(total) else '—',
        if (summary.actualTotal case final total?)
          _amount(total - summary.expectedTotal)
        else
          '—',
      ],
    ];
  }

  List<String> _headers(BuildContext context) => [
    for (final label in ['Payment method', 'Expected', 'Counted', 'Variance'])
      context.tr(label),
  ];

  String _title(BuildContext context) =>
      '${context.tr(draft ? 'Draft reconciliation' : 'Register reconciliation')} #${summary.registerId}';

  // The PDF Arabic shaper reverses Latin text inside an RTL run.
  Iterable<String> _pdfNoteLines(String note) sync* {
    for (final paragraph in note.trim().split('\n')) {
      final words = paragraph.trim().split(RegExp(r'\s+'));
      final run = <String>[];
      for (final word in words) {
        if (run.isNotEmpty &&
            PdfFonts.containsArabic(run.first) !=
                PdfFonts.containsArabic(word)) {
          yield run.join(' ');
          run.clear();
        }
        run.add(word);
      }
      yield run.join(' ');
    }
  }

  Future<Uint8List> buildPdf(BuildContext context) async {
    final title = context.tr(
      draft ? 'Draft reconciliation' : 'Register reconciliation',
    );
    final dateLabel = _dateLabel(context);
    final headers = _headers(context);
    final rows = _rows(context);
    final noteTitle = context.tr('Closing note');
    final pageLabel = context.tr('Page');
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final direction = rtl ? pw.TextDirection.rtl : pw.TextDirection.ltr;
    final theme = await PdfFonts.arabicTheme();
    final document = pw.Document(
      theme: theme,
      title: title,
      creator: 'Eazy POS',
    );
    const ink = PdfColors.blueGrey900;
    const muted = PdfColors.blueGrey700;
    const line = PdfColors.blueGrey200;

    document.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(40),
        textDirection: direction,
        footer: (page) => pw.Container(
          decoration: const pw.BoxDecoration(
            border: pw.Border(top: pw.BorderSide(color: line)),
          ),
          padding: const pw.EdgeInsets.only(top: 8),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              PdfFonts.text(
                'Eazy POS · #${summary.registerId}',
                style: const pw.TextStyle(fontSize: 9, color: muted),
              ),
              PdfFonts.text(
                '$pageLabel ${page.pageNumber} / ${page.pagesCount}',
                style: const pw.TextStyle(fontSize: 9, color: muted),
              ),
            ],
          ),
        ),
        build: (_) => [
          PdfFonts.text(
            'Eazy POS · #${summary.registerId}',
            style: pw.TextStyle(
              fontSize: 12,
              color: muted,
              fontWeight: pw.FontWeight.bold,
            ),
          ),
          pw.SizedBox(height: 8),
          PdfFonts.text(
            title,
            style: pw.TextStyle(
              fontSize: 22,
              color: ink,
              fontWeight: pw.FontWeight.bold,
            ),
          ),
          if (location.isNotEmpty || dateLabel.isNotEmpty) ...[
            pw.SizedBox(height: 6),
            for (final detail in [location, dateLabel])
              if (detail.isNotEmpty)
                PdfFonts.text(
                  detail,
                  style: const pw.TextStyle(fontSize: 10, color: muted),
                ),
          ],
          pw.SizedBox(height: 22),
          pw.Table(
            columnWidths: {rtl ? 3 : 0: const pw.FlexColumnWidth(1.4)},
            defaultColumnWidth: const pw.FlexColumnWidth(),
            children: [
              for (final (index, row) in [headers, ...rows].indexed)
                pw.TableRow(
                  repeat: index == 0,
                  decoration: pw.BoxDecoration(
                    color: index == 0
                        ? PdfColors.blueGrey800
                        : index == rows.length
                        ? PdfColors.blueGrey100
                        : index.isEven
                        ? PdfColors.blueGrey50
                        : PdfColors.white,
                    border: const pw.Border(
                      bottom: pw.BorderSide(color: line, width: 0.5),
                    ),
                  ),
                  children: [
                    for (final (column, value)
                        in (rtl ? row.indexed.toList().reversed : row.indexed))
                      pw.Padding(
                        padding: const pw.EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 11,
                        ),
                        child: PdfFonts.text(
                          value,
                          textAlign: column == 0
                              ? (rtl ? pw.TextAlign.right : pw.TextAlign.left)
                              : (rtl ? pw.TextAlign.left : pw.TextAlign.right),
                          style: pw.TextStyle(
                            fontSize: 10,
                            color: index == 0 ? PdfColors.white : ink,
                            fontWeight: index == 0 || index == rows.length
                                ? pw.FontWeight.bold
                                : pw.FontWeight.normal,
                          ),
                        ),
                      ),
                  ],
                ),
            ],
          ),
          if (note.trim().isNotEmpty) ...[
            pw.SizedBox(height: 22),
            PdfFonts.text(
              noteTitle,
              style: pw.TextStyle(
                fontSize: 11,
                color: ink,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
            pw.SizedBox(height: 6),
            for (final paragraph in _pdfNoteLines(note))
              PdfFonts.text(
                paragraph,
                style: const pw.TextStyle(fontSize: 10, color: ink),
              ),
          ],
        ],
      ),
    );
    return document.save();
  }

  Future<void> print(BuildContext context) async {
    final bytes = await buildPdf(context);
    await Printing.layoutPdf(
      format: PdfPageFormat.a4,
      name: 'Register-${summary.registerId}${draft ? '-draft' : ''}.pdf',
      onLayout: (_) async => bytes,
    );
  }

  Future<void> printWithFeedback(BuildContext context) async {
    try {
      await print(context);
    } catch (_) {
      if (context.mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Unable to print register report.')),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows(context);
    return AlertDialog(
      icon: Icon(
        draft
            ? Icons.receipt_long_outlined
            : Icons.check_circle_outline_rounded,
        color: Theme.of(context).colorScheme.primary,
      ),
      title: Text(_title(context)),
      scrollable: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (location.isNotEmpty) Text(location),
          if (closedAt != null) Text(_dateLabel(context)),
          const SizedBox(height: 12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              headingRowColor: WidgetStatePropertyAll(
                Theme.of(context).colorScheme.surfaceContainerHighest,
              ),
              columns: [
                for (final label in _headers(context))
                  DataColumn(label: Text(label)),
              ],
              rows: [
                for (final (index, row) in rows.indexed)
                  DataRow(
                    cells: [
                      for (final (column, value) in row.indexed)
                        DataCell(
                          Text(
                            value,
                            style: TextStyle(
                              fontWeight: index == rows.length - 1
                                  ? FontWeight.bold
                                  : null,
                              color: column == 3 && value.contains('-')
                                  ? Theme.of(context).colorScheme.error
                                  : null,
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
          if (note.trim().isNotEmpty)
            Text('${context.tr('Closing note')}: $note'),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        FilledButton.icon(
          onPressed: () => printWithFeedback(context),
          icon: const Icon(Icons.print_outlined),
          label: const Text('Print'),
        ),
      ],
    );
  }
}

class RegisterHistoryDialog extends ConsumerStatefulWidget {
  const RegisterHistoryDialog({
    super.key,
    required this.locations,
    required this.labels,
  });

  final Map<String, String> locations, labels;

  @override
  ConsumerState<RegisterHistoryDialog> createState() =>
      _RegisterHistoryDialogState();
}

class _RegisterHistoryDialogState extends ConsumerState<RegisterHistoryDialog> {
  int page = 1;
  String? openingRegister;
  late var request = ref
      .read(cashRegisterControllerProvider.notifier)
      .history(page);

  void _load(int nextPage) => setState(() {
    page = nextPage;
    request = ref.read(cashRegisterControllerProvider.notifier).history(page);
  });

  Future<void> _open(CashRegister register, {bool print = false}) async {
    if (openingRegister != null) return;
    setState(() => openingRegister = register.id);
    try {
      final summary = await ref
          .read(cashRegisterControllerProvider.notifier)
          .historicalSummary(register.id);
      if (!mounted) return;
      final report = RegisterReport(
        summary: summary,
        note: register.closingNote,
        labels: widget.labels,
        location: widget.locations[register.locationId] ?? '',
        closedAt: register.closedAt,
      );
      if (print) {
        await report.printWithFeedback(context);
      } else {
        await showDialog<void>(context: context, builder: (_) => report);
      }
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Unable to load register reconciliation.'),
          ),
        );
    } finally {
      if (mounted) setState(() => openingRegister = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final busy = openingRegister != null;
    return Dialog(
      clipBehavior: Clip.antiAlias,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: SizedBox(
        width: 680,
        height: 590,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(20, 16, 12, 16),
              child: Row(
                children: [
                  CircleAvatar(
                    backgroundColor: colors.primaryContainer,
                    foregroundColor: colors.onPrimaryContainer,
                    child: const Icon(Icons.history_rounded),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Day close history',
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: context.tr('Close'),
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: FutureBuilder(
                future: request,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  if (snapshot.hasError) {
                    return Center(
                      child: OutlinedButton.icon(
                        onPressed: () => _load(page),
                        icon: const Icon(Icons.refresh),
                        label: const Text('Retry loading history'),
                      ),
                    );
                  }
                  final data = snapshot.requireData;
                  final registers =
                      data.registers
                          .where(
                            (register) => widget.locations.containsKey(
                              register.locationId,
                            ),
                          )
                          .toList()
                        ..sort(
                          (a, b) => (b.closedAt ?? b.createdAt).compareTo(
                            a.closedAt ?? a.createdAt,
                          ),
                        );
                  return Column(
                    children: [
                      Expanded(
                        child: registers.isEmpty
                            ? const Center(
                                child: Text(
                                  'No closed registers on this page.',
                                ),
                              )
                            : ListView.separated(
                                padding: const EdgeInsets.all(12),
                                itemCount: registers.length,
                                separatorBuilder: (_, _) =>
                                    const SizedBox(height: 8),
                                itemBuilder: (context, index) {
                                  final register = registers[index];
                                  final date =
                                      (register.closedAt ?? register.createdAt)
                                          .toLocal();
                                  final locale = MaterialLocalizations.of(
                                    context,
                                  );
                                  return Card.outlined(
                                    margin: EdgeInsets.zero,
                                    clipBehavior: Clip.antiAlias,
                                    child: ListTile(
                                      contentPadding:
                                          const EdgeInsetsDirectional.fromSTEB(
                                            12,
                                            4,
                                            6,
                                            4,
                                          ),
                                      leading: const Icon(
                                        Icons.receipt_long_outlined,
                                      ),
                                      title: Text(
                                        '${context.tr('Register')} #${register.id}',
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      subtitle: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            widget.locations[register
                                                    .locationId] ??
                                                '',
                                          ),
                                          Text(
                                            [
                                              locale.formatMediumDate(date),
                                              if (register.closedAt != null)
                                                locale.formatTimeOfDay(
                                                  TimeOfDay.fromDateTime(date),
                                                ),
                                            ].join(' · '),
                                          ),
                                        ],
                                      ),
                                      onTap: busy
                                          ? null
                                          : () => _open(register),
                                      trailing: openingRegister == register.id
                                          ? const Padding(
                                              padding: EdgeInsets.all(12),
                                              child: SizedBox.square(
                                                dimension: 24,
                                                child:
                                                    CircularProgressIndicator(
                                                      strokeWidth: 2,
                                                    ),
                                              ),
                                            )
                                          : Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                IconButton(
                                                  tooltip: context.tr(
                                                    'View report',
                                                  ),
                                                  onPressed: busy
                                                      ? null
                                                      : () => _open(register),
                                                  icon: const Icon(
                                                    Icons.visibility_outlined,
                                                  ),
                                                ),
                                                IconButton(
                                                  tooltip: context.tr('Print'),
                                                  onPressed: busy
                                                      ? null
                                                      : () => _open(
                                                          register,
                                                          print: true,
                                                        ),
                                                  icon: const Icon(
                                                    Icons.print_outlined,
                                                  ),
                                                ),
                                              ],
                                            ),
                                    ),
                                  );
                                },
                              ),
                      ),
                      const Divider(height: 1),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          IconButton(
                            tooltip: context.tr('Previous page'),
                            onPressed: busy || page <= 1
                                ? null
                                : () => _load(page - 1),
                            icon: const Icon(Icons.navigate_before),
                          ),
                          Text(
                            '${context.tr('Page')} $page / ${data.lastPage}',
                          ),
                          IconButton(
                            tooltip: context.tr('Next page'),
                            onPressed: busy || page >= data.lastPage
                                ? null
                                : () => _load(page + 1),
                            icon: const Icon(Icons.navigate_next),
                          ),
                        ],
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
