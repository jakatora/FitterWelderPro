import 'dart:convert';
import '../services/account_cleanup.dart';
import '../features/ideas/idea_board.dart';
import '../widgets/account_session_popup.dart';
import '../widgets/workshop_app_bar.dart';
import '../widgets/workspace_body.dart';
import '../widgets/form_validation.dart';
import '../widgets/field_caption.dart';
import '../utils/validators.dart';
import '../domain/qualification/weld_process.dart';
import '../widgets/account_password_dialog.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../i18n/app_language.dart';
import '../services/account_service.dart';
import '../services/trade_fields.dart';
import '../legal/legal_texts.dart';
import 'legal_screen.dart';
import 'trade_cv_page.dart';
import '../widgets/number_field.dart';
import '../feedback/feedback_consent.dart';
import '../feedback/private_photo_preview.dart';
import '../feedback/feedback_uploader.dart';

class AccountScreen extends StatefulWidget {
  const AccountScreen(
      {super.key, this.initialRegister = false, this.professionalOnly = false, this.onAuthenticated});
  final VoidCallback? onAuthenticated;
  final bool professionalOnly;
  final bool initialRegister;
  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  Map<String, dynamic>? _profileBaseline;
  bool _savingProfile = false;
  bool _profileSaveFailed = false;
  bool _profileConflict = false;
  bool _profileSessionFrozen = false;

  final service = AccountService.instance;
  var _authForm = GlobalKey<FormState>();
  bool _showPassword = false;
  bool _attemptedAuth = false;
  bool _offerLocalSignOut = false;
  final email = TextEditingController();
  final password = TextEditingController();
  final registrationName = TextEditingController();
  final name = TextEditingController();
  final profession = TextEditingController();
  final qualifications = TextEditingController();
  final stamp = TextEditingController();
  final years = TextEditingController(text: '0');
  final Set<String> processes = {};
  bool _tradeExpanded = false;
  final _trade = {for(final f in TradeField.values) f:TextEditingController()};
  final _shared = <TradeField>{};
  bool acceptedPolicy = false;
  final _policyAnchor = GlobalKey();
  bool _missingPolicy = false;
  bool registering = false,
      busy = false,
      publicProfile = false,
      feedbackGranted = false;
  String? error;
  final _errorAnchor = GlobalKey();
  final _pageScroll = ScrollController();
  int _sessionRevision = 0;
  @override
  void initState() {
    super.initState();
    registering = widget.initialRegister;
    _sessionRevision = service.sessionRevision;
    service.addListener(_sessionChanged);
    service.addSessionPreparer(_prepareProfileSessionChange);
    _load();
  }

  Future<VoidCallback> _prepareProfileSessionChange() async {
    if (!mounted || service.account == null) return () {};
    if (_profileDirty || _savingProfile) {
      throw AccountException(context.tr(
          pl: 'Zapisz profil lub wczytaj zapisany profil przed zmianą konta.',
          en: 'Save your profile or reload the saved profile before switching accounts.'));
    }
    FocusScope.of(context).unfocus();
    setState(() => _profileSessionFrozen = true);
    return () {
      if (mounted) setState(() => _profileSessionFrozen = false);
    };
  }

  Map<String, dynamic> _profileDraft() => {
        'displayName': name.text.trim(),
        'profession': profession.text.trim(),
        'experienceYears': int.tryParse(years.text),
        'processes': processes.toList()..sort(),
        'qualifications': qualifications.text.trim(),
        'stamp': stamp.text.trim(),
        'publicProfile': publicProfile,
        if (_profileBaseline?.containsKey('trade') == true)
          'trade': {
            for(final f in TradeField.values) f.name:_trade[f]!.text.trim(),
            'visible':[for(final f in TradeField.values)
              if(publicProfile && _shared.contains(f) && _trade[f]!.text.trim().isNotEmpty) f.name],
          },
      };
  bool get _profileDirty =>
      _profileBaseline != null &&
      !_sameProfessionalProfile(_profileDraft(), _profileBaseline!);
  void _sessionChanged() {
    if (!mounted) return;
    final changedOwner = _sessionRevision != service.sessionRevision;
    if (!changedOwner && _savingProfile) return;
    if (!changedOwner &&
        _profileBaseline != null &&
        _sameProfessionalProfile(
            _professionalProfileValues(service.account), _profileBaseline!)) {
      return;
    }
    setState(() {
      if (changedOwner) _tradeExpanded = false;
      if (changedOwner || !_profileDirty) {
        _fill();
        error = null;
      } else {
        _profileConflict = true;
        error = context.tr(
            pl: 'Profil zmienił się. Wczytaj aktualny profil przed zapisem.',
            en: 'The profile changed. Reload the current profile before saving.');
      }
      _sessionRevision = service.sessionRevision;
      if (changedOwner) {
        // After a sign-in or logout, show the new identity instead of keeping
        // the scroll offset of a different (and often much longer) form.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _pageScroll.hasClients) _pageScroll.jumpTo(0);
        });
        _offerLocalSignOut = false;
        if (service.account == null) {
          email.clear();
          registrationName.clear();
          registering = false;
          _attemptedAuth = false;
          _authForm = GlobalKey<FormState>();
          acceptedPolicy = false;
          _missingPolicy = false;
        }
        password.clear();
        _showPassword = false;
      }
    });
  }

  Future<void> _submitProfile() {
    FocusScope.of(context).unfocus();
    return _run(() async {
      if (name.text.trim().length == 1) {
        throw AccountException(context.tr(
            pl: 'Podpis musi mieć co najmniej 2 znaki.',
            en: 'Use at least 2 characters for your display name.'));
      }
      final experience = int.tryParse(years.text);
      if (experience == null ||
          experience < 0 ||
          experience > 80) {
        throw AccountException(context.tr(
            pl: 'Podaj doświadczenie od 0 do 80 lat.',
            en: 'Enter experience from 0 to 80 years.'));
      }
      if(publicProfile && !supportsTrade(service.account) && stamp.text.trim().isNotEmpty){
        throw AccountException(context.tr(pl:'Aby chronić numer stempla, usuń go lub ukryj profil na tym serwerze.',
            en:'To protect your stamp, clear it or hide the profile on this server.'));
      }
      await _saveProfile();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(context.tr(
                pl: 'Profil zapisany',
                en: 'Profile saved'))));
      }
    });
  }

  Future<void> _saveProfile() async {
    if (_profileConflict ||
        _profileBaseline == null ||
        !_sameProfessionalProfile(
            _profileBaseline!, _professionalProfileValues(service.account))) {
      throw AccountException(context.tr(
          pl: 'Wczytaj aktualny profil przed zapisem.',
          en: 'Reload the current profile before saving.'));
    }
    _savingProfile = true;
    try {
      await service.saveProfile(_profileDraft());
      if (mounted) _fill();
    } catch (e) {
      if(e is AccountException && e.status==409) _profileConflict=true;
      _profileSaveFailed = true;
      rethrow;
    } finally {
      _savingProfile = false;
    }
  }

  Future<void> _load({bool retryIdentity = false}) async {
    await _run(() async {
      // Restoring a stored token already tries /me. Only the retry button
      // attempts it again after an interrupted connection.
      await service.load();
      if (retryIdentity && service.needsIdentityRefresh) {
        await service.refreshIdentity();
      }
      feedbackGranted = await FeedbackConsent.instance.isGranted();
      _fill();
    });
  }

  void _fill() {
    _profileConflict = false;
    _profileBaseline = _professionalProfileValues(service.account);
    final a = service.account;
    name.text = a?['displayName'] as String? ?? '';
    profession.text = a?['profession'] as String? ?? '';
    qualifications.text = a?['qualifications'] as String? ?? '';
    stamp.text = a?['stamp'] as String? ?? '';
    years.text = '${a?['experienceYears'] ?? 0}';
    publicProfile = a?['publicProfile'] == true;
    final trade = _profileBaseline?['trade'];
    _shared.clear();
    for(final f in TradeField.values) {
      _trade[f]!.text = f.value(trade);
      if(trade is Map && (trade['visible'] as List).contains(f.name)) _shared.add(f);
    }
    processes
      ..clear()
      ..addAll((a?['processes'] as List? ?? []).cast<String>());
  }

  Future<void> _signOut() async {
    final revision = service.sessionRevision;
    await _run(() async {
      try {
        await service.signOut();
      } catch (failure) {
        if (mounted && service.sessionRevision == revision && service.account != null &&
            (failure is! AccountException || failure.status != null)) {
          _offerLocalSignOut = true;
        }
        rethrow;
      }
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    if (busy || _profileSessionFrozen) return;
    setState(() {
      _offerLocalSignOut = false;
      _profileSaveFailed = false;
      busy = true;
      error = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) {
        error = e is AccountException
            ? e.forLanguage(english: context.language == AppLanguage.en)
            : context.tr(
                pl: 'Brak połączenia. Spróbuj ponownie.',
                en: 'Connection failed. Please try again.');
      }
    } finally {
      if (mounted) {
        setState(() => busy = false);
        if (error != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            final anchor = _errorAnchor.currentContext;
            if (anchor != null) Scrollable.ensureVisible(anchor, duration: const Duration(milliseconds: 180));
          });
        }
      }
    }
  }

  @override
  void dispose() {
    _pageScroll.dispose();
    service.removeSessionPreparer(_prepareProfileSessionChange);
    service.removeListener(_sessionChanged);
    for (final c in [
      email,
      password,
      registrationName,
      name,
      profession,
      qualifications,
      stamp,
      ..._trade.values,
      years
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _authenticate() async {
    if (busy) return;
    setState(() {
      error = null;
      _attemptedAuth = true;
    });
    if (!validateAndReveal(_authForm.currentState)) return;
    FocusScope.of(context).unfocus();
    if (registering && !acceptedPolicy) {
      setState(() => _missingPolicy = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final anchor = _policyAnchor.currentContext;
        if (anchor != null) {
          Scrollable.ensureVisible(anchor, alignment: .25,
              duration: const Duration(milliseconds: 180));
        }
      });
      return;
    }
    await _run(() async {
      if (registering) {
        await service.register(email.text, password.text, displayName: registrationName.text);
      } else {
        await service.signIn(email.text, password.text);
      }
      if (!mounted) return;
      registrationName.clear();
      TextInput.finishAutofillContext();
      password.clear();
      _showPassword = false;
      _fill();
      widget.onAuthenticated?.call();
    });
  }

  Widget _tradeEditor() {
    final tr = context.tr;
    final colors = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        key: ValueKey('trade-editor-$_sessionRevision'),
        initiallyExpanded: _tradeExpanded,
        onExpansionChanged: (value) => _tradeExpanded = value,
        tilePadding: const EdgeInsets.symmetric(horizontal: 14),
        childrenPadding: const EdgeInsets.symmetric(horizontal: 14),
        shape: const Border(),
        maintainState: true,
        title: Text(tr(pl: 'Moje doświadczenie', en: 'My experience')),
        subtitle: Text(
          tr(
            pl: 'Materiały, języki, dyspozycyjność i realizacje',
            en: 'Materials, languages, availability and projects',
          ),
        ),
        children: [
          Text(
            tr(
              pl: 'Wybierz poniżej, co pokazać innym. Pomiń dane klientów i poufne projekty.',
              en: 'Choose what to share below. Omit client details and confidential projects.',
            ),
            style: Theme.of(context).textTheme.bodyMedium
                ?.copyWith(color: colors.onSurfaceVariant),
          ),
          const SizedBox(height: 18),
          for (final f in TradeField.values)
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: FieldCaption(
                label: tr(pl: f.pl, en: f.en),
                builder: (label, _) => TextFormField(
                  key: ValueKey('trade-${f.name}'),
                  controller: _trade[f],
                  maxLength: f.limit,
                  minLines: f == TradeField.portfolio ? 3 : 1,
                  maxLines: f == TradeField.portfolio ? 8 : 3,
                  keyboardType: TextInputType.multiline,
                  textInputAction: f == TradeField.portfolio
                      ? TextInputAction.newline
                      : TextInputAction.next,
                  readOnly: busy || _profileSessionFrozen,
                  onChanged: (v) => setState(() {
                    if (v.trim().isEmpty) _shared.remove(f);
                  }),
                  decoration: InputDecoration(
                    labelText: label,
                    alignLabelWithHint: true,
                    hintText: f.hint,
                    hintMaxLines: 2,
                    counterText: f == TradeField.portfolio ? null : '',
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _previewProfile(bool extended) async {
    FocusScope.of(context).unfocus();
    // Only copy public fields. The sheet must never receive the account object.
    final signature = name.text.trim();
    final listed = publicProfile;
    final experience = int.tryParse(years.text.trim()) ?? 0;
    final methods = processes.toList()..sort();
    final tr = context.tr;
    final details = <String, String>{
      if (listed) ...{
        tr(pl: 'Zawód', en: 'Trade'): profession.text.trim(),
        if (experience > 0)
          tr(pl: 'Doświadczenie w latach', en: 'Years of experience'): '$experience',
        tr(pl: 'Metody pracy', en: 'Processes'): methods.join(' · '),
        tr(pl: 'Kwalifikacje', en: 'Qualifications'): qualifications.text.trim(),
        if (extended)
          for (final field in TradeField.values)
            if (_shared.contains(field))
              tr(pl: field.pl, en: field.en): _trade[field]!.text.trim(),
      }
    }..removeWhere((_, value) => value.isEmpty);
    await showOwnerBoundBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final colors = theme.colorScheme;
        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * .76),
            child: SingleChildScrollView(
              key: const Key('public-profile-draft'),
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(tr(pl: 'Co zobaczą inni?', en: 'What will others see?'),
                      style: theme.textTheme.titleLarge),
                  const SizedBox(height: 6),
                  Text(tr(pl: 'Tak będzie wyglądać Twój profil po zapisaniu zmian.',
                          en: 'How your board profile will look after saving.'),
                      style: theme.textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant)),
                  const SizedBox(height: 16),
                  Material(
                    color: colors.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(16),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(children: [
                            Icon(listed ? Icons.public : Icons.lock_outline,
                                color: colors.primary),
                            const SizedBox(width: 12),
                            Expanded(child: Text(signature.isEmpty
                              ? tr(pl: 'Podpis z konta', en: 'Account display name')
                              : signature, style: theme.textTheme.titleMedium)),
                          ]),
                          if (details.isEmpty) ...[
                            const SizedBox(height: 10),
                            Text(tr(pl: 'Przy wpisach będzie widoczny tylko podpis.',
                                    en: 'Only your display name will appear on posts.')),
                          ],
                          for (final d in details.entries) ...[
                            const SizedBox(height: 12),
                            Text(d.key, style: theme.textTheme.labelLarge?.copyWith(color: colors.primary)),
                            Text(d.value, style: theme.textTheme.bodyLarge),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    key: const Key('profile-preview-back'),
                    onPressed: () => Navigator.pop(ctx),
                    child: Text(tr(pl: 'Wróć do edycji', en: 'Back to editing')),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _privacy(bool extended) {
    final tr = context.tr;
    final theme = Theme.of(context);
    final active = TradeField.values.where(
      (f) => _trade[f]!.text.trim().isNotEmpty,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          key: const Key('public-profile'),
          contentPadding: EdgeInsets.zero,
          title: Text(tr(pl: 'Profil publiczny', en: 'Public profile')),
          value: publicProfile,
          onChanged: (value) {
            FocusScope.of(context).unfocus();
            setState(() {
              publicProfile = value;
              if (!value) _shared.clear();
            });
          },
        ),
        Text(
          publicProfile
              ? tr(
                  pl: 'Inni zobaczą podpis, zawód, staż, procesy i kwalifikacje, także przy starszych wpisach.',
                  en: 'Others can see your name, trade, experience, processes and qualifications, including on earlier posts.',
                )
              : tr(
                  pl: 'Inni widzą tylko Twój podpis. Dane zawodowe pozostają na Twoim koncie.',
                  en: 'Others only see your display name. Professional details stay in your account.',
                ),
          style: theme.textTheme.bodyMedium,
        ),
        if (publicProfile && extended && active.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            tr(pl: 'Co jeszcze pokazać?', en: 'What else should people see?'),
            style: theme.textTheme.titleSmall,
          ),
          for (final f in active)
            CheckboxListTile(
              key: ValueKey('share-${f.name}'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(tr(pl: f.pl, en: f.en)),
              subtitle: Text(_trade[f]!.text.trim()),
              value: _shared.contains(f),
              onChanged: (v) => setState(() {
                if (v == true) {
                  _shared.add(f);
                } else {
                  _shared.remove(f);
                }
              }),
            ),
        ],
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.lock_outline,
              size: 18,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                extended
                    ? tr(
                        pl: 'E-mail i numer stempla pozostają prywatne.',
                        en: 'Account email and stamp are private.',
                      )
                    : tr(
                        pl: 'Starsza wersja serwera. Przed upublicznieniem profilu usuń numer stempla.',
                        en: 'Older server. Clear the stamp before making the profile public.',
                      ),
                style: theme.textTheme.bodySmall,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (extended || !publicProfile || stamp.text.trim().isEmpty)
          OutlinedButton.icon(
            key: const Key('preview-public-profile'),
            onPressed: () => _previewProfile(extended),
            icon: const Icon(Icons.visibility_outlined),
            label: Text(tr(pl: 'Podgląd profilu na tablicy', en: 'Preview board profile')),
          ),
        const SizedBox(height: 18),
      ],
    );
  }

  Widget field(TextEditingController c, String pl, String en, {
    bool secret = false,
    String? helper,
    int max = 80,
    TextInputType? keyboard,
    Iterable<String>? autofill,
    String? Function(String?)? validator,
    bool submit = false,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: FieldCaption(
      label: context.tr(pl: pl, en: en),
      helper: helper,
      builder: (label, help) => TextFormField(
        controller: c,
        obscureText: secret && !_showPassword,
        readOnly: busy || _profileSessionFrozen,
        enableSuggestions: !secret && c != email,
        autocorrect: !secret && c != email,
        maxLength: max,
        keyboardType: keyboard,
        textInputAction: submit ? TextInputAction.done : TextInputAction.next,
        onFieldSubmitted: submit ? (_) => _authenticate() : null,
        autofillHints: autofill,
        validator: validator,
        inputFormatters: c == years ? numberInputFormatters(decimal: false) : null,
        decoration: InputDecoration(
          labelText: label,
          helperText: help,
          helperMaxLines: 6,
          errorMaxLines: 6,
          counterText: '',
          suffixIcon: secret ? IconButton(
            tooltip: _showPassword
                ? context.tr(pl: 'Ukryj hasło', en: 'Hide password')
                : context.tr(pl: 'Pokaż hasło', en: 'Show password'),
            icon: Icon(_showPassword ? Icons.visibility_off_outlined : Icons.visibility_outlined),
            onPressed: () => setState(() => _showPassword = !_showPassword),
          ) : null,
        ),
    )),
  );
  @override
  Widget build(BuildContext _) {
    final a = service.account;
    return Scaffold(
        appBar: workshopAppBar(context, feedbackId: 'account',
            title: Text(context.tr(
                pl: widget.professionalOnly
                    ? 'Profil zawodowy'
                    : 'Konto i zawód',
                en: widget.professionalOnly
                    ? 'Professional profile'
                    : 'Account and profession'))),
        body: WorkspaceBody(maxWidth: 620, child: AbsorbPointer(
            absorbing: busy || _profileSessionFrozen,
            child: SingleChildScrollView(
              controller: _pageScroll,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.all(20),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (busy) const LinearProgressIndicator(),
              if (error != null)
                Padding(
                    key: _errorAnchor,
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Semantics(liveRegion: true, child: Text(error!,
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.error)))),
              if (error != null && a != null && _profileSaveFailed && !_profileConflict)
                FilledButton.icon(
                  onPressed: _submitProfile,
                  icon: const Icon(Icons.refresh),
                  label: Text(context.tr(pl: 'Ponów zapis profilu', en: 'Retry saving profile')),
                ),
              if (error != null && a != null &&
                  (_profileConflict || _profileDirty || widget.professionalOnly))
                _reloadProfileButton(),
              if (_offerLocalSignOut && a != null) ...[
                Text(context.tr(
                  pl: 'Możesz zakończyć sesję na tym urządzeniu. Serwer zachowa ją do wygaśnięcia.',
                  en: 'You can sign out on this device. The server session will stay active until it expires.',
                )),
                Align(alignment: Alignment.centerLeft, child: OutlinedButton(
                  onPressed: () => _run(service.forgetSession),
                  child: Text(context.tr(pl: 'Wyloguj na tym urządzeniu', en: 'Sign out on this device')),
                )),
                const SizedBox(height: 12),
              ],
              if (feedbackGranted) SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(context.tr(
                      pl: 'Zgłoszenia diagnostyczne z poprzednich wersji',
                      en: 'Diagnostics from earlier versions')),
                  subtitle: Text(context.tr(
                      pl: 'Możesz tutaj wycofać wcześniej udzieloną zgodę na wysyłanie zgłoszeń.',
                      en: 'You can withdraw your previous consent to submit diagnostic reports here.')),
                  value: feedbackGranted,
                  onChanged: (v) => _run(() async {
                        if (v) {
                          if (!await FeedbackConsent.instance.grant()) {
                            throw AccountException(
                                'Nie zapisano zgody / Consent was not saved');
                          }
                        } else {
                          await FeedbackConsent.instance.revoke();
                        }
                        feedbackGranted =
                            await FeedbackConsent.instance.isGranted();
                        if (feedbackGranted) {
                          await FeedbackUploader.instance.flush();
                        }
                      })),
              if (widget.professionalOnly && a == null) ...[
                Text(context.tr(
                    pl: 'Zaloguj się, aby edytować profil zawodowy.',
                    en: 'Sign in to edit your professional profile.')),
                FilledButton(
                    onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                            builder: (_) => const AccountScreen())),
                    child: Text(context.tr(
                        pl: 'Otwórz logowanie', en: 'Open sign-in'))),
              ] else if (a == null && service.needsIdentityRefresh) ...[
                Text(context.tr(
                    pl: 'Nie udało się pobrać profilu. Twoja sesja została zachowana. Spróbuj ponownie po odzyskaniu połączenia.',
                    en: 'Could not load your profile. Your session has been retained. Try again when the connection is restored.')),
                const SizedBox(height: 16),
                OutlinedButton(
                    key: const Key('account-retry-profile'),
                    onPressed: () => _load(retryIdentity: true),
                    child: Text(context.tr(
                        pl: 'Ponów odczyt profilu',
                        en: 'Retry loading profile'))),
                TextButton(
                    key: const Key('account-offline-guest'),
                    onPressed: () => _run(service.forgetSession),
                    child: Text(context.tr(
                        pl: 'Wyloguj na tym urządzeniu i korzystaj jako gość',
                        en: 'Sign out on this device and continue as guest'))),
              ] else if (a == null) ...[
                Form(
                  key: _authForm,
                  autovalidateMode: _attemptedAuth
                      ? AutovalidateMode.onUserInteraction
                      : AutovalidateMode.disabled,
                  child: AutofillGroup(onDisposeAction: AutofillContextAction.cancel, child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Semantics(header: true, child: Text(registering
                          ? context.tr(pl: 'Rejestracja', en: 'Registration')
                          : context.tr(pl: 'Logowanie', en: 'Sign in'),
                          style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700))),
                      const SizedBox(height: 8),
                      Text(registering ? context.tr(
                        pl: 'Do założenia konta wystarczą e-mail i hasło. Twój e-mail pozostaje prywatny.',
                        en: 'Create your account with an email and password. Your email stays private.',
                      ) : context.tr(
                        pl: 'Konto synchronizuje Twój profil. Kalkulatory działają też bez konta.',
                        en: 'Your account synchronizes your profile. Calculators also work without an account.',
                      ), style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
                      const SizedBox(height: 24),
                      field(email, 'E-mail', 'Email', max: 254,
                        keyboard: TextInputType.emailAddress,
                        autofill: const [AutofillHints.email],
                        validator: (v) => Validators.email(v, language: context.language),
                      ),
                      field(password, 'Hasło', 'Password',
                        helper: registering ? context.tr(pl: 'Co najmniej 12 znaków.', en: 'At least 12 characters.') : null,
                        secret: true, max: 128, submit: !registering,
                        autofill: [registering ? AutofillHints.newPassword : AutofillHints.password],
                        validator: (v) {
                          if (v == null || v.isEmpty) return context.tr(pl: 'Podaj hasło.', en: 'Enter your password.');
                          if (registering && v.length < 12) return context.tr(pl: 'Nowe hasło musi mieć co najmniej 12 znaków.', en: 'Use at least 12 characters for a new password.');
                          return null;
                        },
                      ),
                      if (registering)
                        field(registrationName, 'Podpis na czacie (opcjonalnie)', 'Chat display name (optional)',
                          helper: context.tr(
                            pl: 'Możesz wpisać pseudonim. Jeśli pominiesz to pole, nadamy Ci go automatycznie.',
                            en: 'Enter a nickname or leave this blank to get one automatically.',
                          ),
                          submit: true,
                          validator: (value) {
                            final label = (value ?? '').trim();
                            if (label.isNotEmpty && (label.length < 2 || label.length > 80)) {
                              return context.tr(pl: 'Podpis musi mieć od 2 do 80 znaków.', en: 'Use 2 to 80 characters for your display name.');
                            }
                            return null;
                          },
                        ),
                    ],
                  )),
                ),
                if (registering)
                  CheckboxListTile(
                      key: _policyAnchor,
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      subtitle: _missingPolicy
                          ? Semantics(
                              liveRegion: true,
                              child: Text(context.tr(
                                pl: 'Przeczytaj i zaakceptuj zasady konta.',
                                en: 'Read and accept the account terms.',
                              ), style: TextStyle(color: Theme.of(context).colorScheme.error)),
                            )
                          : null,
                      title: Text(context.tr(
                          pl:
                              'Akceptuję regulamin i politykę prywatności konta',
                          en: 'I accept account terms and privacy policy')),
                      value: acceptedPolicy,
                      onChanged: (v) => setState(() {
                        acceptedPolicy = v ?? false;
                        _missingPolicy = !acceptedPolicy && _attemptedAuth;
                      })),
                Wrap(children: [
                  TextButton(
                      onPressed: () => Navigator.of(context)
                          .push(LegalScreen.route(privacyPolicy)),
                      child: Text(context.tr(pl: 'Prywatność', en: 'Privacy'))),
                  TextButton(
                      onPressed: () => Navigator.of(context)
                          .push(LegalScreen.route(termsOfUse)),
                      child: Text(context.tr(pl: 'Regulamin', en: 'Terms')))
                ]),
                FilledButton(
                    onPressed: _authenticate,
                    child: Text(registering
                        ? context.tr(pl: 'Załóż konto', en: 'Create account')
                        : context.tr(pl: 'Zaloguj się', en: 'Sign in'))),
                TextButton(
                    onPressed: () => setState(() {
                          registering = !registering;
                          registrationName.clear();
                          _showPassword = false;
                          _attemptedAuth = false;
                          _authForm = GlobalKey<FormState>();
                          acceptedPolicy = false;
                          _missingPolicy = false;
                          error = null;
                        }),
                    child: Text(registering
                        ? context.tr(
                            pl: 'Mam już konto',
                            en: 'I already have an account')
                        : context.tr(
                            pl: 'Utwórz konto', en: 'Create an account'))),
              ] else ...[
                if (!widget.professionalOnly && a['email'] is String) ...[
                  Card(
                    margin: EdgeInsets.zero,
                    child: ListTile(
                      leading: FieldCaption.expandedFor(context)
                          ? null
                          : Icon(Icons.check_circle_outline, color: Theme.of(context).colorScheme.primary),
                      title: Text(context.tr(pl: 'Zalogowano', en: 'Signed in'),
                          style: Theme.of(context).textTheme.titleMedium),
                      subtitle: Text(a['email'] as String),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(context.tr(
                    pl: 'Podpis zobaczą inni na czacie. Dane zawodowe są opcjonalne.',
                    en: 'Your chat name is public. Professional details are optional.',
                  ), style: Theme.of(context).textTheme.bodyMedium),
                ],
                const SizedBox(height: 20),
                field(name, 'Podpis na czacie', 'Chat display name',
                    helper: context.tr(pl: 'Zostaw puste, aby otrzymać losowy pseudonim.', en: 'Leave blank to get a random nickname.')),
                field(profession, 'Zawód', 'Profession'),
                field(years, 'Lata doświadczenia', 'Years of experience',
                    max: 2, keyboard: numberKeyboard(decimal: false)),
                Text(context.tr(
                    pl: 'Procesy spawania', en: 'Welding processes')),
                Wrap(spacing: 8, children: [
                  for (final number in const [111, 114, 121, 131, 135, 136, 138, 141, 311])
                    _processChip(context, number),
                ]),
                const SizedBox(height: 16),
                field(qualifications, 'Uprawnienia i kwalifikacje',
                    'Qualifications',
                    max: 500),
                field(stamp, 'Numer stempla', 'Welder stamp', max: 40),
                if (supportsTrade(a)) _tradeEditor(),
                _privacy(supportsTrade(a)),
                FilledButton(
                    onPressed: _submitProfile,
                    child: Text(
                        context.tr(pl: 'Zapisz profil', en: 'Save profile'))),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  key: const Key('create-trade-cv'),
                  icon: const Icon(Icons.picture_as_pdf_outlined),
                  label: Text(context.tr(pl: 'Przygotuj CV PDF', en: 'Create CV PDF')),
                  onPressed: () {
                    FocusScope.of(context).unfocus();
                    final page = TradeCvPage(account: service,
                        draft: {..._profileDraft(), 'email': a['email']});
                    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
                  },
                ),
                if (!widget.professionalOnly) ...[
                  if (service.isAdmin)
                    ListTile(
                        leading:
                            const Icon(Icons.admin_panel_settings_outlined),
                        title: Text(context.tr(
                            pl: 'Raporty administratora',
                            en: 'Administrator reports')),
                        onTap: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                                builder: (_) => const AdminReportsScreen()))),
                  TextButton(
                      onPressed: _changePassword,
                      child: Text(context.tr(
                          pl: 'Zmień hasło', en: 'Change password'))),
                  TextButton(
                      onPressed: _signOut,
                      child:
                          Text(context.tr(pl: 'Wyloguj się', en: 'Sign out'))),
                  const Divider(),
                  TextButton(
                      style: TextButton.styleFrom(foregroundColor: Theme.of(context).colorScheme.error),
                      onPressed: busy ? null : _delete,
                      child: Text(
                          context.tr(pl: 'Usuń konto', en: 'Delete account'))),
                ],
                if (widget.professionalOnly && error == null)
                  _reloadProfileButton(),
              ],
            ])))));
  }

  Widget _reloadProfileButton() => TextButton(
      key: const Key('professional-profile-reload'),
      onPressed: () => _run(() async {
            await service.refreshProfile();
            _fill();
          }),
      child: Text(context.tr(
          pl: 'Wczytaj zapisany profil — porzuć edycję',
          en: 'Reload saved profile — discard edits')));

  Widget _processChip(BuildContext context, int number) {
    final code = number.toString();
    final family = familyOfIso4063(number)!;
    final label = context.language == AppLanguage.pl ? family.euName : family.asmeCode;
    return FilterChip(
      label: Text('$code · $label'),
      selected: processes.contains(code),
      onSelected: (selected) {
        FocusScope.of(context).unfocus();
        setState(() {
          selected ? processes.add(code) : processes.remove(code);
        });
      },
    );
  }

  Future<void> _changePassword() async {
    final revision = service.sessionRevision;
    final changed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AccountPasswordDialog(service: service, revision: revision),
    );
    if (!mounted || changed != true) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr(
      pl: 'Hasło zmienione. Zaloguj się ponownie.',
      en: 'Password changed. Sign in again.',
    ))));
  }

  Future<void> _delete() async {
    final revision = service.sessionRevision;
    final credential = await showOwnerBoundDialog<String>(
      context: context,
      builder: (_) => AccountDeletionDialog(
        accountLabel: service.account?['email']?.toString() ?? service.chatDisplayName ?? '',
      ),
    );
    if (credential != null && mounted) {
      if (revision != service.sessionRevision) {
        setState(() => error = context.tr(
          pl: 'Konto zmieniło się. Otwórz potwierdzenie ponownie.',
          en: 'The account changed. Open the confirmation again.',
        ));
        return;
      }
      await _run(() async {
        await deleteAccountWithReports(service, credential, revision);
        if (revision == service.sessionRevision) password.clear();
      });
    }
  }
}

class AdminReportsScreen extends StatefulWidget {
  const AdminReportsScreen({super.key});
  @override
  State<AdminReportsScreen> createState() => _AdminReportsScreenState();
}

class _AdminReportsScreenState extends State<AdminReportsScreen> {
  final service = AccountService.instance;
  int _sessionRevision = 0;
  bool _wasAdmin = false;
  int _generation = 0;
  List<Map<String, dynamic>>? items;
  bool _failedPage = false;
  String? error;
  bool saving = false;
  bool fetching = false;
  int? nextBefore;
  int pendingIdeas = 0;
  @override
  void initState() {
    super.initState();
    _sessionRevision = service.sessionRevision;
    _wasAdmin = service.isAdmin;
    service.addListener(_sessionChanged);
    if (service.isAdmin) _load();
  }

  void _sessionChanged() {
    if (!mounted ||
        (_sessionRevision == service.sessionRevision &&
            _wasAdmin == service.isAdmin)) {
      return;
    }
    _sessionRevision = service.sessionRevision;
    _wasAdmin = service.isAdmin;
    _generation++;
    setState(() {
      items = null;
      nextBefore = null;
      pendingIdeas = 0;
      error = null;
      saving = false;
      fetching = false;
    });
    if (service.isAdmin) _load();
  }

  @override
  void dispose() {
    service.removeListener(_sessionChanged);
    super.dispose();
  }

  Future<void> _load({bool more = false}) async {
    if (fetching || !service.isAdmin) return;
    final generation = _generation;
    setState(() => fetching = true);
    try {
      final r = await service.request(
          'GET',
          more && nextBefore != null
              ? '/reports?before=$nextBefore'
              : '/reports');
      if (mounted && generation == _generation && service.isAdmin) {
        setState(() {
          final page = (r['items'] as List).whereType<Map<String, dynamic>>();
          items = [if (more) ...?items, ...page];
          pendingIdeas = r['pendingIdeas'] as int? ?? 0;
          nextBefore = int.tryParse('${r['nextBefore']}');
          error = null;
        });
      }
    } catch (_) {
      if (mounted && generation == _generation && service.isAdmin) {
        _failedPage = more;
        setState(() => error = context.tr(
            pl: 'Nie udało się pobrać raportów. Sprawdź połączenie i uprawnienia.',
            en: 'Could not load reports. Check connection and permissions.'));
      }
    } finally {
      if (mounted && generation == _generation) setState(() => fetching = false);
    }
  }

  Future<void> _viewPhoto(String id, String text) async {
    if (saving || fetching || !service.isAdmin) return;
    final generation = _generation;
    bool active() => mounted && generation == _generation && service.isAdmin;
    setState(() => saving = true);
    final path = '/reports/${Uri.encodeComponent(id)}/photo';
    try {
      final result = await service.request('GET', path);
      if (!mounted || !active()) return;
      final data = base64Decode(result['jpeg'] as String);
      if (data.length > 360000) throw const FormatException();
      final remove = await Navigator.of(context).push(ownerBoundPageRoute<bool>(
        builder: (_) => PrivatePhotoPreview(data: data, text: text, admin: true),
      ));
      if (!active() || remove != true) return;
      await service.request('DELETE', path);
      if (active()) {
        setState(() => items = [
          for (final row in items ?? const <Map<String, dynamic>>[])
            if (row['id'] == id) {...row, 'hasPhoto': 0} else row,
        ]);
      }
    } catch (_) {
      if (mounted && active()) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
          context.tr(pl: 'Sprawdź połączenie i odśwież raporty.', en: 'Check the connection and refresh reports.'),
        )));
      }
    } finally {
      if (active()) setState(() => saving = false);
    }
  }

  Future<void> _changeStatus(Object id, String status) async {
    if (saving || !service.isAdmin) return;
    final generation = _generation;
    setState(() => saving = true);
    try {
      await service.request('PUT', '/reports/$id', {'status': status});
      if (!mounted || generation != _generation || !service.isAdmin) return;
      // Keep the current page and scroll position when updating an older row.
      setState(() => items = [
        for (final row in items ?? const <Map<String, dynamic>>[])
          if (row['id'] == id) {...row, 'status': status} else row,
      ]);
    } catch (_) {
      if (mounted && generation == _generation && service.isAdmin) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
          context.tr(pl: 'Nie zapisano statusu.', en: 'Status was not saved.'),
        )));
      }
    } finally {
      if (mounted && generation == _generation) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = context.tr(pl: 'Raporty administratora', en: 'Administrator reports');
    return Scaffold(
      appBar: workshopAppBar(context, feedbackId: 'account',title: Text(title), actions: [
        if (service.isAdmin)
          IconButton(
            tooltip: context.tr(pl: 'Odśwież raporty', en: 'Refresh reports'),
            onPressed: fetching || saving ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
      ]),
      body: WorkspaceBody(child: _reportsBody(context)),
    );
  }

  Widget _panel(IconData icon, String text, {VoidCallback? retry}) {
    final colors = Theme.of(context).colorScheme;
    return Center(child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 44, color: colors.primary),
        const SizedBox(height: 14),
        Text(text, textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium),
        if (retry != null) ...[
          const SizedBox(height: 12),
          OutlinedButton.icon(onPressed: retry, icon: const Icon(Icons.refresh),
              label: Text(context.tr(pl: 'Spróbuj ponownie', en: 'Try again'))),
        ],
      ]),
    ));
  }

  Widget _reviewIdeas() => OutlinedButton.icon(
        key: const Key('admin-review-ideas'),
        onPressed: fetching || saving ? null : () async {
          final generation = _generation;
          await Navigator.push(context, ownerBoundPageRoute<void>(
            builder: (_) => const IdeaBoard(reviewQueue: true),
          ));
          if (mounted && generation == _generation && service.isAdmin) {
            await _load();
          }
        },
        icon: const Icon(Icons.how_to_vote_outlined),
        label: Text(context.tr(
            pl: 'Oceń pomysły ($pendingIdeas)',
            en: 'Ideas to review ($pendingIdeas)')),
      );

  Widget _reportsBody(BuildContext context) {
    if (!service.isAdmin) {
      return _panel(Icons.lock_outline, context.tr(
          pl: 'Dostęp tylko dla administratora.', en: 'Administrator access only.'));
    }
    final rows = items;
    if (error != null && (rows == null || rows.isEmpty)) {
      return _panel(Icons.cloud_off_outlined, error!, retry: () => _load());
    }
    if (rows == null) return const Center(child: CircularProgressIndicator());
    if (rows.isEmpty && pendingIdeas == 0) {
      return _panel(Icons.inbox_outlined, context.tr(pl: 'Brak raportów', en: 'No reports'));
    }
    return ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 24), children: [
      if (pendingIdeas > 0) _reviewIdeas(),
      if (rows.isEmpty)
        Padding(padding: const EdgeInsets.all(16), child: Text(context.tr(
          pl: 'Brak prywatnych raportów', en: 'No private reports'),
          textAlign: TextAlign.center)),
      if (error != null)
        ListTile(title: Text(error!), trailing: IconButton(
          tooltip: context.tr(pl: 'Spróbuj ponownie', en: 'Try again'),
          icon: const Icon(Icons.refresh),
          onPressed: fetching ? null : () => _load(more: _failedPage),
        )),
      for (final row in rows) _reportCard(context, row),
      if (nextBefore != null)
        TextButton(onPressed: fetching || saving ? null : () => _load(more: true),
            child: Text(context.tr(pl: 'Starsze raporty', en: 'Older reports'))),
    ]);
  }

  Widget _reportCard(BuildContext context, Map<String, dynamic> row) {
    final textTheme = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    final statuses = {
      'new': context.tr(pl: 'Nowy', en: 'New'),
      'in_progress': context.tr(pl: 'W realizacji', en: 'In progress'),
      'implemented': context.tr(pl: 'Wdrożony', en: 'Implemented'),
    };
    final date = DateTime.tryParse(row['receivedAt']?.toString() ?? '')?.toLocal();
    String pad(int n) => n.toString().padLeft(2, '0');
    final details = [
      if (date != null)
        context.tr(
            pl: '${pad(date.day)}.${pad(date.month)}.${date.year} · ${pad(date.hour)}:${pad(date.minute)}',
            en: '${date.year}-${pad(date.month)}-${pad(date.day)} · ${pad(date.hour)}:${pad(date.minute)}'),
      for (final key in ['app', 'platform'])
        if (row[key] is String && (row[key] as String).isNotEmpty) row[key] as String,
    ];
    final status = row['status'];
    final occurrences = int.tryParse(row['occurrences'].toString()) ?? 1;
    final label = switch(row['tool']) {
      'home.tool' => context.tr(pl:'Brakujące narzędzie',en:'Missing tool'),
      'home.idea' => context.tr(pl:'Pomysł użytkownika',en:'User idea'),
      'home.problem' => context.tr(pl:'Problem w aplikacji',en:'App issue'),
      _ => row['tool'] ?? row['kind'] ?? context.tr(pl:'Raport',en:'Report'),
    };
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 5),
      child: Padding(padding: const EdgeInsets.all(16), child: Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(occurrences > 1 ? '$label · $occurrences×' : '$label',
              style: textTheme.titleMedium),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: SelectableText(row['text']?.toString() ?? ''),
          ),
          if (details.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(details.join(' · '), style: textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
          ],
          if (row['hasPhoto'] == 1 && row['id'] is String)
            TextButton.icon(
              key: ValueKey('report-photo-${row['id']}'),
              onPressed: saving || fetching ? null :
                  () => _viewPhoto(row['id'] as String, row['text']?.toString() ?? ''),
              icon: const Icon(Icons.photo_outlined),
              label: Text(context.tr(pl:'Pokaż zdjęcie',en:'View photo')),
            ),
          const Divider(height: 22),
          Text(context.tr(pl: 'Status raportu', en: 'Report status'), style: textTheme.labelMedium),
          DropdownButton<String>(
            isExpanded: true,
            hint: Text(context.tr(pl: 'Wybierz status', en: 'Select status')),
            value: statuses.containsKey(status) ? status as String : null,
            items: [
              for (final entry in statuses.entries)
                DropdownMenuItem(value: entry.key, child: Text(entry.value)),
            ],
            onChanged: saving || fetching || row['id'] == null ? null : (next) {
              if (next != null) _changeStatus(row['id'] as Object, next);
            },
          ),
        ],
      )),
    );
  }
}

Map<String, dynamic> _professionalProfileValues(Map<String, dynamic>? account) =>
    {
      'displayName': account?['displayName'] ?? '',
      'profession': account?['profession'] ?? '',
      'experienceYears': account?['experienceYears'] ?? 0,
      'processes': List<String>.from(account?['processes'] as List? ?? [])
        ..sort(),
      'qualifications': account?['qualifications'] ?? '',
      'stamp': account?['stamp'] ?? '',
      'publicProfile': account?['publicProfile'] == true,
      if(supportsTrade(account)) 'trade':tradeValues(account!),
    };
bool _sameProfessionalProfile(Map<String, dynamic> a, Map<String, dynamic> b) =>
    jsonEncode(a) == jsonEncode(b);
