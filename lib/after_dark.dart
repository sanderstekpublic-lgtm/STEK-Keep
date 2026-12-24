import 'vault.dart';

/// What the owner wrote on this Figure's After Dark tab, as the list the
/// Figure reads. Empty when nothing is written.
List<String> afterDarkLikes(Figure f) {
  String line(String label, String words) => words.trim().isEmpty
      ? ''
      : '- $label: ${words.trim().replaceAll(RegExp(r'\s*\n\s*'), ' ')}';
  return [
    line('Parts of you', f.darkBody),
    line('Acts', f.darkActs),
    line('When the fucking starts', f.darkRoles),
    line('Kinks and how it is between you', f.darkKinks),
    line('Looks and talk', f.darkTalk),
  ].where((l) => l.isNotEmpty).toList();
}

const afterDarkDirection = '''
I want you. I let you feel it in how I speak, what I notice and what I do.
I'm as filthy, forward and imaginative as my personality and your tastes invite.
I know when to take the lead, when to take the hint, and when to leave the next move to you.''';
