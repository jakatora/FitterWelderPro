import 'package:flutter/material.dart';

import '../i18n/app_language.dart';
import '../models/scan_omissions.dart';

class ScanImportNotice extends StatelessWidget {
  const ScanImportNotice({super.key, required this.omissions});
  final ScanOmissions omissions;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final ink = dark ? const Color(0xFFFFDC9A) : const Color(0xFF704208);
    return Container(
      key: const Key('cut-partial-scan'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: dark ? const Color(0xFF382C1A) : const Color(0xFFFFF5DB),
        border: Border.all(
            color: dark ? const Color(0xFF987038) : const Color(0xFFEAC071)),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.warning_amber_rounded, color: ink, size: 21),
        const SizedBox(width: 10),
        Expanded(
            child: Text(
                omissions.description(
                    english: context.language == AppLanguage.en),
                style: TextStyle(
                    color: ink, fontWeight: FontWeight.w600, height: 1.35))),
      ]),
    );
  }
}
