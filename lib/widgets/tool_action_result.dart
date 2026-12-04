import '../i18n/app_language.dart';

class ToolMessage {
  const ToolMessage(this.pl, this.en);
  final String pl, en;
  String of(AppLanguage language) => language == AppLanguage.pl ? pl : en;
}

class ToolActionResult {
  const ToolActionResult(this.completed, this.message);
  final bool completed;
  final ToolMessage message;
}
