import 'package:flutter/material.dart';

class TradeAvatar extends StatelessWidget {
  const TradeAvatar(this.name, {super.key});

  final String name;

  @override
  Widget build(BuildContext context) {
    final words = name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    final initials =
        words.take(2).map((w) => w.characters.first).join().toUpperCase();
    final colors = Theme.of(context).colorScheme;
    final tones = [
      (colors.primaryContainer, colors.onPrimaryContainer),
      (colors.secondaryContainer, colors.onSecondaryContainer),
      (colors.tertiaryContainer, colors.onTertiaryContainer),
    ];
    final index = name.runes.fold<int>(0, (a, b) => a + b) % tones.length;
    return ExcludeSemantics(
        child: CircleAvatar(
      backgroundColor: tones[index].$1,
      foregroundColor: tones[index].$2,
      child: initials.isEmpty
          ? const Icon(Icons.person_outline)
          : Text(initials, style: const TextStyle(fontWeight: FontWeight.w700)),
    ));
  }
}
