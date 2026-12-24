// What people call things that Keep calls something else. Each entry belongs
// to one control, by its label, and holds whole words and phrases with `|`
// between them. A word that would fit a whole page does not go here: it would
// bring up every control on that page. Only controls that exist have an entry,
// so a search never promises something Keep cannot do.
//
// Delete is three different things. "Delete chat" is Erase history, and it is
// never an everyday word for deleting a Figure or a memory.
const everydayWords = {
  // Settings
  'Settings': 'preferences|options|configuration|setup',
  'Your profile':
      'my profile|name|my name|user name|about me|my facts|personal info|sex|gender|male|female|persona|rename myself|account',
  'Date of birth': 'birthday|my birthday|age|my age|birth date',
  'Background':
      'dark mode|light mode|night mode|theme|wallpaper|midnight|solid|black|backdrop',
  'Color scheme':
      'theme|colors|colours|colour|palette|accent|purple|bubble color|skin',
  'Glow': 'brightness|light|gradient|dim',
  'Text size':
      'font|font size|bigger text|larger text|smaller text|make text bigger|letters|zoom|scale|too small|readability|accessibility',
  'Portrait placement':
      'avatar position|picture position|layout|portrait on the side|portrait on top',
  'Fit entire top portrait': 'whole picture|banner|uncropped',
  'Portrait size':
      'avatar size|picture size|image size|hide portrait|hide avatar|bigger picture|smaller picture',
  'Reply language': 'translate|translation|speak another language',
  'Wandering thoughts':
      'thoughts|automatic messages|messages while away|thought bubble|proactive',
  'Quiet hours':
      'do not disturb|night|sleep|no thoughts at night|silence|schedule',
  'Quiet from': 'do not disturb start',
  'Quiet until': 'do not disturb end',
  'Default Actor model':
      'default model|model for every figure|AI model|LLM|language model|change model|reasoning|temperature|context',
  'Default Director model': 'reflection model|diary model|memory model',
  'Default Soul model': 'compile model',
  'Providers':
      'API key|credential|token|endpoint|provider|connect|account|OpenRouter|NanoGPT|Arli|service',
  'Local speed': 'speech speed|reading speed|voice speed|faster voice|slower',
  'Read new replies aloud':
      'text to speech|TTS|autoplay|automatic reading|speak replies|mute|speech',
  'Refinement': 'dictation|tidy up|grammar|clean up dictation',
  'Microphone': 'mic|dictation|audio input|headset|input device',
  'Parakeet':
      'dictation|voice typing|speech to text|STT|speech recognition|dictation model',
  'Local vault':
      'backup|back up|restore|export everything|save my data|password|encryption|move to new phone|new device|import backup',
  'Device sync':
      'sync|pair|pairing|paired devices|QR|QR code|Firebase|recovery|cloud|devices|phone and computer|move to new phone|link phone',
  'Enthusiast stats':
      'statistics|usage|cost|price|spending|speed|tokens|host reliability|blocked hosts|benchmark|points|performance',
  'Last Request':
      'prompt|trace|log|logs|debug|what was sent|request history|evidence|raw response|inspector',
  'Run Keep at startup':
      'startup|autostart|launch at login|start with Windows|boot',
  'Check for a new version':
      'update|updates|upgrade|version|new version|which version|about',
  'Check when Keep opens': 'automatic updates|update check|check for updates',
  'Field guide': 'help|manual|documentation|guide|how to|instructions|support',
  'Keyboard shortcuts':
      'hotkeys|keys|key bindings|keyboard bindings|shortcut|Ctrl+/|Ctrl+K',

  // The Figure
  'Figure editor':
      'edit figure|edit character|identity|nickname|character settings|bot settings',
  'Soul Engine':
      'compile|recompile|character sheet|compiled figure|first person sheet',
  'Actor model':
      'change model|AI model|LLM|language model|this figure’s model|reasoning|temperature|context|output budget',
  'Director model': 'reflection model|diary model|memory model',
  'Soul model': 'compile model',
  'Create Figure':
      'new figure|new chat|new character|new bot|add figure|add character|make a character|start a chat',
  'Import Figure':
      'character card|card|import character|import card|zip|tavern card',
  'Figures': 'characters|gallery|bots|chats|chat list|all figures|people',
  'Export editable Figure':
      'export|export character|share figure|save figure|character card|zip',
  'Reply rules':
      'banned phrases|repetition|repeating|cliches|phrase rules|stop saying|words to avoid|custom rules',
  'Scene & world': 'setting|location|environment|world',
  'Models': 'model overrides',
  'Portrait & album': 'pictures|photos|images',
  'Speech & audio': 'voice settings|sound',
  'Conversation': 'chat settings',
  'Prompt': 'system prompt|what the actor sees|preview prompt',
  'field.name': 'rename figure|rename character|character name|name',
  'field.soul':
      'backstory|background story|biography|bio|history of the figure',
  'field.appearance': 'looks|body|clothes|face|hair|outfit|description',
  'Relative height': 'tall|taller|shorter|height',
  'Relative attractiveness': 'attractive|beauty',
  'Personality': 'traits|character|temperament|likes and dislikes',
  'Your relationship': 'relationship|girlfriend|boyfriend|partner|spouse',
  'What this Figure calls you':
      'nickname|my nickname|pet name|what she calls me|what he calls me',
  'How you interact': 'interaction|dynamic between you',
  'Speaking voice & style': 'writing style|tone|accent|manner of speaking',
  'Dialogue examples': 'example messages|sample dialogue|sample lines',
  'Scene': 'scenario|setting|where we are|situation',
  'Narration style': 'narrator|point of view|prose style',
  'Response directive':
      'author’s note|reply length|shorter replies|longer replies|instructions|post history instructions',
  'Key knowledge': 'facts|what the figure knows|always remember',
  'World lore': 'lorebook|world info|lore|keywords',
  'After Dark': 'nsfw|adult|explicit|uncensored|intimate|sex scenes|spicy',
  'Share my birthday': 'tell figure my birthday',
  'Figure sex': 'gender|male|female|pronouns',
  'Real date and time': 'clock|time awareness|today|current time|date',
  'Test lore': 'try lore|test keywords',
  'Compile Figure': 'recompile|build soul',
  'Actor size': 'light|standard|compiled length|sheet size',
  'Edit compiled Figure': 'edit sheet|manual edit',
  'Remove compiled Figure': 'remove sheet|undo compile',

  // Portraits
  'Album': 'pictures|photos|images|gallery|artwork',
  'Set portrait':
      'avatar|profile picture|profile photo|change avatar|change picture|figure picture|main photo|pfp',
  'Change portrait':
      'avatar|profile picture|change avatar|change picture|new picture|pfp',
  'Crop portrait': 'crop|zoom picture|frame|adjust avatar|resize avatar',
  'Add photo': 'upload picture|add picture|add image|upload image',
  'Delete photo': 'remove picture|delete picture|delete image|remove photo',

  // Voice
  'Speech voice':
      'voice|figure voice|audio|TTS|text to speech|change voice|voice cloning',
  'System voice': 'windows voice|android voice|built in voice',
  'Google Cloud': 'cloud voice|google voice',
  'xAI speech': 'grok voice|cloud voice',
  'Pocket TTS': 'local voice|clone voice|offline voice|voice cloning',
  'Choose a WAV sample': 'clone voice|voice sample|voice cloning|upload voice',
  'Remove sample': 'delete voice sample|delete voice',
  'Preview voice': 'listen|try voice|test voice',

  // Weather, memory and diary
  'Weather': 'forecast|town|city|location|temperature units|celsius|fahrenheit',
  'Memory': 'memories|remember|facts|what the figure remembers',
  'Suggest a memory': 'generate memory|automatic memory',
  'Add memory': 'new memory|write memory|remember this|create memory',
  'Edit memory': 'change memory|correct memory',
  'Delete memory': 'forget|remove memory|make figure forget',
  'Pin memory': 'keep memory|important memory|always remember',
  'Close chapter': 'end chapter|lifetime',
  'Diary': 'journal|daily reflection|diaries',
  'Reflect now': 'write diary|update diary|summarize now|reflection',
  'Edit entry': 'edit diary|change diary',
  'Away-time diary': 'diary while away|life while away',
  'Proactive memories': 'automatic memories',

  // The conversation
  'Conversation history':
      'branches|old messages|old conversations|old chats|past chats|chat history|previous replies|log',
  'Go to a date':
      'calendar|find a day|jump to date|search messages|scroll back|when',
  'Favorites': 'starred|bookmarks|saved messages|favourites|starred messages',
  'Create What If':
      'what if|branch|branch chat|alternate timeline|scenario|fork|alternate universe|AU',
  'Rename What If': 'rename branch|rename scenario|rename room',
  'Delete What If': 'remove branch|delete branch|delete scenario|delete room',
  'Director mode': 'direct|scene direction|narrate|OOC|out of character',
  'Attach a document': 'file|upload file|send file|txt|markdown|attachment',
  'Attach a picture':
      'send picture|send photo|send image|image|photo|attachment|upload picture',
  'Add narrator aside': 'aside|OOC|out of character|whisper direction|cue',
  'Focus draft': 'type|composer|write message|compose',
  'Erase history':
      'clear chat|delete chat|delete history|clear history|delete messages|delete conversation|wipe conversation|wipe chat|reset chat|start over|restart',
  'Delete Figure': 'delete character|remove figure|remove character|delete bot',
  'Stop reply': 'cancel|cancel reply|stop generating|abort',
  'Stop playback': 'stop voice|stop reading|stop talking|be quiet|silence',
  'Unsay': 'undo|undo message|take back|unsend|delete last message',
  'Revise': 'edit message|edit my message|change my message|rewrite message',
  'Regenerate':
      'reroll|retry|swipe|try again|another reply|new reply|redo|different reply',
  'Edit reply': 'change reply|rewrite reply|correct reply',
  'Read aloud': 'speak|play|listen|say it',
  'Leave out of future replies': 'exclude|hide message|ignore message|omit',

  // Last Request
  'Request history': 'older requests|previous requests',
  'Clear session evidence': 'clear log|delete requests',

  // Sync, vaults and providers
  'Sync now': 'synchronize|refresh|force sync',
  'Create synced vault': 'set up sync|start sync|turn on sync',
  'Join another device’s vault':
      'pair|pair phone|scan QR|connect to other device|link device',
  'Show pairing QR': 'QR code|pair|pair phone|add device|link device',
  'Request access': 'join vault|ask for access',
  'Send providers': 'copy API key to phone|share providers|send API key',
  'Remove device': 'unpair|lost phone|revoke|delete device',
  'Replace recovery code': 'new recovery code|change recovery code',
  'Recover with offline code': 'recovery code|lost all devices|recover',
  'Replace synced vault': 'overwrite synced vault',
  'Disconnect this device': 'turn off sync|stop sync|sign out|log out|unpair',
  'Retire hosted vault': 'delete cloud data|delete from Firebase|stop hosting',
  'Save encrypted backup': 'backup|back up|export everything|save my data',
  'Open backup in a separate vault':
      'restore|restore backup|import backup|load backup',
  'Switch vault': 'other vault|change vault|vaults',
  'Delete restored vault': 'delete vault|remove vault',
  'Import Provider Configuration':
      'add provider|import provider|provider file|new provider',
  'Export Provider Template': 'provider template|make provider file',
  'Add custom endpoint':
      'custom provider|local model|own server|endpoint|base URL|OpenAI compatible',
  'Edit configuration JSON': 'provider json|edit provider',
  'API key': 'key|credential|token|enter key|change key',
  'Account context limit': 'context window|max tokens|token limit',
  'Concurrent requests': 'parallel requests|rate limit',
  'Permissive hosts': 'uncensored hosts|adult hosts|allowed hosts',
};

/// The everyday words for one control. A label that means two things carries
/// its [id] in the table, and `Regenerate · latest reply` is found under its
/// first part.
String wordsFor(String label, [String? id]) =>
    everydayWords[id] ?? everydayWords[label.split(' · ').first] ?? '';

/// What is about the owner and not about a Figure.
const aboutTheOwner = {
  'Your profile',
  'Date of birth',
  'Share my birthday',
  'What this Figure calls you',
};
