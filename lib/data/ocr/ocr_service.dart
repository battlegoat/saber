import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:saber/components/canvas/_stroke.dart';
import 'package:saber/components/canvas/image/editor_image.dart';
import 'package:saber/data/editor/editor_core_info.dart';
import 'package:saber/data/editor/editor_exporter.dart';
import 'package:saber/data/editor/page.dart';
import 'package:saber/data/ocr/page_ocr.dart';
import 'package:saber/data/prefs.dart';

final _log = Logger('Ocr');

/// The operating system's own recognisers: Windows Ink and Windows OCR
/// on Windows; Google ML Kit on Android. See `windows/runner/ocr_channel.cpp`
/// and `OcrHandler.kt`.
abstract final class NativeOcr {
  static const _channel = MethodChannel('saber/ocr');

  static bool get isSupported => Platform.isWindows || Platform.isAndroid;

  /// Exists while a native call runs. A crash in the operating system's
  /// recogniser takes the whole app down; if this file is still there
  /// when Saber starts again, that is what happened.
  static Future<File> _crashMarker() async => File(
    '${(markerDirectory ?? await getApplicationSupportDirectory()).path}'
    '/ocr_in_progress',
  );

  /// Where the crash marker goes, in tests. Defaults to the app's
  /// support directory.
  @visibleForTesting
  static Directory? markerDirectory;

  /// Whether Saber crashed during native OCR last time it ran. Clears
  /// the record, so it is only reported once.
  static Future<bool> crashedLastTime() async {
    if (!isSupported) return false;
    try {
      final marker = await _crashMarker();
      if (!marker.existsSync()) return false;
      marker.deleteSync();
      return true;
    } catch (e) {
      _log.warning('Checking the OCR crash marker failed: $e');
      return false;
    }
  }

  static Future<T> _guarded<T>(Future<T> Function() call) async {
    File? marker;
    try {
      marker = await _crashMarker();
      marker.writeAsStringSync('${DateTime.now()}', flush: true);
    } catch (e) {
      _log.warning('Writing the OCR crash marker failed: $e');
    }
    try {
      return await call();
    } finally {
      try {
        if (marker != null && marker.existsSync()) marker.deleteSync();
      } catch (_) {}
    }
  }

  /// Which recognisers are ready. On Android the handwriting model is
  /// downloaded the first time this is called, so ink may be false
  /// until the download finishes.
  static Future<({bool ink, bool image})> availability() async {
    if (!isSupported) return (ink: false, image: false);
    try {
      final result = await _channel.invokeMapMethod<String, Object?>(
        'availability',
      );
      return (ink: result?['ink'] == true, image: result?['image'] == true);
    } catch (e) {
      _log.warning('availability failed: $e');
      return (ink: false, image: false);
    }
  }

  /// Recognises one line of handwriting from its strokes, in page
  /// coordinates. Returns an empty string if nothing was recognised.
  static Future<String> recognizeInk(List<Stroke> strokes) async {
    final data = [
      for (final stroke in strokes)
        Float64List.fromList([
          for (final point in stroke.pathPoints) ...[point.dx, point.dy],
        ]),
    ];
    final text = await _guarded(
      () => _channel.invokeMethod<String>('recognizeInk', {'strokes': data}),
    );
    return text?.trim() ?? '';
  }

  /// Recognises printed text in a PNG image. Returns each line with its
  /// bounding box in the image's pixels.
  static Future<List<OcrLine>> recognizeImage(Uint8List png) async {
    final result = await _guarded(
      () => _channel.invokeListMethod<Object?>('recognizeImage', {'png': png}),
    );
    return [
      for (final line in result ?? const [])
        if (line is Map)
          OcrLine(
            (line['text'] as String? ?? '').trim(),
            Rect.fromLTRB(
              (line['l'] as num).toDouble(),
              (line['t'] as num).toDouble(),
              (line['r'] as num).toDouble(),
              (line['b'] as num).toDouble(),
            ),
          ),
    ].where((line) => line.text.isNotEmpty).toList();
  }
}

/// Recognises a page with Claude through the Anthropic Messages API.
abstract final class ClaudeOcr {
  /// The models offered in settings, by [stows.ocrClaudeModel].
  static const models = [
    'claude-opus-5-5',
    'claude-sonnet-5-5',
    'claude-haiku-5-5',
  ];

  static String get currentModel =>
      models[stows.ocrClaudeModel.value.clamp(0, models.length - 1)];

  static bool get isConfigured =>
      stows.ocrUseClaude.value && stows.anthropicApiKey.value.trim().isNotEmpty;

  /// Largest image size Claude reads without shrinking it
  /// (high-resolution tier: Claude 4.7 and later models).
  static const _maxEdge = 2576;
  static const _maxVisualTokens = 4784;

  static bool _fits(int w, int h) =>
      (w / 28).ceil() * 28 <= _maxEdge &&
      (h / 28).ceil() * 28 <= _maxEdge &&
      (w / 28).ceil() * (h / 28).ceil() <= _maxVisualTokens;

  /// The pixel size to render a page of [pageSize] at, so Claude sees it
  /// without resizing and its coordinates match the image.
  static Size renderSize(Size pageSize) {
    final aspect = pageSize.width / pageSize.height;
    var lo = 1, hi = 4000;
    while (lo + 1 < hi) {
      final mid = (lo + hi) ~/ 2;
      if (_fits(mid, max((mid / aspect).round(), 1))) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return Size(lo.toDouble(), max((lo / aspect).round(), 1).toDouble());
  }

  static const _schema = {
    'type': 'object',
    'properties': {
      'lines': {
        'type': 'array',
        'items': {
          'type': 'object',
          'properties': {
            'text': {'type': 'string'},
            'box': {
              'type': 'array',
              'items': {'type': 'number'},
            },
          },
          'required': ['text', 'box'],
          'additionalProperties': false,
        },
      },
    },
    'required': ['lines'],
    'additionalProperties': false,
  };

  /// Returns the lines Claude read, with boxes in the image's pixels.
  static Future<List<OcrLine>> recognize(
    Uint8List png, {
    required int width,
    required int height,
    http.Client? client,
  }) async {
    final model = currentModel;
    final body = {
      'model': model,
      'max_tokens': 16000,
      'output_config': {
        'effort': 'low',
        'format': {'type': 'json_schema', 'schema': _schema},
      },
      // Haiku has no server-side fallback.
      if (!model.startsWith('claude-haiku')) 'fallbacks': 'default',
      'messages': [
        {
          'role': 'user',
          'content': [
            {
              'type': 'image',
              'source': {
                'type': 'base64',
                'media_type': 'image/png',
                'data': base64Encode(png),
              },
            },
            {
              'type': 'text',
              'text':
                  'This is a page of notes, $width x $height pixels. '
                  'Transcribe every line of text on it: handwriting, '
                  'printed text and text inside pictures, in reading '
                  'order. Keep the original wording and spelling; do not '
                  'describe drawings. For each line give its text and its '
                  'bounding box as [left, top, right, bottom] in pixels '
                  'of this image. If there is no text, return no lines.',
            },
          ],
        },
      ],
    };

    final httpClient = client ?? http.Client();
    try {
      final response = await httpClient
          .post(
            Uri.parse('https://api.anthropic.com/v1/messages'),
            headers: {
              'content-type': 'application/json',
              'x-api-key': stows.anthropicApiKey.value.trim(),
              'anthropic-version': '2026-10-21',
              if (!model.startsWith('claude-haiku'))
                'anthropic-beta': 'server-side-fallback-2026-07-01',
            },
            body: jsonEncode(body),
          )
          .timeout(const Duration(minutes: 3));
      if (response.statusCode != 200) {
        throw ClaudeOcrException(
          'HTTP ${response.statusCode}: ${response.body}',
        );
      }
      final json = jsonDecode(utf8.decode(response.bodyBytes)) as Map;
      final stopReason = json['stop_reason'];
      if (stopReason == 'refusal') {
        throw const ClaudeOcrException('Claude declined to read the page');
      }
      if (stopReason == 'max_tokens') {
        throw const ClaudeOcrException('The page had too much text');
      }
      final text = [
        for (final block in json['content'] as List? ?? const [])
          if (block is Map && block['type'] == 'text') block['text'] as String,
      ].join();
      final parsed = jsonDecode(text) as Map;
      return [
        for (final line in parsed['lines'] as List? ?? const [])
          if (line is Map)
            if (_lineFromJson(line, width: width, height: height)
                case final OcrLine ocrLine)
              ocrLine,
      ];
    } finally {
      if (client == null) httpClient.close();
    }
  }

  static OcrLine? _lineFromJson(
    Map line, {
    required int width,
    required int height,
  }) {
    final text = (line['text'] as String? ?? '').trim();
    final box = line['box'];
    if (text.isEmpty || box is! List || box.length < 4) return null;
    double coord(int i, int limit) =>
        (box[i] as num).toDouble().clamp(0, limit).toDouble();
    final left = coord(0, width), top = coord(1, height);
    final right = coord(2, width), bottom = coord(3, height);
    return OcrLine(
      text,
      Rect.fromLTRB(
        min(left, right),
        min(top, bottom),
        max(left, right),
        max(top, bottom),
      ),
    );
  }
}

class ClaudeOcrException implements Exception {
  const new(this.message);
  final String message;
  @override
  String toString() => 'ClaudeOcrException: $message';
}

/// Reads the text layer of a PDF page used as a page background.
abstract final class PdfPageTextReader {
  /// The PDF's own text, one entry per line, in page coordinates.
  /// Empty for scanned PDFs, which have no text layer.
  static Future<List<OcrLine>> read(EditorPage page, PdfEditorImage pdf) async {
    final document = await pdf.assetCache.pdfDocumentCache.load(
      pdf.pdfFile?.path ?? 'inline_pdf_${pdf.id}.pdf',
      pdfBytes: pdf.pdfBytes,
    );
    if (pdf.pdfPage >= document.pages.length) return const [];
    final pdfPage = document.pages[pdf.pdfPage];
    final text = await pdfPage.loadStructuredText(ensureLoaded: true);
    if (text.fullText.trim().isEmpty) return const [];

    // Where the PDF page is drawn on the Saber page.
    final pdfSize = Size(pdfPage.width, pdfPage.height);
    final fitted = applyBoxFit(pdf.backgroundFit, pdfSize, page.size);
    final drawn = Alignment.center.inscribe(
      fitted.destination,
      Offset.zero & page.size,
    );
    Rect toPage(Rect pdfRect) => Rect.fromLTRB(
      drawn.left + pdfRect.left / pdfSize.width * drawn.width,
      drawn.top + pdfRect.top / pdfSize.height * drawn.height,
      drawn.left + pdfRect.right / pdfSize.width * drawn.width,
      drawn.top + pdfRect.bottom / pdfSize.height * drawn.height,
    );

    final lines = <OcrLine>[];
    var start = 0;
    final full = text.fullText;
    while (start < full.length) {
      var end = full.indexOf('\n', start);
      if (end < 0) end = full.length;
      final lineText = full.substring(start, end).trim();
      if (lineText.isNotEmpty) {
        Rect? bounds;
        for (var i = start; i < end && i < text.charRects.length; i++) {
          final r = text.charRects[i];
          // PDF coordinates grow upwards from the bottom of the page.
          final rect = Rect.fromLTRB(
            r.left,
            pdfSize.height - r.top,
            r.right,
            pdfSize.height - r.bottom,
          );
          if (rect.width <= 0 && rect.height <= 0) continue;
          bounds = bounds?.expandToInclude(rect) ?? rect;
        }
        if (bounds != null) lines.add(OcrLine(lineText, toPage(bounds)));
      }
      start = end + 1;
    }
    return lines;
  }
}

/// Runs OCR on the pages of a note.
class PageOcrRunner {
  new(this.coreInfo);

  final EditorCoreInfo coreInfo;

  ({bool ink, bool image})? _native;

  /// The engine pages should be recognised with now, given the settings
  /// and what this device offers. A page recognised with another engine
  /// is done again.
  Future<String> preferredEngine() async {
    if (ClaudeOcr.isConfigured) return 'claude:${ClaudeOcr.currentModel}';
    if (!NativeOcr.isSupported) return 'pdf';
    final native = _native = await NativeOcr.availability();
    if (native.ink) return 'device';
    if (native.image) return 'device-noink';
    return 'pdf';
  }

  /// Whether [page] needs recognising with [engine].
  static bool isStale(EditorPage page, String engine) {
    final ocr = page.ocr;
    return ocr == null ||
        ocr.engine != engine ||
        ocr.signature != PageOcr.signatureOf(page);
  }

  /// Recognises the text on page [pageIndex] with [engine].
  Future<PageOcr> run(int pageIndex, String engine) async {
    final page = coreInfo.pages[pageIndex];
    final signature = PageOcr.signatureOf(page);
    final lines = <OcrLine>[];
    // Text boxes are searched directly, so text found inside them is
    // left out.
    final covered = <Rect>[for (final box in page.textBoxes) box.rect];

    void addUncovered(Iterable<OcrLine> found) {
      for (final line in found) {
        if (!PageOcr.isMeaningful(line.text)) continue;
        if (PageOcr.isMostlyCovered(line.rect, covered)) continue;
        lines.add(line);
        covered.add(line.rect);
      }
    }

    final background = page.backgroundImage;
    var pdfHasText = false;
    if (background is PdfEditorImage) {
      try {
        final pdfLines = await PdfPageTextReader.read(page, background);
        pdfHasText = pdfLines.isNotEmpty;
        addUncovered(pdfLines);
      } catch (e, st) {
        _log.warning('Reading PDF text failed', e, st);
      }
    }

    if (engine.startsWith('claude:')) {
      final size = ClaudeOcr.renderSize(page.size);
      final png = await _renderPage(pageIndex, size);
      final found = await ClaudeOcr.recognize(
        png,
        width: size.width.round(),
        height: size.height.round(),
      );
      addUncovered(found.map((line) => _scale(line, size, page.size)));
    } else if (engine == 'device' || engine == 'device-noink') {
      final native = _native ?? await NativeOcr.availability();
      final strokes = page.strokes.where(PageOcr.isTextStroke).toList();
      var inkDone = false;
      if (native.ink && strokes.isNotEmpty) {
        for (final group in PageOcr.groupIntoLines(strokes)) {
          final text = await NativeOcr.recognizeInk(group);
          if (!PageOcr.isMeaningful(text)) continue;
          final rect = PageOcr.boundsOfStrokes(group);
          if (PageOcr.isMostlyCovered(rect, covered)) continue;
          lines.add(OcrLine(text, rect));
          covered.add(rect);
        }
        inkDone = true;
      }

      final needsImageOcr =
          page.images.isNotEmpty ||
          (background != null &&
              !(background is PdfEditorImage && pdfHasText)) ||
          (!inkDone && strokes.isNotEmpty);
      if (native.image && needsImageOcr) {
        final size = _deviceRenderSize(page.size);
        final png = await _renderPage(pageIndex, size);
        final found = await NativeOcr.recognizeImage(png);
        addUncovered(found.map((line) => _scale(line, size, page.size)));
      }
    }

    lines.sort((a, b) {
      final byTop = a.rect.top.compareTo(b.rect.top);
      return byTop != 0 ? byTop : a.rect.left.compareTo(b.rect.left);
    });
    return PageOcr(signature: signature, engine: engine, lines: lines);
  }

  static OcrLine _scale(OcrLine line, Size image, Size page) {
    final sx = page.width / image.width, sy = page.height / image.height;
    return OcrLine(
      line.text,
      Rect.fromLTRB(
        line.rect.left * sx,
        line.rect.top * sy,
        line.rect.right * sx,
        line.rect.bottom * sy,
      ),
    );
  }

  /// About 2000 pixels on the long edge: sharp enough for small print.
  static Size _deviceRenderSize(Size page) {
    final scale = 2000 / max(page.width, page.height);
    return Size(
      (page.width * scale).roundToDouble(),
      (page.height * scale).roundToDouble(),
    );
  }

  Future<Uint8List> _renderPage(int pageIndex, Size size) async {
    final image = await EditorExporter.screenshotPage(
      coreInfo: coreInfo,
      pageIndex: pageIndex,
      rasterizeAllStrokes: true,
      targetSize: size,
      pixelRatio: 1,
    );
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      return bytes!.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  }
}
