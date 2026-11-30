import '../widgets/workshop_app_bar.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../data/database_location_problem.dart';
import '../i18n/app_language.dart';
import '../widgets/workspace_body.dart';

/// Lets the user explicitly choose a database; no database is copied/deleted.
class DatabaseRecoveryScreen extends StatefulWidget {
  const DatabaseRecoveryScreen({
    super.key,
    required this.problem,
    required this.onSelect,
    this.pickFile,
    this.language = AppLanguage.pl,
  });

  final DatabaseLocationProblem problem;
  final AppLanguage language;
  final Future<void> Function(String path, List<String> candidates) onSelect;
  final Future<String?> Function()? pickFile;

  @override
  State<DatabaseRecoveryScreen> createState() => _DatabaseRecoveryScreenState();
}

class _DatabaseRecoveryScreenState extends State<DatabaseRecoveryScreen> {
  bool _busy = false;
  String? _error;

  String _tr(String pl, String en) =>
      widget.language == AppLanguage.en ? en : pl;

  Future<void> _browse() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final path = widget.pickFile != null
          ? await widget.pickFile!()
          : (await FilePicker.platform.pickFiles(
              type: FileType.custom,
              allowedExtensions: ['db'],
            ))
              ?.files
              .single
              .path;
      if (path == null || !mounted) return;
      if (p.basename(path).toLowerCase() != 'cutlist.db') {
        setState(() => _error =
            _tr('Wybierz plik cutlist.db.', 'Select the cutlist.db file.'));
        return;
      }
      setState(() => _busy = false);
      await _choose(p.dirname(path));
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _choose(String path) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_tr('Wybrać tę bazę?', 'Select this database?')),
        content: SingleChildScrollView(
          child: SelectableText(
            '$path\n\n${_tr(
              'Pozostałe bazy zostaną zachowane osobno.',
              'The other databases will be kept separately.',
            )}',
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(_tr('Anuluj', 'Cancel'))),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(_tr('Wybierz', 'Select'))),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final candidates = [...widget.problem.candidates];
      if (!candidates.any((candidate) => p.equals(candidate, path))) {
        candidates.add(path);
      }
      await widget.onSelect(path, candidates);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: workshopAppBar(context,title: Text(_tr('Baza projektów', 'Project database'))),
        body: WorkspaceBody(
          maxWidth: 720,
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Text(
                  _tr('Wybierz bazę projektów', 'Select your project database'),
                  style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 8),
              Text(_tr(
                  'Wskaż lokalizację, z której chcesz otworzyć swoje projekty.',
                  'Choose the location containing the projects you want to open.')),
              if (widget.problem.missing case final missing?) ...[
                const SizedBox(height: 16),
                ListTile(
                  leading: const Icon(Icons.folder_off_outlined),
                  title: Text(_tr('Poprzednia lokalizacja jest niedostępna',
                      'Previous location unavailable')),
                  subtitle: SelectableText(missing),
                ),
              ],
              if (widget.problem.reason case final reason?) ...[
                const SizedBox(height: 8),
                SelectableText(reason),
              ],
              const SizedBox(height: 16),
              for (final path in widget.problem.candidates)
                Card(
                    child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SelectableText(path),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          key: ValueKey(('recovery-use', path)),
                          onPressed: _busy ? null : () => _choose(path),
                          icon: const Icon(Icons.folder_open),
                          label:
                              Text(_tr('Użyj tej bazy', 'Use this database')),
                        ),
                      ]),
                )),
              if (widget.problem.candidates.isEmpty)
                Text(_tr(
                    'Wskaż plik cutlist.db albo przywróć dostęp do poprzedniego folderu.',
                    'Locate cutlist.db or restore access to the previous folder.')),
              const SizedBox(height: 16),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.icon(
                  onPressed: _busy ? null : _browse,
                  icon: const Icon(Icons.drive_file_move_outline),
                  label: Text(_tr('Znajdź plik bazy', 'Find database file')),
                ),
              ),
              if (_busy)
                const Padding(
                    padding: EdgeInsets.only(top: 16),
                    child: LinearProgressIndicator()),
              if (_error case final error?)
                Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Semantics(
                        liveRegion: true,
                        child: SelectableText(error,
                            style: TextStyle(
                                color: Theme.of(context).colorScheme.error)))),
            ],
          ),
        ),
      );
}

/// Startup can also fail before the previous database locations are known.
class DatabaseStartupFailure extends StatefulWidget {
  const DatabaseStartupFailure({
    super.key,
    required this.language,
    required this.error,
    required this.onRetry,
  });

  final AppLanguage language;
  final Object error;
  final Future<void> Function() onRetry;

  @override
  State<DatabaseStartupFailure> createState() => _DatabaseStartupFailureState();
}

class _DatabaseStartupFailureState extends State<DatabaseStartupFailure> {
  bool _retrying = false;
  Object? _lastError;

  Future<void> _retry() async {
    if (_retrying) return;
    setState(() => _retrying = true);
    try {
      await widget.onRetry();
    } catch (error) {
      if (mounted) setState(() => _lastError = error);
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final en = widget.language == AppLanguage.en;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: workshopAppBar(context,title: const Text('FitterWelder Pro')),
      body: WorkspaceBody(
        maxWidth: 640,
        child: ListView(padding: const EdgeInsets.all(20), children: [
          Align(
              alignment: Alignment.centerLeft,
              child: Icon(Icons.folder_off_outlined,
                  size: 36, color: theme.colorScheme.primary)),
          const SizedBox(height: 16),
          Text(
              en
                  ? 'Project database unavailable'
                  : 'Baza projektów jest niedostępna',
              style: theme.textTheme.headlineSmall),
          const SizedBox(height: 8),
          Text(en
              ? 'Check that the drive containing your project database is connected and the data folder is accessible. Then try opening the app again.'
              : 'Sprawdź, czy dysk z bazą projektów jest podłączony i masz dostęp do folderu z danymi. Następnie spróbuj otworzyć aplikację ponownie.'),
          const SizedBox(height: 16),
          Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                onPressed: _retrying ? null : _retry,
                icon: const Icon(Icons.refresh),
                label: Text(en ? 'Try again' : 'Spróbuj ponownie'),
              )),
          SizedBox(height: 4, child: _retrying ? const LinearProgressIndicator() : null),
          const SizedBox(height: 12),
          ExpansionTile(
            title: Text(en ? 'Error details' : 'Szczegóły błędu'),
            expandedAlignment: Alignment.centerLeft,
            childrenPadding:
                const EdgeInsetsDirectional.fromSTEB(16, 0, 16, 16),
            children: [SelectableText((_lastError ?? widget.error).toString())],
          ),
        ]),
      ),
    );
  }
}
