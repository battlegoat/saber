import 'dart:async';

import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:saber/data/routes.dart';
import 'package:saber/data/search/note_search.dart';
import 'package:saber/i18n/strings.g.dart';

/// Opens [SearchNotesPage].
class const SearchNotesButton({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return IconButton(
      padding: const .all(4),
      constraints: const BoxConstraints(
        minWidth: kMinInteractiveDimension,
        minHeight: kMinInteractiveDimension,
      ),
      tooltip: t.home.searchNotes.tooltip,
      icon: const Icon(Icons.search),
      onPressed: () => Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => const SearchNotesPage())),
    );
  }
}

/// Searches the text in every note: names, text boxes and text found by
/// OCR (handwriting, PDFs, pictures).
class const SearchNotesPage({super.key}) extends StatefulWidget {
  /// How many matches to list under each note before "N more".
  static const hitsPerNote = 3;

  @override
  State<SearchNotesPage> createState() => _SearchNotesPageState();
}

class _SearchNotesPageState extends State<SearchNotesPage> {
  final _controller = TextEditingController();
  StreamSubscription<List<NoteText>>? _loading;
  List<NoteText> _notes = const [];
  var _total = 0;
  var _loaded = false;
  List<NoteSearchResult> _results = const [];

  var _includeArchive = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _setIncludeArchive(bool include) {
    setState(() {
      _includeArchive = include;
      _loaded = false;
    });
    _load();
  }

  void _load() {
    _loading?.cancel();
    _loading =
        NoteSearch.loadAll(
          includeArchive: _includeArchive,
          onTotal: (total) {
            if (mounted) setState(() => _total = total);
          },
        ).listen(
          (notes) {
            if (!mounted) return;
            setState(() {
              _notes = notes;
              _results = NoteSearch.search(notes, _controller.text);
            });
          },
          onDone: () {
            if (mounted) setState(() => _loaded = true);
          },
        );
  }

  @override
  void dispose() {
    _loading?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String query) {
    setState(() => _results = NoteSearch.search(_notes, query));
  }

  void _open(NoteSearchResult result, {NoteSearchHit? hit}) {
    hit ??= result.hits.firstOrNull;
    final query = _controller.text.trim();
    context.push(
      RoutePaths.editFilePath(
        result.note.filePath,
        search: hit == null ? null : query,
        page: hit?.pageIndex,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final query = _controller.text.trim();
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: _controller,
          autofocus: true,
          decoration: InputDecoration(
            border: InputBorder.none,
            hintText: t.home.searchNotes.hint,
          ),
          textInputAction: TextInputAction.search,
          onChanged: _onChanged,
        ),
        actions: [
          if (query.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.clear),
              onPressed: () {
                _controller.clear();
                _onChanged('');
              },
            ),
        ],
        bottom: PreferredSize(
          preferredSize: Size.fromHeight(_loaded ? 48 : 72),
          child: Column(
            children: [
              SizedBox(
                height: 48,
                child: CheckboxListTile(
                  dense: true,
                  controlAffinity: .leading,
                  title: Text(t.home.searchNotes.includeArchive),
                  value: _includeArchive,
                  onChanged: (value) => _setIncludeArchive(value!),
                ),
              ),
              if (!_loaded) ...[
                Text(
                  t.home.searchNotes.reading(
                    done: _notes.length,
                    total: _total,
                  ),
                  style: TextTheme.of(context).bodySmall,
                ),
                LinearProgressIndicator(
                  value: _total == 0 ? null : _notes.length / _total,
                ),
              ],
            ],
          ),
        ),
      ),
      body: query.isEmpty
          ? const SizedBox.shrink()
          : _results.isEmpty
          ? Center(child: Text(_loaded ? t.home.searchNotes.noResults : ''))
          : ListView.builder(
              itemCount: _results.length,
              itemBuilder: (context, i) =>
                  _ResultTile(result: _results[i], onOpen: _open),
            ),
    );
  }
}

class _ResultTile extends StatelessWidget {
  const new({required this.result, required this.onOpen});

  final NoteSearchResult result;
  final void Function(NoteSearchResult result, {NoteSearchHit? hit}) onOpen;

  @override
  Widget build(BuildContext context) {
    final colorScheme = ColorScheme.of(context);
    final hits = result.hits.take(SearchNotesPage.hitsPerNote).toList();
    final more = result.hits.length - hits.length;
    final name = result.note.name;
    final nameMatch = result.nameMatch;
    return Card(
      margin: const .symmetric(horizontal: 12, vertical: 6),
      clipBehavior: .antiAlias,
      child: Column(
        crossAxisAlignment: .stretch,
        children: [
          ListTile(
            leading: const Icon(Icons.description_outlined),
            title: nameMatch == null
                ? Text(name)
                : _highlighted(context, name, nameMatch.$1, nameMatch.$2),
            subtitle: Text(
              _folder(result.note.filePath),
              style: TextStyle(color: colorScheme.onSurfaceVariant),
            ),
            onTap: () => onOpen(result),
          ),
          for (final hit in hits)
            InkWell(
              onTap: () => onOpen(result, hit: hit),
              child: Padding(
                padding: const .fromLTRB(72, 4, 16, 8),
                child: Row(
                  crossAxisAlignment: .start,
                  children: [
                    SizedBox(
                      width: 64,
                      child: Text(
                        t.home.searchNotes.page(number: hit.pageIndex + 1),
                        style: TextStyle(color: colorScheme.onSurfaceVariant),
                      ),
                    ),
                    Expanded(child: _snippet(context, hit)),
                  ],
                ),
              ),
            ),
          if (more > 0)
            Padding(
              padding: const .fromLTRB(72, 0, 16, 12),
              child: Text(
                t.home.searchNotes.moreMatches(count: more),
                style: TextStyle(color: colorScheme.onSurfaceVariant),
              ),
            ),
          if (hits.isEmpty) const SizedBox(height: 4),
        ],
      ),
    );
  }

  static String _folder(String filePath) {
    final slash = filePath.lastIndexOf('/');
    return slash <= 0 ? '/' : filePath.substring(0, slash);
  }

  /// The hit's line, cut down to the part around the match.
  static Widget _snippet(BuildContext context, NoteSearchHit hit) {
    const before = 40, after = 80;
    var text = hit.text, start = hit.start, end = hit.end;
    if (start > before) {
      final cut = start - before;
      text = '…${text.substring(cut)}';
      start -= cut - 1;
      end -= cut - 1;
    }
    if (text.length > end + after) text = '${text.substring(0, end + after)}…';
    return _highlighted(context, text, start, end, maxLines: 2);
  }

  static Widget _highlighted(
    BuildContext context,
    String text,
    int start,
    int end, {
    int? maxLines,
  }) {
    final colorScheme = ColorScheme.of(context);
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: text.substring(0, start)),
          TextSpan(
            text: text.substring(start, end),
            style: TextStyle(
              fontWeight: FontWeight.bold,
              backgroundColor: colorScheme.primaryContainer,
              color: colorScheme.onPrimaryContainer,
            ),
          ),
          TextSpan(text: text.substring(end)),
        ],
      ),
      maxLines: maxLines,
      overflow: maxLines == null ? null : TextOverflow.ellipsis,
    );
  }
}
