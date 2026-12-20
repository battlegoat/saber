import 'dart:async';

import 'package:animations/animations.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:material_ui/material_ui.dart';
import 'package:saber/components/canvas/_stroke.dart';
import 'package:saber/components/canvas/inner_canvas.dart';
import 'package:saber/components/canvas/invert_widget.dart';
import 'package:saber/components/home/sync_indicator.dart';
import 'package:saber/data/constants.dart';
import 'package:saber/data/extensions/color_extensions.dart';
import 'package:saber/data/file_manager/file_manager.dart';
import 'package:saber/data/file_manager/note_dates.dart';
import 'package:saber/data/file_manager/pinned_notes.dart';
import 'package:saber/data/is_this_a_test.dart';
import 'package:saber/data/prefs.dart';
import 'package:saber/data/routes.dart';
import 'package:saber/i18n/strings.g.dart';
import 'package:saber/pages/editor/editor.dart';

class PreviewCard extends StatefulWidget {
  new({
    required this.filePath,
    required this.toggleSelection,
    required this.selected,
    required this.isAnythingSelected,
  }) : super(key: ValueKey('PreviewCard$filePath'));

  final String filePath;
  final bool selected;
  final bool isAnythingSelected;
  final void Function(String, bool) toggleSelection;

  @override
  State<PreviewCard> createState() => _PreviewCardState();
}

class _PreviewCardState extends State<PreviewCard> {
  final expanded = ValueNotifier(false);
  final thumbnail = _ThumbnailState();

  @override
  void initState() {
    fileWriteSubscription = FileManager.fileWriteStream.stream.listen(
      fileWriteListener,
    );

    expanded.value = widget.selected;
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    final imageFile = FileManager.getFile(
      '${widget.filePath}${Editor.extension}.p',
    );
    if (isThisATest) {
      // Avoid FileImages in tests
      thumbnail.image = imageFile.existsSync()
          ? MemoryImage(imageFile.readAsBytesSync())
          : null;
    } else {
      thumbnail.image = FileImage(imageFile);
    }
  }

  StreamSubscription? fileWriteSubscription;
  void fileWriteListener(FileOperation event) {
    if (event.filePath != widget.filePath) return;
    if (event.type == .delete) {
      thumbnail.image = null;
    } else if (event.type == .write) {
      thumbnail.image?.evict();
      thumbnail.markAsChanged();
    } else {
      throw Exception('Unknown file operation type: ${event.type}');
    }
  }

  void _toggleCardSelection() {
    expanded.value = !expanded.value;
    widget.toggleSelection(widget.filePath, expanded.value);
  }

  @override
  void didUpdateWidget(covariant PreviewCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // E.g. unselected after being pinned.
    expanded.value = widget.selected;
  }

  Timer? _refreshThumbnailTimer;
  void _refreshThumbnailAfterDelay() {
    _refreshThumbnailTimer?.cancel();
    _refreshThumbnailTimer = Timer(const Duration(milliseconds: 500), () {
      thumbnail.image?.evict();
      thumbnail.markAsChanged();
    });
  }

  /// The rows layout: a small thumbnail, with the name, dates and size
  /// beside it.
  Widget _buildRow(BuildContext context, {required bool invert}) {
    final colorScheme = ColorScheme.of(context);
    return ValueListenableBuilder(
      valueListenable: expanded,
      builder: (context, expanded, child) => ColoredBox(
        color: expanded
            ? colorScheme.primary.withValues(alpha: 0.1)
            : Colors.transparent,
        child: child,
      ),
      child: Padding(
        padding: const .all(8),
        child: Row(
          spacing: 12,
          children: [
            SizedBox(
              width: 60,
              height: 76,
              child: Stack(
                fit: .expand,
                children: [
                  ClipRRect(
                    borderRadius: .circular(kSaberCardRadius / 2),
                    child: InvertWidget(
                      invert: invert,
                      child: ColoredBox(
                        color: InnerCanvas.defaultBackgroundColor,
                        child: ListenableBuilder(
                          listenable: thumbnail,
                          builder: (context, _) => thumbnail.doesImageExist
                              ? Image(
                                  key: ValueKey(thumbnail.updateCount),
                                  image: thumbnail.image!,
                                  alignment: .topCenter,
                                  fit: .cover,
                                )
                              : const SizedBox.shrink(),
                        ),
                      ),
                    ),
                  ),
                  _PinIndicator(filePath: widget.filePath),
                  SyncIndicator(filePath: widget.filePath),
                ],
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: .start,
                mainAxisSize: .min,
                spacing: 4,
                children: [
                  Text(
                    widget.filePath.substring(
                      widget.filePath.lastIndexOf('/') + 1,
                    ),
                    maxLines: 1,
                    overflow: .ellipsis,
                    style: TextTheme.of(context).titleMedium,
                  ),
                  NoteDatesInfo(filePath: widget.filePath, horizontal: true),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final transitionDuration = Duration(
      milliseconds: disableAnimations ? 0 : 300,
    );
    final invert = theme.brightness == .dark && stows.editorAutoInvert.value;

    final borderWidth = MediaQuery.highContrastOf(context)
        ? kSaberBorderWidthAccessible
        : kSaberBorderWidthInaccessible;

    final Widget card = MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.isAnythingSelected ? _toggleCardSelection : null,
        onSecondaryTap: _toggleCardSelection,
        onLongPress: _toggleCardSelection,
        child: stows.homeLayout.value == .rows
            ? _buildRow(context, invert: invert)
            : Column(
                mainAxisSize: stows.homeLayout.value.fillVertical ? .max : .min,
                children: [
                  Flexible(
                    fit: stows.homeLayout.value.fillVertical ? .tight : .loose,
                    child: Stack(
                      children: [
                        Positioned.fill(
                          top: kSaberCardRadius,
                          left: borderWidth,
                          right: borderWidth,
                          child: ColoredBox(
                            color: InnerCanvas.defaultBackgroundColor
                                .withInversion(invert),
                          ),
                        ),
                        ListenableBuilder(
                          listenable: thumbnail,
                          builder: (context, _) => AnimatedSwitcher(
                            duration: const Duration(milliseconds: 300),
                            child: ConstrainedBox(
                              key: ValueKey(thumbnail.updateCount),
                              constraints: const BoxConstraints(
                                minWidth: double.infinity,
                                minHeight: 100,
                              ),
                              child: Padding(
                                padding: EdgeInsets.only(
                                  top: borderWidth,
                                  left: borderWidth,
                                  right: borderWidth,
                                ),
                                child: ClipRRect(
                                  borderRadius: .only(
                                    topLeft: .circular(
                                      kSaberCardRadius - borderWidth,
                                    ),
                                    topRight: .circular(
                                      kSaberCardRadius - borderWidth,
                                    ),
                                  ),
                                  child: InvertWidget(
                                    invert: invert,
                                    child: thumbnail.doesImageExist
                                        ? Image(
                                            image: thumbnail.image!,
                                            alignment: .topCenter,
                                            fit: .cover,
                                          )
                                        : const _FallbackThumbnail(),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        Positioned.fill(
                          left: -1,
                          top: -1,
                          right: -1,
                          bottom: -1,
                          child: ValueListenableBuilder(
                            valueListenable: expanded,
                            builder: (context, expanded, child) =>
                                AnimatedOpacity(
                                  opacity: expanded ? 1 : 0,
                                  duration: const Duration(milliseconds: 200),
                                  child: IgnorePointer(
                                    ignoring: !expanded,
                                    child: child!,
                                  ),
                                ),
                            child: GestureDetector(
                              onTap: _toggleCardSelection,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: .topCenter,
                                    end: .bottomCenter,
                                    colors: [
                                      colorScheme.surface.withValues(
                                        alpha: 0.2,
                                      ),
                                      colorScheme.surface.withValues(
                                        alpha: 0.8,
                                      ),
                                      colorScheme.surface.withValues(alpha: 1),
                                    ],
                                  ),
                                ),
                                child: ColoredBox(
                                  color: colorScheme.primary.withValues(
                                    alpha: 0.05,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        // When selected (long press or right click): its dates.
                        Positioned(
                          left: 8,
                          right: 8,
                          bottom: 8,
                          child: ValueListenableBuilder(
                            valueListenable: expanded,
                            builder: (context, expanded, _) => expanded
                                ? IgnorePointer(
                                    child: NoteDatesInfo(
                                      filePath: widget.filePath,
                                    ),
                                  )
                                : const SizedBox.shrink(),
                          ),
                        ),
                        _PinIndicator(filePath: widget.filePath),
                        SyncIndicator(filePath: widget.filePath),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const .all(8),
                    child: Text(
                      widget.filePath.substring(
                        widget.filePath.lastIndexOf('/') + 1,
                      ),
                      maxLines: 2,
                      overflow: .ellipsis,
                    ),
                  ),
                ],
              ),
      ),
    );

    return ValueListenableBuilder(
      valueListenable: expanded,
      builder: (context, expanded, _) {
        return OpenContainer(
          clipBehavior: Clip.none,
          closedColor: colorScheme.surface,
          closedShape: RoundedRectangleBorder(
            side: BorderSide(
              color: expanded
                  ? colorScheme.primary
                  : colorScheme.onSurface.withValues(alpha: 0.12),
              width: borderWidth,
            ),
            borderRadius: const .all(.circular(kSaberCardRadius)),
          ),
          closedElevation: 0,
          closedBuilder: (context, action) => card,
          openColor: colorScheme.surface,
          openBuilder: (context, action) => Editor(path: widget.filePath),
          transitionDuration: transitionDuration,
          routeSettings: RouteSettings(
            name: RoutePaths.editFilePath(widget.filePath),
          ),
          onClosed: (_) => _refreshThumbnailAfterDelay(),
        );
      },
    );
  }

  @override
  void dispose() {
    _refreshThumbnailTimer?.cancel();
    fileWriteSubscription?.cancel();
    super.dispose();
  }
}

class const _FallbackThumbnail() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: InnerCanvas.defaultBackgroundColor,
      child: Center(
        child: Text(
          t.home.noPreviewAvailable,
          style: TextTheme.of(context).bodyMedium?.copyWith(
            color: Stroke.defaultColor.withValues(alpha: 0.7),
            fontStyle: FontStyle.italic,
          ),
          textAlign: .center,
        ),
      ),
    );
  }
}

class _ThumbnailState extends ChangeNotifier {
  var updateCount = 0;
  ImageProvider? _image;

  void markAsChanged() {
    ++updateCount;
    notifyListeners();
  }

  ImageProvider? get image => _image;
  set image(ImageProvider? image) {
    _image = image;
    markAsChanged();
  }

  bool get doesImageExist => switch (image) {
    (final FileImage fileImage) => fileImage.file.existsSync(),
    null => false,
    _ => true,
  };
}

/// Shows that a note is pinned, in a corner of its thumbnail.
class const _PinIndicator({required final String filePath})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final colorScheme = ColorScheme.of(context);
    return Positioned(
      top: 4,
      left: 4,
      child: IgnorePointer(
        child: ValueListenableBuilder(
          valueListenable: stows.pinnedNotes,
          builder: (context, _, _) => !PinnedNotes.isPinned(filePath)
              ? const SizedBox.shrink()
              : DecoratedBox(
                  decoration: BoxDecoration(
                    color: colorScheme.primaryContainer,
                    shape: .circle,
                  ),
                  child: Padding(
                    padding: const .all(4),
                    child: Icon(
                      Icons.push_pin,
                      size: 16,
                      color: colorScheme.onPrimaryContainer,
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}

/// When the note at [filePath] was made and last changed, its size and its
/// number of pages.
class NoteDatesInfo extends StatefulWidget {
  const new({super.key, required this.filePath, this.horizontal = false});

  /// Without the extension.
  final String filePath;

  /// On two lines (the dates, then the rest), rather than one under another.
  final bool horizontal;

  @override
  State<NoteDatesInfo> createState() => _NoteDatesInfoState();
}

class _NoteDatesInfoState extends State<NoteDatesInfo> {
  ({DateTime? created, DateTime? updated, int size, int? pages})? _dates;
  StreamSubscription<FileOperation>? _writes;
  Timer? _reloadTimer;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    _writes = FileManager.fileWriteStream.stream.listen((event) {
      if (event.filePath != widget.filePath || event.type != .write) return;
      // Its pictures and thumbnail are written just after the note.
      _reloadTimer?.cancel();
      _reloadTimer = Timer(
        const Duration(milliseconds: 500),
        () => unawaited(_load()),
      );
    });
  }

  Future<void> _load() async {
    final dates = await NoteDates.of(widget.filePath);
    if (mounted) setState(() => _dates = dates);
  }

  @override
  void dispose() {
    _writes?.cancel();
    _reloadTimer?.cancel();
    super.dispose();
  }

  String _format(BuildContext context, DateTime? date) {
    if (date == null) return t.home.noteDates.unknown;
    final locale = Localizations.localeOf(context).toLanguageTag();
    try {
      return DateFormat.yMMMd(locale).add_jm().format(date.toLocal());
    } catch (_) {
      // That language's date formats aren't loaded.
      return DateFormat.yMMMd().add_jm().format(date.toLocal());
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dates = _dates;
    if (dates == null) {
      // Keep a row's height while its note is read.
      return widget.horizontal
          ? Text('\n', style: theme.textTheme.bodySmall)
          : const SizedBox.shrink();
    }
    final dateTexts = [
      Text(t.home.noteDates.created(date: _format(context, dates.created))),
      Text(t.home.noteDates.updated(date: _format(context, dates.updated))),
    ];
    final sizeTexts = [
      Text(t.home.noteDates.size(size: NoteDates.formatSize(dates.size))),
      if (dates.pages case final pages?) Text(t.home.noteDates.pages(n: pages)),
    ];
    return DefaultTextStyle(
      style: theme.textTheme.bodySmall!.copyWith(
        color: widget.horizontal
            ? theme.colorScheme.onSurfaceVariant
            : theme.colorScheme.onSurface,
      ),
      child: widget.horizontal
          ? Column(
              crossAxisAlignment: .start,
              mainAxisSize: .min,
              children: [
                for (final line in [dateTexts, sizeTexts])
                  // Shrunk to stay on one line on a narrow screen.
                  FittedBox(
                    fit: .scaleDown,
                    alignment: .centerLeft,
                    child: Row(mainAxisSize: .min, spacing: 16, children: line),
                  ),
              ],
            )
          : Column(
              crossAxisAlignment: .start,
              mainAxisSize: .min,
              children: [...dateTexts, ...sizeTexts],
            ),
    );
  }
}
