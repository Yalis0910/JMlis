import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/data/models/comic_models.dart';
import 'package:jmlis/data/sources/direct_jm_source.dart';

void main() {
  test('parseJsonInt and parseJsonDouble accept num and numeric String values', () {
    expect(parseJsonInt(42), 42);
    expect(parseJsonInt(42.9), 42);
    expect(parseJsonInt(' 18 '), 18);
    expect(parseJsonInt('18.5'), 18);
    expect(parseJsonInt('', 7), 7);
    expect(parseJsonInt(null, 7), 7);

    expect(parseJsonDouble(12), 12.0);
    expect(parseJsonDouble(' 45.6 '), 45.6);
    expect(parseJsonDouble(null, 1.5), 1.5);
  });

  test('UserAccountStatus.fromJson handles String numeric fields from JM API', () {
    final status = UserAccountStatus.fromJson({
      'uid': 2232080,
      'username': '2232080',
      'level_name': 'Lv.3',
      'level': '3',
      'coin': '120',
      'exp': '350',
      'expPercent': '62.5',
      'album_favorites': '14',
      'album_favorites_max': '500',
    });

    expect(status.isLoggedIn, isTrue);
    expect(status.uid, '2232080');
    expect(status.level, 3);
    expect(status.coin, 120);
    expect(status.expPercent, 62.5);
    expect(status.favoritesCount, 14);
    expect(status.favoritesMax, 500);
  });

  test('DailyCheckinInfo.fromJson parses calendar days and rewards', () {
    final info = DailyCheckinInfo.fromJson({
      'daily_id': '72',
      'event_name': '11月签到',
      'progress_text': '25%',
      'streak_days': 2,
      'checked_in_today': true,
      'rewards': {
        'three_days_coin': '150',
        'three_days_exp': '150',
        'seven_days_coin': '350',
        'seven_days_exp': '350',
      },
      'days': [
        {'day': 1, 'label': '01', 'signed': true, 'bonus': false},
        {'day': 2, 'label': '02', 'signed': null, 'bonus': true},
      ],
    });

    expect(info.eventName, '11月签到');
    expect(info.streakDays, 2);
    expect(info.checkedInToday, isTrue);
    expect(info.sevenDaysCoin, '350');
    expect(info.days.length, 2);
    expect(info.days[0].signed, isTrue);
    expect(info.days[1].bonus, isTrue);
    expect(info.days[1].signed, isNull);
  });

  test('HistoryRecord, BookmarkRecord, OfflineChapterMeta, and ServerDownloadTask roundtrip', () {
    final hist = HistoryRecord.fromJson({
      'album_id': '123456',
      'photo_id': '1',
      'source': 'local',
      'title': 'Local Comic',
      'page_index': 4,
      'total_pages': 20,
      'updated_at': 1700000000000,
    });
    expect(hist.source, 'local');
    expect(hist.toJson()['source'], 'local');

    final bm = BookmarkRecord.fromJson({
      'bookmark_id': 'local:123456:1:4',
      'album_id': '123456',
      'photo_id': '1',
      'source': 'local',
      'title': 'Local Comic',
      'page_index': 4,
      'created_at': 1000,
      'updated_at': 2000,
      'deleted': 0,
    });
    expect(bm.deleted, isFalse);
    expect(bm.pageIndex, 4);

    final offline = OfflineChapterMeta.fromJson({
      'album_id': '123456',
      'album_title': 'Test Album',
      'photo_id': '789',
      'chapter_title': '第 1 话',
      'page_count': 15,
      'cached_at': 9999,
    });
    expect(offline.albumTitle, 'Test Album');
    expect(offline.toJson()['page_count'], 15);

    final dl = ServerDownloadTask.fromJson({
      'task_id': 'abc',
      'album_id': '123456',
      'status': 'pending',
      'download_type': 'zip',
      'progress': '0',
      'completed_count': 0,
      'total_count': 30,
    });
    expect(dl.status, 'pending');
    expect(dl.totalCount, 30);

    final shelf = LocalShelfModel.fromJson({
      'shelf_id': 's1',
      'name': '我的书单',
      'description': 'desc',
      'item_count': '3',
      'updated_at': 12345,
    });
    expect(shelf.itemCount, 3);
    expect(shelf.toJson()['name'], '我的书单');

    final shelfItem = LocalShelfItemModel.fromJson({
      'shelf_id': 's1',
      'album_id': '1493425',
      'title': 'Demo',
      'author': 'Auth',
      'cover_url': 'https://example.com/c.jpg',
      'tags': ['tag1'],
    });
    expect(shelfItem.tags, ['tag1']);
    expect(shelfItem.toJson()['album_id'], '1493425');

    const promoteSec = PromoteSection(id: '26', title: '连载更新', type: 'promote');
    const categorySec = PromoteSection(id: '999', title: '韩漫更新', slug: 'hanman', type: 'category_id');
    const searchSec = PromoteSection(id: '998', title: '禁漫汉化组', slug: '禁漫漢化組', type: 'not_in_category_id');
    const novelSec = PromoteSection(id: '1002', title: '禁漫小说', slug: 'novels', type: 'novels');
    expect(promoteSec.supportsMore, isTrue);
    expect(categorySec.supportsMore, isTrue);
    expect(searchSec.supportsMore, isTrue);
    expect(novelSec.supportsMore, isFalse);

    final folder = OfflineFolderModel.fromJson({
      'folder_id': 'f1',
      'name': '纯爱收藏',
      'updated_at': 123456,
    });
    expect(folder.folderId, 'f1');
    expect(folder.toJson()['name'], '纯爱收藏');

    final task = OfflineDownloadTask.fromJson({
      'task_id': '1489509:1489509',
      'album_id': '1489509',
      'photo_id': '1489509',
      'album_title': 'Demo Comic',
      'chapter_title': '第 1 话',
      'chapter_index': 1,
      'folder_id': 'f1',
      'status': 'running',
      'completed_pages': 12,
      'total_pages': 24,
    });
    expect(task.status, OfflineTaskStatus.running);
    expect(task.progressPercent, 50);
    expect(task.toJson()['folder_id'], 'f1');

    const singleChapter = ComicDetail(
      albumId: '500001',
      title: 'Single Chapter Comic',
      coverUrl: 'https://example.com/c.jpg',
      pageCount: 36,
      episodes: [ComicEpisode(photoId: '500001', index: 1, name: 'Single Chapter Comic')],
    );
    expect(singleChapter.pageCount, 36);
    expect(singleChapter.episodes.length, 1);

    const defaultDetail = ComicDetail(
      albumId: '500002',
      title: 'Default Comic',
      coverUrl: 'https://example.com/c2.jpg',
    );
    expect(defaultDetail.pageCount, 0);

    final tracked = TrackedComicRecord.fromJson({
      'album_id': '601655',
      'title': 'Tracked Work',
      'known_chapter_count': 3,
      'latest_photo_id': '601655_3',
      'has_update': 1,
      'remote_chapter_count': 4,
    });
    expect(tracked.hasUpdate, isTrue);
    expect(tracked.remoteChapterCount, 4);
    expect(tracked.toJson()['latest_photo_id'], '601655_3');

    final lanTask = OfflineDownloadTask.fromJson({
      'task_id': '777001:local_777001__1',
      'album_id': '777001',
      'photo_id': 'local_777001__1',
      'source_chapter_id': '1',
      'from_lan_library': true,
      'album_title': 'LAN Comic',
      'chapter_title': '第 1 话',
    });
    expect(lanTask.fromLanLibrary, isTrue);
    expect(lanTask.sourceChapterId, '1');
    expect(lanTask.toJson()['from_lan_library'], isTrue);

    final comics = [
      const ComicSummary(albumId: '1', title: 'Normal Story', tags: ['纯爱'], coverUrl: ''),
      const ComicSummary(albumId: '2', title: 'Hidden NTR Story', tags: ['全彩'], coverUrl: ''),
      const ComicSummary(albumId: '3', title: 'Other', tags: ['猎奇'], coverUrl: ''),
    ];
    final filtered = filterBlockedComics(comics, ['ntr', '猎奇']);
    expect(filtered.map((c) => c.albumId).toList(), ['1']);
  });

  test('HistoryRecord and resolveHistoryNavigation distinguish JMLis vs external imports', () {
    final extLocal = HistoryRecord.fromJson({
      'album_id': '20260101',
      'photo_id': '1',
      'source': 'local',
      'title': 'External Folder',
      'page_index': 3,
      'total_pages': 12,
      'updated_at': 1000,
      'from_jmlis': false,
      'local_format': 'folder',
    });
    expect(extLocal.fromJmlis, isFalse);
    expect(extLocal.localFormat, 'folder');
    expect(extLocal.toJson()['from_jmlis'], isFalse);

    final navExtLocal = resolveHistoryNavigation(extLocal);
    expect(navExtLocal.openReaderDirectly, isTrue);
    expect(navExtLocal.showResumeButton, isFalse);
    expect(navExtLocal.isPdf, isFalse);
    expect(navExtLocal.readerSource, 'local');

    final extPdf = HistoryRecord(
      albumId: '556677',
      photoId: '1',
      source: 'local',
      title: 'Local PDF',
      pageIndex: 0,
      totalPages: 1,
      updatedAt: 1000,
      fromJmlis: false,
      localFormat: 'pdf',
    );
    final navPdf = resolveHistoryNavigation(extPdf);
    expect(navPdf.openReaderDirectly, isTrue);
    expect(navPdf.showResumeButton, isFalse);
    expect(navPdf.isPdf, isTrue);

    final jmlisLocal = HistoryRecord(
      albumId: '422866',
      photoId: '1',
      source: 'local',
      title: 'JMLis Downloaded',
      pageIndex: 4,
      totalPages: 20,
      updatedAt: 1000,
      fromJmlis: true,
      localFormat: 'folder',
    );
    final navJmlis = resolveHistoryNavigation(jmlisLocal);
    expect(navJmlis.openReaderDirectly, isFalse);
    expect(navJmlis.showResumeButton, isTrue);
    expect(navJmlis.readerSource, 'local');

    const offlineImportGroup = OfflineAlbumGroup(
      albumId: 'imp_abc123',
      title: 'Imported Zip',
      coverUrl: 'file:///data/covers/imp_abc123.jpg',
      fromJmlis: false,
    );
    const offlineJmGroup = OfflineAlbumGroup(
      albumId: '987654',
      title: 'Cached JM',
      coverUrl: 'https://cdn.example/987654.jpg',
      fromJmlis: true,
    );
    const offlineImportHist = HistoryRecord(
      albumId: 'imp_abc123',
      photoId: 'imp_abc123_c1',
      source: 'offline',
      title: 'Imported Zip',
      pageIndex: 1,
      totalPages: 10,
      updatedAt: 1000,
    );
    const offlineJmHist = HistoryRecord(
      albumId: '987654',
      photoId: '987654',
      source: 'offline',
      title: 'Cached JM',
      pageIndex: 1,
      totalPages: 10,
      updatedAt: 1000,
    );

    final navOfflineImport = resolveHistoryNavigation(
      offlineImportHist,
      offlineAlbums: [offlineImportGroup, offlineJmGroup],
    );
    expect(navOfflineImport.openReaderDirectly, isTrue);
    expect(navOfflineImport.showResumeButton, isFalse);

    final navOfflineJm = resolveHistoryNavigation(
      offlineJmHist,
      offlineAlbums: [offlineImportGroup, offlineJmGroup],
    );
    expect(navOfflineJm.openReaderDirectly, isFalse);
    expect(navOfflineJm.showResumeButton, isTrue);
  });

  test('FavoriteTagItem and DirectJmSource.parseTagFavorites parse and deduplicate tags', () {
    final item = FavoriteTagItem.fromJson({'tag': '全彩', 'updated_at': '1003 天 前'});
    expect(item.tag, '全彩');
    expect(item.updatedAt, '1003 天 前');
    expect(item.toJson(), {'tag': '全彩', 'updated_at': '1003 天 前'});

    final parsed = DirectJmSource.parseTagFavorites({
      'list': [
        {'tag': 'Arty亞緹', 'updated_at': '915 天 前'},
        {'tag': 'Arty亞緹', 'updated_at': '915 天 前'},
        {'tag': '', 'updated_at': '0'},
        {'tag': '無修正', 'updated_at': '1001 天 前'},
      ],
    });
    expect(parsed.length, 2);
    expect(parsed[0].tag, 'Arty亞緹');
    expect(parsed[1].tag, '無修正');
    expect(parsed[1].updatedAt, '1001 天 前');
  });
}
