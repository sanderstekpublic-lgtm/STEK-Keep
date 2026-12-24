import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import 'appearance.dart';
import 'vault.dart';

PortraitVariant portraitVariant(BuildContext context) {
  if (!Platform.isAndroid) return PortraitVariant.desktop;
  return MediaQuery.orientationOf(context) == Orientation.portrait
      ? PortraitVariant.mobilePortrait
      : PortraitVariant.mobileLandscape;
}

Future<Size> photoSize(Uint8List bytes) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final header = await ui.ImageDescriptor.encoded(buffer);
    final size = Size(header.width.toDouble(), header.height.toDouble());
    header.dispose();
    return size;
  } finally {
    buffer.dispose();
  }
}

Widget positionPortrait(Widget photo, Size viewport, Rect crop) {
  final width = viewport.width / crop.width;
  final height = viewport.height / crop.height;
  return Stack(
    clipBehavior: Clip.none,
    children: [
      Positioned(
        left: -crop.left * width,
        top: -crop.top * height,
        width: width,
        height: height,
        child: photo,
      ),
    ],
  );
}

// A wide photo beside the conversation is short and leaves the column under it
// empty. A shape narrower than the photo lets the Desktop crop fill that height.
// Tall is the shape of the side column at the Balanced size in a 16:9 window.
enum CropShape {
  original('Original', 0),
  tall('Tall', 2 / 3),
  medium('Medium', 4 / 5),
  square('Square', 1);

  final String label;
  final double aspect;
  const CropShape(this.label, this.aspect);
}

bool _sameShape(double a, double b) => (a / b - 1).abs() < .002;

// The least part of either side a crop may show. The vault refuses less than
// .049 (portraitCrops in vault.dart), and the difference absorbs rounding.
const _leastSide = .05;

// Match the upright room at Balanced. Start at the hairline end of a tall
// photo and let the owner drag down. Wide artwork keeps its full width.
Rect mobilePortraitFrame(Size source) => Alignment.topCenter.inscribe(
  Size(1, source.aspectRatio.clamp(_leastSide, 1.0)),
  fullPortrait,
);

// A shape equal to the photo's own is Original, not a second choice. A long
// panorama leaves out the shapes that would show too little of it to save.
List<CropShape> cropShapes(Size source) => [
  for (final shape in CropShape.values)
    if (shape == CropShape.original ||
        !_sameShape(shape.aspect, source.aspectRatio) &&
            _savable(shape.aspect / source.aspectRatio))
      shape,
];

bool _savable(double relative) =>
    math.min(relative, 1 / relative) >= _leastSide;

// Null for a crop saved in a shape that is no longer offered.
CropShape? cropShape(Size source, Rect crop) {
  final aspect = source.aspectRatio * crop.width / crop.height;
  for (final shape in cropShapes(source)) {
    if (_sameShape(
      aspect,
      shape.aspect > 0 ? shape.aspect : source.aspectRatio,
    )) {
      return shape;
    }
  }
  return null;
}

// The largest rectangle of this shape inside the photo. It stays on what the
// crop already showed. From the whole photo it takes the framing Keep gives an
// uncropped portrait.
Rect shapedCrop(Size source, Rect crop, CropShape shape) {
  if (shape == CropShape.original) return fullPortrait;
  final relative = shape.aspect / source.aspectRatio;
  final size = relative < 1 ? Size(relative, 1) : Size(1, 1 / relative);
  if (crop == fullPortrait) {
    return portraitAlignment.inscribe(size, fullPortrait);
  }
  final left = (crop.center.dx - size.width / 2).clamp(0.0, 1 - size.width);
  final top = (crop.center.dy - size.height / 2).clamp(0.0, 1 - size.height);
  return Rect.fromLTRB(
    left,
    top,
    math.min(1.0, left + size.width),
    math.min(1.0, top + size.height),
  );
}

Future<Map<PortraitVariant, Rect>?> editPortraitCrop(
  BuildContext context,
  Uint8List bytes,
  Map<PortraitVariant, Rect> original,
) async {
  final source = await photoSize(bytes);
  if (!context.mounted) return null;
  return openPage(context, _CropPage(bytes, source, original));
}

// Crop origin and extent are relative to the original image. Editing desktop,
// upright phone and landscape crops independently prevents one display's aspect
// ratio from rewriting another. Reset means the full-image rectangle, not
// deletion of a crop row (a synced deletion would have terminal semantics).
class _CropPage extends StatefulWidget {
  final Uint8List bytes;
  final Size source;
  final Map<PortraitVariant, Rect> original;
  const _CropPage(this.bytes, this.source, this.original);

  @override
  State<_CropPage> createState() => _CropPageState();
}

class _CropPageState extends State<_CropPage> {
  // First read during build, when the route's orientation is known.
  late var variant = portraitVariant(context);
  final changes = <PortraitVariant, Rect>{};
  ({Offset focal, double scale, int pointers})? gesture;
  late final preview = Image.memory(
    widget.bytes,
    // Sharp across a large window and when zoomed in on a face.
    cacheWidth: widget.source.width >= widget.source.height ? 2048 : null,
    cacheHeight: widget.source.height > widget.source.width ? 2048 : null,
    fit: BoxFit.fill,
  );

  @override
  void dispose() {
    // The preview's cache key is this one body's identity (MemoryImage), so
    // no later open can reuse it. Left in the cache it would keep a decode
    // and the whole encoded original until evicted for space.
    preview.image.evict();
    super.dispose();
  }

  Rect get saved => widget.original[variant] ?? fullPortrait;
  Rect get crop => changes[variant] ?? saved;
  Rect get visible {
    // Saved crops, including older wide frames, stay exactly as authored.
    if (crop != fullPortrait || variant != PortraitVariant.mobilePortrait) {
      return crop;
    }
    return mobilePortraitFrame(widget.source);
  }

  void change(Rect next) => setState(() {
    if (sameCrop(next, saved)) {
      changes.remove(variant);
    } else {
      changes[variant] = next;
    }
  });

  // Floating-point residue at the zoom limit is not a crop edit.
  bool sameCrop(Rect a, Rect b) =>
      (a.topLeft - b.topLeft).distanceSquared <= 1e-18 &&
      (a.bottomRight - b.bottomRight).distanceSquared <= 1e-18;

  void move(Size frame, Offset from, Offset to, double ratio) {
    // Zoom around the cursor or pinch midpoint. The largest rectangle of
    // this shape fits wholly inside the source, so panning cannot expose gaps.
    final region = visible;
    final largest = math.min(1 / region.width, 1 / region.height);
    final smallest = math.min(largest, _leastSide / region.shortestSide);
    final scale = ratio.clamp(smallest, largest);
    final w = math.min(1.0, region.width * scale);
    final h = math.min(1.0, region.height * scale);
    final x = (region.left + (from.dx * region.width - to.dx * w) / frame.width)
        .clamp(0.0, 1 - w);
    final y =
        (region.top + (from.dy * region.height - to.dy * h) / frame.height)
            .clamp(0.0, 1 - h);
    final next = Rect.fromLTRB(
      x,
      y,
      math.min(1.0, x + w),
      math.min(1.0, y + h),
    );
    if (!sameCrop(next, region)) change(next);
  }

  Widget viewport(Size available) {
    final region = visible;
    final frame = applyBoxFit(
      BoxFit.contain,
      Size(
        widget.source.width * region.width,
        widget.source.height * region.height,
      ),
      available,
    ).destination;
    if (frame.isEmpty) return const SizedBox.shrink();
    // An arrow moves the crop that way over the photo.
    void nudge(double x, double y, [double ratio = 1]) {
      final middle = frame.center(Offset.zero);
      move(frame, middle, middle - Offset(x, y), ratio);
    }

    return Center(
      child: SizedBox.fromSize(
        size: frame,
        child: Semantics(
          label: 'Portrait crop',
          hint: Platform.isAndroid
              ? 'Drag to position. Pinch to zoom.'
              : 'Drag or use the arrow keys to position. '
                    'Scroll or press + and - to zoom.',
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                  nudge(-12, 0),
              const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                  nudge(12, 0),
              const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                  nudge(0, -12),
              const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                  nudge(0, 12),
              const CharacterActivator('+'): () => nudge(0, 0, .92),
              const CharacterActivator('-'): () => nudge(0, 0, 1 / .92),
            },
            child: Focus(
              child: MouseRegion(
                cursor: SystemMouseCursors.grab,
                child: Listener(
                  onPointerSignal: (event) {
                    if (event is PointerScrollEvent &&
                        event.scrollDelta.dy != 0) {
                      move(
                        frame,
                        event.localPosition,
                        event.localPosition,
                        // Windows scales wheel deltas by its scroll-line
                        // setting. Cap a single event so a fast wheel still
                        // allows precise framing, while preserving small
                        // trackpad deltas.
                        math.exp(
                          event.scrollDelta.dy.clamp(-120.0, 120.0) / 3300,
                        ),
                      );
                    }
                  },
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onScaleStart: (event) => gesture = (
                      focal: event.localFocalPoint,
                      scale: 1,
                      pointers: event.pointerCount,
                    ),
                    onScaleUpdate: (event) {
                      final previous = gesture;
                      if (event.scale <= 0) return;
                      gesture = (
                        focal: event.localFocalPoint,
                        scale: event.scale,
                        pointers: event.pointerCount,
                      );
                      if (previous != null &&
                          previous.pointers == event.pointerCount) {
                        move(
                          frame,
                          previous.focal,
                          event.localFocalPoint,
                          previous.scale / event.scale,
                        );
                      }
                    },
                    child: Builder(
                      builder: (context) => DecoratedBox(
                        position: DecorationPosition.foreground,
                        decoration: BoxDecoration(
                          borderRadius: portraitCorners,
                          border: Focus.of(context).hasFocus
                              ? Border.all(
                                  color: Theme.of(context).colorScheme.primary,
                                  width: 2,
                                )
                              : null,
                        ),
                        child: ClipRRect(
                          borderRadius: portraitCorners,
                          child: positionPortrait(preview, frame, region),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final landscapePhone =
        portraitVariant(context) == PortraitVariant.mobileLandscape ||
        (size.width >= 540 && size.height < 500);
    final variants = choiceBand(
      PortraitVariant.values,
      variant,
      (v) => v.label,
      (v) => setState(() => variant = v),
      alignment: landscapePhone ? WrapAlignment.start : WrapAlignment.center,
    );
    // On mobile the full rectangle means automatic framing, restored by Reset.
    final choices = cropShapes(widget.source);
    if (variant == PortraitVariant.mobilePortrait) {
      choices.remove(CropShape.original);
    }
    final shapes = variant == PortraitVariant.mobileLandscape
        ? null
        : choiceBand<CropShape?>(
            choices,
            cropShape(widget.source, visible),
            (s) => s!.label,
            (s) => change(shapedCrop(widget.source, visible, s!)),
            alignment: landscapePhone
                ? WrapAlignment.start
                : WrapAlignment.center,
          );
    final actions = Wrap(
      spacing: 8,
      runSpacing: wrapGap,
      alignment: WrapAlignment.end,
      children: [
        actionButton(
          'Reset',
          crop == fullPortrait ? null : () => change(fullPortrait),
        ),
        dialogButton(context, 'Cancel'),
        actionButton(
          'Save',
          changes.isEmpty ? null : () => Navigator.pop(context, changes),
          button: FilledButton.icon,
        ),
      ],
    );
    final canvas = Expanded(
      child: Padding(
        padding: landscapePhone
            ? const EdgeInsets.symmetric(horizontal: 8)
            : const EdgeInsets.all(22),
        child: LayoutBuilder(builder: (_, box) => viewport(box.biggest)),
      ),
    );
    // Three framings take careful dragging. Cancel is the explicit way out and
    // closes at once.
    return PopScope(
      canPop: changes.isEmpty,
      onPopInvokedWithResult: (popped, _) async {
        if (popped ||
            !await confirm(
              context,
              'Discard your changes?',
              action: 'Discard',
            )) {
          return;
        }
        if (context.mounted) Navigator.pop(context);
      },
      child: ExitGuard(
        unsaved: () => changes.isNotEmpty,
        question: 'Discard your changes?',
        child: KeepBackdrop(
          child: Scaffold(
            backgroundColor: Colors.transparent,
            appBar: landscapePhone
                ? null
                : PageBar(title: const Text('Crop portrait')),
            body: SafeArea(
              child: landscapePhone
                  ? Row(
                      children: [
                        canvas,
                        SizedBox(
                          width: math.min(
                            240,
                            MediaQuery.sizeOf(context).width * .38,
                          ),
                          child: ListView(
                            padding: const EdgeInsets.fromLTRB(4, 8, 12, 8),
                            children: [
                              Row(
                                children: [
                                  const MouseBackButton(),
                                  Expanded(
                                    child: Text(
                                      'Crop portrait',
                                      style: Theme.of(
                                        context,
                                      ).textTheme.titleLarge,
                                    ),
                                  ),
                                ],
                              ),
                              variants,
                              if (shapes != null) ...[
                                const SizedBox(height: controlGap),
                                shapes,
                              ],
                              const SizedBox(height: controlGap),
                              actions,
                            ],
                          ),
                        ),
                      ],
                    )
                  : Column(
                      spacing: controlGap,
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: variants,
                        ),
                        if (shapes != null)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: shapes,
                          ),
                        canvas,
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                          child: SizedBox(
                            width: double.infinity,
                            child: actions,
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
