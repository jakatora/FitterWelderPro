import '../widgets/app_language_button.dart';
import '../widgets/trade_avatar.dart';
import '../services/board_bookmarks.dart';
import '../services/board_post_draft.dart';
import '../services/slope_draft.dart';
import '../widgets/workshop_app_bar.dart';
import '../widgets/field_mode_sheet.dart';
import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import '../widgets/workspace_body.dart';
import '../services/legacy_voice_data.dart';
import '../database/local_record_owner.dart';
import '../services/work_offer_store.dart';
import '../config/app_links.dart';
import '../i18n/app_language.dart';
import '../legal/legal_texts.dart';
import '../feedback/feedback_consent.dart';
import '../feedback/feedback_uploader.dart';
import '../services/blocked_users.dart';
import '../services/data_backup.dart';
import '../services/legal_consent.dart';
import '../services/premium_service.dart';
import '../services/server_data_deletion.dart';
import '../services/user_profile.dart';
import '../services/account_service.dart';
import '../services/welder_identity.dart';
import '../theme/app_theme.dart';
import '../utils/haptic.dart';
import '../widgets/scan_consent_gate.dart';
import '../widgets/wpqr_chip.dart';
import 'legal_screen.dart';
import 'account_screen.dart';
import 'onboarding_name_screen.dart'
    show describeNameProblem, fullNameTooLongMessage;
import 'root_gate.dart';

// Twój profil.
//
// Powstał, bo onboarding obiecywał „możesz je później zmienić w ustawieniach",
// a żadnych ustawień nie było. Obietnica bez pokrycia w aplikacji, w której
// Twoje imię widzą inni ludzie, to nie drobiazg.
//
// Ekran robi trzy rzeczy i nic więcej:
//   1. mówi wprost, co jest publiczne, a co zostaje na telefonie,
//   2. pozwala poprawić imię i nazwisko,
//   3. pokazuje, kogo zablokowałeś, i pozwala odblokować.

class ProfileScreen extends StatefulWidget {
  /// Otwiera od razu okno „Usunąć moje dane?" (wejście z wyszukiwarki na
  /// ekranie głównym). Nic nie znika bez potwierdzenia w tym oknie.
  final bool openDeleteOnStart;

  const ProfileScreen({super.key, this.openDeleteOnStart = false});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final _backupAnchor = GlobalKey();
  final _firstAnchor = GlobalKey();
  final _lastAnchor = GlobalKey();
  final _firstCtrl = TextEditingController();
  final _lastCtrl = TextEditingController();

  String? _firstError;
  String? _lastError;
  bool _saving = false;
  bool _loading = true;

  // Backup/restore blocks the whole screen while it runs: both operations
  // touch every table, and a second tap mid-restore would race the first.
  bool _busy = false;
  bool _deletingData = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final profile = await UserProfileService.instance.get();
    await BlockedUsers.instance.load();
    await LegalConsent.instance.load();
    await ScanConsent.load();
    if (!mounted) return;
    setState(() {
      _firstCtrl.text = profile?.firstName ?? '';
      _lastCtrl.text = profile?.lastName ?? '';
      _loading = false;
    });
    if (widget.openDeleteOnStart) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _deleteMyData();
      });
    }
  }

  @override
  void dispose() {
    _firstCtrl.dispose();
    _lastCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    // Ten sam walidator co krok imienia przed czatem (user_profile.dart).
    final firstErr =
        describeNameProblem(context, checkNamePart(_firstCtrl.text));
    var lastErr = describeNameProblem(context, checkNamePart(_lastCtrl.text));
    if (firstErr == null &&
        lastErr == null &&
        fullNameTooLong(_firstCtrl.text, _lastCtrl.text)) {
      lastErr = fullNameTooLongMessage(context);
    }
    setState(() {
      _firstError = firstErr;
      _lastError = lastErr;
    });
    if (firstErr != null || lastErr != null) {
      Haptic.error();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final field = (firstErr != null ? _firstAnchor : _lastAnchor).currentContext;
        if (field != null) {
          Scrollable.ensureVisible(field, alignment: .2,
              duration: const Duration(milliseconds: 180));
        }
      });
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    final ok = await UserProfileService.instance.save(UserProfile(
      firstName: _firstCtrl.text.trim(),
      lastName: _lastCtrl.text.trim(),
    ));
    if (!mounted) return;
    setState(() => _saving = false);
    if (!ok) {
      Haptic.error();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(context.tr(
          pl: 'Nie udało się zapisać. Spróbuj ponownie.',
          en: 'Could not save. Please try again.',
        )),
      ));
      return;
    }
    Haptic.saved();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(context.tr(pl: 'Dane zapisane na tym urządzeniu.', en: 'Details saved on this device.')),
    ));
  }

  Future<void> _contact() async {
    final uri = Uri(
      scheme: 'mailto',
      path: AppLinks.supportEmail,
      queryParameters: {'subject': 'Fitter Welder Pro'},
    );
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // The operating system may have no registered email application.
    }
    if (!mounted) return;
    // Bez klienta poczty i tak musi zobaczyć adres — inaczej kontakt jest fikcją.
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(context.tr(
        pl: 'Napisz na ${AppLinks.supportEmail}',
        en: 'Write to ${AppLinks.supportEmail}',
      )),
      duration: const Duration(seconds: 6),
    ));
  }

  // ───────────────────────── Kopia zapasowa / restore ─────────────────────
  //
  // Do tej pory dane montera nie miały jak wyjść z telefonu: bazy SQLite i
  // zdjęcia certyfikatów wytopu żyły wyłącznie w piaskownicy aplikacji, więc
  // nie dało się ani oddać dokumentacji brygadziście na koniec kontraktu, ani
  // przejść z Androida na iOS, ani odzyskać czegokolwiek po zgubieniu
  // telefonu. Obie pozycje siedzą w profilu, bo to jedyny ekran, który już
  // dziś mówi wprost „to są Twoje dane i to z nimi robimy".
  //
  // Plik nigdzie nie leci sam: powstaje w katalogu tymczasowym i trafia
  // prosto do systemowego arkusza udostępniania. Dokąd pójdzie dalej,
  // decyduje monter — żadnej chmury, żadnego backendu.

  /// Renders a service-level failure in the user's language.
  ///
  /// Called only by mounted error handlers.
  String _describeBackupError(Object error) {
    if (error is BackupFormatException) {
      return context.tr(pl: error.messagePl, en: error.messageEn);
    }
    debugPrint('Profile data operation: ${error.runtimeType}');
    if (error is AccountException) {
      return context.tr(pl: 'Sesja zmieniła się. Sprawdź aktywne konto i spróbuj ponownie.', en: 'The session changed. Check the active account and try again.');
    }
    if (error is FileSystemException) {
      return context.tr(pl: 'Nie udało się odczytać lub zapisać pliku. Sprawdź uprawnienia do folderu i wolne miejsce na dysku.', en: 'Could not read or write the file. Check folder permissions and available storage.');
    }
    return context.tr(pl: 'Operacja nie została zakończona. Sprawdź wybrany plik i spróbuj ponownie.', en: 'The operation could not be completed. Check the selected file and try again.');
  }

  /// Runs [task] behind a non-dismissible progress dialog.
  ///
  /// Returns false when [task] threw — the reason is shown in a snackbar
  /// before returning, so every caller can simply bail out on false.
  Future<bool> _runBlocking(String label, Future<void> Function() task) async {
    final colors = Theme.of(context).colorScheme;
    if (_busy) return false;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context, rootNavigator: true);
    final progress = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
        content: Row(
          children: [
            SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2.4, color: colors.primary),
            ),
            const SizedBox(width: 16),
            Expanded(child: Text(label)),
          ],
        ),
      )),
    );
    navigator.push(progress);

    Object? failure;
    try {
      await task();
    } catch (e) {
      failure = e;
    }

    // Take the dialog down BEFORE the snackbar, otherwise the explanation
    // lands behind the barrier and the user only sees a spinner vanish.
    if (navigator.mounted && progress.isActive) navigator.removeRoute(progress);
    if (!mounted) return false;
    setState(() => _busy = false);
    if (failure == null) return true;

    Haptic.error();
    messenger.showSnackBar(SnackBar(
      content: Text(_describeBackupError(failure)),
      duration: const Duration(seconds: 8),
    ));
    return false;
  }

  Future<void> _backup() async {
    File? archive;
    final built = await _runBlocking(
      context.tr(pl: 'Pakuję kopię zapasową…', en: 'Packing your backup…'),
      () async { archive = await DataBackup.createBackupFile(); },
    );
    final file = archive;
    if (!built || file == null || !mounted) return;
    setState(() => _busy = true);
    final desktop = {
      TargetPlatform.windows, TargetPlatform.macOS, TargetPlatform.linux,
    }.contains(defaultTargetPlatform);
    var keepOriginal = false;
    try {
      if (desktop) {
        final path = await FilePicker.platform.saveFile(
          dialogTitle: context.tr(pl: 'Zapisz kopię zapasową', en: 'Save backup'),
          fileName: p.basename(file.path), type: FileType.custom,
          allowedExtensions: const ['zip'], lockParentWindow: true,
        );
        if (path == null || !mounted) return;
        keepOriginal = p.equals(p.absolute(file.path), p.absolute(path));
        await DataBackup.saveBackupFile(file, path);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr(
          pl: 'Zapisano kopię w $path', en: 'Backup saved to $path',
        ))));
      } else {
        final render = _backupAnchor.currentContext?.findRenderObject();
        final fallback = context.findRenderObject();
        final box = render is RenderBox && render.hasSize ? render : fallback;
        final origin = box is RenderBox && box.hasSize
            ? box.localToGlobal(Offset.zero) & box.size : null;
        await DataBackup.shareBackupFile(file, sharePositionOrigin: origin);
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_describeBackupError(error)),
        ));
      }
    } finally {
      if (desktop && !keepOriginal) await DataBackup.discardPreparedFile(file);
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restore() async {
    if (_busy) return;

    // No extension filter on purpose: iOS reports the archive as
    // `public.zip-archive` and Android hands back a `content://` URI whose
    // name may carry no extension at all, so a filter would hide the very
    // file this app wrote. The archive proves its own identity instead —
    // DataBackup.inspect() reads the manifest and refuses a foreign file
    // without touching anything.
    PlatformFile? picked;
    setState(() => _busy = true);
    try {
      final result = await FilePicker.platform.pickFiles(allowMultiple: false);
      if (result != null && result.files.isNotEmpty) picked = result.files.first;
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
          context.tr(pl: 'Nie udało się otworzyć wyboru pliku. Spróbuj ponownie.',
              en: 'Could not open the file picker. Please try again.'),
        )));
      }
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted || picked == null) return;
    final path = picked.path;
    if (path == null || path.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
        context.tr(pl: 'Nie można odczytać tego pliku. Wybierz lokalną kopię.',
            en: 'This file cannot be read. Choose a local copy.'),
      )));
      return;
    }
    final pickedName = picked.name;

    BackupContents? found;
    LocalRecordOwner? approvedOwner;
    final read = await _runBlocking(
      context.tr(pl: 'Sprawdzam plik…', en: 'Checking the file…'),
      () async {
        approvedOwner = await LocalRecordOwner.capture();
        found = await DataBackup.inspect(path);
        approvedOwner!.requireCurrent();
      },
    );
    final contents = found;
    final ownerAtApproval = approvedOwner;
    if (!read || contents == null || ownerAtApproval == null || !mounted) {
      return;
    }

    final confirmed = await showBackupRestoreConfirmation(
      context, fileName: pickedName, contents: contents,
    );
    if (confirmed != true || !mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context,rootNavigator:true);
    RestoreReport? outcome;
    final restored = await _runBlocking(
      context.tr(pl: 'Przywracam dane…', en: 'Restoring your data…'),
      () async {
        outcome =
            await DataBackup.restore(path, expectedOwner: ownerAtApproval);
      },
    );
    final report = outcome;
    if (!restored || report == null || !mounted) return;

    // Kopia z nowszej wersji aplikacji mogła nieść tabele albo kolumny, których
    // ta wersja nie ma — tych danych nie przywróciliśmy. Snackbar znika po
    // kilku sekundach, a to jest informacja o brakujących danych, więc okno
    // czeka na potwierdzenie, ZANIM przebudujemy aplikację.
    if (!report.isComplete) {
      await showRestoreWarning(context, report);
      if (!mounted) return;
    } else {
      Haptic.saved();
    }
    messenger.showSnackBar(SnackBar(
      // Liczby podane w formie „etykieta: N", bo polska odmiana rzeczownika
      // po liczbie (1 rekord / 2 rekordy / 5 rekordów) i tak nie zmieści się
      // w jednym stringu, a „1 rekordów" wygląda jak błąd aplikacji.
      content: Text(context.tr(
        pl: 'Przywrócono. Rekordy: ${report.rowCount}. '
            'Zdjęcia: ${report.photoCount}.',
        en: 'Restored. Records: ${report.rowCount}. '
            'Photos: ${report.photoCount}.',
      )),
      duration: const Duration(seconds: 6),
    ));
    // Every screen underneath is rendering rows that no longer exist. Same
    // exit as „usuń moje dane": rebuild the app from the gate.
    navigator.pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const RootGate()),
      (route) => false,
    );
  }

  /// Google Play wymaga ścieżki usunięcia danych, gdy aplikacja cokolwiek
  /// wysyła. Kolejność ma znaczenie:
  ///   1. `DELETE /api/fitter/me` — serwer rozpoznaje nas po device_id i
  ///      sekrecie instalacji, więc to musi pójść, ZANIM je skasujemy;
  ///   2. dane na telefonie;
  ///   3. podsumowanie: co zniknęło z serwera, a co z telefonu.
  /// Stary backend (404) nie umie usuwać — wtedy mówimy wprost, że wiadomości
  /// z czatu usuwamy mailowo, zamiast udawać, że przycisk cofnął to, co
  /// zobaczyli inni. Bez sieci pytamy, czy usunąć tylko lokalnie.
  Future<void> _deleteMyData() async {
    if (_busy || _deletingData) return;
    setState(() => _deletingData = true);
    try {
      final owner = await LocalRecordOwner.capture();
      if (mounted) await _confirmDataDeletion(owner);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr(
        pl: 'Nie udało się dokończyć usuwania danych dla wybranego profilu. Sprawdź aktywne konto i spróbuj ponownie.',
        en: 'Could not complete deletion for this profile. Check the active account and try again.',
      ))));
    } finally {
      if (mounted) setState(() => _deletingData = false);
    }
  }

  Future<void> _confirmDataDeletion(LocalRecordOwner owner) async {
    final colors = Theme.of(context).colorScheme;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        scrollable: true,
        title: Text(context.tr(pl: 'Usunąć moje dane?', en: 'Delete my data?')),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _DialogSection(
              title: context.tr(pl: 'Na serwerze', en: 'On the server'),
              body: context.tr(
                pl: 'Usuniemy wcześniejsze wiadomości, zgłoszenia i ogłoszenia przypisane do tej instalacji. Jeśli wysłano zgłoszenia diagnostyczne, dołączymy ich zapisany identyfikator, aby je usunąć.',
                en: 'We will delete server data tied to this installation, including earlier messages, reports and job listings. If diagnostics were submitted, we include their stored identifier to delete those reports.',
              ),
            ),
            _DialogSection(
              title: context.tr(pl: 'Na tym urządzeniu', en: 'On this device'),
              body: context.tr(
                pl: 'Usuniemy imię i nazwisko, zgody czatu i skanera, szkice wpisu i spadku rury, zapisane porównanie ofert pracy, dawną historię i pamięć asystenta, blokady i zgłoszenia, tożsamość spawacza (stempel i e-mail) oraz rejestr uprawnień (certyfikaty, zdjęcia i przypomnienia).',
                en: 'We will clear your name, rules and scanner consents, post and pipe slope drafts, the saved job comparison, earlier assistant history and memory, block and report lists, welder identity (stamp and email) and welder qualification register (certificates, photos, reminders).',
              ),
            ),
            _DialogSection(
              title: context.tr(pl: 'Co pozostanie', en: 'What remains'),
              body: context.tr(
                pl: 'Projekty, listy cięć, Biblioteka WPS i zapisane spoiny zachowają dotychczasowe podpisy. Aby usunąć konto i podpisane nim wiadomości, otwórz „Konto i profil zawodowy” i wybierz „Usuń konto”.',
                en: 'Projects, cut lists, the WPS library and saved welds keep their recorded signatures. To delete your account and messages posted under it, open Account and professional profile and select Delete account.',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx, false),
            child: Text(context.tr(pl: 'Anuluj', en: 'Cancel')),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: colors.error, foregroundColor: colors.onError),
            onPressed: () => Navigator.pop(dctx, true),
            child: Text(context.tr(pl: 'Usuń', en: 'Delete')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    owner.requireCurrent();

    await FeedbackUploader.instance.withUploadsPaused(() => _deleteConfirmedData(owner));
  }

  Future<void> _deleteConfirmedData(LocalRecordOwner owner) async {
    if (!mounted) return;
    final colors = Theme.of(context).colorScheme;
    // 1. Serwer — przed skasowaniem identyfikatora instalacji.
    final feedbackId = await FeedbackConsent.instance.storedInstallId();
    if (!mounted) return;
    owner.requireCurrent();
    ServerDeletionResult? outcome;
    final ran = await _runBlocking(
      context.tr(
          pl: 'Usuwam dane z serwera…',
          en: 'Deleting your data from the server…'),
      () async {
        owner.requireCurrent();
        outcome = await ServerDataDeletion.deleteMyServerData(feedbackId: feedbackId);
      },
    );
    final server = outcome;
    if (!ran || server == null || !mounted) return;
    owner.requireCurrent();

    switch (server.status) {
      case ServerDeletionStatus.rateLimited:
        // Nic nie kasujemy: identyfikator instalacji musi zostać, żeby
        // ponowienie później mogło usunąć dane z serwera.
        await _showDeletionInfo(
          title: context.tr(pl: 'Spróbuj później', en: 'Try again later'),
          body: context.tr(
            pl: 'Serwer chwilowo nie przyjmuje kolejnych próśb o usunięcie '
                'danych z tej sieci. Spróbuj później (najpóźniej jutro) albo '
                'napisz na ${AppLinks.supportEmail}.\n\n'
                'Na tym urządzeniu niczego nie usunęliśmy.',
            en: 'The server is not accepting more deletion requests from this '
                'network right now. Try again later (tomorrow at the latest) '
                'or write to ${AppLinks.supportEmail}.\n\n'
                'Nothing was deleted on this device.',
          ),
        );
        return;
      case ServerDeletionStatus.offline:
      case ServerDeletionStatus.rejected:
      case ServerDeletionStatus.failed:
        final localOnly = await _askDeleteLocalOnly(server.status);
        if (localOnly != true || !mounted) return;
      case ServerDeletionStatus.deleted:
      case ServerDeletionStatus.nothingToDelete:
      case ServerDeletionStatus.notSupported:
        break;
    }
    if (!mounted) return;
    owner.requireCurrent();

    // Identyfikator instalacji łączy urządzenie z aktywną subskrypcją (Stripe
    // client_reference_id). Póki ona trwa, nie odcinamy od niej płacącego.
    final keepIdentity =
        server.premiumRetained || PremiumService.instance.isPremium;
    final summaryTitle = server.serverDataDeleted ||
            server.status == ServerDeletionStatus.nothingToDelete
        ? context.tr(pl: 'Dane usunięte', en: 'Data deleted')
        : context.tr(
            pl: 'Usunięto tylko z urządzenia', en: 'Deleted from this device only');
    final retainedFeedback = feedbackId != null && !server.serverDataDeleted;
    final feedbackNote = retainedFeedback
        ? context.tr(
            pl: 'Zachowaliśmy identyfikator diagnostyki. Ponów usuwanie po odzyskaniu połączenia, aby usunąć zgłoszenia diagnostyczne z serwera.',
            en: 'We retained the diagnostics identifier. Retry deletion when connected to remove the diagnostic reports from the server.',
          )
        : '';
    final summaryBody = [
      _serverSummary(server),
      _localSummary(keepIdentity),
      if (feedbackNote.isNotEmpty) feedbackNote,
    ].join('\n\n');
    final gotIt = context.tr(pl: 'Rozumiem', en: 'Got it');

    // 2. Telefon.
    final feedback = await eraseAllFeedback(
      deleteOnServer: (id) async => id == feedbackId && server.serverDataDeleted,
    );
    owner.requireCurrent();
    final localOk = await _eraseLocalData(owner, resetIdentity: !keepIdentity);
    final feedbackOk = feedback == FeedbackEraseResult.erased ||
        feedback == FeedbackEraseResult.nothingOnServer ||
        (retainedFeedback && feedback == FeedbackEraseResult.serverFailed);
    if (!mounted) return;
    if (!localOk || !feedbackOk) {
      await _showDeletionInfo(
        title: context.tr(
            pl: 'Niepełne usunięcie danych', en: 'Data deletion incomplete'),
        body: '${_serverSummary(server)}\n\n${context.tr(
          pl: 'Nie udało się usunąć z urządzenia wszystkich danych: historii lub pamięci asystenta, oznaczeń zgłoszonych wiadomości, blokad autorów, zgody skanera, tożsamości i uprawnień spawacza, imienia i nazwiska, zgody na zasady, diagnostyki lub identyfikatora instalacji. Ponów usunięcie danych.',
          en: 'Could not delete all local data: assistant history or memory, reported message markers, blocked authors, scanner consent, welder identity and qualifications, profile name, rules consent, diagnostics or installation identifier. Retry data deletion.',
        )}',
      );
      return;
    }
    if (!mounted) return;
    Haptic.saved();
    // Wracamy na ekran główny od nowa. Kalkulatory działają dalej; czat przy
    // następnym wejściu zapyta o imię, nazwisko i zasady (community_gate.dart).
    final navigator = Navigator.of(context,rootNavigator:true);
    navigator.pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const RootGate()),
      (route) => false,
    );
    // 3. Podsumowanie nad świeżym ekranem głównym (ten ekran już nie żyje,
    // więc teksty są policzone wyżej). Okno, nie snackbar — to informacja o
    // danych, której nie wolno przegapić.
    unawaited(showDialog<void>(
      context: navigator.context,
      builder: (dctx) => AlertDialog(
        scrollable: true,
        title: Text(summaryTitle),
        content: Text(summaryBody,
            style: TextStyle(color: colors.onSurface, fontSize: 14, height: 1.5)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx),
            child: Text(gotIt),
          ),
        ],
      ),
    ));
  }

  /// Co stało się na serwerze — jednym akapitem, po ludzku.
  String _serverSummary(ServerDeletionResult server) {
    final byMail = context.tr(
      pl: 'Żeby je usunąć, napisz na ${AppLinks.supportEmail} i podaj '
          'podpis, którym podpisywałeś wiadomości, oraz przybliżone daty. '
          'Usuniemy je najpóźniej w ciągu 30 dni.',
      en: 'To delete them, write to ${AppLinks.supportEmail} with the name you '
          'signed your messages with and approximate dates. We delete them '
          'within 30 days at the latest.',
    );
    switch (server.status) {
      case ServerDeletionStatus.deleted:
        // „Etykieta: N" zamiast odmiany — polska liczba mnoga po liczbie nie
        // zmieści się w jednym stringu („1 wiadomości" wygląda jak błąd).
        final premium = server.premiumRetained
            ? context.tr(
                pl: '\n\nDane aktywnej subskrypcji Premium zostają na serwerze '
                    'do jej zakończenia — anuluj ją w „Zarządzaj subskrypcją", '
                    'a potem ponów usunięcie.',
                en: '\n\nThe data of your active Premium subscription stays on '
                    'the server until it ends — cancel it in "Manage '
                    'subscription", then delete again.',
              )
            : '';
        return context.tr(
              pl: 'Z serwera usunęliśmy dane przypisane do tej instalacji. '
                  'Wiadomości z czatu: ${server.count('chat_messages')}. '
                  'Zgłoszenia: ${server.count('chat_reports')}. '
                  'Ogłoszenia: ${server.count('job_listings')}. '
                  '${server.deleted.containsKey('feedback_reports') ? 'Zgłoszenia diagnostyczne: ${server.count('feedback_reports')}.' : ''}',
              en: 'We deleted server data tied to this installation. '
                  'Chat messages: ${server.count('chat_messages')}. '
                  'Reports: ${server.count('chat_reports')}. '
                  'Job listings: ${server.count('job_listings')}. '
                  '${server.deleted.containsKey('feedback_reports') ? 'Diagnostic reports: ${server.count('feedback_reports')}.' : ''}',
            ) +
            premium;
      case ServerDeletionStatus.nothingToDelete:
        return context.tr(
          pl: 'Na urządzeniu nie ma identyfikatora instalacji. Nie wysłaliśmy prośby o usunięcie danych z serwera.',
          en: 'There is no installation identifier on this device. No server deletion request was sent.',
        );
      case ServerDeletionStatus.notSupported:
        return context.tr(
              pl: 'Serwer nie obsługuje jeszcze usuwania danych z aplikacji, '
                  'a wcześniejsze dane instalacji mogą wciąż być na serwerze. ',
              en: 'The server does not support deletion from the app yet, so '
                  'earlier installation data may still be there. ',
            ) +
            byMail;
      case ServerDeletionStatus.offline:
      case ServerDeletionStatus.rejected:
      case ServerDeletionStatus.failed:
      case ServerDeletionStatus.rateLimited:
        return context.tr(
              pl: 'Serwer nie potwierdził usunięcia danych tej instalacji. ',
              en: 'The server did not confirm deletion of this installation’s data. ',
            ) +
            byMail;
    }
  }

  String _localSummary(bool identityKept) => identityKept
      ? context.tr(
          pl: 'Z urządzenia usunęliśmy: imię i nazwisko, zgodę na zasady, zgodę '
              'skanera (wysyłka zdjęć), historię i pamięć asystenta, listę '
              'zablokowanych i zgłoszonych, tożsamość spawacza (stempel, '
              'e-mail) i rejestr uprawnień (certyfikaty, zdjęcia, '
              'przypomnienia). Identyfikator instalacji zostaje, bo łączy '
              'urządzenie z aktywną subskrypcją Premium. Projekty, cut listy i '
              'dziennik spoin zostają.',
          en: 'Deleted from the device: your name, your consent to the rules, '
              'your scanner consent (photo upload), the assistant history and memory, '
              'your block and report lists, your welder identity (stamp, '
              'e-mail) and the qualification register (certificates, photos, '
              'reminders). The installation identifier stays because it '
              'links this device to your active Premium subscription. Projects, '
              'cut lists and the weld journal stay.',
        )
      : context.tr(
          pl: 'Z urządzenia usunęliśmy: imię i nazwisko, zgodę na zasady, zgodę '
              'skanera (wysyłka zdjęć), historię i pamięć asystenta, listę '
              'zablokowanych i zgłoszonych, tożsamość spawacza (stempel, '
              'e-mail), rejestr uprawnień (certyfikaty, zdjęcia, '
              'przypomnienia) oraz identyfikator i sekret instalacji. '
              'Projekty, cut listy i dziennik spoin zostają.',
          en: 'Deleted from the device: your name, your consent to the rules, '
              'your scanner consent (photo upload), the assistant history and memory, '
              'your block and report lists, your welder identity (stamp, '
              'e-mail), the qualification register (certificates, photos, '
              'reminders) and the installation identifier and secret. '
              'Projects, cut lists and the weld journal stay.',
        );

  /// Serwer nie usunął danych (brak sieci, odrzucona instalacja, błąd).
  /// Pytamy, czy mimo to usunąć dane z telefonu — i mówimy, jak potem
  /// usunąć te z serwera.
  Future<bool?> _askDeleteLocalOnly(ServerDeletionStatus status) {
    final colors = Theme.of(context).colorScheme;
    final reason = switch (status) {
      ServerDeletionStatus.offline => context.tr(
          pl: 'Nie udało się połączyć z serwerem, więc Twoich danych z czatu '
              'jeszcze nie usunęliśmy.',
          en: 'We could not reach the server, so your chat data has not been '
              'deleted yet.',
        ),
      ServerDeletionStatus.rejected => context.tr(
          pl: 'Serwer nie rozpoznał tej instalacji aplikacji, więc nie usunął '
              'Twoich danych z czatu.',
          en: 'The server did not recognise this app installation, so it did '
              'not delete your chat data.',
        ),
      _ => context.tr(
          pl: 'Usunięcie danych instalacji nie zostało potwierdzone. Możesz ponowić operację.',
          en: 'Deletion of the installation data was not confirmed. You can try again.',
        ),
    };
    return showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        scrollable: true,
        title: Text(status == ServerDeletionStatus.offline
            ? context.tr(pl: 'Brak połączenia', en: 'No connection')
            : context.tr(
                pl: 'Serwer nie usunął danych',
                en: 'The server did not delete your data')),
        content: Text(
          reason +
              context.tr(
                pl: '\n\nAnuluj i spróbuj ponownie później (np. w zasięgu) — '
                    'wtedy aplikacja usunie je sama.\n\n'
                    'Możesz też usunąć dane tylko z tego urządzenia. Dane z '
                    'serwera usuniesz wtedy już tylko mailowo: napisz na '
                    '${AppLinks.supportEmail}, podaj podpis, którym '
                    'podpisywałeś wiadomości, i przybliżone daty.',
                en: '\n\nCancel and try again later (e.g. with signal) — the '
                    'app will then delete it itself.\n\n'
                    'You can also delete the data from this device only. The '
                    'server data can then be deleted only by e-mail: write to '
                    '${AppLinks.supportEmail} with the name you signed your '
                    'messages with and approximate dates.',
              ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx, false),
            child: Text(context.tr(pl: 'Anuluj', en: 'Cancel')),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: colors.error, foregroundColor: colors.onError),
            onPressed: () => Navigator.pop(dctx, true),
            child: Text(context.tr(
                pl: 'Usuń tylko z urządzenia', en: 'Delete from device only')),
          ),
        ],
      ),
    );
  }

  Future<void> _showDeletionInfo(
      {required String title, required String body}) {
    return showDialog<void>(
      context: context,
      builder: (dctx) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx),
            child: Text(context.tr(pl: 'Rozumiem', en: 'Got it')),
          ),
        ],
      ),
    );
  }

  /// Dane na telefonie: profil, zgody (zasady i skaner), historia asystenta,
  /// tożsamość spawacza, blokady, zgłoszone wiadomości i — gdy
  /// [resetIdentity] — identyfikator i sekret instalacji (nowa para powstanie
  /// dopiero przy następnym kontakcie z serwerem; nic nie leci na serwer).
  Future<bool> _eraseLocalData(LocalRecordOwner owner, {required bool resetIdentity}) async {
    owner.requireCurrent();
    var correctionMemoryCleared = false;
    try {
      await LegacyVoiceData.clearCorrections(owner);
      correctionMemoryCleared = true;
    } catch (_) {
      // The final deletion report must not claim success if secure storage fails.
    }
    bool bookmarksCleared = false;
    try { await BoardBookmarks.clear(owner); bookmarksCleared = true; } catch (_) {}
    bool draftCleared = false;
    try {
      await BoardPostDraft.clear(owner);
      await SlopeDraft.clear(owner);
      await OfferStore.clear(owner);
      draftCleared = true;
    } catch (_) {}
    final profileCleared = await UserProfileService.instance.clear();
    final legalCleared = await LegalConsent.instance.clear();
    // Zgoda na wysyłkę zdjęć do skanera to osobna zgoda — bez tego skaner po
    // „usuń moje dane" dalej wysyłał zdjęcia bez pytania.
    final scanCleared = await ScanConsent.clear();
    // Historia asystenta trzyma opisy zapisanych operacji (parametry, notatki).
    final historyCleared = await LegacyVoiceData.clearHistory(owner);
    final reportedCleared = await ReportedMessages.instance.clear();
    // Tego brakowało. Bez tego wywołania „usuń moje dane" zostawiało na
    // telefonie komplet danych spawacza (stempel, nr WPQR, e-mail), a
    // weld_journal_screen dalej pre-wypełniał nimi pole „spawacz" — nowe
    // spoiny podpisywały się człowiekiem, który właśnie kazał się usunąć.
    // WelderIdentityService.clear() istniał od P0-08 i nie wołał go NIKT.
    final identityCleared = await WelderIdentityService.instance.clear(expectedOwner: owner);
    final blockedCleared = await BlockedUsers.instance.clear();
    final installationCleared =
        !resetIdentity || await PremiumService.instance.resetIdentity();
    return bookmarksCleared && draftCleared && installationCleared &&
        correctionMemoryCleared &&
        legalCleared &&
        profileCleared &&
        scanCleared &&
        historyCleared &&
        reportedCleared &&
        blockedCleared &&
        identityCleared;
  }

  // ───────────────────────────── Zgody ─────────────────────────────────────
  //
  // RODO art. 7 ust. 3: wycofanie zgody ma być tak łatwe jak jej wyrażenie.
  // Wycofanie działa na przyszłość — dane już wysłane na serwer usuwa
  // „Usuń moje dane", i okno mówi to wprost.

  static String _formatDate(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}.'
      '${d.month.toString().padLeft(2, '0')}.${d.year}';

  Future<void> _withdrawConsent({required bool scanner}) async {
    final colors = Theme.of(context).colorScheme;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) => AlertDialog(
        scrollable: true,
        title: Text(context.tr(pl: 'Wycofać zgodę?', en: 'Withdraw consent?')),
        content: Text(scanner
            ? context.tr(
                pl: 'Skaner nie wyśle żadnego zdjęcia, dopóki znowu się nie '
                    'zgodzisz — zapyta o to przy następnym skanie. Ręczne '
                    'wpisywanie wymiarów działa bez zgody.',
                en: 'The scanner will not send any photo until you agree '
                    'again — it asks before the next scan. Typing dimensions '
                    'by hand works without consent.',
              )
            : context.tr(
                pl: 'Czat zapyta o akceptację zasad '
                    'przy następnym użyciu. Kalkulatory działają bez niej.\n\n'
                    'To, co już wysłałeś, zostaje na serwerze — żeby to '
                    'usunąć, użyj „Usuń moje dane".',
                en: 'Chat will ask you to accept the '
                    'rules the next time you use them. The calculators work '
                    'without it.\n\n'
                    'What you already sent stays on the server — to remove '
                    'it, use "Delete my data".',
              )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dctx, false),
            child: Text(context.tr(pl: 'Anuluj', en: 'Cancel')),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: colors.error, foregroundColor: colors.onError),
            onPressed: () => Navigator.pop(dctx, true),
            child: Text(context.tr(pl: 'Wycofaj', en: 'Withdraw')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    var persisted = true;
    if (scanner) {
      persisted = await ScanConsent.clear();
    } else {
      persisted = await LegalConsent.instance.clear();
    }
    if (!mounted) return;
    Haptic.saved();
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(persisted
          ? context.tr(pl: 'Zgoda wycofana.', en: 'Consent withdrawn.')
          : context.tr(
              pl: 'Zgoda wycofana w tej sesji. Nie udało się usunąć zapisu z urządzenia. Ponów wycofanie przed zamknięciem aplikacji.',
              en: 'Consent withdrawn for this session. Could not delete the saved consent from this device. Retry before closing the app.',
            )),
    ));
  }

  Widget _consentTile({
    required String keyId,
    required IconData icon,
    required String title,
    required DateTime? acceptedAt,
    required bool accepted,
    bool withdrawalPending = false,
    required VoidCallback onWithdraw,
  }) {
    final colors = Theme.of(context).colorScheme;
    final status = withdrawalPending
        ? context.tr(
            pl: 'Wycofana w tej sesji — ponów usunięcie zapisu z urządzenia',
            en: 'Withdrawn for this session — retry deleting the saved consent',
          )
        : accepted
            ? context.tr(
                pl: acceptedAt == null
                    ? 'Udzielona (zasady w wersji $kLegalVersion)'
                    : 'Udzielona ${_formatDate(acceptedAt)} '
                        '(zasady w wersji $kLegalVersion)',
                en: acceptedAt == null
                    ? 'Given (rules version $kLegalVersion)'
                    : 'Given ${_formatDate(acceptedAt)} '
                        '(rules version $kLegalVersion)',
              )
            : context.tr(
                pl: 'Nie udzielona — zapytamy, gdy będzie potrzebna',
                en: 'Not given — we ask when it is needed');
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: colors.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: colors.outlineVariant),
        ),
        child: Padding(padding: const EdgeInsets.fromLTRB(14, 12, 14, 10), child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: colors.onSurfaceVariant, size: 20),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: TextStyle(color: colors.onSurface, fontWeight: FontWeight.w600, fontSize: 14)),
              const SizedBox(height: 3),
              Text(status, style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13)),
              if (accepted || withdrawalPending)
                TextButton(
                  key: ValueKey('consent-withdraw-$keyId'),
                  onPressed: onWithdraw,
                  style: TextButton.styleFrom(minimumSize: const Size(kMinTapTarget, kMinTapTarget)),
                  child: Text(withdrawalPending
                      ? context.tr(pl: 'Ponów', en: 'Retry')
                      : context.tr(pl: 'Wycofaj', en: 'Withdraw')),
                ),
            ])),
          ],
        )),
      ),
    );
  }

  Future<void> _unblock(BlockedUser u) async {
    final persisted = await BlockedUsers.instance.unblock(u.deviceId);
    if (!mounted) return;
    Haptic.saved();
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(persisted
          ? context.tr(pl: 'Odblokowano osobę „${u.name}”.', en: 'Unblocked ${u.name}.')
          : context.tr(
              pl: 'Odblokowano w tej sesji. Nie udało się zapisać zmiany na później.',
              en: 'Unblocked for this session. Could not save the change for later.')),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final blocked = BlockedUsers.instance.all;
    final fullName = UserProfileService.instance.current?.fullName ?? '';

    return Scaffold(
      appBar: workshopAppBar(context, feedbackId: 'profile',
          title: Text(context.tr(pl: 'Twój profil', en: 'Your profile')),
          actions: [
            if (FieldModeScope.maybeOf(context) != null)
              const FieldModeButton(),
            const AppLanguageButton(key: ValueKey('profile-language')),
          ]),
      body: WorkspaceBody(maxWidth: 744, child: _loading
          ? Center(child: CircularProgressIndicator(color: colors.primary))
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
              children: [
                ListenableBuilder(
                  listenable: AccountService.instance,
                  builder: (context, _) {
                    final publicName = AccountService.instance.chatDisplayName;
                    return _Identity(name: publicName ?? fullName, signedIn: publicName != null);
                  },
                ),
                const SizedBox(height: 12),
                _LinkTile(
                    icon: Icons.account_circle_outlined,
                    label: context.tr(
                        pl: 'Konto i profil zawodowy',
                        en: 'Account and professional profile'),
                    onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                            builder: (_) => const AccountScreen()))),
                // Ostrzeżenie o uprawnieniu tuż pod nazwiskiem, bo to ten sam
                // temat: czym się podpisujesz. Znika samo, gdy WPQR jest
                // ważny albo nie ma daty — i znika od razu po „usuń moje
                // dane", bo słucha strumienia zmian tożsamości.
                const WpqrChipLive(padding: EdgeInsets.only(top: 16)),
                const SizedBox(height: 12),
                Card(
                  margin: EdgeInsets.zero,
                  child: ExpansionTile(
                    key: const ValueKey('local-name-panel'),
                    shape: const Border(),
                    collapsedShape: const Border(),
                    title: Text(context.tr(pl: 'Dane na tym urządzeniu', en: 'Details on this device')),
                    subtitle: Text(fullName.isEmpty
                        ? context.tr(pl: 'Imię i nazwisko · opcjonalnie', en: 'Name · optional')
                        : fullName),
                    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                    childrenPadding: const EdgeInsets.fromLTRB(14, 4, 14, 14),
                    children: [
                      Text(context.tr(
                        pl: 'Te dane ułatwiają podpisanie kontroli kołnierzy. Zmiana tutaj nie zmienia podpisu na czacie.',
                        en: 'These details help sign flange inspections. Editing them keeps your chat name unchanged.',
                      ), style: Theme.of(context).textTheme.bodyMedium),
                      const SizedBox(height: 14),
                      TextField(
                        key: _firstAnchor,
                        readOnly: _saving,
                        controller: _firstCtrl,
                        textCapitalization: TextCapitalization.words,
                        textInputAction: TextInputAction.next,
                        autofillHints: const [AutofillHints.givenName],
                        maxLength: kNamePartMaxLength,
                        decoration: InputDecoration(
                          labelText: context.tr(pl: 'Imię', en: 'First name'),
                          errorText: _firstError,
                          errorMaxLines: 6,
                          counterText: '',
                        ),
                        onChanged: (_) => setState(() => _firstError = null),
                      ),
                      const SizedBox(height: 16),
                      TextField(
                        key: _lastAnchor,
                        readOnly: _saving,
                        onSubmitted: (_) => _save(),
                        controller: _lastCtrl,
                        textCapitalization: TextCapitalization.words,
                        textInputAction: TextInputAction.done,
                        autofillHints: const [AutofillHints.familyName],
                        maxLength: kNamePartMaxLength,
                        decoration: InputDecoration(
                          labelText: context.tr(pl: 'Nazwisko', en: 'Last name'),
                          errorText: _lastError,
                          errorMaxLines: 6,
                          counterText: '',
                        ),
                        onChanged: (_) => setState(() => _lastError = null),
                      ),
                      const SizedBox(height: 20),
                      ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: kMinTapTarget + 4),
                        child: FilledButton(
                          onPressed: _saving ? null : _save,
                          style: FilledButton.styleFrom(
                            backgroundColor: colors.primary,
                            foregroundColor: colors.onPrimary,
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12)),
                          ),
                          child: _saving
                              ? SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2.4, color: colors.onPrimary),
                                )
                              : Text(
                                  context.tr(pl: 'Zapisz', en: 'Save'),
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w800, fontSize: 15),
                                ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                // Uczciwość zamiast ogólników: dokładnie co widzą inni.
                _Notice(
                  icon: Icons.visibility_outlined,
                  accent: colors.primary,
                  title: context.tr(pl: 'Co widzą inni', en: 'What others see'),
                  body: context.tr(
                    pl: 'Wiadomości podpisujesz nazwą z konta. Możesz ją zmienić '
                        'w sekcji „Konto i profil zawodowy”.',
                    en: 'Chat messages use your account display name. Change it '
                        'under “Account and professional profile”.',
                  ),
                ),
                const SizedBox(height: 10),
                _Notice(
                  icon: Icons.phone_iphone,
                  accent: colors.onSurfaceVariant,
                  title: context.tr(
                      pl: 'Co zostaje na urządzeniu',
                      en: 'What stays on this device'),
                  body: context.tr(
                    pl: 'Projekty, listy cięć, dziennik spoin i wyniki obliczeń '
                        'są zapisane na tym urządzeniu. Wiadomości z czatu '
                        'oraz zdjęcia wysyłane do skanera trafiają na serwer.',
                    en: 'Projects, cut lists, the weld journal and calculation '
                        'results are stored on this device. Chat messages and '
                        'photos you submit to the scanner are sent to the server.',
                  ),
                ),
                const SizedBox(height: 26),

                _Label(context.tr(pl: 'Zablokowani', en: 'Blocked')),
                const SizedBox(height: 8),
                if (blocked.isEmpty)
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: colors.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: colors.outlineVariant),
                    ),
                    child: Text(
                      context.tr(
                        pl: 'Nikogo nie zablokowałeś. Aby zgłosić wiadomość lub zablokować jej autora, otwórz menu wiadomości na czacie albo przytrzymaj wiadomość.',
                        en: 'You have not blocked anyone. To report a message or block its author, open the message menu in chat or press and hold the message.',
                      ),
                      style: TextStyle(
                          color: colors.onSurfaceVariant, fontSize: 13, height: 1.5),
                    ),
                  )
                else
                  ...blocked.map((u) => Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      // Material (not a DecoratedBox) so the tile's ink
                      // splash stays visible on the card background.
                      child: Material(
                        color: colors.surface,
                        clipBehavior: Clip.antiAlias,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                          side: BorderSide(color: colors.outlineVariant),
                        ),
                        child: Padding(
                          key: ValueKey('blocked-author-${u.deviceId}'),
                          padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(Icons.block, size: 20, color: colors.error),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(u.name, style: TextStyle(color: colors.onSurface, fontWeight: FontWeight.w600)),
                                    const SizedBox(height: 3),
                                    Text(
                                      context.tr(pl: 'Wiadomości tej osoby są ukryte', en: 'Their messages are hidden'),
                                      style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
                                    ),
                                    TextButton(
                                      onPressed: () => _unblock(u),
                                      child: Text(context.tr(pl: 'Odblokuj', en: 'Unblock')),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ))),

                const SizedBox(height: 32),
                _Label(context.tr(pl: 'Twoje dane', en: 'Your data')),
                const SizedBox(height: 8),
                _Notice(
                  icon: Icons.inventory_2_outlined,
                  accent: colors.onSurfaceVariant,
                  title: context.tr(
                      pl: 'Co jest w kopii', en: "What's in the backup"),
                  body: context.tr(
                    pl: 'Kopia ZIP obejmuje projekty, listy cięć, dziennik spoin, zdjęcia, certyfikaty, pliki WPS oraz historię ferrytu i PMI. '
                        'Dane osobowe wpisane do tych dokumentów pozostają w kopii. Ustawienia profilu, zgody i dane logowania zostają na urządzeniu.',
                    en: 'The ZIP contains projects, cut lists, the weld journal, photos, certificates, WPS files and ferrite and PMI history. '
                        'Personal details entered in these records travel with the backup. Profile settings, consents and sign-in credentials stay on the device.',
                  ),
                ),
                const SizedBox(height: 10),
                _LinkTile(
                  key: _backupAnchor,
                  icon: Icons.save_alt,
                  label:
                      context.tr(pl: 'Kopia zapasowa', en: 'Back up my data'),
                  subtitle: context.tr(
                      pl: 'Eksportuj projekty i dokumentację do ZIP',
                      en: 'Export projects and records as a ZIP'),
                  onTap: _busy ? null : _backup,
                ),
                _LinkTile(
                  icon: Icons.settings_backup_restore,
                  label: context.tr(
                      pl: 'Przywróć z pliku', en: 'Restore from a file'),
                  subtitle: context.tr(
                      pl: 'Sprawdź zawartość kopii przed nadpisaniem danych',
                      en: 'Review the backup before replacing local data'),
                  onTap: _busy ? null : _restore,
                ),

                const SizedBox(height: 32),
                _Label(context.tr(pl: 'Zgody', en: 'Consents')),
                const SizedBox(height: 8),
                _consentTile(
                  keyId: 'rules',
                  icon: Icons.gavel_outlined,
                  title: context.tr(
                      pl: 'Zasady czatu społecznościowego',
                      en: 'Community chat rules'),
                  acceptedAt: LegalConsent.instance.acceptedAt,
                  accepted: LegalConsent.instance.isAccepted,
                  withdrawalPending: LegalConsent.instance.withdrawalPending,
                  onWithdraw: () => _withdrawConsent(scanner: false),
                ),
                _consentTile(
                  keyId: 'scanner',
                  icon: Icons.document_scanner_outlined,
                  title: context.tr(
                      pl: 'Wysyłka zdjęć do skanera',
                      en: 'Sending photos to the scanner'),
                  acceptedAt: ScanConsent.acceptedAt,
                  accepted: ScanConsent.isAccepted,
                  withdrawalPending: ScanConsent.withdrawalPending,
                  onWithdraw: () => _withdrawConsent(scanner: true),
                ),

                const SizedBox(height: 32),
                _Label(context.tr(
                    pl: 'Zasady i prywatność', en: 'Rules and privacy')),
                const SizedBox(height: 8),
                _LinkTile(
                  icon: Icons.description_outlined,
                  label: context.tr(pl: 'Regulamin', en: 'Terms of Use'),
                  onTap: () =>
                      Navigator.push(context, LegalScreen.route(termsOfUse)),
                ),
                _LinkTile(
                  icon: Icons.privacy_tip_outlined,
                  label: context.tr(
                      pl: 'Polityka prywatności', en: 'Privacy Policy'),
                  onTap: () =>
                      Navigator.push(context, LegalScreen.route(privacyPolicy)),
                ),
                _LinkTile(
                  icon: Icons.mail_outline,
                  label: context.tr(pl: 'Kontakt', en: 'Contact'),
                  subtitle: AppLinks.supportEmail,
                  onTap: _contact,
                ),
                _LinkTile(
                  icon: Icons.delete_outline,
                  label: context.tr(pl: 'Usuń moje dane', en: 'Delete my data'),
                  danger: true,
                  subtitle: context.tr(pl: 'Profil lokalny i dane tej instalacji', en: 'Local profile and installation data'),
                  onTap: _busy || _deletingData ? null : _deleteMyData,
                ),
                const SizedBox(height: 16),
                Center(
                  child: Text(
                    context.tr(
                        pl: 'Zasady w wersji $kLegalVersion · $kLegalUpdated',
                        en: 'Rules version $kLegalVersion · $kLegalUpdated'),
                    style: TextStyle(color: colors.onSurfaceVariant, fontSize: 11),
                  ),
                ),
              ],
            )),
    );
  }
}

Future<bool?> showBackupRestoreConfirmation(
  BuildContext context, {
  required String fileName,
  required BackupContents contents,
}) {
  final created = formatBackupTimestamp(contents.manifest.createdAt);
  final includesMeasurements = contents.manifest.recordFiles.isNotEmpty;
  return showDialog<bool>(
    context: context,
    builder: (dialog) {
      final colors = Theme.of(dialog).colorScheme;
      return AlertDialog(
        scrollable: true,
        title: Text(context.tr(pl: 'Nadpisać dane z tego pliku?', en: 'Overwrite with this file?')),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _DialogSection(
              title: fileName,
              body: context.tr(
                pl: 'Zapisano $created. Pliki załączników w kopii: ${contents.photoCount}.',
                en: 'Created $created. Attached files in the backup: ${contents.photoCount}.',
              ),
            ),
            _DialogSection(
              title: context.tr(pl: 'Co zostanie nadpisane', en: 'What will be overwritten'),
              body: context.tr(
                pl: 'Dane objęte kopią, w tym projekty, listy cięć, dziennik spoin, certyfikaty i WPS. W starszej kopii z danymi kilku kont zostaną wczytane wpisy aktywnego profilu oraz wspólne dane urządzenia.',
                en: 'Data covered by the backup, including projects, cut lists, weld logs, certificates and WPS. An older backup with several accounts restores the active profile’s records and shared device data.',
              ),
            ),
            _DialogSection(
              title: context.tr(pl: 'Historia ferrytu i PMI', en: 'Ferrite and PMI history'),
              body: includesMeasurements ? context.tr(
                pl: 'Pomiary z kopii jednego profilu zastąpią historię obecnego profilu. Przy kopii z kilkoma kontami obecna historia pozostanie na urządzeniu.',
                en: 'Measurements from a single-profile backup replace the current profile’s history. A multi-account backup preserves its existing history.',
              ) : context.tr(
                pl: 'Plik nie zawiera tej historii. Obecne pomiary pozostaną na urządzeniu.',
                en: 'This file contains no measurement history. Your existing readings will stay on the device.',
              ),
            ),
            _DialogSection(
              title: context.tr(pl: 'Przed przywróceniem', en: 'Before you restore'),
              body: context.tr(
                pl: 'Najpierw zrób kopię nowych wpisów, które chcesz zachować. Zgody i ustawienia konta pozostaną na urządzeniu. Podpisy w dokumentacji wrócą z pliku.',
                en: 'Back up newer records you want to keep. Consents and account settings stay on the device. Signatures in the restored records come from this file.',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false),
              child: Text(context.tr(pl: 'Anuluj', en: 'Cancel'))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: colors.error, foregroundColor: colors.onError),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(context.tr(pl: 'Nadpisz', en: 'Overwrite')),
          ),
        ],
      );
    },
  );
}

/// Ostrzeżenie po przywróceniu kopii, z której części danych nie dało się
/// zapisać ([RestoreReport.isComplete] == false). Nic nie robi, gdy kopia
/// weszła w całości.
Future<void> showRestoreWarning(BuildContext context, RestoreReport report) {
  if (report.isComplete) return Future.value();
  final onlyThisProfile = report.selectedProfileOnly &&
      report.lostTables.isEmpty && report.droppedColumns.isEmpty;
  if (onlyThisProfile) {
    Haptic.saved();
  } else {
    Haptic.error();
  }
  return showDialog<void>(
    context: context,
    builder: (dctx) => AlertDialog(
      // Lista pominiętych tabel bywa długa — przewijane okno jej nie utnie.
      scrollable: true,
      icon: Icon(
        onlyThisProfile ? Icons.person_outline : Icons.warning_amber_rounded,
        color: onlyThisProfile ? Theme.of(dctx).colorScheme.primary
            : Theme.of(dctx).brightness == Brightness.dark ? kWarn : Theme.of(dctx).colorScheme.tertiary,
        size: 30,
      ),
      title: Text(onlyThisProfile
          ? context.tr(pl: 'Przywrócono dane tego profilu', en: 'This profile was restored')
          : context.tr(pl: 'Przywrócono, ale nie wszystko', en: 'Restored, but not everything')),
      content: Text(
        context.tr(pl: report.warningPl!, en: report.warningEn!),
        style: TextStyle(color: Theme.of(dctx).colorScheme.onSurface, fontSize: 14, height: 1.5),
      ),
      actions: [
        TextButton(
          style: TextButton.styleFrom(
            minimumSize: const Size(kMinTapTarget, kMinTapTarget),
          ),
          onPressed: () => Navigator.pop(dctx),
          child: Text(context.tr(pl: 'Rozumiem', en: 'Got it')),
        ),
      ],
    ),
  );
}

class _DialogSection extends StatelessWidget {
  const _DialogSection({required this.title, required this.body});
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 8, bottom: 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 4),
        Text(body),
      ],
    ),
  );
}

class _LinkTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final String? subtitle;
  final bool danger;

  /// Nullable so backup/restore can be greyed out while one of them is
  /// running — a second tap mid-restore would race the first over the same
  /// tables. A disabled tile that still looks tappable is worse than none.
  final VoidCallback? onTap;

  const _LinkTile({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.subtitle,
    this.danger = false,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final enabled = onTap != null;
    final color = !enabled
        ? colors.onSurfaceVariant
        : danger
            ? colors.error
            : colors.onSurface;
    // Material (not a DecoratedBox) so the tile's ink splash stays visible on
    // the card background — a tap needs visible feedback in gloves.
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: colors.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: colors.outlineVariant),
        ),
        child: ListTile(
          enabled: enabled,
          minVerticalPadding: 12,
          leading: Icon(icon,
              color: !enabled
                  ? colors.onSurfaceVariant
                  : danger
                      ? colors.error
                      : colors.onSurfaceVariant,
              size: 20),
          title: Text(label,
              style: TextStyle(
                  color: color, fontWeight: FontWeight.w600, fontSize: 14)),
          subtitle: subtitle == null
              ? null
              : Text(subtitle!,
                  style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12)),
          trailing: Icon(Icons.chevron_right, color: colors.onSurfaceVariant, size: 20),
          onTap: onTap,
        ),
      ),
    );
  }
}

class _Identity extends StatelessWidget {
  final String name;
  final bool signedIn;
  const _Identity({required this.name, required this.signedIn});

  String get _initials {
    final parts =
        name.split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first.characters.first.toUpperCase();
    return (parts.first.characters.first + parts.last.characters.first)
        .toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Card(margin: EdgeInsets.zero,clipBehavior:Clip.antiAlias,child:Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      const TradeProfileCover(height:68),
      Padding(padding:const EdgeInsets.fromLTRB(16,12,16,16),child:Row(
      children: [
        Container(
          width: 62,
          height: 62,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: colors.primary.withValues(alpha: 0.14),
            shape: BoxShape.circle,
            border: Border.all(color: colors.primary.withValues(alpha: 0.4), width: 1.5),
          ),
          child: Padding(
            padding: const EdgeInsets.all(7),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(_initials, maxLines: 1,
                style: TextStyle(color: colors.primary, fontSize: 22, fontWeight: FontWeight.w800),
              ),
            ),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name.isEmpty
                    ? context.tr(pl: 'Bez nazwy', en: 'Unnamed')
                    : name,
                style: TextStyle(
                    color: colors.onSurface, fontSize: 19, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 3),
              Text(
                signedIn
                    ? context.tr(pl: 'Publiczny podpis na czacie', en: 'Your public chat name')
                    : context.tr(pl: 'Profil na tym urządzeniu', en: 'Profile on this device'),
                style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
              ),
            ],
          ),
        ),
      ],
    ))]));
  }
}

class _Notice extends StatelessWidget {
  final IconData icon;
  final Color accent;
  final String title;
  final String body;
  const _Notice({
    required this.icon,
    required this.accent,
    required this.title,
    required this.body,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: accent),
              const SizedBox(width: 8),
              Expanded(child: Text(
                title.toUpperCase(),
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  color: accent,
                  letterSpacing: 1.1,
                ),
              )),
            ],
          ),
          const SizedBox(height: 8),
          Text(body,
              style:
                  TextStyle(color: colors.onSurfaceVariant, fontSize: 13, height: 1.5)),
        ],
      ),
    );
  }
}

class _Label extends StatelessWidget {
  final String text;
  const _Label(this.text);

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Text(
      text.toUpperCase(),
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w700,
        color: colors.onSurfaceVariant,
        letterSpacing: 1.2,
      ),
    );
  }
}
