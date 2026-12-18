import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/core/i18n/app_i18n.dart';
import 'package:jmlis/core/utils/opencc_converter.dart';
import 'package:jmlis/data/sources/comic_data_source.dart';

void main() {
  setUpAll(() {
    final raw = File('assets/opencc/tw2sp.json').readAsStringSync();
    OpenCcManager.instance.loadFromJsonStringForTest(raw);
  });

  test('AppI18n provides localized strings for zhHans, zhHant, and en', () {
    const zhHans = AppI18n(
      language: AppLanguage.zhHans,
      remoteConversionMode: RemoteConversionMode.auto,
      convertRemote: true,
      openCcVersion: 1,
    );
    const zhHant = AppI18n(
      language: AppLanguage.zhHant,
      remoteConversionMode: RemoteConversionMode.auto,
      convertRemote: false,
      openCcVersion: 1,
    );
    const en = AppI18n(
      language: AppLanguage.en,
      remoteConversionMode: RemoteConversionMode.auto,
      convertRemote: false,
      openCcVersion: 1,
    );

    expect(zhHans.s.tabHome, '探索');
    expect(zhHant.s.tabHome, '探索');
    expect(en.s.tabHome, 'Discover');

    expect(zhHans.s.settingsTitle, '我的与设置');
    expect(zhHant.s.settingsTitle, '我的與設定');
    expect(en.s.settingsTitle, 'Me & Settings');

    expect(zhHans.s.sectionBlockedTags, '黑名单');
    expect(zhHant.s.sectionBlockedTags, '黑名單');
    expect(en.s.sectionBlockedTags, 'BLACKLIST');

    expect(zhHans.s.settingsTabBlacklist, '黑名单与标签');
    expect(zhHant.s.settingsTabBlacklist, '黑名單與標籤');
    expect(en.s.settingsTabBlacklist, 'Blacklist & Tags');
  });

  test('AppI18n.td respects convertRemote flag cleanly', () {
    const sample = '連載更新→右滑看更多→ C108&推薦本本';

    const convertOn = AppI18n(
      language: AppLanguage.zhHans,
      remoteConversionMode: RemoteConversionMode.auto,
      convertRemote: true,
      openCcVersion: 1,
    );
    const convertAlwaysInEn = AppI18n(
      language: AppLanguage.en,
      remoteConversionMode: RemoteConversionMode.always,
      convertRemote: true,
      openCcVersion: 1,
    );
    const convertOff = AppI18n(
      language: AppLanguage.zhHans,
      remoteConversionMode: RemoteConversionMode.off,
      convertRemote: false,
      openCcVersion: 1,
    );
    const englishAuto = AppI18n(
      language: AppLanguage.en,
      remoteConversionMode: RemoteConversionMode.auto,
      convertRemote: false,
      openCcVersion: 1,
    );

    expect(convertOn.td(sample), '连载更新→右滑看更多→ C108&推荐本本');
    expect(convertAlwaysInEn.td(sample), '连载更新→右滑看更多→ C108&推荐本本');
    expect(convertOff.td(sample), sample);
    expect(englishAuto.td(sample), sample);
    expect(convertOn.td(''), '');
  });

  test('AppI18n.fmt, categoryLabel, and subCategoryLabel format properly', () {
    const zhHans = AppI18n(
      language: AppLanguage.zhHans,
      remoteConversionMode: RemoteConversionMode.auto,
      convertRemote: true,
      openCcVersion: 1,
    );
    const en = AppI18n(
      language: AppLanguage.en,
      remoteConversionMode: RemoteConversionMode.auto,
      convertRemote: false,
      openCcVersion: 1,
    );

    expect(zhHans.fmt(zhHans.s.totalWorksTpl, {'count': 42}), '共 42 部');
    expect(en.fmt(en.s.totalWorksTpl, {'count': 42}), '42 titles');

    expect(zhHans.categoryLabel('single', '單行本'), '单行本');
    expect(en.categoryLabel('single', '單行本'), 'Tankobon');
    expect(zhHans.categoryLabel('unknown_slug', '推薦分類'), '推荐分类');

    expect(zhHans.subCategoryLabel('chinese', '漢化'), '汉化');
    expect(en.subCategoryLabel('no_mosaic', '去碼'), 'Uncensored');
    expect(zhHans.subCategoryLabel('custom_sub', '全彩漫畫'), '全彩漫画');

    expect(zhHans.fmt(zhHans.s.authorBadgeTpl, {'name': '画师A'}), '作者: 画师A');
    expect(zhHans.fmt(zhHans.s.workBadgeTpl, {'name': '原作B'}), '原作: 原作B');
    expect(zhHans.fmt(zhHans.s.actorBadgeTpl, {'name': '角色C'}), '角色: 角色C');
    expect(zhHans.fmt(zhHans.s.copiedAlbumIdTpl, {'id': 'JM279111'}), '已复制车号：JM279111');
    expect(en.fmt(en.s.copiedAlbumIdTpl, {'id': 'JM279111'}), 'Copied ID: JM279111');
    expect(zhHans.categoryLabel('meiman', 'English Manga'), 'English / 美漫');
    expect(en.categoryLabel('meiman', 'English Manga'), 'English Manga');
    expect(zhHans.categoryLabel('another_cosplay', 'Cosplay'), 'Cosplay');
    expect(zhHans.categoryLabel('3D', '3D'), '3D');
    expect(zhHans.categoryLabel('禁漫漢化組', '禁漫漢化組'), '禁漫汉化组');
    expect(en.categoryLabel('禁漫漢化組', '禁漫漢化組'), 'JM Fansub');
  });
}
