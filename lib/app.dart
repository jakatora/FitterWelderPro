import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'i18n/app_language.dart';
import 'app_navigator.dart';
import 'l10n/app_localizations.dart';
import 'screens/product_feedback_screen.dart';
import 'screens/root_gate.dart';
import 'widgets/tool_registry.dart';
import 'widgets/workshop_app_bar.dart';
import 'theme/app_theme.dart';
import 'widgets/weld_timer_alarm_overlay.dart';

String? _feedbackLabel(BuildContext context, String id) {
  final tool = toolById(id);
  if (tool != null) return tool.title(context);
  for (final entry in kNavEntries) {
    if (entry.available && entry.id == id && id != 'product_feedback') {
      return entry.title(context);
    }
  }
  return null;
}

void _openFeedback(BuildContext context, String id, String label) {
  Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => ProductFeedbackScreen(
        module: (id: id, name: label), initialProblem: true),
  ));
}

class CutListApp extends StatefulWidget {
  const CutListApp({super.key, this.startupDrawing});
  final String? startupDrawing;

  @override
  State<CutListApp> createState() => _CutListAppState();
}

class _CutListAppState extends State<CutListApp> {
  late final AppLanguageController _languageController;

  @override
  void initState() {
    super.initState();
    // Język ustalony w main() przed runApp (zapisany wybór albo język
    // telefonu). Kontroler aplikacji zapisuje każdą zmianę.
    _languageController =
        AppLanguageController.persistent(AppLanguageController.current);
  }

  @override
  void dispose() {
    _languageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppLanguageScope(
      controller: _languageController,
      child: ListenableBuilder(
        listenable: _languageController,
        builder: (context, _) {
          return MaterialApp(
            title: 'Fitter Welder Pro',
            navigatorKey: appNavigatorKey,
            debugShowCheckedModeBanner: false,
            locale: _languageController.locale,
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
              AppLocalizations.delegate,
            ],
            supportedLocales: const [
              Locale('pl'),
              Locale('en'),
            ],
            // Tokeny i motyw mieszkają w lib/theme/app_theme.dart — jedno
            // źródło prawdy dla kolorów, typografii i celów dotyku.
            theme: buildAppTheme(),
            builder: (context, child) {
              final media = MediaQuery.of(context);
              return GestureDetector(
                excludeFromSemantics: true,
                onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
                child: MediaQuery(
                  data: media.copyWith(),
                  child: SafeArea(
                    top: false,
                    left: true,
                    right: true,
                    bottom: true,
                    minimum: const EdgeInsets.only(bottom: 4),
                    // Koniec odliczania timera spawalniczego — pełny ekran
                    // nad każdym ekranem aplikacji.
                    child: WeldTimerAlarmOverlay(
                      child: ToolFeedbackScope(
                        label: _feedbackLabel,
                        open: _openFeedback,
                        child: child ?? const SizedBox.shrink(),
                      ),
                    ),
                  ),
                ),
              );
            },
            home: RootGate(startupDrawing: widget.startupDrawing),
          );
        },
      ),
    );
  }
}
