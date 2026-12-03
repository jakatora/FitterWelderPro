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

class TradeProfileCover extends StatelessWidget {
  const TradeProfileCover({super.key, this.height = 80});
  final double height;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: height,
        width: double.infinity,
        child: FittedBox(
            fit: BoxFit.cover,
            clipBehavior: Clip.hardEdge,
            child: ClipRect(
                child: Align(
                    alignment: Alignment.topCenter,
                    heightFactor: 0.72,
                    child: Image.asset('assets/workshop/profil.png',
                        width: 1040,
                        height: 210,
                        excludeFromSemantics: true)))),
      );
}
