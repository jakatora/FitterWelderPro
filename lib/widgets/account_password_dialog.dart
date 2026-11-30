import 'package:flutter/material.dart';
import '../i18n/app_language.dart';
import '../services/account_service.dart';
import 'form_validation.dart';

class AccountPasswordDialog extends StatefulWidget {
  const AccountPasswordDialog(
      {super.key, required this.service, required this.revision});
  final AccountService service;
  final int revision;

  @override
  State<AccountPasswordDialog> createState() => _AccountPasswordDialogState();
}

class _AccountPasswordDialogState extends State<AccountPasswordDialog> {
  final _form = GlobalKey<FormState>();
  final _current = TextEditingController();
  final _replacement = TextEditingController();
  bool _showCurrent = false;
  bool _showReplacement = false;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.service.addListener(_sessionChanged);
  }

  void _sessionChanged() {
    if (_saving || widget.revision == widget.service.sessionRevision) return;
    _current.clear();
    _replacement.clear();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, false);
      }
    });
  }

  @override
  void dispose() {
    widget.service.removeListener(_sessionChanged);
    _current.dispose();
    _replacement.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving || !validateAndReveal(_form.currentState)) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.service.changePassword(
        current: _current.text,
        replacement: _replacement.text,
        expectedRevision: widget.revision,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      if (widget.revision != widget.service.sessionRevision) {
        Navigator.pop(context, false);
        return;
      }
      setState(() {
        _saving = false;
        _error = e is AccountException
            ? e.forLanguage(english: context.language == AppLanguage.en)
            : context.tr(
                pl: 'Nie udało się zmienić hasła. Sprawdź połączenie i spróbuj ponownie.',
                en: 'Could not change your password. Check your connection and try again.',
              );
      });
    }
  }

  Widget _passwordField({required bool replacement}) {
    final showing = replacement ? _showReplacement : _showCurrent;
    return TextFormField(
      controller: replacement ? _replacement : _current,
      obscureText: !showing,
      readOnly: _saving,
      enableSuggestions: false,
      autocorrect: false,
      maxLength: 128,
      autofillHints: [
        replacement ? AutofillHints.newPassword : AutofillHints.password
      ],
      textInputAction:
          replacement ? TextInputAction.done : TextInputAction.next,
      onFieldSubmitted: replacement ? (_) => _submit() : null,
      validator: (value) {
        if (value == null || value.isEmpty) {
          return context.tr(pl: 'Podaj hasło.', en: 'Enter a password.');
        }
        if (replacement && value.length < 12) {
          return context.tr(
              pl: 'Nowe hasło musi mieć co najmniej 12 znaków.',
              en: 'Use at least 12 characters for your new password.');
        }
        return null;
      },
      decoration: InputDecoration(
        labelText: replacement
            ? context.tr(pl: 'Nowe hasło', en: 'New password')
            : context.tr(pl: 'Obecne hasło', en: 'Current password'),
        counterText: '',
        errorMaxLines: 4,
        floatingLabelBehavior: FloatingLabelBehavior.always,
        suffixIcon: IconButton(
          tooltip: showing
              ? context.tr(pl: 'Ukryj hasło', en: 'Hide password')
              : context.tr(pl: 'Pokaż hasło', en: 'Show password'),
          onPressed: _saving
              ? null
              : () => setState(() {
                    if (replacement) {
                      _showReplacement = !_showReplacement;
                    } else {
                      _showCurrent = !_showCurrent;
                    }
                  }),
          icon: Icon(showing
              ? Icons.visibility_off_outlined
              : Icons.visibility_outlined),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final change = context.tr(pl: 'Zmień hasło', en: 'Change password');
    return PopScope(
        canPop: !_saving,
        child: AlertDialog(
          scrollable: true,
          title: Text(change),
          content: Form(
              key: _form,
              child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _passwordField(replacement: false),
                    const SizedBox(height: 16),
                    _passwordField(replacement: true),
                    const SizedBox(height: 12),
                    Text(context.tr(
                        pl: 'Zmiana wyloguje Cię na wszystkich urządzeniach.',
                        en: 'Changing your password signs you out on all devices.')),
                    if (_error != null) ...[
                      const SizedBox(height: 8),
                      Semantics(
                          liveRegion: true,
                          child: Text(_error!,
                              style: TextStyle(
                                  color: Theme.of(context).colorScheme.error))),
                    ],
                    if (_saving) ...[
                      const SizedBox(height: 12),
                      const LinearProgressIndicator()
                    ],
                  ])),
          actions: [
            TextButton(
                onPressed: _saving ? null : () => Navigator.pop(context),
                child: Text(context.tr(pl: 'Anuluj', en: 'Cancel'))),
            FilledButton(
                onPressed: _saving ? null : _submit,
                child: Text(change, textAlign: TextAlign.center)),
          ],
        ));
  }
}

class AccountDeletionDialog extends StatefulWidget {
  const AccountDeletionDialog({super.key, required this.accountLabel});

  final String accountLabel;

  @override
  State<AccountDeletionDialog> createState() => _AccountDeletionDialogState();
}

class _AccountDeletionDialogState extends State<AccountDeletionDialog> {
  final _form = GlobalKey<FormState>();
  final _password = TextEditingController();
  bool _visible = false;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  void _confirm() {
    if (validateAndReveal(_form.currentState)) {
      Navigator.pop(context, _password.text);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return AlertDialog(
      scrollable: true,
      title: Text(context.tr(pl: 'Usunąć konto?', en: 'Delete account?')),
      content: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.accountLabel.isNotEmpty) ...[
              Text(widget.accountLabel,
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
            ],
            Text(context.tr(
              pl: 'Twój profil, sesje i wiadomości tego konta na czacie zostaną usunięte. Aby potwierdzić, podaj hasło do konta.',
              en: 'Your profile, sessions and chat messages from this account will be deleted. Enter your account password to confirm.',
            )),
            const SizedBox(height: 16),
            TextFormField(
              controller: _password,
              obscureText: !_visible,
              enableSuggestions: false,
              autocorrect: false,
              autofillHints: const [AutofillHints.password],
              maxLength: 128,
              textInputAction: TextInputAction.done,
              onFieldSubmitted: (_) => _confirm(),
              validator: (value) => value == null || value.isEmpty
                  ? context.tr(pl: 'Podaj hasło.', en: 'Enter a password.')
                  : null,
              decoration: InputDecoration(
                labelText: context.tr(pl: 'Hasło', en: 'Password'),
                counterText: '',
                suffixIcon: IconButton(
                  tooltip: _visible
                      ? context.tr(pl: 'Ukryj hasło', en: 'Hide password')
                      : context.tr(pl: 'Pokaż hasło', en: 'Show password'),
                  icon: Icon(_visible
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined),
                  onPressed: () => setState(() => _visible = !_visible),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(context.tr(pl: 'Anuluj', en: 'Cancel'))),
        FilledButton(
          onPressed: _confirm,
          style: FilledButton.styleFrom(
              backgroundColor: colors.error, foregroundColor: colors.onError),
          child: Text(context.tr(pl: 'Usuń', en: 'Delete')),
        ),
      ],
    );
  }
}
