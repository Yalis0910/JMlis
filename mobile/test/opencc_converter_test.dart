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

  test('OpenCcManager caches results and skips ASCII-only strings', () {
    final raw = File('assets/opencc/tw2sp.json').readAsStringSync();
    final mgr = OpenCcManager.instance;
    mgr.loadFromJsonStringForTest(raw);

    expect(mgr.isReady, isTrue);
    expect(mgr.convert('JM998877'), 'JM998877');
    expect(mgr.convert('連載更新'), '连载更新');
    expect(mgr.convert('連載更新'), '连载更新');
  });
}
