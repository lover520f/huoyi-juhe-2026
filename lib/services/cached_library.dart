import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/media_item.dart';
import 'audio_download_store.dart';
import 'chapter_cache_store.dart';
import 'drama_download_store.dart';
import 'library_store.dart';
import 'media_history_store.dart';
import 'shelf_store.dart';

/// A transient projection of the three existing stores, never a new cache log.
class CachedContent {
  const CachedContent({
    required this.item,
    required this.chapters,
    required this.cachedIds,
    required this.bytes,
    this.toneId,
    this.typeUnknown = false,
  });

  final MediaItem item;
  final List<Chapter> chapters;
  final Set<String> cachedIds;
  final int bytes;
  final String? toneId;
  final bool typeUnknown;

  String get key => '${item.kind}:${item.id}:${toneId ?? ''}';
  String get progress =>
      '${cachedIds.length} ${isVideoKind(item.kind) ? '集' : '章'}';
  int get firstCachedIndex =>
      chapters.indexWhere((chapter) => cachedIds.contains(chapter.itemId));
}

class CachedLibrarySnapshot {
  const CachedLibrarySnapshot(this.entries, {this.failedKinds = const {}});
  final List<CachedContent> entries;
  final Set<String> failedKinds;
  int get bytes => entries.fold(0, (sum, entry) => sum + entry.bytes);
}

class CachedLibrary {
  CachedLibrary({
    ChapterCacheStore? novels,
    DramaDownloadStore? videos,
    HiveAudioDownloadStore? audio,
    Map<String, String> Function()? videoKinds,
  }) : novels = novels ?? ChapterCacheStore.instance,
       videos = videos ?? HiveDramaDownloadStore.instance,
       audio = audio ?? HiveAudioDownloadStore.instance,
       _videoKinds = videoKinds ?? _savedVideoKinds;

  final ChapterCacheStore novels;
  final DramaDownloadStore videos;
  final HiveAudioDownloadStore audio;
  final Map<String, String> Function() _videoKinds;

  late final Listenable changes = Listenable.merge([
    novels.changes,
    videos.changes,
    audio.changes,
  ]);

  static Map<String, String> _savedVideoKinds() {
    final evidence = <String, Set<String>>{};

    void add(String id, String kind) {
      if (isVideoKind(kind)) (evidence[id] ??= {}).add(kind);
    }

    for (final row in LibraryStore.instance.historySnapshot()) {
      add(historyContentId(row), row['kind']?.toString() ?? '');
    }

    for (final record in ShelfStore.instance.records()) {
      add(record.item.seriesId ?? record.item.id, record.item.kind);
    }

    return {
      for (final entry in evidence.entries)
        if (entry.value.length == 1) entry.key: entry.value.single,
    };
  }

  static MediaItem _item(String id, String title, String cover, String kind) =>
      MediaItem(
        id: id,
        title: title,
        cover: cover,
        author: '',
        badge: '',
        ep: '',
        kind: kind,
      );

  /// Missing/truncated media is removed through its original owner. In-flight
  /// `.part` files and recovery journals are deliberately not playable entries.
  Future<CachedLibrarySnapshot> load() async {
    final entries = <CachedContent>[];
    final failedKinds = <String>{};
    try {
      entries.addAll(await _novels());
    } catch (_) {
      failedKinds.add('小说');
    }
    try {
      entries.addAll(await _videos());
    } catch (_) {
      failedKinds.add('短剧/漫剧');
    }
    try {
      entries.addAll(await _audio());
    } catch (_) {
      failedKinds.add('听书');
    }
    return CachedLibrarySnapshot(
      List.unmodifiable(entries),
      failedKinds: Set.unmodifiable(failedKinds),
    );
  }

  Future<List<CachedContent>> _novels() async {
    final entries = <CachedContent>[];
    for (final summary in await novels.verifiedBooks()) {
      entries.add(
        CachedContent(
          item: _item(
            summary.book.id,
            summary.book.title,
            summary.book.cover,
            'book',
          ),
          chapters: summary.book.chapters,
          cachedIds: await novels.cachedChapterIds(summary.book.id),
          bytes: summary.stats.byteCount,
        ),
      );
    }
    return entries;
  }

  Future<List<CachedContent>> _videos() async {
    final entries = <CachedContent>[];
    final kinds = _videoKinds();
    for (final summary in await videos.dramas()) {
      final valid = <CachedEpisode>[];
      var bytes = 0;
      for (final episode in summary.episodes) {
        final size = await _fileBytes(episode.filePath, episode.bytes);
        if (size == null) {
          await videos.removeEpisode(episode.itemId);
        } else {
          valid.add(episode);
          bytes += size;
        }
      }
      if (valid.isEmpty) continue;
      final drama = summary.drama;
      final kind = drama.kind ?? kinds[drama.id];
      entries.add(
        CachedContent(
          item: _item(drama.id, drama.title, drama.cover, kind ?? 'video'),
          chapters: _withMissingChapters(drama.episodes, [
            for (final e in valid)
              Chapter(
                itemId: e.itemId,
                title: e.title,
                volumeName: '',
                hasKnownIndex: false,
              ),
          ]),
          cachedIds: {for (final e in valid) e.itemId},
          bytes: bytes,
          typeUnknown: kind == null,
        ),
      );
    }
    return entries;
  }

  Future<List<CachedContent>> _audio() async {
    final entries = <CachedContent>[];
    for (final summary in await audio.books()) {
      final valid = <CachedAudioChapter>[];
      var bytes = 0;
      for (final chapter in summary.chapters) {
        final size = await _fileBytes(chapter.filePath, chapter.bytes);
        if (size == null) {
          await audio.removeChapter(chapter.itemId, toneId: chapter.toneId);
        } else {
          valid.add(chapter);
          bytes += size;
        }
      }
      if (valid.isEmpty) continue;
      final book = summary.book;
      entries.add(
        CachedContent(
          item: _item(book.bookId, book.title, book.cover, 'audio'),
          chapters: _withMissingChapters(book.chapters, [
            for (final c in valid)
              Chapter(itemId: c.itemId, title: c.title, volumeName: ''),
          ]),
          cachedIds: {for (final c in valid) c.itemId},
          bytes: bytes,
          toneId: book.toneId,
        ),
      );
    }
    return entries;
  }

  static List<Chapter> _withMissingChapters(
    List<Chapter> saved,
    List<Chapter> cached,
  ) {
    final known = saved.map((c) => c.itemId).toSet();
    return [...saved, ...cached.where((c) => !known.contains(c.itemId))];
  }

  static Future<int?> _fileBytes(String path, int expected) async {
    try {
      final stat = await File(path).stat();
      return stat.type == FileSystemEntityType.file &&
              expected > 0 &&
              stat.size == expected
          ? stat.size
          : null;
    } on FileSystemException {
      return null;
    }
  }

  Future<void> remove(CachedContent entry) => switch (entry.item.kind) {
    'book' => novels.clear(bookId: entry.item.id),
    'audio' => audio.removeBook(entry.item.id, toneId: entry.toneId!),
    _ => videos.removeDrama(entry.item.id),
  };
}
