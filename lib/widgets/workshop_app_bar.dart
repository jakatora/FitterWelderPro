import 'dart:math' as math;
import 'package:flutter/material.dart';

/// Keeps a module's name readable when text and toolbar actions compete
/// for horizontal space. Tabs stay below the title, and every action keeps its
/// original hit target, tooltip and shortcut.
AppBar workshopAppBar(
  BuildContext context, {
  Widget? title,
  Widget? leading,
  List<Widget>? actions,
  PreferredSizeWidget? bottom,
  Color? backgroundColor,
}) {
  final media = MediaQuery.of(context);
  final width = media.size.width - media.padding.horizontal;
  final scale = media.textScaler;
  final theme = Theme.of(context);
  final baseStyle =
      theme.appBarTheme.titleTextStyle ?? theme.textTheme.titleLarge!;
  if (title is Text && title.data != null && width <= 480) {
    final plainTitle = title.data!;
    final style =
        baseStyle.merge(title.style).copyWith(inherit: false, height: 1.25);
    final span = TextSpan(text: plainTitle, style: style);
    final hasLeading = leading != null ||
        ModalRoute.of(context)?.impliesAppBarDismissal == true;
    final hasActions = actions?.isNotEmpty ?? false;
    final measurer = TextPainter(
      text: span,
      textDirection: Directionality.of(context),
      textScaler: scale,
      locale: Localizations.maybeLocaleOf(context),
    )..layout();
    final titleSpace =
        width - 32 - (hasLeading ? 56 : 0) - (actions?.length ?? 0) * 48;
    // Text buttons and counters can be wider than an icon. Use the full row
    // in that case so a change in the counter value can't hide the title.
    final wideAction = actions?.any((action) =>
            action is ButtonStyleButton ||
            (scale.scale(18) >= 23 && action is! IconButton)) ??
        false;
    final split = measurer.width > titleSpace || wideAction;
    if (split) {
      measurer.layout(maxWidth: math.max(1, width - 32));
      final height = measurer.height.ceilToDouble() + 12;
      measurer.dispose();
      return AppBar(
        leading: leading,
        actions: actions,
        backgroundColor: backgroundColor,
        toolbarHeight: hasLeading || hasActions ? kMinInteractiveDimension : 0,
        bottom: PreferredSize(
          preferredSize:
              Size.fromHeight(height + (bottom?.preferredSize.height ?? 0)),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            SizedBox(
              width: double.infinity,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
                child: Semantics(
                  header: true,
                  child: Text(plainTitle,
                      style: style,
                      softWrap: true,
                      semanticsLabel: title.semanticsLabel),
                ),
              ),
            ),
            if (bottom != null) bottom,
          ]),
        ),
      );
    }
    measurer.dispose();
  }
  return AppBar(
      title: title,
      leading: leading,
      actions: actions,
      bottom: bottom,
      backgroundColor: backgroundColor);
}
