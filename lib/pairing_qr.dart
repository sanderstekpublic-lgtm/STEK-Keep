import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'attachments.dart' show decodeBounded;
import 'package:file_selector/file_selector.dart';
import 'picked_file.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zxing2/qrcode.dart' as qr;

Future<void> showPairingQr(
  BuildContext context,
  String title,
  String value,
) async {
  final code = qr.Encoder.encode(value, qr.ErrorCorrectionLevel.m);
  await showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: SizedBox.square(
        dimension: 440,
        child: FittedBox(
          child: Semantics(
            label: title,
            image: true,
            child: CustomPaint(
              size: Size.square((code.matrix!.width + 8) * 4.0),
              painter: _QrPainter(code),
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c),
          child: const Text('Done'),
        ),
      ],
    ),
  );
}

class _QrPainter extends CustomPainter {
  final qr.QRCode code;
  const _QrPainter(this.code);
  @override
  void paint(Canvas canvas, Size size) {
    final matrix = code.matrix!, s = size.width / (matrix.width + 8);
    // Preserve a four-module quiet zone even in the darkest palette. Scanners
    // use the light margin to distinguish finder patterns from nearby controls.
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xffffffff),
    );
    final ink = Paint()
      ..color = const Color(0xff000000)
      ..isAntiAlias = false;
    for (var y = 0; y < matrix.height; y++) {
      for (var x = 0; x < matrix.width; x++) {
        if (matrix.get(x, y) == 1) {
          canvas.drawRect(Rect.fromLTWH((x + 4) * s, (y + 4) * s, s, s), ink);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.code != code;
}

Future<String?> scanPairingQr({required bool camera}) async {
  // The result is untrusted text. It never opens a link or authorizes a device.
  // The caller previews the same admission or join action used by text pairing.
  if (camera && Platform.isAndroid) return scanWithCamera();
  return readSelection(
    (file) async {
      if (await file.length() > 16 * 1024 * 1024) {
        throw const FormatException('Choose a QR image smaller than 16 MiB.');
      }
      return decodePairingImage(await file.readAsBytes());
    },
    acceptedTypeGroups: [
      const XTypeGroup(
        label: 'QR image',
        extensions: ['png', 'jpg', 'jpeg'],
        mimeTypes: ['image/png', 'image/jpeg'],
      ),
    ],
  );
}

@visibleForTesting
Future<String?> scanWithCamera() async {
  try {
    return await const MethodChannel(
      'keep/pairing',
    ).invokeMethod<String>('scan');
  } on PlatformException catch (e) {
    throw StateError(
      e.message ?? 'Camera unavailable. Use a QR image or paste the code.',
    );
  }
}

Future<String> decodePairingImage(Uint8List image) async {
  final (:data, :width, :height) = await decodeBounded(
    image,
    2048,
    ui.ImageByteFormat.rawRgba,
  );
  if (data == null) {
    throw const FormatException('Could not read this QR image.');
  }
  final pixels = data.buffer.asInt32List(
    data.offsetInBytes,
    data.lengthInBytes ~/ 4,
  );
  return Isolate.run(() => decodePairingPixels(width, height, pixels));
}

String decodePairingPixels(int width, int height, Int32List pixels) {
  // A dense valid Windows dialog QR once produced the wrong alignment
  // estimate at full screenshot resolution. Sampling the same image on a
  // coarser grid recovered it on both platforms. Keep all attempts on-device.
  final hints = qr.DecodeHints()..put(qr.DecodeHintType.tryHarder);
  for (final step in [1, 2, 3, 4]) {
    final w = width ~/ step, h = height ~/ step;
    if (w < 21 || h < 21) break;
    final data = step == 1 ? pixels : Int32List(w * h);
    if (step != 1) {
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          data[y * w + x] = pixels[y * step * width + x * step];
        }
      }
    }
    try {
      return qr.QRCodeReader()
          .decode(
            qr.BinaryBitmap(
              qr.HybridBinarizer(qr.RGBLuminanceSource(w, h, data)),
            ),
            hints: hints,
          )
          .text;
    } on Exception {
      continue;
    }
  }
  throw const FormatException(
    'No readable pairing QR was found in this image.',
  );
}
