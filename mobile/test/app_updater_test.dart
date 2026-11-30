import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/core/network/app_updater.dart';

void main() {
  test('compareAppVersions compares semantic versions numerically and ignores build metadata', () {
    expect(compareAppVersions('v2.1.1', '2.1.0'), greaterThan(0));
    expect(compareAppVersions('v2.10.0', 'v2.2.0'), greaterThan(0));
    expect(compareAppVersions('v2.1.0', '2.1.0+42'), 0);
    expect(compareAppVersions('2.1.0', '2.1.1'), lessThan(0));
    expect(compareAppVersions('v2.2.0-beta.1', '2.2.0'), lessThan(0));
    expect(compareAppVersions('v2.2.0-beta.2', 'v2.2.0-beta.1'), greaterThan(0));
    expect(compareAppVersions('v2.2.0', 'v2.2.0-rc.1'), greaterThan(0));
  });

  test('selectBestApkAsset filters non-apk assets and prefers release JMlis APK', () {
    final selected = selectBestApkAsset([
      {
        'name': 'checksums.txt',
        'browser_download_url': 'https://example.com/checksums.txt',
        'size': 128,
      },
      {
        'name': 'app-x86_64-release.apk',
        'browser_download_url': 'https://example.com/x86_64.apk',
        'size': 20000000,
      },
      {
        'name': 'JMlis-v2.1.1.apk',
        'browser_download_url': 'https://example.com/JMlis-v2.1.1.apk',
        'size': 28500000,
      },
    ]);

    expect(selected, isNotNull);
    expect(selected!.name, 'JMlis-v2.1.1.apk');
    expect(selected.sizeBytes, 28500000);

    expect(
      selectBestApkAsset([
        {
          'name': 'source.tar.gz',
          'browser_download_url': 'https://example.com/source.tar.gz',
          'size': 1024,
        },
      ]),
      isNull,
    );
  });

  test('AppReleaseInfo.fromGithubReleaseJson parses release payload and detects update', () {
    final info = AppReleaseInfo.fromGithubReleaseJson(
      {
        'tag_name': 'v2.2.0',
        'name': 'JMlis v2.2.0',
        'body': '1. 支持应用内检查更新\n2. 优化双页阅读',
        'html_url': 'https://github.com/Yalis0910/JMlis/releases/tag/v2.2.0',
        'published_at': '2026-11-30T02:00:00Z',
        'assets': [
          {
            'name': 'JMlis-v2.2.0.apk',
            'browser_download_url':
                'https://github.com/Yalis0910/JMlis/releases/download/v2.2.0/JMlis-v2.2.0.apk',
            'size': 30000000,
          },
        ],
      },
      currentVersion: '2.1.0',
    );

    expect(info.tagName, 'v2.2.0');
    expect(info.version, '2.2.0');
    expect(info.hasUpdate, isTrue);
    expect(info.hasApkAsset, isTrue);
    expect(info.apkName, 'JMlis-v2.2.0.apk');
    expect(info.apkSizeBytes, 30000000);
    expect(info.publishedAt, isNotNull);

    final same = AppReleaseInfo.fromGithubReleaseJson(
      {
        'tag_name': 'v2.1.0',
        'name': 'v2.1.0',
        'assets': [],
      },
      currentVersion: '2.1.0',
    );
    expect(same.hasUpdate, isFalse);
    expect(same.hasApkAsset, isFalse);
  });

  test('formatBytes formats byte counts cleanly', () {
    expect(formatBytes(0), '未知大小');
    expect(formatBytes(512), '512 B');
    expect(formatBytes(15 * 1024), '15 KB');
    expect(formatBytes((28.4 * 1024 * 1024).round()), '28.4 MB');
  });
}
