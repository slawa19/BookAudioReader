import 'package:audiobook_reader/app/app.dart';
import 'package:audiobook_reader/book/model.dart';
import 'package:audiobook_reader/library/library.dart';
import 'package:audiobook_reader/library/settings.dart';
import 'package:audiobook_reader/playback/chapter_download.dart';
import 'package:audiobook_reader/playback/narration.dart';
import 'package:audiobook_reader/playback/voice_sample.dart';
import 'package:audiobook_reader/screens/common.dart';
import 'package:audiobook_reader/screens/l10n/app_localizations.dart';
import 'package:audiobook_reader/screens/quote_builder_screen.dart';
import 'package:audiobook_reader/screens/reader_screen.dart';
import 'package:audiobook_reader/screens/services.dart';
import 'package:audiobook_reader/screens/settings_screen.dart';
import 'package:audiobook_reader/screens/toc_screen.dart';
import 'package:audiobook_reader/screens/voice_screen.dart';
import 'package:audiobook_reader/translation/coordinator.dart';
import 'package:audiobook_reader/translation/engine.dart';
import 'package:audiobook_reader/translation/fake_engine.dart';
import 'package:audiobook_reader/translation/quotes.dart';
import 'package:audiobook_reader/translation/store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/demo_en.dart';
import 'support/flows.dart';
import 'support/harness.dart';
import 'support/secret_store.dart';

Finder _key(String name) => find.byKey(Key(name));

final _book = Book(
  id: 'shore',
  title: 'The Shore',
  author: 'A. Writer',
  language: 'en',
  chapters: const [
    Chapter(title: 'A long walk along the western shore at sunset', level: 1, firstBlock: 0, blockCount: 1),
  ],
  blocks: const [Block(index: 0, kind: BlockKind.paragraph, text: 'They walked until the path met the sea.')],
  notes: const {},
);

AppServices _services(Prototype p, {AppSettings? settings, TranslationCoordinator? translator}) => AppServices(
  library: p.library,
  settings: settings ?? p.settings,
  narration: p.narration,
  downloads: p.downloads,
  sampler: p.sampler,
  audio: p.audio,
  tariffs: p.services.tariffs,
  addBook: p.services.addBook,
  openUrl: p.services.openUrl,
  spentByMonth: p.services.spentByMonth,
  themePreviews: p.services.themePreviews,
  translator: translator,
);

Future<void> _show(WidgetTester tester, Widget screen, {String locale = 'en'}) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: Locale(locale),
      localizationsDelegates: [AppLocalizations.delegate, ...GlobalMaterialLocalizations.delegates],
      supportedLocales: AppLocalizations.supportedLocales,
      home: screen,
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _until(WidgetTester tester, bool Function() ready) async {
  final deadline = tester.binding.clock.now().add(const Duration(seconds: 5));
  while (!ready()) {
    if (tester.binding.clock.now().isAfter(deadline)) fail('Timed out waiting for the UI');
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<void> _showPanels(WidgetTester tester) async {
  await tester.pump(layerSettleTime);
  await tapCenter(tester);
  await tester.pump(layerSettleTime);
  expect(reader(tester).panelsVisible, isTrue);
}

void main() {
  for (final translation in [true, false]) {
    testWidgets('narrow header keeps both labels and only the available actions, translation $translation', (
      tester,
    ) async {
      final p = await pumpPrototype(tester, size: phone320, textScale: 1.3);
      final services = translation ? p.services : _services(p);
      await _show(tester, ReaderScreen(services: services, book: _book));
      await _showPanels(tester);
      final bar = _key('reader-top-bar');
      expect(find.descendant(of: bar, matching: find.byType(IconButton)), findsNWidgets(translation ? 4 : 3));
      expect(_key('reader-translation-btn'), translation ? findsOneWidget : findsNothing);
      for (final icon in [Icons.arrow_back_rounded, Icons.toc_rounded, Icons.text_fields_rounded]) {
        expect(find.descendant(of: bar, matching: find.byIcon(icon)), findsOneWidget);
      }
      for (final label in [find.text(_book.title), _key('top-bar-chapter')]) {
        expect(tester.widget<Text>(label).data, isNotEmpty);
        expect(tester.getSize(label).isEmpty, isFalse);
      }
      expect(tester.takeException(), isNull);
      if (!translation) {
        await tester.tap(find.byIcon(Icons.toc_rounded));
        await tester.pumpAndSettle();
        expect(_key('toc-recap-btn'), findsNothing);
      }
    });
  }

  testWidgets('Contents opens Recap at the same page with plain character names and an aligned heading', (
    tester,
  ) async {
    final p = await pumpPrototype(tester, content: englishDemoContent(), locale: 'en');
    useDemoRecap(p);
    p.library.setBookViewMode(englishBookId, ViewMode.translation);
    p.library.savePosition(englishBookId, const ReadingPosition(58, 0));
    await openBook(tester, 'Alice’s Adventures in Wonderland');
    await seedDemoCharacters(p, currentBook(tester));
    await _showPanels(tester);
    final state = reader(tester);
    final page = state.page;
    final position = p.library.positionOf(englishBookId);
    await tester.tap(find.byIcon(Icons.toc_rounded));
    await tester.pumpAndSettle();
    final recap = _key('toc-recap-btn');
    await tester.ensureVisible(recap);
    expect(tester.getSize(recap).height, greaterThanOrEqualTo(48));
    await tester.tap(recap);
    await tester.pumpAndSettle();
    expect(find.byType(TocScreen, skipOffstage: false), findsNothing);
    final sheet = _key('recap-sheet');
    final title = tester.element(sheet).l10n.recapTitle;
    expect(tester.getTopLeft(find.text(title)).dx, 24);
    final names = _key('recap-characters');
    expect(find.descendant(of: names, matching: find.text('Alice')), findsOneWidget);
    expect(find.descendant(of: names, matching: find.byType(Chip)), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(reader(tester).page, page);
    expect(p.library.positionOf(englishBookId), position);
  });

  testWidgets('reading mode heading and source order match the text choices after translation', (tester) async {
    final p = await pumpPrototype(tester, locale: 'en');
    p.settings.translationLanguage = 'de';
    await p.translator.translateChapterAhead(_book, 0, targetLang: 'de');
    await _show(tester, ReaderScreen(services: p.services, book: _book));
    await _showPanels(tester);
    await tester.tap(_key('reader-translation-btn'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('Reading text')).dx, 24);
    final first = tester.getTopLeft(_key('narration-source-original'));
    final second = tester.getTopLeft(_key('narration-source-translation'));
    expect(first.dy < second.dy || (first.dy == second.dy && first.dx < second.dx), isTrue);
    final action = _key('retranslate-chapter');
    expect(tester.widget(action), isA<TextButton>());
    expect(tester.getSize(action).height, greaterThanOrEqualTo(48));
  });

  testWidgets('translation progress clears the measured two-line header and disappears on completion', (tester) async {
    final p = await pumpPrototype(tester, size: phone320, textScale: 1.3);
    final engine = FakeTranslationEngine(manual: true);
    final translator = TranslationCoordinator(engine: engine, store: MemoryTranslationStore());
    addTearDown(translator.dispose);
    p.settings.translationLanguage = 'de';
    await _show(
      tester,
      ReaderScreen(
        services: _services(p, translator: translator),
        book: _book,
      ),
    );
    await _showPanels(tester);
    final pill = _key('translation-status-pill');
    expect(pill, findsNothing);
    p.library.setBookViewMode(_book.id, ViewMode.translation);
    await _until(tester, () => engine.calls.isNotEmpty && pill.evaluate().isNotEmpty);
    final subtitle = _key('top-bar-chapter');
    final text = tester.widget<Text>(subtitle);
    final style = text.style!;
    final oneLine = (style.fontSize! * style.height! * 1.3).ceil();
    expect(tester.getSize(subtitle).height, greaterThan(oneLine));
    expect(tester.getTopLeft(pill).dy, greaterThanOrEqualTo(tester.getBottomLeft(_key('reader-top-bar')).dy + 8));
    engine.calls.single.release();
    await _until(tester, () => pill.evaluate().isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('chapter download explains saved progress before and during download', (tester) async {
    final p = await pumpPrototype(tester, size: phone320, textScale: 1.3);
    await _show(tester, TocScreen(services: p.services, book: _book, current: 0));
    final note = _key('download-saved-note');
    expect(tester.widget<Text>(note).data, 'Finished parts are saved');
    expect(tester.getTopLeft(note).dy, greaterThanOrEqualTo(tester.getBottomLeft(_key('download-start')).dy));
    await tester.tap(_key('download-start'));
    await tester.pump();
    expect(p.downloads.task?.status, DownloadStatus.running);
    expect(tester.getTopLeft(note).dy, greaterThan(tester.getBottomLeft(find.byType(LinearProgressIndicator)).dy));
    await tester.tap(_key('download-stop'));
    await tester.pumpAndSettle();
    expect(note, findsOneWidget);
  });

  testWidgets('player separates the quote and close targets', (tester) async {
    final p = await pumpPrototype(tester, size: phone320, textScale: 1.3);
    await _show(tester, ReaderScreen(services: p.services, book: _book));
    p.narration.readFrom(_book, 0);
    await _until(tester, () => _key('player-quote-btn').evaluate().isNotEmpty);
    final gap = tester.getTopLeft(_key('player-close')).dx - tester.getTopRight(_key('player-quote-btn')).dx;
    expect(gap, greaterThanOrEqualTo(8));
  });

  for (final narrow in [true, false]) {
    testWidgets('quote style choices, wave playback and export labels, narrow $narrow', (tester) async {
      final locale = narrow ? 'en' : 'ru';
      final p = await pumpPrototype(
        tester,
        size: narrow ? phone320 : phone412,
        textScale: narrow ? 1.3 : 1,
        locale: locale,
      );
      await _show(
        tester,
        QuoteBuilderScreen(
          services: p.services,
          book: _book,
          initialSpan: QuoteSpan(startBlock: 0, startOffset: 0, endBlock: 0, endOffset: _book.blocks.first.text.length),
        ),
        locale: locale,
      );
      expect(find.text(narrow ? 'Style' : 'Вид'), findsOneWidget);
      final wave = _key('quote-wave-toggle');
      final detector = tester.widget<GestureDetector>(wave);
      expect(detector.behavior, HitTestBehavior.opaque);
      // A stopped wave has no accented bars.
      Set<Color?> colors() => tester
          .widgetList<Container>(find.descendant(of: wave, matching: find.byType(Container)))
          .map((bar) => (bar.decoration! as BoxDecoration).color)
          .toSet();
      expect(colors(), hasLength(1));
      await tester.tap(wave);
      await _until(tester, () => colors().length == 2);
      await tester.tap(wave);
      await tester.pump();
      expect(colors(), hasLength(1));

      await tester.tap(_key('quote-open-style'));
      await tester.pumpAndSettle();
      void checkGrid(String prefix, List<String> choices) {
        final rects = [for (final name in choices) tester.getRect(_key('quote-$prefix-$name'))];
        expect(rects.map((r) => r.height), everyElement(greaterThanOrEqualTo(48)));
        expect(rects.map((r) => r.top).toSet(), hasLength(narrow ? 2 : 1));
        expect(rects.map((r) => r.left).toSet(), hasLength(narrow ? 2 : 4));
        expect(rects.first.right, lessThan(rects[1].left));
        if (narrow) {
          expect(rects[2].left, rects.first.left);
          expect(rects[2].top, greaterThan(rects.first.bottom));
        }
      }

      checkGrid('theme', ['paper', 'sepia', 'dark', 'cover']);
      checkGrid('aspect', ['auto', '9x16', '4x5', '1x1']);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(_key('quote-open-share'));
      await tester.pumpAndSettle();
      if (narrow) {
        for (final label in ['Copy text', 'for notes, with author and chapter', 'Voice message', 'for Telegram']) {
          expect(find.text(label), findsOneWidget);
        }
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('voice note precedes the list and the active probe offers Stop, compact $narrow', (tester) async {
      final p = await pumpPrototype(
        tester,
        size: narrow ? phone320 : phone412,
        textScale: narrow ? 1.3 : 1,
        locale: 'en',
      );
      p.settings.voice = 'Achernar';
      await _show(tester, VoiceScreen(services: p.services, book: narrow ? _book : null));
      final tile = _key('voice-Achernar');
      final l10n = tester.element(tile).l10n;
      final note = find.text(l10n.probeNote(p.sampler.phraseFor('en')));
      expect(tester.getBottomLeft(note).dy, lessThan(tester.getTopLeft(tile).dy));
      if (narrow) {
        expect(tester.getBottomLeft(find.text(l10n.voiceAsSettings)).dy, lessThan(tester.getTopLeft(note).dy));
        expect(find.descendant(of: tile, matching: find.textContaining(l10n.voiceAsSettings)), findsOneWidget);
      }
      final probe = _key('probe-Achernar');
      await tester.ensureVisible(probe);
      await tester.tap(probe);
      await tester.pump();
      for (final state in [SampleState.loading, SampleState.playing]) {
        await _until(tester, () => p.sampler.state == state);
        expect(tester.getSize(probe).height, greaterThanOrEqualTo(48));
        expect(tester.getSize(probe).width, greaterThanOrEqualTo(48));
        expect(find.descendant(of: probe, matching: find.byIcon(Icons.stop_rounded)), findsOneWidget);
        expect(narrow ? find.byTooltip('Stop') : find.text('Stop'), findsOneWidget);
      }
      await tester.tap(probe);
      await tester.pumpAndSettle();
      expect(p.sampler.state, SampleState.idle);
    });
  }

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('storage hint wraps and Clear fits below the size at large text in $locale', (tester) async {
      final p = await pumpPrototype(tester, size: phone320, textScale: 1.3, locale: locale.languageCode);
      await _show(tester, SettingsScreen(services: p.services), locale: locale.languageCode);
      final l10n = tester.element(find.byType(SettingsScreen)).l10n;
      await tester.tap(_key('key-delete'));
      await tester.pumpAndSettle();
      expect(find.text(l10n.deleteKeyTitle), findsOneWidget);
      expect(_key('key-delete-confirm').hitTestable(), findsOneWidget);
      await tester.tap(find.text(l10n.cancel));
      await tester.pumpAndSettle();
      expect(p.settings.hasApiKey, isTrue);
      final hint = find.text(l10n.storageSingleBookHint);
      await tester.dragUntilVisible(hint, find.byType(CustomScrollView), const Offset(0, -250));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(hint).maxLines, isNull);
      final bounds = tester.getRect(hint);
      expect(bounds.height, greaterThan(32));
      expect(bounds.left, greaterThanOrEqualTo(0));
      expect(bounds.right, lessThanOrEqualTo(320));
      final clear = tester.getRect(_key('clear'));
      expect(clear.height, greaterThanOrEqualTo(48));
      expect(clear.top, greaterThanOrEqualTo(tester.getBottomLeft(_key('storage-size')).dy));
      expect(clear.left, lessThan(tester.getTopLeft(_key('storage-size')).dx));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('cancel and failed deletion preserve live work, successful retry stops it', (tester) async {
    final p = await pumpPrototype(tester, size: phone320, textScale: 1.3);
    final store = TestSecretStore('saved')..deleteError = StateError('sensitive details');
    final settings = AppSettings(voice: p.settings.voice, modelId: p.settings.modelId, secretStore: store);
    await settings.loadApiKey();
    final engine = FakeTranslationEngine(manual: true);
    final translator = TranslationCoordinator(engine: engine, store: MemoryTranslationStore());
    addTearDown(translator.dispose);
    final services = _services(p, settings: settings, translator: translator);
    await _show(tester, SettingsScreen(services: services));
    final l10n = tester.element(find.byType(SettingsScreen)).l10n;
    final delete = _key('key-delete');
    expect(tester.getSize(delete), const Size.square(48));
    Future<void> confirm() async {
      await tester.tap(delete);
      await tester.pumpAndSettle();
      expect(find.text(l10n.deleteKeyTitle), findsOneWidget);
      expect(find.text(l10n.deleteKeyBody), findsOneWidget);
      await tester.tap(_key('key-delete-confirm'));
      await tester.pumpAndSettle();
    }

    await tester.tap(delete);
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.cancel));
    await tester.pumpAndSettle();
    expect(store.deletes, 0);
    final profile = p.downloads.profileFor(_book.id);
    p.narration.readFrom(_book, 0);
    p.downloads.start(_book, 0, profile);
    p.sampler.play(profile, bookLanguage: 'en');
    Object? translationFailure;
    final translation = translator
        .ensureBlockTranslated(_book, 0, targetLang: 'de')
        .then<void>(
          (_) => fail('The request should have been cancelled'),
          onError: (Object error) {
            translationFailure = error;
          },
        );
    await _until(tester, () => engine.calls.isNotEmpty);
    await confirm();
    expect(store.deletes, 1);
    expect(settings.hasApiKey, isTrue);
    expect(delete, findsOneWidget);
    expect(find.text(l10n.deleteKeyFailed), findsOneWidget);
    expect(find.textContaining('sensitive'), findsNothing);
    expect(p.narration.isActive, isTrue);
    expect(p.downloads.task?.status, DownloadStatus.running);
    expect(p.sampler.state, isNot(SampleState.idle));
    expect(translationFailure, isNull);
    store.deleteError = null;
    await confirm();
    expect(store.deletes, 2);
    expect(settings.hasApiKey, isFalse);
    expect(delete, findsNothing);
    expect(tester.widget<TextField>(_key('key-field')).controller!.text, isEmpty);
    expect(p.narration.state, NarrationState.idle);
    expect(p.downloads.task, isNull);
    expect(p.sampler.state, SampleState.idle);
    expect(
      translationFailure,
      isA<TranslationError>().having((e) => e.reason, 'reason', TranslationErrorReason.cancelled),
    );
    engine.calls.single.release();
    await translation;
    expect(tester.takeException(), isNull);
  });
}
