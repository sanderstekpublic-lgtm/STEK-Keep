import 'dart:io' show Platform;

import 'package:flutter_test/flutter_test.dart';
import 'package:keep/editors.dart' show figureSections;
import 'package:keep/help.dart' show articlesFor;
import 'package:keep/preferences.dart' show settingEntries;
import 'package:keep/room_tools.dart';
import 'package:keep/search.dart';
import 'package:material_ui/material_ui.dart' show Icons;

// One table for the three searches: what somebody types and what they mean.
// `|` separates targets that are all right in first place.
const _help = {
  'hotkeys': 'Keyboard shortcuts',
  'ctrl+/': 'Keyboard shortcuts',
  'profile': 'Your profile',
  'profiles': 'Your profile',
  'my name': 'Your profile',
  'change my name': 'Your profile',
  'birthday': 'Your profile',
  'room layout': 'Search and room layout',
  'startup': 'Windows startup, taskbar and window size',
  'dark mode': 'Appearance and message actions',
  'theme': 'Appearance and message actions',
  'text size': 'Appearance and message actions',
  'go to a date': 'Go to a date',
  'favorites': 'Favorites',
  'starred messages': 'Favorites',
  'avatar': 'Portraits and the album',
  'profile picture': 'Portraits and the album',
  'portrait size': 'Search and room layout|Portraits and the album',
  'editing figures': 'Opening and editing Figures',
  'first message': 'First message',
  'delete chat': 'Figure identity',
  'erase history': 'Figure identity',
  'delete figure': 'Figure identity',
  'recollection': 'Memory, recollection and diaries',
  'what if': 'What If',
  'changing a turn': 'Sending and changing a turn',
  'reply language': 'Reply language and phrase rules',
  'documents': 'Documents and images',
  'after dark': 'After Dark',
  'soul engine': 'Soul Engine',
  'quiet hours': 'Wandering Thoughts',
  'voise': 'Voice and dictation',
  'read aloud': 'Voice and dictation',
  'mic': 'Dictation on Windows',
  'local speech': 'Local speech models',
  'weather': 'Weather',
  'date and time': 'Date and time',
  'api key': 'Models, providers and charges',
  'sync status': 'Understanding sync status',
  'backup': 'Vault and sync',
  'restore': 'Vault and sync',
  'providers on a new device': 'Providers on a new device',
  'updates': 'Updates',
  'uninstall': 'Remove Keep',
  'stats': 'Enthusiast stats',
  'last request': 'Last Request',
  'request fails': 'When a request fails',
  'reflect now': 'Reflect now and automatic writing',
  'writing a compelling figure': 'Writing a compelling Figure',
  // More everyday wordings.
  'keyboard bindings': 'Keyboard shortcuts',
  'rename myself': 'Your profile',
  'night theme': 'Appearance and message actions',
  'change my picture': 'Portraits and the album',
  'wipe conversation': 'Figure identity',
  'branch chat': 'What If',
  'send pdf': 'Documents and images',
  'speak replies': 'Voice and dictation',
  'voice typing': 'Dictation on Windows',
  'move to new phone': 'Vault and sync|Providers on a new device',
  'remove app': 'Remove Keep',
  'what was sent': 'Last Request',
};
final _keep = {
  'my name': 'Your profile',
  'change my name': 'Your profile',
  'figure name': 'Figure name',
  'my birthday': 'Date of birth',
  'my hotkeys': 'Keyboard shortcuts',
  'change my avatar': 'Set portrait|Change portrait',
  'profile': 'Your profile',
  'avatar': 'Set portrait|Change portrait',
  'avatar size': 'Portrait size',
  'font': 'Text size',
  'dark mode': 'Background',
  // Dictation is on Windows only.
  if (Platform.isWindows) 'mic': 'Microphone',
  'backup': 'Local vault|Save encrypted backup',
  'clear chat': 'Erase history',
  'delete chat': 'Erase history',
  'delete figure': 'Delete Figure',
  'delete memory': 'Delete memory',
  'delete photo': 'Delete photo',
  'reroll': 'Regenerate · latest reply',
  'undo': 'Unsay',
  'nsfw': 'After Dark',
  'new chat': 'Create Figure',
  'qr': 'Device sync|Show pairing QR',
  'api': 'API key|Providers',
  'what if': 'Create What If',
  'read aloud': 'Read aloud · latest reply',
  'wren': 'Wren',
  'weathr': 'Weather',
  'dairy': 'Diary',
  'price': 'Enthusiast stats',
};
const _settings = {
  'profile': 'Profile',
  'my name': 'Your profile',
  'avatar size': 'Portrait size',
  'font size': 'Text size',
  'dark mode': 'Background',
  'speech speed': 'Local speed',
  'text to speech': 'Read new replies aloud',
  'api key': 'Providers',
  'backup': 'Local vault',
  'hotkeys': 'Keyboard shortcuts',
  'version': 'Check for a new version',
  'do not disturb': 'Quiet hours',
};

// Nothing in Keep answers these.
const _absent = ['bitcoin', 'printer', 'bluetooth', 'speedboat', 'soulmate'];

final _commands = [
  const KeepCommand('Wren', 'Figure', Icons.person, null, aliases: 'room'),
  ...commandIndex(
    const {},
    figureSections,
    creating: false,
    uprightPhone: false,
  ),
  // The open room adds these (studio.dart).
  for (final label in [
    'Director mode',
    'Attach a document',
    'Attach a picture',
    'Add narrator aside',
    'Focus draft',
    'Erase history',
    'Delete Figure',
    'Stop reply',
    'Stop playback',
    'Unsay',
    'Revise · latest message',
    'Regenerate · latest reply',
    'Edit reply · latest reply',
    'Read aloud · latest reply',
    'Leave out of future replies · latest reply',
  ])
    KeepCommand(label, 'Conversation', Icons.chat_bubble_outline, null),
];
List<String> _command(String query) => [
  for (final hit in searchFor([
    for (final c in _commands) c.entry,
  ], query).found)
    hit.item.label,
];
List<String> _setting(String query) => [
  for (final hit in searchFor(settingEntries(), query).found)
    hit.item.$2 ?? hit.item.$1,
];

void main() {
  for (final (name, search, table) in [
    ('Help', articlesFor, _help),
    ('Search Keep', _command, _keep),
    ('Settings', _setting, _settings),
  ]) {
    test('$name puts what was meant first', () {
      final wrong = [
        for (final MapEntry(key: query, value: meant) in table.entries)
          if (search(query) case final found
              when found.isEmpty || !meant.split('|').contains(found.first))
            '$query → ${found.take(4).join(', ')} (meant $meant)',
      ];
      expect(wrong, isEmpty);
    });
  }

  test('what Keep does not have finds nothing', () {
    for (final query in _absent) {
      expect(articlesFor(query), isEmpty, reason: query);
      expect(_command(query), isEmpty, reason: query);
      expect(_setting(query), isEmpty, reason: query);
    }
  });

  test('a word matches from its start only', () {
    expect(_command('mic'), isNot(contains('How you interact')));
    expect(_command('mic'), isNot(contains('Kinks and dynamic')));
  });

  test('name alone lists the owner and the Figure', () {
    expect(_command('name'), containsAll(['Your profile', 'Figure name']));
    expect(_command('my name').first, 'Your profile');
  });

  test('delete keeps its meanings apart', () {
    expect(
      _command('delete'),
      containsAll([
        'Erase history',
        'Delete Figure',
        'Delete memory',
        'Delete photo',
      ]),
    );
    expect(_command('delete chat'), isNot(contains('Delete Figure')));
    expect(_command('delete figure'), isNot(contains('Erase history')));
    expect(_command('delete memory'), isNot(contains('Erase history')));
  });

  test('a corrected word is reported', () {
    final entries = [for (final c in _commands) c.entry];
    expect(searchFor(entries, 'weathr').corrected, 'weather');
    expect(searchFor(entries, 'weather').corrected, isNull);
    expect(searchFor(entries, 'wether').corrected, 'weather');
    // Four letters are too few to guess from.
    expect(searchFor(entries, 'dlte').found, isEmpty);
  });

  test('an empty search keeps the list in its order', () {
    expect(_command(''), [for (final c in _commands) c.label]);
  });
}
