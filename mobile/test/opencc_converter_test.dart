import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jmlis/core/utils/opencc_converter.dart';

void main() {
  test('OpenCcConverter converts JM traditional titles and TW phrases accurately', () {
    final raw = File('assets/opencc/tw2sp.json').readAsStringSync();
    final converter = OpenCcConverter.fromJsonString(raw);

    expect(converter.convert('連載更新→右滑看更多→'), '连载更新→右滑看更多→');
    expect(converter.convert('C108&推薦本本'), 'C108&推荐本本');
    expect(converter.convert('想被職權騷擾我的...'), '想被职权骚扰我的...');
    expect(converter.convert('全彩 無修正 單行本 漢化 觸手 蘿莉'), '全彩 无修正 单行本 汉化 触手 萝莉');
    expect(converter.convert('軟體 網路 影片 伺服器 資料夾 檔案'), '软件 网络 视频 服务器 文件夹 文件');
    expect(converter.convert('台灣 臺灣 裡面 後面 頭髮 發展 皇后'), '台湾 台湾 里面 后面 头发 发展 皇后');
    expect(converter.convert('JM123456'), 'JM123456');
    expect(converter.convert(''), '');
  });

  test('OpenCcConverter converts Simplified Chinese to Traditional (s2twp) accurately', () {
    final gzBytes = File('assets/opencc/s2twp.json.gz').readAsBytesSync();
    final raw = utf8.decode(gzip.decode(gzBytes));
    final converter = OpenCcConverter.fromJsonString(raw);

    expect(converter.convert('连载更新 文件夹 软件 服务器'), '連載更新 資料夾 軟體 伺服器');
    expect(converter.convert('某栋高楼大厦 侦探事务所 招呼'), '某棟高樓大廈 偵探事務所 招呼');
    expect(converter.convert('头发 后面 皇后 发展'), '頭髮 後面 皇后 發展');
  });

  test('OpenCcManager caches both tw2sp and s2twp results', () {
    final raw = File('assets/opencc/tw2sp.json').readAsStringSync();
    final tradGz = File('assets/opencc/s2twp.json.gz').readAsBytesSync();
    final tradRaw = utf8.decode(gzip.decode(tradGz));
    final mgr = OpenCcManager.instance;
    mgr.loadFromJsonStringForTest(raw);
    mgr.loadTraditionalFromJsonStringForTest(tradRaw);

    expect(mgr.isReady, isTrue);
    expect(mgr.isTraditionalReady, isTrue);
    expect(mgr.convert('JM998877'), 'JM998877');
    expect(mgr.convert('連載更新'), '连载更新');
    expect(mgr.convert('連載更新'), '连载更新');
    expect(mgr.convertToTraditional('连载更新'), '連載更新');
    expect(mgr.convertToTraditional('连载更新'), '連載更新');
  });
}
