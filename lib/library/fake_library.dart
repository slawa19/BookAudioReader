import 'dart:convert';

import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';

import '../book/model.dart';
import 'library.dart';

/// Alternative content for the prototype's shelf, used by the README screenshots
/// (test/readme_screenshots_test.dart). Without it the prototype shows the built-in Russian demo shelf.
class DemoContent {
  const DemoContent({
    required this.entries,
    required this.books,
    required this.positions,
    this.finished = const {},
    this.voicedChapters = const [],
    this.audioBytes = const {},
  });

  /// The shelf; gets the app's "now".
  final List<ShelfEntry> Function(DateTime now) entries;

  /// Books that have a text, by id; the other shelf entries open a placeholder page.
  final Map<String, Book> books;

  /// Reading positions by book id.
  final Map<String, ReadingPosition> positions;

  /// Ids of finished books.
  final Set<String> finished;

  /// (book id, chapter index) pairs narrated in the default voice and model.
  final List<(String, int)> voicedChapters;

  /// Bytes of narration on disk by book id.
  final Map<String, int> audioBytes;
}

/// The prototype's fake shelf: several books, two of them with real text from assets/demo/.
/// Writes nothing to disk and goes nowhere. In the real app `Library` on files replaces it (A§4).
class FakeLibrary extends Library {
  FakeLibrary({DateTime? now, DemoContent? content})
      : _now = now ?? DateTime(2026, 11, 14, 12, 30),
        _content = content {
    if (content == null) {
      _entries.addAll(_demoEntries(_now));
      _positions['kapitanskaya'] = const ReadingPosition(39, 0);
      _positions['dama'] = const ReadingPosition(40, 0);
      _finished.add('dushi');
    } else {
      _entries.addAll(content.entries(_now));
      _positions.addAll(content.positions);
      _finished.addAll(content.finished);
      _books.addAll(content.books);
    }
  }

  final DemoContent? _content;

  final DateTime _now;
  final List<ShelfEntry> _entries = [];
  final List<AddJob> _jobs = [];
  final Map<String, ReadingPosition> _positions = {};
  final Map<String, String?> _bookVoices = {};
  final Map<String, ViewMode> _viewModes = {};
  final Map<String, NarrationSource?> _narrationSources = {};
  final Map<String, Book> _books = {};
  final Map<DateTime, Map<String, UsageTokens>> _usage = {};

  @override
  Map<DateTime, Map<String, UsageTokens>> get usage => Map.unmodifiable({
    for (final month in _usage.entries)
      month.key: Map<String, UsageTokens>.unmodifiable(month.value),
  });

  @override
  Future<void> recordUsage({
    required String modelId,
    required int audioTokens,
    required int inputTokens,
    int outputTokens = 0,
    int cachedInputTokens = 0,
    DateTime? at,
  }) async {
    final local = (at ?? _now).toLocal();
    final month = DateTime(local.year, local.month);
    if (audioTokens < 0 || inputTokens < 0 || outputTokens < 0 || cachedInputTokens < 0) {
      throw ArgumentError('The token count cannot be negative');
    }
    final previous = _usage[month]?[modelId];
    (_usage[month] ??= {})[modelId] = UsageTokens(
      audioTokens: (previous?.audioTokens ?? 0) + audioTokens,
      inputTokens: (previous?.inputTokens ?? 0) + inputTokens,
      outputTokens: (previous?.outputTokens ?? 0) + outputTokens,
      cachedInputTokens: (previous?.cachedInputTokens ?? 0) + cachedInputTokens,
    );
    notifyListeners();
  }

  /// "Empty shelf" for display (prototype only).
  bool demoEmptyShelf = false;

  static const _textAssets = {'kapitanskaya': 'assets/demo/kapitanskaya.json', 'dama': 'assets/demo/dama.json'};

  /// Loads the texts in advance so that opening a book is instant (and tests do not wait for the platform).
  Future<void> preload() async {
    if (_content == null) {
      for (final e in _textAssets.entries) {
        final data = await rootBundle.load(e.value);
        final json = jsonDecode(utf8.decode(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes)));
        _books[e.key] = Book.fromJson(json as Map<String, Object?>);
      }
    }
    for (final entry in _entries) {
      final book = _books[entry.id];
      final pos = _positions[entry.id];
      if (book != null && pos != null) {
        entry.fraction = book.fractionAt(pos.block, pos.offset);
        entry.chapterTitle = chapterLabel(book, book.chapterOf(pos.block));
      }
    }
  }

  @override
  List<ShelfEntry> get shelf {
    if (demoEmptyShelf) return const [];
    final opened = _entries.where((e) => e.opened).toList()..sort((a, b) => b.lastOpened!.compareTo(a.lastOpened!));
    final fresh = _entries.where((e) => !e.opened).toList()..sort((a, b) => b.addedAt.compareTo(a.addedAt));
    return [...opened, ...fresh];
  }

  @override
  List<AddJob> get addJobs => List.unmodifiable(_jobs);

  @override
  void recordFileFailure(String fileName, Object error) {
    _jobs.insert(0, AddJob(fileName: fileName, status: AddJobStatus.failed,
        failure: AddFailure.unreadable, technical: error.toString()));
    notifyListeners();
  }

  @override
  ShelfEntry entry(String bookId) => _entries.firstWhere((e) => e.id == bookId);

  Book? cachedBook(String bookId) => _books[bookId] ?? (_entries.any((e) => e.id == bookId) ? _stub(bookId) : null);

  @override
  Future<Book> loadBook(String bookId) async {
    if (loadDelay > Duration.zero) await Future<void>.delayed(loadDelay);
    return cachedBook(bookId)!;
  }

  /// Book open delay — like reading `book.json` from disk (for the double-tap test).
  Duration loadDelay = Duration.zero;

  @override
  Map<String, Size> imageSizes(String bookId) => const {'steppe': Size(960, 600)};

  @override
  ImageProvider image(String bookId, String imageId) => AssetImage('assets/demo/images/$imageId.png');

  @override
  ReadingPosition? positionOf(String bookId) => _positions[bookId];

  /// In the real library — `state.json` next to the reading position; in the prototype — memory.
  final Map<String, ReadingPosition> _listening = {};

  @override
  ReadingPosition? listeningPositionOf(String bookId) => _listening[bookId];

  @override
  void saveListeningPosition(String bookId, ReadingPosition position) => _listening[bookId] = position;

  /// Finished books (FR-L4) are a separate fact; in the app — in `state.json`.
  final Set<String> _finished = {};

  @override
  bool isFinished(String bookId) => _finished.contains(bookId);

  @override
  void setFinished(String bookId, bool finished) {
    if (_finished.contains(bookId) == finished) return;
    finished ? _finished.add(bookId) : _finished.remove(bookId);
    final e = _entries.where((e) => e.id == bookId).firstOrNull;
    final book = _books[bookId];
    final pos = _positions[bookId];
    if (e != null) {
      if (finished) {
        e.fraction = 1;
      } else if (book != null && pos != null) {
        e.fraction = book.fractionAt(pos.block, pos.offset);
      }
    }
    notifyListeners();
  }

  @override
  void savePosition(String bookId, ReadingPosition position, {double? fraction}) {
    if (_positions[bookId] == position) return;
    _positions[bookId] = position;
    final e = _entries.where((e) => e.id == bookId).firstOrNull;
    final book = _books[bookId];
    if (e != null) {
      final f = fraction ?? book?.fractionAt(position.block, position.offset);
      if (_finished.contains(bookId)) {
        e.fraction = 1;
      } else if (f != null) {
        e.fraction = f;
      }
      if (book != null) e.chapterTitle = chapterLabel(book, book.chapterOf(position.block));
    }
    notifyListeners();
  }

  @override
  void markOpened(String bookId) {
    final e = entry(bookId);
    final last = _entries.map((e) => e.lastOpened).whereType<DateTime>().fold<DateTime>(_now, (a, b) => b.isAfter(a) ? b : a);
    final now = DateTime.now();
    e.lastOpened = now.isAfter(last) ? now : last.add(const Duration(minutes: 1));
    e.fraction ??= 0;
    notifyListeners();
  }

  @override
  String? bookVoice(String bookId) => _bookVoices[bookId];

  @override
  void setBookVoice(String bookId, String? voice) {
    _bookVoices[bookId] = voice;
    notifyListeners();
  }

  @override
  ViewMode bookViewMode(String bookId) => _viewModes[bookId] ?? ViewMode.original;

  @override
  void setBookViewMode(String bookId, ViewMode mode) {
    _viewModes[bookId] = mode;
    notifyListeners();
  }

  @override
  NarrationSource bookNarrationSource(String bookId) =>
      _narrationSources[bookId] ??
      (bookViewMode(bookId) == ViewMode.original ? NarrationSource.original : NarrationSource.translation);

  @override
  void setBookNarrationSource(String bookId, NarrationSource? source) {
    _narrationSources[bookId] = source;
    notifyListeners();
  }

  @override
  Future<void> deleteBook(String bookId) async {
    _entries.removeWhere((e) => e.id == bookId);
    _positions.remove(bookId);
    _listening.remove(bookId);
    _finished.remove(bookId);
    _bookVoices.remove(bookId);
    _viewModes.remove(bookId);
    _narrationSources.remove(bookId);
    notifyListeners();
  }

  @override
  void dismissAddJob(AddJob job) {
    _jobs.remove(job);
    notifyListeners();
  }

  // --- simulated adding (the prototype has no system file picker) ---------------------------------------

  /// Files that the simulated system file picker "selects".
  static const demoFiles = <({String name, String kind})>[
    (name: 'turgenev_zapiski_ohotnika.fb2', kind: 'duplicate'),
    (name: 'pushkin_povesti_belkina.fb2.zip', kind: 'ok'),
    (name: 'scan_2019.pdf', kind: 'unsupported'),
    (name: 'rasskazy.fb2', kind: 'broken'),
    (name: 'bestseller.epub', kind: 'drm'),
  ];

  /// Books produced from the simulated picker's "files" (id — like the first characters of sha256 in the real one,
  /// A§4).
  static final _demoFileBooks = <String, ShelfEntry Function(DateTime addedAt)>{
    'duplicate': (at) => ShelfEntry(
        id: 'zapiski', title: 'Записки охотника', author: 'Иван Тургенев', addedAt: at, bookBytes: 1300 * 1024),
    'ok': (at) => ShelfEntry(
        id: 'belkin', title: 'Повести Белкина', author: 'Александр Пушкин', addedAt: at, bookBytes: 410 * 1024),
  };

  /// Returns the id of an existing book if the file is already on the shelf (FR-L3); otherwise starts adding. The same
  /// file that is already being added is not added a second time. A deleted book is added again.
  String? addDemoFile(String name, String kind) {
    final make = _demoFileBooks[kind];
    if (make != null) {
      final id = make(_now).id;
      if (_entries.any((e) => e.id == id)) return id;
    }
    if (_jobs.any((j) => j.fileName == name && j.status == AddJobStatus.adding)) return null;
    final job = AddJob(fileName: name, status: AddJobStatus.adding);
    _jobs.insert(0, job);
    notifyListeners();
    Future<void>.delayed(const Duration(milliseconds: 2200), () {
      if (!_jobs.contains(job)) return;
      if (make != null) {
        _jobs.remove(job);
        final entry = make(DateTime.now());
        if (!_entries.any((e) => e.id == entry.id)) _entries.add(entry);
      } else {
        _fail(job, kind);
      }
      notifyListeners();
    });
    return null;
  }

  /// Shows an add row in the given state immediately, without waiting (the "Demo states" panel).
  void demoAddJob(String kind) {
    final names = {
      'adding': 'tolstoy_voyna_i_mir.fb2.zip',
      'unsupported': 'scan_2019.pdf',
      'broken': 'rasskazy.fb2',
      'drm': 'bestseller.epub',
    };
    final job = AddJob(fileName: names[kind]!, status: AddJobStatus.adding);
    if (kind != 'adding') _fail(job, kind);
    _jobs.insert(0, job);
    notifyListeners();
  }

  void clearAddJobs() {
    _jobs.clear();
    notifyListeners();
  }

  void _fail(AddJob job, String kind) {
    job.status = AddJobStatus.failed;
    switch (kind) {
      case 'unsupported':
        job.failure = AddFailure.unsupported;
      case 'broken':
        job.failure = AddFailure.unreadable;
        job.technical = 'XML: unexpected end of file, line 1204';
      case 'drm':
        job.failure = AddFailure.protected;
    }
  }

  void setDemoEmptyShelf(bool value) {
    demoEmptyShelf = value;
    notifyListeners();
  }

  Book _stub(String bookId) {
    final e = entry(bookId);
    return _books[bookId] = Book(
      id: bookId,
      title: e.title,
      author: e.author,
      language: 'ru',
      chapters: const [Chapter(title: 'О прототипе', level: 1, firstBlock: 0, blockCount: 3)],
      blocks: [
        Block(index: 0, kind: BlockKind.heading, text: e.title),
        Block(index: 1, kind: BlockKind.paragraph, text: '${e.author}.'),
        const Block(
          index: 2,
          kind: BlockKind.paragraph,
          text: 'Текста этой книги в прототипе нет — она стоит на полке, чтобы полка выглядела как настоящая. '
              'Полный текст есть у «Капитанской дочки» и у сборника «Дама с собачкой. Рассказы».',
        ),
      ],
      notes: const {},
    );
  }

  static List<ShelfEntry> _demoEntries(DateTime now) {
    // [hoursAgo] — when it was opened; `null` — never (the book is "new").
    ShelfEntry e(String id, String title, String author, int? hoursAgo,
            {bool cover = true, double? fraction, int kb = 600, int addedDaysAgo = 60}) =>
        ShelfEntry(
          id: id,
          title: title,
          author: author,
          addedAt: now.subtract(Duration(days: addedDaysAgo)),
          lastOpened: hoursAgo == null ? null : now.subtract(Duration(hours: hoursAgo)),
          cover: cover ? AssetImage('assets/demo/covers/$id.png') : null,
          fraction: fraction,
          bookBytes: kb * 1024,
        );
    return [
      e('kapitanskaya', 'Капитанская дочка', 'Александр Пушкин', 1, kb: 480),
      e('dama', 'Дама с собачкой. Рассказы', 'Антон Чехов', 30, kb: 520),
      e('voyna', 'Война и мир', 'Лев Толстой', null, kb: 5800, addedDaysAgo: 8),
      e('zapiski', 'Записки охотника', 'Иван Тургенев', 260, cover: false, fraction: 0.58, kb: 1300),
      e('geroy', 'Герой нашего времени', 'Михаил Лермонтов', 400, fraction: 0.03, kb: 700),
      e('dushi', 'Мёртвые души', 'Николай Гоголь', 900, fraction: 1, kb: 1900),
    ];
  }
}
