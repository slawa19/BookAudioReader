import 'dart:convert';
import 'dart:io';

import 'package:audiobook_reader/app/app.dart';
import 'package:audiobook_reader/book/model.dart';
import 'package:audiobook_reader/library/fake_library.dart';
import 'package:audiobook_reader/library/library.dart';
import 'package:audiobook_reader/translation/engine.dart';
import 'package:audiobook_reader/translation/fake_engine.dart';
import 'package:audiobook_reader/translation/memory.dart';
import 'package:audiobook_reader/translation/recap.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'flows.dart';
import 'harness.dart';

/// The English demo shelf for the README screenshots (test/readme_screenshots_test.dart): one book with a real
/// public-domain text (test/fixtures/screenshots_en/, see SOURCES.txt there) and five more with metadata only.
/// The covers are the text-free abstract ones from assets/demo/covers/ (drawn by scripts/prototype-texts.py).
const englishBookId = 'alice';

DemoContent englishDemoContent() {
  final json = jsonDecode(File('test/fixtures/screenshots_en/alice.json').readAsStringSync());
  final book = Book.fromJson(json as Map<String, Object?>);
  return DemoContent(
    entries: _entries,
    books: {englishBookId: book},
    positions: {englishBookId: const ReadingPosition(40, 0)},
    finished: {'moby'},
    // Chapters I and II are narrated in the default voice and model.
    voicedChapters: [(englishBookId, 0), (englishBookId, 1)],
    audioBytes: {englishBookId: 96 * 1024 * 1024, 'pride': 274 * 1024 * 1024, 'sawyer': 38 * 1024 * 1024},
  );
}

List<ShelfEntry> _entries(DateTime now) {
  // [hoursAgo] — when it was opened; `null` — never (the book is "new").
  ShelfEntry e(String id, String title, String author, int? hoursAgo,
          {String? cover, double? fraction, int kb = 600, int addedDaysAgo = 60}) =>
      ShelfEntry(
        id: id,
        title: title,
        author: author,
        addedAt: now.subtract(Duration(days: addedDaysAgo)),
        lastOpened: hoursAgo == null ? null : now.subtract(Duration(hours: hoursAgo)),
        cover: cover == null ? null : AssetImage('assets/demo/covers/$cover.png'),
        fraction: fraction,
        bookBytes: kb * 1024,
      );
  return [
    e(englishBookId, 'Alice’s Adventures in Wonderland', 'Lewis Carroll', 1, cover: 'kapitanskaya', kb: 150),
    e('pride', 'Pride and Prejudice', 'Jane Austen', 30, cover: 'dama', fraction: 0.13, kb: 710),
    e('sawyer', 'The Adventures of Tom Sawyer', 'Mark Twain', null, cover: 'voyna', kb: 420, addedDaysAgo: 8),
    e('expectations', 'Great Expectations', 'Charles Dickens', 260, fraction: 0.58, kb: 1100),
    e('wuthering', 'Wuthering Heights', 'Emily Brontë', 400, cover: 'geroy', fraction: 0.03, kb: 640),
    e('moby', 'Moby-Dick', 'Herman Melville', 900, cover: 'dushi', fraction: 1, kb: 1300),
  ];
}

/// Target language of the translation, bilingual and recap screenshots.
const demoTranslationLanguage = 'de';

/// German text for the first translation window of chapter I (blocks 0-7), written for this project; the original text
/// is public domain. Keyed by block index. `<i>` marks the same emphasis the English blocks carry.
const demoAliceGerman = <int, String>{
  0: 'Kapitel I\nHinunter in den Kaninchenbau',
  1: 'Alice wurde es allmählich leid, neben ihrer Schwester auf der Bank zu sitzen und nichts zu tun zu haben: '
      'ein- oder zweimal hatte sie einen Blick in das Buch geworfen, in dem ihre Schwester las, aber es hatte weder '
      'Bilder noch Gespräche, „und was nützt ein Buch“, dachte Alice, „ohne Bilder und Gespräche?“',
  2: 'Sie überlegte also bei sich (so gut sie das konnte, denn der heiße Tag machte sie schläfrig und dumm), ob das '
      'Vergnügen, eine Gänseblümchenkette zu flechten, wohl die Mühe wert wäre, aufzustehen und die Blümchen zu '
      'pflücken, als plötzlich ein Weißes Kaninchen mit rosa Augen dicht an ihr vorbeilief.',
  3: 'Daran war nichts <i>so</i> Merkwürdiges; auch fand Alice es nicht <i>sehr</i> ungewöhnlich, das Kaninchen vor '
      'sich hin sagen zu hören: „O weh! O weh! Ich werde zu spät kommen!“ (als sie später darüber nachdachte, fiel ihr '
      'ein, dass sie sich darüber hätte wundern müssen, aber in dem Augenblick erschien ihr alles ganz natürlich); doch '
      'als das Kaninchen tatsächlich eine Uhr aus seiner Westentasche zog, darauf blickte und dann weiterhastete, '
      'sprang Alice auf, denn ihr schoss durch den Kopf, dass sie <i>noch nie ein Kaninchen mit einer Westentasche</i> '
      'gesehen hatte, geschweige denn eines, das eine Uhr daraus hervorholte, und vor Neugier brennend rannte sie ihm '
      'über die Wiese nach und kam gerade noch rechtzeitig, um es in einen großen Kaninchenbau unter der Hecke '
      'springen zu sehen.',
  4: 'Im nächsten Augenblick sprang Alice hinterher, ohne auch nur einmal zu bedenken, wie um alles in der Welt sie '
      'wieder herauskommen sollte.',
  5: 'Der Kaninchenbau führte zunächst wie ein Tunnel geradeaus und fiel dann plötzlich ab, so plötzlich, dass Alice '
      'nicht einmal Zeit hatte, daran zu denken, sich festzuhalten, bevor sie schon in einen sehr tiefen Brunnenschacht '
      'hinabfiel.',
  6: 'Entweder war der Schacht sehr tief, oder sie fiel sehr langsam, denn sie hatte beim Hinabsinken reichlich Zeit, '
      'sich umzusehen und sich zu fragen, was als Nächstes geschehen würde. Zuerst versuchte sie, nach unten zu '
      'spähen und zu erkennen, worauf sie zufiel, aber es war zu dunkel, um etwas zu sehen; dann betrachtete sie die '
      'Wände des Schachts und bemerkte, dass sie voller Schränke und Bücherregale waren; hier und da sah sie '
      'Landkarten und Bilder an Haken hängen. Im Vorbeifallen nahm sie von einem der Regale ein Glas herunter; es '
      'trug das Etikett „ORANGENMARMELADE“, aber zu ihrer großen Enttäuschung war es leer: sie mochte das Glas nicht '
      'fallen lassen, aus Angst, jemanden da unten zu erschlagen, und so schaffte sie es, es im Vorbeifallen in einen '
      'der Schränke zu stellen.',
  7: '„Na so was!“, dachte Alice bei sich, „nach einem solchen Sturz ist es mir nicht mehr der Rede wert, eine Treppe '
      'hinunterzupurzeln! Wie tapfer sie mich daheim alle finden werden! Ich würde kein Wort darüber verlieren, '
      'selbst wenn ich vom Dach des Hauses fiele!“ (Was sehr wahrscheinlich stimmte.)',
};

/// Makes the demo translator answer with [demoAliceGerman] (a block outside that map is returned as it came in) and
/// sets German as the translation language. The fake engine takes queued answers, so a few are queued: the first
/// window, its prefetched neighbour, and room for a retry.
void useDemoTranslation(Prototype p) {
  p.settings.translationLanguage = demoTranslationLanguage;
  final engine = p.translator.engine as FakeTranslationEngine;
  for (var i = 0; i < 6; i++) {
    engine.enqueueCallback(
      (request) => TranslationResponse(
        blocks: {for (final b in request.blocks) b.id: demoAliceGerman[b.id] ?? b.text},
        usage: const TranslationUsage(inputTokens: 900, outputTokens: 1000),
      ),
    );
  }
}

/// Waits until the translator has stored a translation of block [block] (real time: the store is asynchronous).
Future<void> waitForDemoTranslation(WidgetTester tester, Prototype p, int block, {String bookId = englishBookId}) async {
  final book = currentBook(tester);
  final chapter = book.chapterOf(block);
  await tester.runAsync(() async {
    final limit = DateTime.now().add(const Duration(seconds: 8));
    while (true) {
      final stored = await p.translator.store.loadChapter(bookId, chapter,
          targetLang: demoTranslationLanguage, parserVersion: book.parserVersion);
      if (stored != null && stored.blocks.containsKey(block)) break;
      if (DateTime.now().isAfter(limit)) fail('The demo translation of block $block was not stored');
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await p.translator.waitForPrefetches();
  });
  await settle(tester);
}

/// Recap texts for chapters I and II and for the start of chapter III, in German, written for this project.
const demoRecapChapter1 =
    'Alice langweilt sich am Ufer neben ihrer Schwester, als ein Weißes Kaninchen mit einer Taschenuhr an ihr '
    'vorbeihastet. Neugierig folgt sie ihm in seinen Bau und fällt lange durch einen tiefen Schacht. Unten gelangt '
    'sie in eine Halle mit lauter verschlossenen Türen; hinter einer winzigen Tür liegt ein Garten, in den sie nicht '
    'hindurchpasst. Ein Fläschchen lässt sie auf zehn Zoll schrumpfen, doch nun kommt sie nicht mehr an den Schlüssel '
    'auf dem Tisch, und so macht sie sich über einen kleinen Kuchen her, der ihr Abhilfe verspricht.';

const demoRecapChapter2 =
    'Der Kuchen lässt Alice auf über zwei Meter wachsen, und vor Verzweiflung weint sie einen See aus Tränen. Als '
    'das Kaninchen Fächer und Handschuhe verliert, fächelt sie sich Luft zu, schrumpft erneut und fällt in ihre eigene '
    'Tränenlache. Dort begegnet sie einer Maus; als Alice von ihrer Katze Dinah schwärmt, flieht die Maus gekränkt. '
    'Zuletzt füllt sich der Teich mit allerlei Tieren, und alle schwimmen ans Ufer.';

const demoRecapChapter3Start =
    'Am Ufer sammelt sich eine durchnässte, mürrische Gesellschaft aus Vögeln und anderen Tieren, und Alice ist '
    'bald mitten im Gespräch mit ihnen. Sie beraten, wie man wieder trocken wird. Die Maus, die unter ihnen '
    'Ansehen zu genießen scheint, setzt alle in einen großen Kreis und verspricht, sie schon trocken zu bekommen; '
    'Alice sieht sie besorgt an, denn sie fürchtet, sich sonst zu erkälten.';

/// Queues the three recap answers in the order the coordinator asks for them: chapter I, chapter II, the unfinished
/// chapter III.
void useDemoRecap(Prototype p) {
  p.settings.translationLanguage = demoTranslationLanguage;
  final engine = p.recap.engine as FakeRecapEngine;
  final localized = [
    ('Kapitel I. Hinunter in den Kaninchenbau', demoRecapChapter1),
    ('Kapitel II. Der Tränensee', demoRecapChapter2),
    (null, demoRecapChapter3Start),
  ];
  for (final (title, text) in localized) {
    engine.enqueueResponse(RecapResponse(
      summary: text,
      title: title,
      usage: const TranslationUsage(inputTokens: 1200, outputTokens: 180),
    ));
  }
}

/// The characters the translator has met so far: the recap lists those first seen before the reading position.
Future<void> seedDemoCharacters(Prototype p, Book book) async {
  EntityEntry e(String source, String target, int firstSeenBlock) =>
      EntityEntry(source: source, target: target, firstSeenBlock: firstSeenBlock);
  await p.translator.store.commitWindow(
    bookId: book.id,
    chapterIndex: 0,
    parserVersion: book.parserVersion,
    targetLang: demoTranslationLanguage,
    translatorVersion: currentTranslatorVersion,
    model: defaultTranslationModel,
    newBlocks: const {},
    memory: TranslationMemory(entities: [
      e('Alice', 'Alice', 1),
      e('White Rabbit', 'Weißes Kaninchen', 2),
      e('Dinah', 'Dinah', 10),
      e('Mouse', 'Maus', 49),
      e('Dodo', 'Dodo', 72),
    ]),
  );
}
