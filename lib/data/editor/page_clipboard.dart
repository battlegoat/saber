import 'package:flutter/foundation.dart';
import 'package:saber/components/canvas/_asset_cache.dart';
import 'package:saber/data/editor/editor_core_info.dart';
import 'package:saber/data/editor/page.dart';

/// A page cut from a notebook, with its own copy of its pictures and PDF,
/// so it can be pasted into any notebook (even after the one it came from
/// has saved without it).
class ClippedPage {
  const new(this.json, this.assets);

  /// The page as saved ([EditorPage.toJson]).
  final Map<String, dynamic> json;

  /// The bytes of each asset [json] refers to, by index.
  final List<Uint8List> assets;
}

/// Pages cut from the page list, for pasting into this or another notebook
/// while Saber is open.
abstract class PageClipboard {
  /// The cut page, if any. The page list listens to it.
  static final clipped = ValueNotifier<ClippedPage?>(null);

  static bool get hasPage => clipped.value != null;

  /// Copies [page] to the clipboard. Its assets are read now, before the
  /// notebook it's from can save without them.
  static Future<void> cut(EditorPage page) async {
    final assets = OrderedAssetCache();
    final json = page.toJson(assets);
    final bytes = <Uint8List>[
      for (var i = 0; i < assets.length; ++i)
        Uint8List.fromList(await assets.getBytes(i)),
    ];
    clipped.value = ClippedPage(json, bytes);
  }

  /// A new copy of the cut page for [coreInfo] (the clipboard keeps it, so
  /// it can be pasted again), or null if nothing has been cut.
  static EditorPage? paste(EditorCoreInfo coreInfo) {
    final clip = clipped.value;
    if (clip == null) return null;
    final page = EditorPage.fromJson(
      clip.json,
      inlineAssets: clip.assets,
      readOnly: false,
      fileVersion: EditorCoreInfo.sbnVersion,
      sbnPath: coreInfo.filePath,
      assetCache: coreInfo.assetCache,
    );
    for (final image in page.images) {
      image.id = coreInfo.nextImageId++;
    }
    page.backgroundImage?.id = coreInfo.nextImageId++;
    return page;
  }
}
