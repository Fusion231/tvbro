import 'package:flutter_test/flutter_test.dart';
import 'package:iptvs/l10n/app_localizations.dart';

void main() {
  test('onboarding copy is localized in every selectable language', () {
    const messages = [
      'How do you want to set up TVBro?',
      'From a cloud account',
      'Sign in by email to set up or restore a profile.',
      'Add a playlist with the remote or your phone. No sign-in needed.',
      'Add a playlist on this device. No sign-in needed.',
      'Add your first playlist',
      'Edit playlist',
      'Add playlist',
      'Playlist type',
      'Playlist address',
      'Add by phone',
      'QR code',
      'Add manually',
      'Paste',
      'Enter with your remote',
      'Enter on this device',
      'Options',
      'Show and edit address',
      'Preparing connection…',
      'Waiting for a connection',
      'Browser connected',
      'The code expired',
      'Browser setup is unavailable',
      'Show connection code',
      'QR code for playlist setup',
      'Scan the QR code or go to',
      'Scan with another device or go to',
      'Code valid for 10 minutes',
      'Playlist received',
      'Loading your library…',
      'Could not save the playlist',
      'Could not load the playlist. Check the address.',
      'This profile is local',
      'Edit playlist in browser',
      'Connect a phone or computer without email.',
      'Connect email account',
      'Sign in to TVBro to use cloud and Premium.',
      'Email account connected',
      'Cloud profile transfers',
      'Choose a playlist',
      'No playlist to edit',
      'This playlist changed. Reopen the editor and try again.',
      'Scan with your phone and confirm the sign-in link in your email.',
      'To try TVBro Premium, first connect your email address.',
      'Scan the code with your phone. Stripe will open after you confirm your email.',
      'On your phone, you can check whether you qualify for 7 days free.',
      'Default profile',
      'Loading the playlist…',
      'Playlist entries processed: {count}',
      'Unnamed source',
      'Skip',
      'Set up {name}',
    ];
    const parameters = {'name': 'Sample profile', 'count': 12345};
    for (final language in AppLanguage.values) {
      if (language == AppLanguage.english) continue;
      for (final message in messages) {
        final english = translate(message, AppLanguage.english, parameters);
        final localized = translate(message, language, parameters);
        final reason = '${language.code}: $message';
        expect(localized, isNot(english), reason: reason);
        for (final parameter in parameters.entries) {
          if (message.contains('{${parameter.key}}')) {
            expect(
              localized,
              contains(parameter.value.toString()),
              reason: reason,
            );
          }
        }
      }
      expect(translate('TVBro account', language), contains('TVBro'));
    }
  });
}
