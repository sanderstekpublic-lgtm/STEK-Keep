import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:file_selector/file_selector.dart';
import 'picked_file.dart';
import 'package:sqlite_async/sqlite_async.dart';

// Input attachments are committed bytes belonging to a particular user turn.
// Picker paths are not durable: retry, retake, reflection, recollection and
// backup must not depend on an external file still being present or unchanged.
// Text attachments participate in attributed history; present-turn image input
// is a separate model capability, not an invitation to route to another model.
class TurnFile {
  final String name, mime;
  final Uint8List bytes;
  bool get image => mime.startsWith('image/');
  const TurnFile(this.name, this.mime, this.bytes);

  static Future<TurnFile> read(XFile file) async {
    final name = file.name
        .split(RegExp(r'[/\\]'))
        .last
        .replaceAll(RegExp(r'[\x00-\x1f]'), '');
    final ext = name.split('.').last.toLowerCase();
    final text = ext == 'txt' || ext == 'md';
    if (!text && !const ['png', 'jpg', 'jpeg', 'webp'].contains(ext)) {
      throw const FormatException(
        'Choose UTF-8 text, Markdown, PNG, JPEG or WebP.',
      );
    }
    final limit = text ? 128 * 1024 : 48 * 1024 * 1024;
    void checkSize(int size) {
      if (size > limit) {
        throw FormatException(
          text
              ? 'Text attachments can contain up to 128 KiB.'
              : 'Choose a file up to 48 MiB.',
        );
      }
      if (size == 0) throw const FormatException('The selected file is empty.');
    }

    checkSize(await file.length());
    final data = await file.readAsBytes();
    checkSize(data.length);
    if (text) {
      try {
        utf8.decode(data);
      } on FormatException {
        throw const FormatException(
          'This text file is not UTF-8. Save it as UTF-8 and attach it again.',
        );
      }
      return TurnFile(name, ext == 'md' ? 'text/markdown' : 'text/plain', data);
    }
    // A turn can leave the device. Decode and redraw the selected picture
    // before storing the attachment so every retake sends the same bounded
    // pixels without the original file metadata. Album artwork has a different
    // retention contract. PNG keeps a photo at about 2 bytes a pixel, so 1024
    // on the longest side is what fits the limit below.
    final clean = (await decodeBounded(
      data,
      1024,
      ui.ImageByteFormat.png,
    )).data;
    if (clean == null || clean.lengthInBytes > 2 * 1024 * 1024) {
      throw const FormatException(
        'The cleaned picture exceeds 2 MiB. Choose a smaller image.',
      );
    }
    return TurnFile(name, 'image/png', Uint8List.sublistView(clean));
  }
}

/// Decodes [bytes] with the longest side reduced to [longest] pixels and
/// returns the frame in [format]. Dimensions are inspected before rasterizing:
/// a tiny compressed image can otherwise allocate a huge RGBA surface.
Future<({ByteData? data, int width, int height})> decodeBounded(
  Uint8List bytes,
  int longest,
  ui.ImageByteFormat format,
) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  ui.ImageDescriptor? header;
  ui.Codec? codec;
  ui.Image? image;
  // Whichever step fails, release what was acquired in reverse order.
  try {
    try {
      header = await ui.ImageDescriptor.encoded(buffer);
      if (header.width * header.height > 64000000) {
        throw const FormatException('Choose an image under 64 megapixels.');
      }
      final scale = min(1.0, longest / max(header.width, header.height));
      codec = await header.instantiateCodec(
        targetWidth: max(1, (header.width * scale).round()),
        targetHeight: max(1, (header.height * scale).round()),
      );
      image = (await codec.getNextFrame()).image;
    } on FormatException {
      rethrow;
    } on Exception {
      // The engine reports bytes it cannot decode as a bare Exception, at any
      // of these steps: a cut-off picture still has a readable header.
      throw const FormatException(
        'Keep cannot read this picture. It may be damaged, or its name may '
        'not match its format.',
      );
    }
    return (
      data: await image.toByteData(format: format),
      width: image.width,
      height: image.height,
    );
  } finally {
    image?.dispose();
    codec?.dispose();
    header?.dispose();
    buffer.dispose();
  }
}

void checkTurnFiles(List<TurnFile> files) {
  final images = files.where((file) => file.image).length;
  if (images > 1 || files.length - images > 4) {
    throw const FormatException(
      'A turn holds one image and up to four documents.',
    );
  }
}

Future<List<TurnFile>> messageFiles(SqliteReadContext db, String id) async => [
  for (final r in await db.getAll(
    'SELECT name,mime,body FROM attachments WHERE message=? ORDER BY rowid',
    [id],
  ))
    TurnFile(r['name'], r['mime'], r['body']),
];
Future<TurnFile?> chooseTurnFile({
  bool documents = true,
  required bool images,
}) => readSelection(
  TurnFile.read,
  acceptedTypeGroups: [
    XTypeGroup(
      label: documents
          ? (images ? 'Text and images' : 'Text documents')
          : 'Images',
      extensions: [
        if (documents) ...['txt', 'md'],
        if (images) ...['png', 'jpg', 'jpeg', 'webp'],
      ],
      mimeTypes: [
        if (documents) ...['text/plain', 'text/markdown'],
        if (images) ...['image/png', 'image/jpeg', 'image/webp'],
      ],
    ),
  ],
);
