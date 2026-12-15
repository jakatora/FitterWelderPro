import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import '../database/db.dart';
import '../database/local_record_owner.dart';
import '../database/weld_journal_dao.dart';
import '../database/welder_certificate_dao.dart';
import '../domain/qualification/certificate_status.dart';
import '../domain/qualification/journal_welds.dart';
import '../domain/qualification/qualification_dates.dart';
import '../domain/qualification/weld_process.dart';
import '../domain/qualification/welder_certificate.dart';
import 'share_workshop_file.dart';
import 'trade_fields.dart';

/// No copy of the account, certificate number, stamp, notes or photos reaches
/// the PDF writer. Only reviewed labels and values go to the renderer.
typedef CvEntry = ({String label, String value});
typedef CvDelivery = Future<ShareResult> Function(
    Uint8List bytes, bool Function() current);

Map<String, CvEntry> cvFields(Map<String, dynamic> profile,
    {required bool english}) {
  final fields = <String, CvEntry>{};
  void add(String key, String pl, String en, Object? raw) {
    if (raw is String && raw.trim().isNotEmpty) {
      fields[key] = (label: english ? en : pl, value: raw.trim());
    }
  }

  add('profession', 'Zawód', 'Trade', profile['profession']);
  final years = profile['experienceYears'];
  if (years is int && years > 0 && years <= 80) {
    add('experienceYears', 'Doświadczenie w latach', 'Years of experience',
        '$years');
  }
  final codes = profile['processes'];
  if (codes is List) {
    final methods = <String>{};
    for (final code in codes.whereType<String>()) {
      final number = int.tryParse(code);
      final family = number == null ? null : familyOfIso4063(number);
      if (family != null) {
        methods.add('$number · ${english ? family.asmeCode : family.euName}');
      }
    }
    add('processes', 'Procesy spawania', 'Welding processes',
        methods.join(', '));
  }
  for (final f in TradeField.values) {
    add(f.name, f.pl, f.en, f.value(profile['trade']));
  }
  add('qualifications', 'Kwalifikacje', 'Qualifications',
      profile['qualifications']);
  add('email', 'E-mail', 'Email', profile['email']);
  return fields;
}

/// Read a single owner-scoped snapshot. Do not rely on cached evaluations or
/// use a device-wide welder identity for another person's continuity history.
Future<List<CertificateEvaluation>> readCvCertificates(DateTime today) async {
  final owner = await LocalRecordOwner.capture();
  if (owner.key == LocalRecordOwner.guest) throw StateError('Account required');
  final db = await AppDatabase.get();
  owner.requireCurrent();
  final evaluated = await db.transaction((tx) async {
    final records = await WelderCertificateDao(captureOwner: () async => owner)
        .listAll(db: tx);
    final rows = records.any((c) =>
            c.standard == QualificationStandard.asmeIx && c.stampKey != null)
        ? await readOwnedWeldJournalRows(tx, owner)
        : const <Map<String, Object?>>[];
    final journals = <String, List<JournalWeld>>{};
    return [
      for (final c in records)
        evaluateCertificate(c,
            asOf: today,
            journalWelds:
                c.standard != QualificationStandard.asmeIx || c.stampKey == null
                    ? const <DateTime>[]
                    : journalWeldsFor(
                        c,
                        journals.putIfAbsent(
                            c.stampKey!,
                            () => journalWeldsFromRows(rows,
                                stamp: c.stampKey, today: today)))),
    ];
  });
  owner.requireCurrent();
  return evaluated;
}

CvEntry cvCertificate(CertificateEvaluation e, {required bool english}) {
  final c = e.certificate;
  String tr(String pl, String en) => english ? en : pl;
  final test = c.testDate;
  final expiry = e.expiryDate;
  final due = e.continuityDeadline;
  final uncertain = e.continuityUnknown ||
      (test != null && dateOnly(test).isAfter(e.asOf)) ||
      (c.standard == QualificationStandard.asmeIx &&
          (c.stampKey == null || processFamiliesIn(c.processes).isEmpty));
  final status = switch (e.state) {
    QualificationState.expired => tr('Po terminie ważności', 'Expired'),
    _ when uncertain => tr('Do weryfikacji', 'Check records'),
    QualificationState.lapsed => tr('Przerwa w ciągłości', 'Continuity lapsed'),
    QualificationState.confirmationDue =>
      tr('Zbliża się termin ciągłości', 'Continuity check due soon'),
    QualificationState.expiringSoon => tr('Wkrótce wygasa', 'Expiring soon'),
    QualificationState.valid => expiry == null && due == null
        ? tr('Brak dat', 'No dates recorded')
        : tr('W terminie według rejestru', 'Within recorded dates'),
  };
  final label = [
    c.standardName(english: english),
    if (c.processes.trim().isNotEmpty) c.processes.trim()
  ].join(' · ');
  final lines = [
    status,
    if (expiry != null)
      '${tr("Data ważności", "Expiry")}: ${formatIsoDate(expiry)}',
    if (due != null && !uncertain)
      '${tr("Termin ciągłości", "Continuity deadline")}: ${formatIsoDate(due)}',
  ];
  return (label: label, value: lines.join('\n'));
}

class TradeCv {
  final bool english;
  final String name;
  final DateTime date;
  final List<CvEntry> fields;
  final List<CvEntry> certificates;
  TradeCv(
      {required this.english,
      required this.name,
      required this.date,
      required List<CvEntry> fields,
      required List<CvEntry> certificates})
      : fields = List.unmodifiable(fields),
        certificates = List.unmodifiable(certificates);
  String get heading => english ? 'Professional profile' : 'Profil zawodowy';
  String get register => english
      ? 'Certificates from my records'
      : 'Certyfikaty z mojego rejestru';
  String get note => english
      ? 'Self-reported information. Check original documents for scope and validity.'
      : 'Dane zadeklarowane przez autora. Zakres i ważność sprawdź w oryginalnych dokumentach.';

  /// Returns null if the supplied text cannot be represented in the bundled fonts.
  Future<Uint8List?> pdf() async {
    if (fields.isEmpty && certificates.isEmpty) throw StateError('Empty CV');
    final regular =
        pw.Font.ttf(await rootBundle.load('assets/fonts/Roboto-Regular.ttf'));
    final bold =
        pw.Font.ttf(await rootBundle.load('assets/fonts/Roboto-Bold.ttf'));
    final doc = pw.Document(
        title: 'CV', theme: pw.ThemeData.withFont(base: regular, bold: bold));
    final context = pw.Context(document: doc.document);
    final textFont = regular.getFont(context);
    final labelFont = bold.getFont(context);
    bool supported(String text, PdfFont font) =>
        text.replaceAll(RegExp(r'\s+'), ' ').runes.every(font.isRuneSupported);
    if (!supported(name, labelFont) ||
        [...fields, ...certificates].any((entry) =>
            !supported(entry.label, labelFont) ||
            !supported(entry.value, textFont))) {
      return null;
    }
    const ink = PdfColor.fromInt(0xff172d39),
        accent = PdfColor.fromInt(0xff06695f),
        muted = PdfColor.fromInt(0xff475f67),
        line = PdfColor.fromInt(0xffcbdcd7);
    pw.TextStyle style(double size,
            {bool strong = false, PdfColor color = ink}) =>
        pw.TextStyle(
            fontSize: size,
            fontWeight: strong ? pw.FontWeight.bold : pw.FontWeight.normal,
            color: color,
            lineSpacing: 2);
    doc.addPage(pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(42, 38, 42, 36),
        maxPages: 100,
        header: (ctx) => pw.Container(
            decoration: const pw.BoxDecoration(
                border: pw.Border(top: pw.BorderSide(color: accent, width: 4))),
            padding: const pw.EdgeInsets.only(top: 12, bottom: 22),
            child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text('CV    /    $heading',
                      style: style(13, strong: true, color: accent)),
                  pw.Text(formatIsoDate(date), style: style(10, color: muted))
                ])),
        footer: (ctx) => pw.Container(
            decoration: const pw.BoxDecoration(
                border: pw.Border(top: pw.BorderSide(color: line))),
            padding: const pw.EdgeInsets.only(top: 9),
            child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text('Fitter Welder Pro', style: style(9, color: muted)),
                  pw.Text('${ctx.pageNumber} / ${ctx.pagesCount}',
                      style: style(9, color: muted))
                ])),
        build: (ctx) {
          // Wrap even a pasted long identifier. Never silently omit unsupported characters.
          String fit(String text, double size, double width,
              {bool strong = false}) {
            final font = (strong ? bold : regular).getFont(ctx);
            final normalized = text.replaceAll(RegExp(r'\s+'), ' ').trim();
            final out = StringBuffer();
            var length = 0.0;
            for (final rune in normalized.runes) {
              final w = font.glyphMetrics(rune).advanceWidth * size;
              if (rune == 32) length = 0;
              if (length + w > width) {
                out.write('\n');
                length = 0;
              }
              out.writeCharCode(rune);
              length += w;
            }
            return out.toString();
          }

          pw.Widget row(CvEntry entry, {bool certificate = false}) =>
              pw.Container(
                  decoration: const pw.BoxDecoration(
                      border: pw.Border(
                          bottom: pw.BorderSide(color: line, width: .65))),
                  padding: const pw.EdgeInsets.symmetric(vertical: 11),
                  child: pw.Row(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.SizedBox(
                            width: 146,
                            child: pw.Text(
                                fit(entry.label, 10.5, 141, strong: true),
                                style:
                                    style(10.5, strong: true, color: accent))),
                        pw.SizedBox(width: 16),
                        pw.Expanded(
                            child: pw.Text(
                                certificate
                                    ? entry.value
                                        .split('\n')
                                        .map((s) => fit(s, 11.5, 344))
                                        .join('\n')
                                    : fit(entry.value, 11.5, 344),
                                style: style(11.5))),
                      ]));
          return [
            if (name.trim().isNotEmpty)
              pw.Padding(
                  padding: const pw.EdgeInsets.only(bottom: 12),
                  child: pw.Text(fit(name, 25, 504, strong: true),
                      style: style(25, strong: true))),
            for (final field in fields) row(field),
            if (certificates.isNotEmpty) ...[
              pw.NewPage(freeSpace: 178),
              pw.Container(
                  child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                      children: [
                        pw.SizedBox(height: 24),
                        pw.Text(register, style: style(16, strong: true)),
                        pw.SizedBox(height: 5),
                        pw.Text(note, style: style(10, color: muted)),
                        row(certificates.first, certificate: true),
                      ],
                      mainAxisSize: pw.MainAxisSize.min)),
              for (final cert in certificates.skip(1))
                row(cert, certificate: true),
            ],
          ];
        }));
    return doc.save();
  }
}

Future<ShareResult> deliverTradeCv(
    Uint8List bytes, bool Function() current) async {
  const cancelled = ShareResult('', ShareResultStatus.dismissed);
  if (!current()) return cancelled;
  final directory = await createWorkshopShareDirectory('cv_');
  final file = File('${directory.path}${Platform.pathSeparator}CV.pdf');
  var handedOff = false;
  try {
    if (!current()) return cancelled;
    await file.writeAsBytes(bytes, flush: true);
    if (!current()) return cancelled;
    final result = await shareWorkshopFile(
        XFile(file.path, mimeType: 'application/pdf'),
        subject: 'CV',
        canDeliver: current);
    handedOff = result.status != ShareResultStatus.dismissed;
    return result;
  } finally {
    if (!handedOff) {
      if (await file.exists()) await file.delete();
      await directory.delete();
    }
  }
}
