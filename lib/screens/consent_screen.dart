import '../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';

import '../widgets/workspace_body.dart';
import '../i18n/app_language.dart';
import '../legal/legal_texts.dart';
import '../services/legal_consent.dart';
import '../theme/app_theme.dart';
import '../utils/haptic.dart';
import 'legal_screen.dart';

// Zgoda dla osób, które mają już profil, ale nie akceptowały zasad — albo
// akceptowały ich starszą wersję. Kto jeszcze się nie przedstawił, zgadza się
// w kroku imienia i nazwiska (onboarding_name_screen.dart).
//
// Ekran jest bramą CZATU, nie aplikacji: bez akceptacji nie ma czatu, bo nie
// ma czatu bez zasad — ale kalkulatory działają dalej. Pokazuje go bramka
// lib/widgets/community_gate.dart.

/// Po co pytamy o zgodę — od tego zależy, co ekran mówi. Zgoda jest jedna
/// (LegalConsent, bieżąca wersja zasad), ale użytkownik ma wiedzieć, na co
/// się zgadza W TYM miejscu: czat publikuje imię i nazwisko, asystent wysyła
/// treść pytań do Anthropic bez nazwiska. (Skaner ma własne okno zgody na
/// zdjęcie — `scan_consent_gate.dart`.)
enum ConsentPurpose {
  /// Czat: wiadomości publiczne, podpisane imieniem i nazwiskiem.
  chat,

  /// Asystent AI: treść pytań idzie na serwer i do Anthropic, bez nazwiska.
  assistant,
}

class ConsentScreen extends StatefulWidget {
  final VoidCallback onAccepted;
  final ConsentPurpose purpose;
  const ConsentScreen({
    super.key,
    required this.onAccepted,
    this.purpose = ConsentPurpose.chat,
  });

  @override
  State<ConsentScreen> createState() => _ConsentScreenState();
}

class _ConsentScreenState extends State<ConsentScreen> {
  bool _checked = false;
  bool _saving = false;

  Future<void> _accept() async {
    // Przycisk wyłącza się dopiero po przebudowie ekranu. Dwa szybkie
    // stuknięcia przed kolejną klatką nie mogą zapisać zgody dwa razy ani
    // dwa razy przełączyć bramy startowej.
    if (_saving) return;
    if (!_checked) {
      Haptic.error();
      return;
    }
    setState(() => _saving = true);
    final persisted = await LegalConsent.instance.accept();
    if (!mounted) return;
    if (!persisted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr(
        pl: 'Zgoda obowiązuje w tej sesji. Przy następnym uruchomieniu zapytamy ponownie.',
        en: 'Your consent applies to this session. You will be asked again next time.',
      ))));
    }
    Haptic.saved();
    widget.onAccepted();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    // Zgoda była, ale na starszą wersję zasad — mówimy „zmieniliśmy". Kto
    // zgody nigdy nie dał (np. wpisał imię w profilu), słyszy, po co ona jest.
    final rulesChanged = LegalConsent.instance.acceptedAt != null &&
        !LegalConsent.instance.isAccepted;
    final assistant = widget.purpose == ConsentPurpose.assistant;
    final String lead;
    if (assistant) {
      lead = rulesChanged
          ? context.tr(
              pl: 'Zmieniliśmy zasady. Zanim zadasz pytanie asystentowi, '
                  'przeczytaj je i zaakceptuj.',
              en: 'The rules have changed. Read and accept them before you '
                  'ask the assistant.',
            )
          : context.tr(
              pl: 'AI pomaga rozumieć polecenia i odpowiadać na pytania. Do serwera '
                  'wysyłamy treść, kilka ostatnich wymian rozmowy i udostępnione dane bieżącego kalkulatora. Gdy wiedza aplikacji nie wystarczy, AI może wyszukać informacje w internecie i wskazać źródła. Przeczytaj i zaakceptuj zasady. Polecenia '
                  'rozpoznane na telefonie działają bez tego.',
              en: 'AI helps understand commands and answer questions. We send the text, '
                  'a few recent conversation turns and shared inputs of the current calculator to our server. If app knowledge is insufficient, AI can search the web and cite sources. Read and accept the rules first. Commands recognised '
                  'on the phone work without this.',
            );
    } else {
      lead = rulesChanged
          ? context.tr(
              pl: 'Zmieniliśmy zasady. Zanim napiszesz na czacie, '
                  'przeczytaj je i zaakceptuj.',
              en: 'The rules have changed. Read and accept them before '
                  'you post in chat.',
            )
          : context.tr(
              pl: 'Na czacie piszesz pod własnym nazwiskiem. Zanim '
                  'napiszesz, przeczytaj zasady i zaakceptuj je. '
                  'Kalkulatory działają bez tego.',
              en: 'In chat you post under your own name. Read and '
                  'accept the rules before you post. The calculators '
                  'work without this.',
            );
    }
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      // Krok otwierany z ekranu głównego — musi dać się z niego wycofać.
      appBar: workshopAppBar(context,backgroundColor: Theme.of(context).scaffoldBackgroundColor),
      body: WorkspaceBody(maxWidth: 620, child: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 28),
          children: [
            Center(
              child: Container(
                width: 66,
                height: 66,
                decoration: BoxDecoration(
                  color: colors.primary.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                      color: colors.primary.withValues(alpha: 0.4), width: 1.5),
                ),
                child: Icon(Icons.gavel_outlined, color: colors.primary, size: 30),
              ),
            ),
            const SizedBox(height: 18),
            Text(
              context.tr(pl: 'Zasady i prywatność', en: 'Rules and privacy'),
              textAlign: TextAlign.center,
              style: TextStyle(
                  color: colors.onSurface, fontSize: 23, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 10),
            Text(
              lead,
              textAlign: TextAlign.center,
              style:
                  TextStyle(color: colors.onSurfaceVariant, fontSize: 13, height: 1.5),
            ),
            const SizedBox(height: 26),
            _Bullets(purpose: widget.purpose),
            const SizedBox(height: 22),
            _DocButton(
              icon: Icons.description_outlined,
              label: context.tr(pl: 'Regulamin', en: 'Terms of Use'),
              onTap: () =>
                  Navigator.push(context, LegalScreen.route(termsOfUse)),
            ),
            const SizedBox(height: 8),
            _DocButton(
              icon: Icons.privacy_tip_outlined,
              label:
                  context.tr(pl: 'Polityka prywatności', en: 'Privacy Policy'),
              onTap: () =>
                  Navigator.push(context, LegalScreen.route(privacyPolicy)),
            ),
            const SizedBox(height: 20),
            _ConsentCheckbox(
              value: _checked,
              onChanged: (v) => setState(() => _checked = v),
            ),
            const SizedBox(height: 18),
            SizedBox(
              height: kMinTapTarget + 6,
              child: FilledButton(
                onPressed: (_checked && !_saving) ? _accept : null,
                style: FilledButton.styleFrom(
                  backgroundColor: colors.primary,
                  foregroundColor: colors.onPrimary,
                  disabledBackgroundColor: colors.primary.withValues(alpha: 0.3),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(13)),
                ),
                child: _saving
                    ? SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                            strokeWidth: 2.4, color: colors.onPrimary),
                      )
                    : Text(
                        context.tr(pl: 'Akceptuję', en: 'I accept'),
                        style: const TextStyle(
                            fontWeight: FontWeight.w800, fontSize: 15.5),
                      ),
              ),
            ),
          ],
        ),
      )),
    );
  }
}

/// Trzy zdania, które naprawdę zmieniają zachowanie użytkownika. Nikt nie czyta
/// regulaminu — ale to przeczyta.
class _Bullets extends StatelessWidget {
  final ConsentPurpose purpose;
  const _Bullets({required this.purpose});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final items = purpose == ConsentPurpose.assistant
        ? <(IconData, String)>[
            (
              Icons.cloud_upload_outlined,
              context.tr(
                pl: 'Treść pytania (i kilka ostatnich wiadomości rozmowy) '
                    'wysyłamy na nasz serwer, a stamtąd do Anthropic (model '
                    'Claude), który przygotuje odpowiedź. Możemy dołączyć dane '
                    'widocznego kalkulatora lub podsumowanie rysunku. AI może '
                    'utworzyć zapytanie do wyszukiwarki internetowej. Nie '
                    'zapisujemy pytań ani odpowiedzi.',
                en: 'We send the question (and a few recent messages of the '
                    'conversation) to our server and on to Anthropic (the '
                    'Claude model), which prepares the answer. We may include '
                    'visible calculator data or a drawing summary. AI may '
                    'create a web search query. We do not store questions or answers.',
              )
            ),
            (
              Icons.person_off_outlined,
              context.tr(
                pl: 'Nie wysyłamy imienia ani nazwiska automatycznie do modelu. '
                    'Jeśli włączysz profil zawodowy, serwer użyje sesji konta '
                    'i dołączy zawód, metody spawania oraz staż. Nie wpisuj '
                    'danych osobowych ani poufnych.',
                en: 'We do not automatically send your name to the model. '
                    'If you enable the professional profile, the server uses '
                    'your account session and adds your profession, welding '
                    'processes and experience. Do not enter personal or confidential data.',
              )
            ),
            (
              Icons.engineering_outlined,
              context.tr(
                pl: 'Odpowiedzi AI mogą zawierać błędy — sprawdzaj je z WPS i '
                    'normą. Za spoinę odpowiada człowiek, nie aplikacja.',
                en: 'AI answers can be wrong — check them against your WPS '
                    'and the standard. A person is responsible for the weld, '
                    'not the app.',
              )
            ),
          ]
        : <(IconData, String)>[
            (
              Icons.badge_outlined,
              context.tr(
                pl: 'Piszesz pod własnym imieniem i nazwiskiem — widzi je każdy '
                    'użytkownik czatu. Nie ma anonimowych ksywek.',
                en: 'You post under your own first and last name — every chat '
                    'user sees it. No anonymous nicknames.',
              )
            ),
            (
              Icons.block,
              context.tr(
                pl: 'Zero tolerancji dla wyzwisk, nękania i treści seksualnych. '
                    'Zgłoszoną wiadomość od razu ukrywamy u zgłaszającego, a '
                    'po 3 zgłoszeniach — u wszystkich.',
                en: 'Zero tolerance for insults, harassment and sexual content. '
                    'A reported message is hidden for the reporter right away, '
                    'and after 3 reports — for everyone.',
              )
            ),
            (
              Icons.engineering_outlined,
              context.tr(
                pl: 'Wyniki kalkulatorów sprawdzaj z WPS i normą. Za spoinę '
                    'odpowiada człowiek, nie aplikacja.',
                en: 'Verify calculator results against your WPS and the '
                    'standard. A person is responsible for the weld, not the '
                    'app.',
              )
            ),
          ];

    return Column(
      children: [
        for (final (icon, text) in items)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, size: 18, color: colors.primary),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    text,
                    style: TextStyle(
                        color: colors.onSurfaceVariant, fontSize: 13.5, height: 1.5),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _DocButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _DocButton(
      {required this.icon, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surface,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: kMinTapTarget + 6),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.outlineVariant),
          ),
          child: Row(
            children: [
              Icon(icon, size: 18, color: colors.onSurfaceVariant),
              const SizedBox(width: 12),
              Expanded(
                child: Text(label,
                    style: TextStyle(
                        color: colors.onSurface,
                        fontSize: 14,
                        fontWeight: FontWeight.w600)),
              ),
              Icon(Icons.chevron_right, size: 20, color: colors.onSurfaceVariant),
            ],
          ),
        ),
      ),
    );
  }
}

class _ConsentCheckbox extends StatelessWidget {
  final bool value;
  final ValueChanged<bool> onChanged;
  const _ConsentCheckbox({required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return CheckboxListTile(
      value: value,
      controlAffinity: ListTileControlAffinity.leading,
      activeColor: colors.primary,
      checkColor: colors.onPrimary,
      contentPadding: EdgeInsets.zero,
      onChanged: (next) => onChanged(next ?? false),
      title: Text(
        context.tr(
          pl: 'Mam ukończone $kMinimumAge lat, przeczytałem Regulamin i Politykę prywatności i akceptuję je.',
          en: 'I am at least $kMinimumAge years old, I have read the Terms of Use and the Privacy Policy, and I accept them.',
        ),
        style: TextStyle(color: colors.onSurface, fontSize: 14, height: 1.4),
      ),
    );
  }
}
