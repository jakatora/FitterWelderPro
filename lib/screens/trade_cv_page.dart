import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import '../domain/qualification/certificate_status.dart';
import '../domain/qualification/qualification_dates.dart';
import '../i18n/app_language.dart';
import '../services/account_service.dart';
import '../services/trade_cv.dart';
import '../widgets/workshop_app_bar.dart';
import '../widgets/workspace_body.dart';

class TradeCvPage extends StatefulWidget {
  final Map<String, dynamic> draft;
  final AccountService account;
  final int session;
  final int revision;
  final Future<List<CertificateEvaluation>> Function(DateTime) read;
  final CvDelivery deliver;
  TradeCvPage(
      {super.key,
      required this.draft,
      required this.account,
      this.read = readCvCertificates,
      this.deliver = deliverTradeCv})
      : session = account.sessionRevision,
        revision = account.profileRevision;
  @override
  State<TradeCvPage> createState() => _TradeCvPageState();
}

class _TradeCvPageState extends State<TradeCvPage> {
  late final _name =
      TextEditingController(text: widget.draft['displayName'] as String? ?? '');
  final _chosen = <String>{};
  final _certs = <String>{};
  final _scroll = ScrollController();
  List<CertificateEvaluation>? _register;
  bool _loading = false, _failed = false, _busy = false, _review = false;
  bool _invalid = false;
  String? _message;
  late final DateTime _date = dateOnly(DateTime.now());

  bool get _current =>
      mounted &&
      !_invalid &&
      identical(widget.account, AccountService.instance) &&
      widget.account.account != null &&
      widget.session == widget.account.sessionRevision &&
      widget.revision == widget.account.profileRevision;
  bool _canDeliver() =>
      _current &&
      ModalRoute.of(context)?.isCurrent == true &&
      dateOnly(DateTime.now()) == _date;

  @override
  void initState() {
    super.initState();
    widget.account.addListener(_identity);
  }

  void _identity() {
    if (_current || !mounted) return;
    _name.clear();
    setState(() {
      _invalid = true;
      _register = null;
      _certs.clear();
      _chosen.clear();
    });
  }

  @override
  void dispose() {
    widget.account.removeListener(_identity);
    _name.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_loading || _busy || !_current) return;
    setState(() {
      _loading = true;
      _failed = false;
      _message = null;
    });
    try {
      final data = await widget.read(_date);
      if (_current) {
        setState(() {
          _register = data;
          _certs.clear();
        });
      }
    } catch (_) {
      if (_current) setState(() => _failed = true);
    } finally {
      if (_current) setState(() => _loading = false);
    }
  }

  void _stage(bool review) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _review = review;
      _message = null;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _share(TradeCv cv) async {
    if (_busy || !_current) return;
    final tr = context.tr;
    final stale = tr(
        pl: 'Dane się zmieniły. Otwórz CV ponownie.',
        en: 'Details changed. Reopen the CV.');
    final unsupported = tr(
        pl: 'Czcionka PDF nie obsługuje jednego ze znaków. Usuń symbole specjalne lub odznacz pole.',
        en: 'A character is missing from the PDF font. Remove special characters or deselect the field.');
    final error = tr(
        pl: 'Nie udało się przygotować lub udostępnić PDF. Spróbuj ponownie.',
        en: 'Could not prepare or share the PDF. Try again.');
    final cancelled =
        tr(pl: 'Anulowano udostępnianie.', en: 'Sharing cancelled.');
    final unknown = tr(
        pl: 'Nie można potwierdzić przekazania pliku.',
        en: 'File delivery could not be confirmed.');
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      if (!_canDeliver()) {
        _message = stale;
        return;
      }
      final bytes = await cv.pdf();
      if (bytes == null) {
        _message = unsupported;
        return;
      }
      if (!_canDeliver()) {
        _message = stale;
        return;
      }
      if (_certs.isNotEmpty) {
        final latest = await widget.read(_date);
        if (!_canDeliver()) return;
        final check = {for (final e in latest) e.certificate.id: e};
        for (final e in _register!) {
          if (!_certs.contains(e.certificate.id)) continue;
          final n = check[e.certificate.id];
          if (n == null ||
              n.certificate.updatedAt != e.certificate.updatedAt ||
              n.certificate.stampKey != e.certificate.stampKey ||
              cvCertificate(n, english: cv.english) !=
                  cvCertificate(e, english: cv.english)) {
            _register = latest;
            _certs.clear();
            _stage(false);
            _message = tr(
                pl: 'Rejestr się zmienił. Wybierz certyfikaty ponownie.',
                en: 'Records changed. Select certificates again.');
            return;
          }
        }
      }
      final result = await widget.deliver(bytes, _canDeliver);
      if (!_current) return;
      _message = switch (result.status) {
        ShareResultStatus.dismissed => cancelled,
        ShareResultStatus.unavailable => unknown,
        ShareResultStatus.success => tr(
            pl: 'Przekazano PDF do wybranej aplikacji.',
            en: 'PDF handed to the selected app.'),
      };
    } catch (_) {
      _message = error;
    } finally {
      if (_current) setState(() => _busy = false);
    }
  }

  String? _reference(CertificateEvaluation e) {
    final parts = [e.certificate.certNo, e.certificate.stampKey]
        .whereType<String>()
        .where((s) => s.trim().isNotEmpty);
    return parts.isEmpty ? null : parts.join(' · ');
  }

  Widget _choice(String key, CvEntry entry, Set<String> selected,
      {bool cert = false, String? reference}) {
    return CheckboxListTile(
      key: ValueKey('cv-${cert ? 'cert-' : ''}$key'),
      controlAffinity: ListTileControlAffinity.leading,
      contentPadding: EdgeInsets.zero,
      title: Text(entry.label),
      subtitle:
          Text([if (reference != null) reference, entry.value].join('\n')),
      value: selected.contains(key),
      onChanged: (v) {
        FocusScope.of(context).unfocus();
        setState(() {
          _message = null;
          if (v == true) {
            selected.add(key);
          } else {
            selected.remove(key);
          }
        });
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final tr = context.tr;
    final en = context.language == AppLanguage.en;
    final theme = Theme.of(context);
    final appBar = workshopAppBar(context,
        feedbackId: 'professional_profile',
        title:
            Text(_review ? tr(pl: 'Treść CV', en: 'CV contents') : 'CV PDF'));
    if (!_current) {
      return Scaffold(
          appBar: appBar,
          body: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(tr(
                  pl: 'Konto lub profil się zmienił. Otwórz CV ponownie.',
                  en: 'Account or profile changed. Reopen the CV.'))));
    }
    final fields = cvFields(widget.draft, english: en);
    final entries = _register ?? const <CertificateEvaluation>[];
    final cv =
        TradeCv(english: en, name: _name.text.trim(), date: _date, fields: [
      for (final f in fields.entries)
        if (_chosen.contains(f.key)) f.value
    ], certificates: [
      for (final e in entries)
        if (_certs.contains(e.certificate.id)) cvCertificate(e, english: en)
    ]);
    final count = cv.fields.length + cv.certificates.length;
    Widget title(String value) => Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 6),
        child: Text(value, style: theme.textTheme.titleMedium));
    return Scaffold(
        appBar: appBar,
        body: SafeArea(
            child: WorkspaceBody(
                maxWidth: 620,
                child: Column(children: [
                  Expanded(
                      child: SingleChildScrollView(
                          controller: _scroll,
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          padding: const EdgeInsets.fromLTRB(18, 6, 18, 18),
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (!_review) ...[
                                  title(tr(
                                      pl: 'Co dodać do CV?',
                                      en: 'What goes in your CV?')),
                                  Text(tr(
                                      pl: 'Wybierz dane z formularza. Zmiany dotyczą tylko tego PDF. Niczego nie publikujesz.',
                                      en: 'Choose details from the form. Changes apply only to this PDF. Nothing is posted.')),
                                  const SizedBox(height: 16),
                                  Text(tr(pl: 'Podpis w CV', en: 'Name on CV'),
                                      style: theme.textTheme.labelLarge),
                                  const SizedBox(height: 5),
                                  TextField(
                                      key: const Key('cv-name'),
                                      controller: _name,
                                      maxLength: 80,
                                      decoration: InputDecoration(
                                          counterText: '',
                                          hintText: tr(
                                              pl: 'Opcjonalnie',
                                              en: 'Optional'))),
                                  if (fields.isEmpty)
                                    Text(tr(
                                        pl: 'Uzupełnij dane zawodowe w profilu lub dodaj certyfikat.',
                                        en: 'Enter professional details in your profile or add a certificate.')),
                                  for (final f in fields.entries)
                                    _choice(f.key, f.value, _chosen),
                                  const Divider(),
                                  title(cv.register),
                                  Text(tr(
                                      pl: 'Dodaj tylko własne uprawnienia. Numery, stemple, zdjęcia i notatki z rejestru nie trafią do CV.',
                                      en: 'Include only your own records. Certificate numbers, stamps, photos and notes stay out of the CV.')),
                                  const SizedBox(height: 12),
                                  if (_loading)
                                    const LinearProgressIndicator()
                                  else if (_register == null) ...[
                                    if (_failed)
                                      Text(tr(
                                          pl: 'Nie udało się odczytać rejestru.',
                                          en: 'Could not read the register.')),
                                    OutlinedButton(
                                        key: const Key('cv-load'),
                                        onPressed: _load,
                                        child: Text(_failed
                                            ? tr(
                                                pl: 'Ponów odczyt', en: 'Retry')
                                            : tr(
                                                pl: 'Wybierz z rejestru',
                                                en: 'Choose from records'))),
                                  ] else if (entries.isEmpty)
                                    Text(tr(
                                        pl: 'Brak certyfikatów na tym koncie.',
                                        en: 'No certificates on this account.'))
                                  else
                                    for (final e in entries)
                                      _choice(e.certificate.id,
                                          cvCertificate(e, english: en), _certs,
                                          cert: true, reference: _reference(e)),
                                ] else ...[
                                  title(
                                      '${cv.heading}  ·  ${formatIsoDate(_date)}'),
                                  if (cv.name.isNotEmpty)
                                    Text(cv.name,
                                        style: theme.textTheme.headlineSmall),
                                  for (final f in cv.fields) ...[
                                    title(f.label),
                                    Text(f.value)
                                  ],
                                  if (cv.certificates.isNotEmpty) ...[
                                    const Divider(height: 26),
                                    title(cv.register),
                                    Text(cv.note),
                                    for (final e in cv.certificates) ...[
                                      title(e.label),
                                      Text(e.value)
                                    ],
                                  ],
                                ]
                              ]))),
                  const Divider(height: 1),
                  Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 10),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (_message != null)
                              Semantics(
                                  liveRegion: true, child: Text(_message!)),
                            if (_busy)
                              const LinearProgressIndicator()
                            else if (_review) ...[
                              FilledButton.icon(
                                  key: const Key('cv-share'),
                                  onPressed: () => _share(cv),
                                  icon: const Icon(Icons.share_outlined),
                                  label: Text(tr(
                                      pl: 'Udostępnij PDF', en: 'Share PDF'))),
                              TextButton(
                                  key: const Key('cv-edit'),
                                  onPressed: () => _stage(false),
                                  child: Text(tr(
                                      pl: 'Zmień wybór',
                                      en: 'Change selection'))),
                            ] else
                              FilledButton(
                                  key: const Key('cv-review'),
                                  onPressed: count == 0 || _loading
                                      ? null
                                      : () => _stage(true),
                                  child: Text(count == 0
                                      ? tr(
                                          pl: 'Zaznacz dane do CV',
                                          en: 'Select CV details')
                                      : tr(
                                          pl: 'Sprawdź treść ($count)',
                                          en: 'Review contents ($count)'))),
                          ]))
                ]))));
  }
}
