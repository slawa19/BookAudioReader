import 'package:material_ui/material_ui.dart';

import '../book/model.dart';
import '../playback/chapter_download.dart';
import '../tts/voices.dart';
import 'common.dart';
import 'services.dart';

/// The table of contents (FR-R4) and "Download chapter" for the current chapter (FR-D2, A§6.7). Returns the chosen
/// chapter.
class TocScreen extends StatefulWidget {
  const TocScreen({
    super.key,
    required this.services,
    required this.book,
    required this.current,
    this.onOpenRecap,
    this.onListenNow,
  });

  final AppServices services;
  final Book book;
  final int current;
  final VoidCallback? onOpenRecap;
  final VoidCallback? onListenNow;

  @override
  State<TocScreen> createState() => _TocScreenState();
}

class _TocScreenState extends State<TocScreen> {
  final _currentKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _currentKey.currentContext;
      if (ctx != null) Scrollable.ensureVisible(ctx, alignment: 0.3);
    });
  }

  @override
  void dispose() {
    widget.services.extensions?.leave(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final book = widget.book;
    final downloads = widget.services.downloads;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(tooltip: l10n.close, icon: const Icon(Icons.close_rounded), onPressed: () => Navigator.pop(context)),
        titleSpacing: 0,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(l10n.contents),
          Text(book.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
        ]),
      ),
      body: SafeArea(
        top: false,
        child: ListenableBuilder(
          listenable: Listenable.merge([
            downloads,
            widget.services.settings,
            widget.services.library,
            ?widget.services.extensions?.listenable,
          ]),
          builder: (context, _) {
            // Readiness and the estimate are for the book's effective voice profile (FR-D2, rule g).
            final profile = downloads.profileFor(book.id);
            final task = downloads.task;
            final running = task != null && task.status == DownloadStatus.running;
            // The task block (progress or error) is at the chapter the task belongs to, even if the reader is already
            // in another; the offer to download is at the current chapter and only when no task is running.
            int? blockAt(int i) {
              if (task != null && task.bookId == book.id && task.chapter == i) return i;
              if (i == widget.current && !running && !downloads.isVoiced(book.id, i, profile)) return i;
              return null;
            }

            return ListView(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
              children: [
                if (widget.services.recap != null)
                  ListTile(
                    key: const Key('toc-recap-btn'),
                    minTileHeight: 48,
                    leading: const Icon(Icons.auto_stories_rounded),
                    title: Text(l10n.recapTitle),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: () {
                      widget.onOpenRecap?.call();
                      Navigator.pop(context);
                    },
                  ),
                for (var i = 0; i < book.chapters.length; i++)
                  if (chapterLabel(book, i, includeParent: false).isNotEmpty) ...[
                    _ChapterTile(
                      key: i == widget.current ? _currentKey : Key('chapter-$i'),
                      chapter: book.chapters[i],
                      label: chapterLabel(book, i, includeParent: false),
                      current: i == widget.current,
                      voiced: downloads.isVoiced(book.id, i, profile),
                      onTap: () => Navigator.pop(context, i),
                    ),
                    if (blockAt(i) != null)
                      _DownloadBlock(
                        services: widget.services,
                        book: book,
                        chapter: i,
                        profile: profile,
                        origin: this,
                        onListenNow: widget.onListenNow,
                      )
                    else if (i == widget.current)
                      const SizedBox(height: 4),
                  ],
              ],
            );
          },
        ),
      ),
    );
  }
}

class _ChapterTile extends StatelessWidget {
  const _ChapterTile({super.key, required this.chapter, required this.label,
    required this.current, required this.voiced, required this.onTap});

  final Chapter chapter;
  final String label;
  final bool current;
  final bool voiced;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final top = chapter.level == 1;
    final excerpt = chapter.title.trim().isEmpty;
    // On the selected row's highlight — the primary text color: the secondary one on `hl` in sepia gives 4.2 (review
    // item 17).
    final markColor = current ? scheme.onSurface : scheme.onSurfaceVariant;
    final narrow = MediaQuery.sizeOf(context).width / MediaQuery.textScalerOf(context).scale(1) < 340;
    final mark = voiced
        ? Row(key: const Key('voiced-mark'), mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.download_done_rounded, size: 18, color: markColor),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                context.l10n.voiced,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(color: markColor),
              ),
            ),
          ])
        : null;
    return Padding(
      padding: EdgeInsets.only(left: (chapter.level - 1) * 24.0, top: top ? 6 : 0),
      child: ListTile(
        selected: current,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
        minTileHeight: 52,
        title: Text(
          label,
          maxLines: excerpt ? 1 : null,
          overflow: excerpt ? TextOverflow.ellipsis : null,
          style: bookTitleStyle(context, top ? 17 : 16, weight: top || current ? FontWeight.w700 : FontWeight.w400)
              .copyWith(color: excerpt ? scheme.onSurfaceVariant : current ? scheme.primary : scheme.onSurface),
        ),
        subtitle: narrow ? mark : null,
        trailing: narrow ? null : mark,
        onTap: onTap,
      ),
    );
  }
}

class _DownloadBlock extends StatelessWidget {
  const _DownloadBlock({
    required this.services,
    required this.book,
    required this.chapter,
    required this.profile,
    required this.origin,
    this.onListenNow,
  });

  final AppServices services;
  final Book book;
  final int chapter;
  final VoiceProfile profile;
  final Object origin;
  final VoidCallback? onListenNow;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final downloads = services.downloads;
    final task = downloads.task;
    final mine = task != null && task.bookId == book.id && task.chapter == chapter;
    // The estimate is the remainder for the effective profile: after "Stop" and after an error — not the price of the
    // whole chapter.
    final est = downloads.estimate(book, chapter, profile);
    final minutes = (est.seconds / 60).ceil();
    final indent = (book.chapters[chapter].level - 1) * 24.0 + 16;

    final List<Widget> children;
    if (mine && task.status == DownloadStatus.running) {
      children = [
        Text(l10n.downloading((task.readySeconds / 60).floor(), (task.totalSeconds / 60).ceil()),
            style: theme.textTheme.bodyMedium),
        const SizedBox(height: 10),
        LinearProgressIndicator(
          value: task.fraction,
          minHeight: 6,
          borderRadius: BorderRadius.circular(3),
          // The 2024 Material 3 look; the flag is marked deprecated, but there is no other way to turn it on.
          // ignore: deprecated_member_use
          year2023: false,
        ),
        const SizedBox(height: 8),
        Text(l10n.downloadingWhileOpen, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            key: const Key('download-stop'),
            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48)),
            onPressed: downloads.stop,
            icon: const Icon(Icons.stop_rounded),
            label: Text(l10n.stopDownload),
          ),
        ),
      ];
    } else {
      final ext = services.extensions;
      final guard = ext?.buildTocDownloadGuard(
        context,
        onListenNow: onListenNow == null
            ? null
            : () {
                onListenNow!();
                Navigator.pop(context);
              },
      );
      if (guard != null) {
        children = [guard];
      } else {
        final failed = mine && task.status == DownloadStatus.failed;
        children = [
          if (failed) ...[
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.error_outline_rounded, size: 20, color: scheme.error),
              const SizedBox(width: 8),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(l10n.downloadFailed, style: theme.textTheme.titleSmall),
                  Text(
                    ext?.formatDownloadError(context, task.googleMessage) ??
                        (task.translationErrorReason != null
                            ? translationErrorTextForReason(
                                l10n,
                                task.translationErrorReason!,
                                rawMessage: task.googleMessage ?? '',
                              )
                            : l10n.google(task.googleMessage ?? '')),
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ]),
              ),
            ]),
            const SizedBox(height: 12),
          ],
          // The estimate is a separate line before the button (FR-D2).
          Text(
              ext?.formatDownloadEstimate(context, minutes) ?? l10n.notVoicedEstimate(minutes, est.dollars),
              key: const Key('download-estimate'),
              style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.tonalIcon(
              key: const Key('download-start'),
              style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
              onPressed: () async {
                if (ext != null) {
                  if (!await ext.authorizeChapterDownload(context, origin) || !context.mounted) return;
                }
                if (context.mounted) downloads.start(book, chapter, profile);
              },
              icon: Icon(failed ? Icons.refresh_rounded : Icons.download_rounded),
              label: Text(failed ? l10n.downloadAgain : l10n.downloadChapter),
            ),
          ),
        ];
      }
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(indent, 4, 8, 12),
      child: Card.outlined(
        shape: RoundedRectangleBorder(
          side: BorderSide(color: scheme.outlineVariant),
          borderRadius: BorderRadius.circular(20),
        ),
        color: scheme.surfaceContainerLow,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ...children,
            const SizedBox(height: 8),
            Text(
              l10n.downloadSavedNote,
              key: const Key('download-saved-note'),
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ]),
        ),
      ),
    );
  }
}
