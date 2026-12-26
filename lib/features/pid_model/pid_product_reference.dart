import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../widgets/account_session_popup.dart';
import '../../widgets/local_record_scope.dart';

Future<void> openPidProductReference(
    BuildContext context, String address, bool polish) async {
  final session = LocalRecordSession.capture();
  try {
    if (await launchUrl(Uri.parse(address),
        mode: LaunchMode.externalApplication)) {
      return;
    }
  } catch (error) {
    debugPrint('P&ID product reference: $error');
  }
  if (!context.mounted || !session.isCurrent) return;
  await showOwnerBoundDialog<void>(
    context: context,
    builder: (dialog) => AlertDialog(
      scrollable: true,
      title: Text(
          polish ? 'Dokumentacja producenta' : 'Manufacturer documentation'),
      content: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(polish
            ? 'Nie udało się otworzyć przeglądarki. Skopiuj adres dokumentu.'
            : 'The browser could not open. Copy the document address.'),
        const SizedBox(height: 10),
        SelectableText(address),
      ]),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(polish ? 'Zamknij' : 'Close')),
        FilledButton.icon(
          icon: const Icon(Icons.copy),
          label: Text(polish ? 'Skopiuj adres' : 'Copy address'),
          onPressed: () async {
            try {
              await Clipboard.setData(ClipboardData(text: address));
            } on PlatformException {
              if (dialog.mounted) {
                ScaffoldMessenger.of(dialog).showSnackBar(SnackBar(
                    content: Text(
                  polish
                      ? 'Zaznacz adres, aby skopiować go ręcznie.'
                      : 'Select the address to copy it manually.',
                )));
              }
              return;
            }
            if (dialog.mounted) Navigator.pop(dialog);
          },
        ),
      ],
    ),
  );
}

class PidCatalogDimension extends StatelessWidget {
  const PidCatalogDimension(this.name, this.value, {super.key});
  final String name, value;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme.bodyMedium;
    final number =
        Text(value, style: text?.copyWith(fontWeight: FontWeight.w600));
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: LayoutBuilder(builder: (context, box) {
        final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
        if (box.maxWidth / scale < 280) {
          return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [Text(name), number]);
        }
        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(flex: 3, child: Text(name)),
          const SizedBox(width: 10),
          Flexible(flex: 2, child: number),
        ]);
      }),
    );
  }
}
