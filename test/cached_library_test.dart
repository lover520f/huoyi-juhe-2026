import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/audio_download_store.dart';
import 'package:fqapp/services/cached_library.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/drama_download_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/secure_key_provider.dart';
import 'package:fqapp/services/shelf_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late ChapterCacheStore novels;
  late HiveDramaDownloadStore videos;
  late HiveAudioDownloadStore audio;
  late CachedLibrary library;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('cached-library-');
    Hive.init(root.path);
    final keys = SecureKeyProvider(storage: InMemorySecureKeyStorage());
    novels = ChapterCacheStore(keys: keys);
    videos = HiveDramaDownloadStore(
      keys: keys,
      directoryResolver: () async => root,
    );
    audio = HiveAudioDownloadStore(
      keys: keys,
      directoryResolver: () async => root,
    );
    library = CachedLibrary(
      novels: novels,
      videos: videos,
      audio: audio,
      videoKinds: () => {'legacy': 'manju'},
    );
  });

  tearDown(() async {
    await Hive.close();
    await root.delete(recursive: true);
  });

  Future<File> video(
    String id, {
    String? kind = 'video',
    String? series,
  }) async {
    final file = File('${(await videos.directory()).path}/$id.mp4');
    await file.writeAsBytes(List.filled(16, 1));
    await videos.ensureCatalogue(
      CachedDrama(
        id: series ?? id,
        title: '视频 $id',
        cover: '',
        kind: kind,
        episodes: [Chapter(itemId: id, title: id, volumeName: '')],
      ),
    );
    await videos.saveEpisode(
      CachedEpisode(
        seriesId: series ?? id,
        itemId: id,
        title: id,
        index: 0,
        keyHex: '',
        height: 720,
        variantName: '',
        bytes: 16,
        filePath: file.path,
        cachedAt: 1,
      ),
    );
    return file;
  }

  Future<File> sound(String tone) async {
    final file = File('${(await audio.directory()).path}/a__$tone.m4a');
    await file.writeAsBytes(List.filled(32, 2));
    await audio.ensureBook(
      CachedAudioBook(
        bookId: 'same',
        title: '听书',
        cover: '',
        toneId: tone,
        chapters: [
          Chapter(itemId: 'not-cached', title: '', volumeName: ''),
          Chapter(itemId: 'a', title: '音频', volumeName: ''),
        ],
      ),
    );
    await audio.saveChapter(
      CachedAudioChapter(
        bookId: 'same',
        itemId: 'a',
        toneId: tone,
        title: '音频',
        index: 1,
        keyHex: '',
        bytes: 32,
        filePath: file.path,
        cachedAt: 1,
      ),
    );
    return file;
  }

  Future<void> novel() async {
    await novels.saveBook(
      CachedBook(
        id: 'same',
        title: '小说',
        chapters: [Chapter(itemId: 'n', title: '正文', volumeName: '')],
      ),
    );
    await novels.write(
      bookId: 'same',
      chapterId: 'n',
      title: '正文',
      text: '正文',
      pinned: true,
    );
  }

  test(
    'merges existing stores, keeps colliding media IDs and audio tones distinct',
    () async {
      await novel();
      await video('d');
      await video('m', kind: 'manju');
      await sound('one');
      await sound('two');
      final snapshot = await library.load();
      expect(
        snapshot.entries.map((e) => e.item.kind),
        unorderedEquals(['book', 'manju', 'video', 'audio', 'audio']),
      );
      expect(snapshot.entries.map((e) => e.key).toSet(), hasLength(5));
      expect(snapshot.bytes, 6 + 16 + 16 + 32 + 32);
      expect(snapshot.entries.every((e) => e.cachedIds.length == 1), isTrue);
      expect(snapshot.entries.last.firstCachedIndex, 1);
      expect(snapshot.entries.first.chapters.single.itemId, 'n');
    },
  );

  test(
    'filters missing and truncated files and cleans their original records',
    () async {
      final missing = await video('gone');
      await missing.delete();
      final truncated = await sound('one');
      await truncated.writeAsBytes([1]);
      await video('kept', kind: 'manju');
      final snapshot = await library.load();
      expect(snapshot.entries.map((e) => e.item.id), ['kept']);
      expect(snapshot.bytes, 16);
      expect(await videos.episode('gone'), isNull);
      expect(await audio.chapter('a', toneId: 'one'), isNull);
    },
  );

  test(
    'a catalogue with a deleted body box cannot advertise readable chapters',
    () async {
      await novel();
      await Hive.close();
      await Hive.deleteBoxFromDisk('chapter_cache_v1_enc');
      expect((await library.load()).entries, isEmpty);
      expect((await novels.stats()).chapterCount, 0);
      expect(await novels.cachedChapterIds('same'), isEmpty);
      expect(await novels.savedCatalogue('same'), isNotNull);
    },
  );

  test(
    'lazy reconciliation reads persisted bodies and repairs a same-count wrong index',
    () async {
      await novel();
      final catalog = Hive.box<dynamic>('chapter_cache_catalog_v1_enc');
      final raw = Map<String, dynamic>.from(catalog.get('book:same'));
      raw['cachedChapterIds'] = ['wrong'];
      raw['cachedByteCount'] = 1000;
      await catalog.put('book:same', raw);
      await Hive.close();
      final snapshot = await library.load();
      expect(snapshot.entries.single.cachedIds, {'n'});
      expect(snapshot.bytes, 6);
      expect(Hive.isBoxOpen('chapter_cache_v1_enc'), isFalse);
    },
  );

  test(
    'deletion updates item counts and byte totals without removing another tone',
    () async {
      await novel();
      final media = await video('d');
      final one = await sound('one');
      final two = await sound('two');
      var snapshot = await library.load();
      await library.remove(
        snapshot.entries.firstWhere((e) => e.toneId == 'one'),
      );
      snapshot = await library.load();
      expect(snapshot.entries, hasLength(3));
      expect(snapshot.bytes, 6 + 16 + 32);
      expect(await one.exists(), isFalse);
      expect(await two.exists(), isTrue);
      for (final entry in snapshot.entries) {
        await library.remove(entry);
      }
      snapshot = await library.load();
      expect(snapshot.entries, isEmpty);
      expect(snapshot.bytes, 0);
      expect(await media.exists(), isFalse);
    },
  );

  test(
    'legacy type uses existing metadata and never silently claims a known type',
    () async {
      await video('old', kind: null, series: 'legacy');
      await video('unknown', kind: null);
      final snapshot = await library.load();
      expect(
        snapshot.entries.firstWhere((e) => e.item.id == 'legacy').item.kind,
        'manju',
      );
      expect(
        snapshot.entries.firstWhere((e) => e.item.id == 'unknown').typeUnknown,
        isTrue,
      );
    },
  );

  test('conflicting legacy types remain explicitly unknown', () async {
    // 本地 LibraryStore.historySnapshot() 读 late 的 _histBox：默认
    // videoKinds 路径须先 init，否则 _videos() 整段失败、条目为空。
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();

    for (final kind in ['video', 'manju']) {
      await ShelfStore.instance.add(
        MediaItem(
          id: 'conflict',
          title: '旧视频',
          cover: '',
          author: '',
          badge: '',
          ep: '',
          kind: kind,
        ),
      );
    }

    await video('conflict', kind: null);

    final snapshot = await CachedLibrary(
      novels: novels,
      videos: videos,
      audio: audio,
    ).load();

    expect(snapshot.entries.single.typeUnknown, isTrue);
  });

  test(
    'one unavailable store preserves other sources and reports partial data',
    () async {
      await video('kept');
      await sound('one');
      final partial = CachedLibrary(
        novels: _UnavailableNovels(),
        videos: videos,
        audio: audio,
        videoKinds: () => {},
      );
      final snapshot = await partial.load();
      expect(snapshot.entries.map((entry) => entry.item.kind), [
        'video',
        'audio',
      ]);
      expect(snapshot.bytes, 48);
      expect(snapshot.failedKinds, {'小说'});
    },
  );
}

class _UnavailableNovels extends ChapterCacheStore {
  @override
  Future<List<CachedBookSummary>> verifiedBooks() =>
      Future.error(StateError('Unavailable key'));
}
