import 'dart:io';

import 'package:flutter_quill/flutter_quill.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/i18n/strings.g.dart';

/// Lets the user pick the font and size of the selected text in a
/// text box (or of the text about to be typed, if nothing is selected).
class TextFontPanel extends StatefulWidget {
  const new({super.key, required this.controller, this.vertical = false});

  final QuillController controller;

  /// Whether the toolbar runs down the side of the screen,
  /// so the panel should be narrow.
  final bool vertical;

  /// Fonts bundled with Saber, so they look the same on every device.
  /// The first is Saber's default handwriting font.
  static const bundledFonts = [
    'Neucha',
    'AtkinsonHyperlegibleNext',
    'Dekko',
    'FiraMono',
  ];

  /// Fonts installed on desktop computers. On a device without one,
  /// the text shows in the default font.
  static const desktopFonts = [
    'Arial',
    'Times New Roman',
    'Georgia',
    'Courier New',
    'Comic Sans MS',
  ];

  static List<String> get fonts => [
    ...bundledFonts,
    if (Platform.isWindows || Platform.isMacOS || Platform.isLinux)
      ...desktopFonts,
  ];

  static String fontLabel(String font) => switch (font) {
    'AtkinsonHyperlegibleNext' => 'Atkinson Hyperlegible',
    'FiraMono' => 'Fira Mono',
    _ => font,
  };

  static const sizes = [14, 18, 22, 28, 36, 48, 64, 96];
  static const minSize = 8.0;
  static const maxSize = 120.0;

  /// The size text has without a size of its own, on the default
  /// line height. Only used to place the slider.
  static const nominalDefaultSize = 28.0;

  @override
  State<TextFontPanel> createState() => _TextFontPanelState();
}

class _TextFontPanelState extends State<TextFontPanel> {
  /// The slider must not take focus from the text box.
  final _sliderFocusNode = FocusNode(
    debugLabel: 'Font size slider',
    canRequestFocus: false,
    skipTraversal: true,
  );

  /// The slider's value while it is being dragged.
  double? _draggingSize;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChange);
  }

  @override
  void didUpdateWidget(covariant TextFontPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onChange);
      widget.controller.addListener(_onChange);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChange);
    _sliderFocusNode.dispose();
    super.dispose();
  }

  void _onChange() {
    if (mounted) setState(() {});
  }

  String? get _currentFont =>
      widget.controller
              .getSelectionStyle()
              .attributes[Attribute.font.key]
              ?.value
          as String?;

  double? get _currentSize {
    final value = widget.controller
        .getSelectionStyle()
        .attributes[Attribute.size.key]
        ?.value;
    return switch (value) {
      final num n => n.toDouble(),
      final String s => double.tryParse(s),
      _ => null,
    };
  }

  void _setFont(String? font) {
    widget.controller.formatSelection(
      font == null || font == TextFontPanel.bundledFonts.first
          ? Attribute.clone(Attribute.font, null)
          : Attribute.fromKeyValue(Attribute.font.key, font),
    );
  }

  void _setSize(double? size) {
    widget.controller.formatSelection(
      size == null
          ? Attribute.clone(Attribute.size, null)
          : Attribute.fromKeyValue(Attribute.size.key, size.round().toString()),
    );
  }

  static String _formatSize(double size) => size.round().toString();

  @override
  Widget build(BuildContext context) {
    final textTheme = TextTheme.of(context);
    final currentFont = _currentFont ?? TextFontPanel.bundledFonts.first;
    final currentSize = _currentSize;
    final sliderSize =
        (_draggingSize ?? currentSize ?? TextFontPanel.nominalDefaultSize)
            .clamp(TextFontPanel.minSize, TextFontPanel.maxSize)
            .toDouble();

    Widget heading(String text) => Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 4),
      child: Text(text, style: textTheme.labelLarge),
    );

    return ConstrainedBox(
      // Leave room for the page on small screens; the panel scrolls.
      constraints: BoxConstraints(
        maxWidth: widget.vertical ? 260 : double.infinity,
        maxHeight: widget.vertical
            ? double.infinity
            : MediaQuery.sizeOf(context).height * 0.3,
      ),
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              heading(t.editor.fontPanel.font),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final font in TextFontPanel.fonts)
                    ChoiceChip(
                      label: Text(
                        font == TextFontPanel.bundledFonts.first
                            ? t.editor.fontPanel.defaultFont(
                                font: TextFontPanel.fontLabel(font),
                              )
                            : TextFontPanel.fontLabel(font),
                        style: TextStyle(fontFamily: font, fontSize: 16),
                      ),
                      selected: currentFont == font,
                      onSelected: (_) => _setFont(font),
                    ),
                ],
              ),
              heading(
                t.editor.fontPanel.size(
                  size: currentSize == null
                      ? t.editor.fontPanel.defaultSize
                      : _formatSize(currentSize),
                ),
              ),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  ChoiceChip(
                    label: Text(t.editor.fontPanel.defaultSize),
                    selected: currentSize == null,
                    onSelected: (_) => _setSize(null),
                  ),
                  for (final size in TextFontPanel.sizes)
                    ChoiceChip(
                      label: Text('$size'),
                      selected: currentSize?.round() == size,
                      onSelected: (_) => _setSize(size.toDouble()),
                    ),
                ],
              ),
              Slider(
                focusNode: _sliderFocusNode,
                min: TextFontPanel.minSize,
                max: TextFontPanel.maxSize,
                value: sliderSize,
                label: _formatSize(sliderSize),
                divisions: (TextFontPanel.maxSize - TextFontPanel.minSize)
                    .round(),
                onChanged: (value) => setState(() => _draggingSize = value),
                onChangeEnd: (value) {
                  _draggingSize = null;
                  _setSize(value);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
