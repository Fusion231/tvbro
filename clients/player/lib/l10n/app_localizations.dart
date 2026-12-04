import 'app_language.dart';
import 'international_messages.dart';
import 'messages_browsing.dart';
import 'messages_onboarding.dart';
import 'messages_player.dart';
import 'messages_settings.dart';

export 'app_language.dart';

final polishMessages = <String, String>{
  ...polishBrowsingMessages,
  ...polishSettingsMessages,
  ...polishPlayerMessages,
  ...polishOnboardingMessages,
};

String tr(String english, [Map<String, Object> parameters = const {}]) =>
    translate(english, AppLanguageController.instance.language, parameters);

String translate(
  String english,
  AppLanguage language, [
  Map<String, Object> parameters = const {},
]) {
  final polish = language == AppLanguage.polish
      ? polishMessages[english]
      : null;
  final message =
      polish ?? internationalMessages[language.code]?[english] ?? english;
  // Keep the existing translation keys and leave user-supplied values intact.
  final branded = message.contains('Supporter') || message.contains('TVBro Pro')
      ? message.replaceAllMapped(
          RegExp(r'\b(?:(TVBro) (?:Pro|Supporter)|Supporter)\b'),
          (match) => match[1] == null ? 'Premium' : 'TVBro Premium',
        )
      : message;
  return branded.replaceAllMapped(RegExp(r'\{(\w+)\}'), (match) {
    final value = parameters[match[1]];
    return value?.toString() ?? match[0]!;
  });
}
