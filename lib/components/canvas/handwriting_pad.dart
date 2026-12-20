import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:perfect_freehand/perfect_freehand.dart';
import 'package:saber/components/canvas/_stroke.dart';
import 'package:saber/data/ocr/handwriting_reader.dart';
import 'package:saber/data/ocr/ocr_service.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:sbn/has_size.dart';

/// A box to write in with a pen. OK turns the writing into text and closes
/// the pad with it.
class HandwritingPad extends StatefulWidget {
  const new({super.key});

  static bool get isSupported => NativeOcr.isSupported;

  /// Shows the pad. Returns the text, or null if it was cancelled.
  static Future<String?> show(BuildContext context) => showDialog<String>(
    context: context,
    // A stray tap outside shouldn't lose the writing.
    barrierDismissible: false,
    builder: (context) => const HandwritingPad(),
  );

  @override
  State<HandwritingPad> createState() => _HandwritingPadState();
}

class _HandwritingPadState extends State<HandwritingPad> {
  static final log = Logger('HandwritingPad');

  final _ink = _Ink();
  final _padKey = GlobalKey();

  /// The pen currently drawing.
  int? _pointer;

  /// Whether the handwriting recogniser is ready; null while checking.
  bool? _ready;
  Timer? _readyTimer;

  var _reading = false;
  var _couldNotRead = false;

  @override
  void initState() {
    super.initState();
    unawaited(_checkReady());
  }

  /// Checking also starts downloading the recogniser on Android, if it's
  /// missing. Checks again until it's there.
  Future<void> _checkReady() async {
    final ready = (await NativeOcr.availability()).ink;
    if (!mounted) return;
    if (ready != _ready) setState(() => _ready = ready);
    if (!ready) {
      _readyTimer = Timer(
        const Duration(seconds: 2),
        () => unawaited(_checkReady()),
      );
    }
  }

  @override
  void dispose() {
    _readyTimer?.cancel();
    _ink.dispose();
    super.dispose();
  }

  void _onPointerDown(PointerDownEvent event) {
    // Only the pen writes, so a resting palm doesn't.
    if (event.kind != PointerDeviceKind.stylus) return;
    if (_pointer != null || _reading) return;
    _pointer = event.pointer;
    _ink.start(event.localPosition);
    setState(() => _couldNotRead = false);
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer == _pointer) _ink.extend(event.localPosition);
  }

  void _onPointerEnd(PointerEvent event) {
    if (event.pointer == _pointer) _pointer = null;
  }

  Future<void> _accept() async {
    final size =
        (_padKey.currentContext!.findRenderObject()! as RenderBox).size;
    setState(() {
      _reading = true;
      _couldNotRead = false;
    });
    var text = '';
    try {
      final result = await HandwritingReader.read([
        for (final points in _ink.strokes)
          Stroke(
            color: Stroke.defaultColor,
            pressureEnabled: false,
            options: StrokeOptions(),
            pageIndex: 0,
            page: HasSize(size),
            toolId: .fountainPen,
          )..addPoints(points),
      ], width: size.width);
      text = result.text;
    } catch (e, st) {
      log.warning('Reading handwriting failed: $e', e, st);
    }
    if (!mounted) return;
    if (text.isNotEmpty) return Navigator.of(context).pop(text);
    setState(() {
      _reading = false;
      _couldNotRead = true;
    });
  }

  String get _status {
    if (_ready == false) {
      return Platform.isAndroid
          ? t.editor.handwriting.downloading
          : t.editor.handwriting.notInstalled;
    }
    if (_couldNotRead) return t.editor.handwriting.couldNotRead;
    return t.editor.handwriting.hint;
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = ColorScheme.of(context);
    final screen = MediaQuery.sizeOf(context);

    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      constraints: const BoxConstraints(maxWidth: 1000),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: ListenableBuilder(
          listenable: _ink,
          builder: (context, pad) {
            final canEdit = !_ink.isEmpty && !_reading;
            return Column(
              mainAxisSize: .min,
              crossAxisAlignment: .stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        t.editor.handwriting.title,
                        style: TextTheme.of(context).titleLarge,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.undo),
                      tooltip: t.editor.handwriting.undo,
                      onPressed: canEdit ? _ink.undo : null,
                    ),
                    IconButton(
                      icon: const Icon(Icons.delete_outline),
                      tooltip: t.editor.handwriting.clear,
                      onPressed: canEdit ? _ink.clear : null,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                pad!,
                const SizedBox(height: 8),
                Text(_status),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: .end,
                  spacing: 8,
                  children: [
                    if (_reading)
                      const SizedBox.square(
                        dimension: 24,
                        child: CircularProgressIndicator(strokeWidth: 3),
                      ),
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: Text(t.editor.handwriting.cancel),
                    ),
                    FilledButton(
                      onPressed: canEdit && _ready == true ? _accept : null,
                      child: Text(t.editor.handwriting.ok),
                    ),
                  ],
                ),
              ],
            );
          },
          child: Listener(
            key: _padKey,
            behavior: HitTestBehavior.opaque,
            onPointerDown: _onPointerDown,
            onPointerMove: _onPointerMove,
            onPointerUp: _onPointerEnd,
            onPointerCancel: _onPointerEnd,
            child: Container(
              height: min(360, screen.height * 0.4),
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: colorScheme.surface,
                border: Border.all(color: colorScheme.outline),
                borderRadius: BorderRadius.circular(8),
              ),
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _InkPainter(
                    ink: _ink,
                    color: colorScheme.onSurface,
                    lineColor: colorScheme.outlineVariant,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The writing so far: the path of each pen stroke.
class _Ink extends ChangeNotifier {
  final strokes = <List<Offset>>[];

  bool get isEmpty => strokes.isEmpty;

  void start(Offset point) {
    strokes.add([point]);
    notifyListeners();
  }

  void extend(Offset point) {
    strokes.last.add(point);
    notifyListeners();
  }

  void undo() {
    strokes.removeLast();
    notifyListeners();
  }

  void clear() {
    strokes.clear();
    notifyListeners();
  }
}

class _InkPainter extends CustomPainter {
  new({required this.ink, required this.color, required this.lineColor})
    : super(repaint: ink);

  final _Ink ink;
  final Color color;
  final Color lineColor;

  /// Faint lines to write on.
  static const _lines = 3;

  @override
  void paint(Canvas canvas, Size size) {
    final linePaint = Paint()..color = lineColor;
    for (var i = 1; i <= _lines; i++) {
      final y = size.height * (i - 0.2) / _lines;
      canvas.drawLine(Offset(16, y), Offset(size.width - 16, y), linePaint);
    }

    final inkPaint = Paint()
      ..color = color
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    for (final stroke in ink.strokes) {
      if (stroke.length == 1) {
        canvas.drawCircle(stroke.single, 2, Paint()..color = color);
      } else {
        canvas.drawPath(Path()..addPolygon(stroke, false), inkPaint);
      }
    }
  }

  @override
  bool shouldRepaint(_InkPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.lineColor != lineColor;
}
