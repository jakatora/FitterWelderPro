import '../../../widgets/workshop_app_bar.dart';
import 'package:flutter/material.dart';

import '../../../i18n/app_language.dart';
import '../../../widgets/help_button.dart';
import 'tandem_calculator_screen.dart';
import 'tandem_library_screen.dart';
import 'tandem_my_params_screen.dart';
import '../../../widgets/workspace_body.dart';

class TandemMenuScreen extends StatelessWidget {
  final String position; // 'HORIZONTAL' | 'VERTICAL'
  const TandemMenuScreen({super.key, required this.position});

  String _posName(BuildContext context) {
    return position == 'VERTICAL'
        ? context.tr(pl: 'Tandem PION', en: 'Tandem VERTICAL')
        : context.tr(pl: 'Tandem POZIOM', en: 'Tandem HORIZONTAL');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: workshopAppBar(context,
        title: Text(_posName(context)),
        actions: [HelpButton(help: kHelpTandemMenu)],
      ),
      body: WorkspaceBody(
        maxWidth: 720,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _Tile(
              icon: Icons.calculate_outlined,
              title: context.tr(pl: 'Kalkulator', en: 'Calculator'),
              subtitle: context.tr(
                  pl: 'Prąd po stronie wewnętrznej i zewnętrznej',
                  en: 'Current on the inside and outside'),
              onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) =>
                          TandemCalculatorScreen(position: position))),
            ),
            _Tile(
              icon: Icons.library_books_outlined,
              title: context.tr(pl: 'Biblioteka', en: 'Library'),
              subtitle: context.tr(
                  pl: 'Zatwierdzone zestawy parametrów',
                  en: 'Approved parameter sets'),
              onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => TandemLibraryScreen(position: position))),
            ),
            _Tile(
              icon: Icons.person_outline,
              title: context.tr(pl: 'Moje parametry', en: 'My parameters'),
              subtitle: context.tr(
                  pl: 'Własne zapisane zestawy',
                  en: 'Your saved parameter sets'),
              onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) =>
                          TandemMyParamsScreen(position: position))),
            ),
          ],
        ),
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _Tile(
      {required this.icon,
      required this.title,
      required this.subtitle,
      required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        onTap: onTap,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: Icon(icon, color: Theme.of(context).colorScheme.primary),
        title: Text(title, style: Theme.of(context).textTheme.titleMedium),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.chevron_right),
      ),
    );
  }
}
