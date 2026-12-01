import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/data/models/comic_models.dart';

void main() {
  test('buildOfflineAlbumGroups aggregates chapters and active tasks by albumId', () {
    const chapters = [
      OfflineChapterMeta(
        albumId: '100',
        albumTitle: 'Multi Chapter',
        photoId: '1002',
        chapterTitle: '第 2 话',
        chapterIndex: 2,
        pageCount: 20,
        cachedAt: 2000,
      ),
      OfflineChapterMeta(
        albumId: '100',
        albumTitle: 'Multi Chapter',
        photoId: '1001',
        chapterTitle: '第 1 话',
        chapterIndex: 1,
        pageCount: 15,
        cachedAt: 1000,
      ),
    ];
    const tasks = [
      OfflineDownloadTask(
        taskId: '100:1003',
        albumId: '100',
        photoId: '1003',
        albumTitle: 'Multi Chapter',
        chapterTitle: '第 3 话',
        chapterIndex: 3,
        status: OfflineTaskStatus.running,
        completedPages: 5,
        totalPages: 10,
        updatedAt: 3000,
      ),
      OfflineDownloadTask(
        taskId: '200:2001',
        albumId: '200',
        photoId: '2001',
        albumTitle: 'Queued Only Comic',
        chapterTitle: '第 1 话',
        chapterIndex: 1,
        folderId: 'folder_1',
        status: OfflineTaskStatus.queued,
        completedPages: 0,
        totalPages: 0,
        updatedAt: 4000,
      ),
    ];

    final groups = buildOfflineAlbumGroups(
      chapters: chapters,
      albumMetas: const {
        '100': OfflineAlbumMeta(
          albumId: '100',
          title: 'Multi Chapter',
          author: 'Author A',
          folderId: 'deleted_folder',
          localCoverPath: '/tmp/100.jpg',
          updatedAt: 2500,
        ),
      },
      tasks: tasks,
      validFolderIds: {'folder_1'},
    );

    expect(groups.length, 2);

    // Sorted by latest updatedAt descending: album 200 (4000) then 100 (3000)
    final queuedGroup = groups[0];
    expect(queuedGroup.albumId, '200');
    expect(queuedGroup.folderId, 'folder_1');
    expect(queuedGroup.hasActiveDownload, isTrue);
    expect(queuedGroup.badgeText, '准备中');

    final multiGroup = groups[1];
    expect(multiGroup.albumId, '100');
    // Deleted folder normalizes back to uncategorized ('')
    expect(multiGroup.folderId, '');
    expect(multiGroup.chapters.map((c) => c.photoId).toList(), ['1001', '1002']);
    expect(multiGroup.totalPages, 35);
    expect(multiGroup.localCoverPath, '/tmp/100.jpg');
    expect(multiGroup.badgeText, '下载 50%');
  });

  test('buildOfflineAlbumGroups formats completed single and multi chapter badges', () {
    final groups = buildOfflineAlbumGroups(
      chapters: const [
        OfflineChapterMeta(
          albumId: '300',
          albumTitle: 'Single Ep',
          photoId: '3001',
          chapterTitle: '第 1 话',
          chapterIndex: 1,
          pageCount: 28,
          cachedAt: 5000,
        ),
        OfflineChapterMeta(
          albumId: '400',
          albumTitle: 'Two Eps',
          photoId: '4001',
          chapterTitle: '第 1 话',
          chapterIndex: 1,
          pageCount: 10,
          cachedAt: 1000,
        ),
        OfflineChapterMeta(
          albumId: '400',
          albumTitle: 'Two Eps',
          photoId: '4002',
          chapterTitle: '第 2 话',
          chapterIndex: 2,
          pageCount: 12,
          cachedAt: 2000,
        ),
      ],
      albumMetas: const {},
      tasks: const [],
      validFolderIds: const {},
    );

    final g300 = groups.firstWhere((g) => g.albumId == '300');
    final g400 = groups.firstWhere((g) => g.albumId == '400');
    expect(g300.badgeText, '28P');
    expect(g400.badgeText, '2话 · 22P');
  });
}
