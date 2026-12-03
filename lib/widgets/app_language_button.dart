import 'package:flutter/material.dart';

import '../i18n/app_language.dart';
import '../theme/app_theme.dart';

// ─── PRZEŁĄCZNIK JĘZYKA ───────────────────────────────────────────────────────
// Cel dotyku co najmniej 48 dp — wcześniej ok. 30 dp, nie do trafienia w
// rękawicy.
class AppLanguageButton extends StatelessWidget {
  const AppLanguageButton({super.key});

  @override
  Widget build(BuildContext context) {
    final lang = context.language;
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: PopupMenuButton<AppLanguage>(
        tooltip: context.tr(pl: 'Zmień język', en: 'Change language'),
        initialValue: lang,
        onSelected: context.setLanguage,
        itemBuilder: (_) => const [
          PopupMenuItem(value: AppLanguage.pl, child: Text('Polski')),
          PopupMenuItem(value: AppLanguage.en, child: Text('English')),
        ],
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: kMinTapTarget + 8,
            minHeight: kMinTapTarget,
          ),
          child: Center(
            child: Container(
              padding: const EdgeInsets.fromLTRB(10, 7, 8, 7),
              decoration: BoxDecoration(
                color: kBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: kBorder),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.language, size: 15, color: kArc),
                  const SizedBox(width: 6),
                  Text(
                    lang == AppLanguage.en ? 'EN' : 'PL',
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13.5,
                      color: kArc,
                    ),
                  ),
                  const SizedBox(width: 2),
                  const Icon(Icons.expand_more, size: 16, color: kArc),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
