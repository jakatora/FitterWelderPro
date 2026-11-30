// P0-08 (audit 2026-06-08). Replaces the vestigial in-memory
// register_screen with a persistent welder identity setup flow that
// satisfies ISO 3834, EN ISO 9606 and ASME IX QW-301 documentation
// requirements (unique welder identifier on every joint).
//
// v21: the "WPQR / WPS no" and "WPQR expiry" fields are gone from this form.
// They mixed the welder's own qualification (EN ISO 9606-1 certificate /
// ASME WPQ) with the procedure record (WPQR, EN ISO 15614-1), and one number
// with one date could not hold a welder's real set of certificates. The
// qualifications now live in their own register (CertificateRegisterPage),
// linked from here; the old values were migrated there and are kept,
// untouched, in the stored identity.

import '../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../widgets/workspace_body.dart';
import '../widgets/form_validation.dart';
import '../database/local_record_owner.dart';
import '../features/qualification/certificate_register_page.dart';
import '../i18n/app_language.dart';
import '../services/welder_identity.dart';
import '../services/welder_qualification_service.dart';
import '../widgets/local_record_scope.dart';

/// Tożsamość należy do konta (albo gościa), dla którego otwarto ekran. Po
/// zmianie konta formularz z danymi poprzedniego chowa się (jak edytory
/// rejestru uprawnień), a zapis nieaktualnej sesji jest odrzucany.
class WelderIdentitySetupScreen extends StatelessWidget {
  const WelderIdentitySetupScreen({super.key});

  @override
  Widget build(BuildContext context) => LocalRecordScope(
      restartOnAccountChange: false,
      builder: (_, session) => _WelderIdentityForm(session: session));
}

class _WelderIdentityForm extends StatefulWidget {
  const _WelderIdentityForm({required this.session});
  final LocalRecordSession session;

  @override
  State<_WelderIdentityForm> createState() => _WelderIdentitySetupScreenState();
}

class _WelderIdentitySetupScreenState extends State<_WelderIdentityForm> {
  final _formKey = GlobalKey<FormState>();

  final _stampCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();

  bool _gdprConsent = false;
  bool _qualDeclared = false;
  bool _checkingStamp = false;
  bool _saving = false;
  bool _loading = true;
  bool _readFailed = false;

  /// Owner captured when the form loaded; save and stamp reassignment are
  /// bound to it. Null until loaded (save waits for it).
  LocalRecordOwner? _owner;
  WelderIdentity? _existing;

  String _tr(String pl, String en) => context.tr(pl: pl, en: en);

  @override
  void initState() {
    super.initState();
    _hydrate();
  }

  Future<void> _hydrate() async {
    try {
      final owner = await widget.session.captureOwner();
      final existing = await WelderIdentityService.instance.get();
      if (!mounted || !owner.isCurrent) return;
      setState(() {
        _owner = owner;
        _existing = existing;
        _loading = false;
        _readFailed = false;
        if (existing == null) return;
        _stampCtrl.text = existing.stamp;
        _nameCtrl.text = existing.displayName ?? '';
        _emailCtrl.text = existing.email ?? '';
        _gdprConsent = true;
        _qualDeclared = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _readFailed = true;
      });
    }
  }

  @override
  void dispose() {
    _stampCtrl.dispose();
    _nameCtrl.dispose();
    _emailCtrl.dispose();
    super.dispose();
  }

  Future<void> _openQualifications() async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => const CertificateRegisterPage(),
    ));
  }

  Future<void> _save() async {
    if (_saving || _checkingStamp) return;
    if (!validateAndReveal(_formKey.currentState)) return;
    if (!_gdprConsent) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_tr(
          'Aby zapisać tożsamość, musisz wyrazić zgodę RODO.',
          'You must consent to data processing to save your identity.',
        )),
      ));
      return;
    }
    if (!_qualDeclared) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_tr(
          'Potwierdź swoje kwalifikacje przed zapisem.',
          'Please confirm your qualifications before saving.',
        )),
      ));
      return;
    }
    final owner = _owner;
    if (owner == null || !owner.isCurrent) {
      _showStaleSession();
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _checkingStamp = true);
    try {
      await _saveIdentity(owner);
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
          _checkingStamp = false;
        });
      }
    }
  }

  Future<void> _saveIdentity(LocalRecordOwner owner) async {
    final existing = _existing;
    final newStamp = _stampCtrl.text.trim().toUpperCase();
    final oldStamp = existing?.stamp.trim().toUpperCase() ?? '';
    var reassign = false;
    if (oldStamp.isNotEmpty && oldStamp != newStamp) {
      final decision = await _confirmStampChange(oldStamp, newStamp);
      if (decision == null || !mounted) return;
      if (!owner.isCurrent) {
        _showStaleSession();
        return;
      }
      reassign = decision;
    }
    setState(() => _saving = true);
    final now = DateTime.now();
    final identity = WelderIdentity(
      stamp: newStamp,
      pendingCertificateTransferFrom: reassign ? oldStamp : null,
      // Legacy qualification fields: no longer edited here (see the header),
      // but carried over unchanged so re-saving the identity never erases
      // what the welder typed before v21.
      wpqrNo: existing?.wpqrNo,
      wpqrExpiry: existing?.wpqrExpiry,
      certBody: existing?.certBody ?? CertificationBody.other,
      displayName: _nameCtrl.text.trim().isEmpty
          ? null
          : _nameCtrl.text.trim(),
      email: _emailCtrl.text.trim().isEmpty ? null : _emailCtrl.text.trim(),
      // Preserve original consent/declaration timestamps for returning
      // users — re-saving an edit doesn't restart the audit clock.
      gdprConsentAt: existing?.gdprConsentAt ?? now,
      qualificationDeclaredAt: existing?.qualificationDeclaredAt ?? now,
    );
    final ok = await WelderIdentityService.instance
        .save(identity, expectedOwner: owner);
    if (!mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_tr(
          'Nie udało się zapisać tożsamości. Sprawdź pamięć urządzenia.',
          'Failed to save identity. Check device storage.',
        )),
      ));
      return;
    }
    setState(() => _existing = identity);
    if (reassign) {
      if (!await WelderIdentityService.instance.completeCertificateTransfer(
          owner: owner, expectedStamp: newStamp)) {
        return;
      }
      if (!mounted) return;
    }
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(_tr(
        'Tożsamość spawacza zapisana.',
        'Welder identity saved.',
      )),
    ));
    Navigator.pop(context, true);
  }

  Future<void> _resumeCertificateTransfer() async {
    final owner = _owner;
    final identity = _existing;
    if (_saving || identity == null || owner == null || !owner.isCurrent) return;
    setState(() => _saving = true);
    try {
      final ok = await WelderIdentityService.instance.completeCertificateTransfer(
          owner: owner, expectedStamp: identity.stamp);
      if (!mounted || !owner.isCurrent) return;
      if (ok) {
        await _hydrate();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
          _tr('Nie udało się przenieść certyfikatów. Spróbuj ponownie.',
              'Could not transfer certificates. Please retry.'),
        )));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _showStaleSession() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(_tr(
        'Konto zmieniło się. Otwórz tożsamość ponownie — nic nie zapisano.',
        'The account changed. Reopen the identity — nothing was saved.',
      )),
    ));
  }

  /// Zmiana stempla: `null` = anuluj, `false` = zmień tylko stempel,
  /// `true` = przepisz też stempel certyfikatów.
  Future<bool?> _confirmStampChange(String oldStamp, String newStamp) async {
    final service = WelderQualificationService.instance;
    var certs = 0;
    var welds = 0;
    try {
      certs = await service.countCertificatesWithStamp(oldStamp);
      welds = await service.countJournalWeldsWithStamp(oldStamp);
    } catch (e) {
      debugPrint('[identity] stamp usage count failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_tr(
          'Nie udało się sprawdzić spoin i certyfikatów obecnego stempla. Ponów zmianę stempla.',
          'Could not check welds and certificates for the current stamp. Retry the stamp change.',
        ))));
      }
      return null;
    }
    if (!mounted) return null;
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(_tr('Zmienić stempel?', 'Change stamp?')),
        content: Text([
          _tr('Obecny: $oldStamp\nNowy: $newStamp', 'Current: $oldStamp\nNew: $newStamp'),
          if (certs > 0)
            _tr(
                'Certyfikatów ze stemplem $oldStamp: $certs. Bez przepisania '
                    'przestaną pasować do spoin nowego stempla — dziennik '
                    'pokaże „brak certyfikatów”.',
                'Certificates with stamp $oldStamp: $certs. Unless '
                    'reassigned they stop matching welds of the new stamp — '
                    'the journal will show "no certificates".'),
          if (welds > 0)
            _tr(
                'Spoin w dzienniku ze stemplem $oldStamp: $welds. Tych nie '
                    'zmieniamy (to dowód) i nie liczą się już do ciągłości '
                    'ASME nowego stempla.',
                'Journal welds with stamp $oldStamp: $welds. They stay as '
                    'they are (evidence) and no longer count towards ASME '
                    'continuity of the new stamp.'),
          _tr('Historia zmian będzie miała od teraz autora $newStamp.',
              'From now on the change history is authored by $newStamp.'),
        ].join('\n\n')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(_tr('Anuluj', 'Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(_tr('Zmień tylko stempel', 'Change the stamp only'), textAlign: TextAlign.center),
          ),
          if (certs > 0)
            FilledButton(
              key: const ValueKey('identity-reassign-certs'),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(_tr('Przepisz certyfikaty ($certs)',
                  'Reassign certificates ($certs)'), textAlign: TextAlign.center),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: workshopAppBar(context,
        title: Text(_tr('Tożsamość spawacza', 'Welder identity')),
      ),
      body: WorkspaceBody(maxWidth: 680, child: _loading
          ? const Center(child: CircularProgressIndicator())
          : _readFailed
              ? Center(child: OutlinedButton.icon(
                  icon: const Icon(Icons.refresh),
                  label: Text(_tr('Ponów odczyt profilu', 'Retry loading profile')),
                  onPressed: _hydrate,
                ))
              : _existing?.pendingCertificateTransferFrom != null
                  ? ListView(padding: const EdgeInsets.all(20), children: [
                      Icon(Icons.badge_outlined, color: colors.primary, size: 32),
                      const SizedBox(height: 16),
                      Text(_tr('Przenoszenie certyfikatów', 'Certificate transfer'),
                          style: Theme.of(context).textTheme.titleLarge),
                      const SizedBox(height: 8),
                      Text(_tr(
                        'Stempel ${_existing!.stamp} jest zapisany. Dokończ przenoszenie certyfikatów z ${_existing!.pendingCertificateTransferFrom}.',
                        'Stamp ${_existing!.stamp} is saved. Finish transferring certificates from ${_existing!.pendingCertificateTransferFrom}.',
                      )),
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        key: const ValueKey('identity-resume-transfer'),
                        onPressed: _saving ? null : _resumeCertificateTransfer,
                        icon: const Icon(Icons.sync),
                        label: Text(_tr('Dokończ przenoszenie', 'Finish transfer')),
                      ),
                    ])
                  : AbsorbPointer(absorbing: _saving || _checkingStamp, child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _tr(
                'Tym stemplem podpiszesz nowe spoiny w dzienniku. Dane zapisują się na tym urządzeniu.',
                'This stamp identifies the new welds in your journal. Your details are stored on this device.',
              ),
              style: TextStyle(
                fontSize: 15,
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 18),
            TextFormField(
              controller: _stampCtrl,
              textInputAction: TextInputAction.next,
              maxLength: 12,
              textCapitalization: TextCapitalization.characters,
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[A-Z0-9a-z-]')),
              ],
              decoration: InputDecoration(
                labelText: _tr('Stempel (wymagane)', 'Stamp (required)'),
                helperMaxLines: 6,
                errorMaxLines: 5,
                helperText: _tr(
                  '2–12 znaków: A–Z, 0–9 lub myślnik, np. JK-014.',
                  '2–12 characters: A–Z, 0–9 or a hyphen, e.g. JK-014.',
                ),
                border: const OutlineInputBorder(),
              ),
              validator: (raw) {
                final v = (raw ?? '').trim().toUpperCase();
                if (v.isEmpty) {
                  return _tr('Stempel jest wymagany.', 'Stamp is required.');
                }
                if (!kStampRegex.hasMatch(v)) {
                  return _tr(
                    'Nieprawidłowy format. Tylko A–Z, 0–9, "-". 2–12 znaków.',
                    'Invalid format. Only A–Z, 0–9, "-". 2–12 chars.',
                  );
                }
                return null;
              },
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _nameCtrl,
              maxLength: 80,
              inputFormatters: [
                FilteringTextInputFormatter.deny(RegExp(r'[\r\n]')),
              ],
              decoration: InputDecoration(
                labelText: _tr('Imię i nazwisko', 'Full name'),
                helperText: _tr('Opcjonalne', 'Optional'),
                helperMaxLines: 2,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _emailCtrl,
              keyboardType: TextInputType.emailAddress,
              maxLength: 80,
              inputFormatters: [
                FilteringTextInputFormatter.deny(RegExp(r'[\r\n\s]')),
              ],
              decoration: InputDecoration(
                labelText: _tr('E-mail', 'Email'),
                helperText: _tr('Do faktury, opcjonalnie', 'Optional, for invoices'),
                helperMaxLines: 3,
                errorMaxLines: 3,
                border: const OutlineInputBorder(),
              ),
              validator: (raw) {
                final v = (raw ?? '').trim();
                if (v.isEmpty) return null;
                if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(v)) {
                  return _tr('Nieprawidłowy e-mail.', 'Invalid email.');
                }
                return null;
              },
            ),
            const SizedBox(height: 12),
            // Kwalifikacje spawacza mają własny rejestr — wiele certyfikatów,
            // zakres i terminy 6-miesięczne. Tu tylko wejście.
            Material(
              color: colors.surface,
              borderRadius: BorderRadius.circular(10),
              child: ListTile(
                key: const ValueKey('identity-open-qualifications'),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                  side: BorderSide(color: colors.outlineVariant),
                ),
                leading: Icon(Icons.workspace_premium_outlined,
                    color: colors.primary),
                title: Text(_tr('Uprawnienia spawacza', 'Welder qualifications')),
                subtitle: Text(_tr(
                  'ISO 9606-1 / ASME WPQ. Certyfikaty, zakres, ważność i potwierdzenia co 6 miesięcy. Numer WPS wpiszesz w Bibliotece WPS.',
                  'ISO 9606-1 / ASME WPQ. Certificates, range, validity and six-month confirmations. Enter WPS numbers in the WPS library.',
                )),
                trailing: const Icon(Icons.chevron_right),
                onTap: _openQualifications,
              ),
            ),
            const SizedBox(height: 24),
            CheckboxListTile(
              value: _gdprConsent,
              onChanged: (v) => setState(() => _gdprConsent = v ?? false),
              dense: false,
              controlAffinity: ListTileControlAffinity.leading,
              contentPadding: EdgeInsets.zero,
              title: Text(
                _tr(
                  'Wyrażam zgodę na przetwarzanie powyższych danych '
                      'lokalnie na urządzeniu w celach identyfikacji '
                      'spawacza w dzienniku spoin (GDPR / RODO Art. 6(1)(a)).',
                  'I consent to local processing of these data on this '
                      'device for the purpose of welder identification '
                      'in the joint log (GDPR Art. 6(1)(a)).',
                ),
                style: const TextStyle(fontSize: 14),
              ),
            ),
            CheckboxListTile(
              value: _qualDeclared,
              onChanged: (v) => setState(() => _qualDeclared = v ?? false),
              dense: false,
              controlAffinity: ListTileControlAffinity.leading,
              contentPadding: EdgeInsets.zero,
              title: Text(
                _tr(
                  'Oświadczam, że posiadam kwalifikacje odpowiednie do '
                      'rejestrowanych w aplikacji spoin (PED 2014/68/EU '
                      'Aneks I 3.1.2).',
                  'I declare that I am qualified for the joints I will '
                      'document in this app (PED 2014/68/EU Annex I 3.1.2).',
                ),
                style: const TextStyle(fontSize: 14),
              ),
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.save),
              label: Text(
                  _saving ? _tr('Zapisuję…', 'Saving…') : _tr('Zapisz', 'Save')),
            ),
          ],
          ),
        ),
      ))),
    );
  }
}
