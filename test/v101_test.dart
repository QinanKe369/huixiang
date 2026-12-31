import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:fast_gbk/fast_gbk.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:huixiang/notes.dart';
import 'package:huixiang/one_listen_parse.dart';
import 'package:huixiang/data.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('笔记切段与编码', () {
    test('标题挂到下一段、按句号收段', () {
      final raw = '第一章 执行力\n为什么道理懂却做不到？因为对自己不够狠。真正厉害的人说到做到。\n\n念佛的重要性\n念佛是念念归心，不退转。';
      final cs = splitIntoChunks(raw);
      expect(cs.length, 2);
      expect(cs[0].contains('第一章'), true);
      expect(cs[0].contains('说到做到'), true);
      expect(cs[1].startsWith('【念佛的重要性】'), true);
    });

    test('GBK 编码 txt 能正确解码', () {
      final s = '执行力训练：说到做到，绝不拖延。';
      final bytes = gbk.encode(s);
      expect(decodeTxtBytes(bytes), s);
      final u8 = utf8.encode(s);
      expect(decodeTxtBytes(u8), s);
    });
  });

  group('按意思查找 + 教一次记住 + 智能归组', () {
    final chunks = [
      {'id': 1, 'docId': 1, 'groupId': 2, 'ord': 0, 'text': '执行力的底层逻辑：先动起来再追求完美，行动是治愈恐惧的良药。'},
      {'id': 2, 'docId': 1, 'groupId': 2, 'ord': 1, 'text': '面对困难不要退缩，把大目标拆成今天能做的一小步。'},
      {'id': 3, 'docId': 2, 'groupId': 3, 'ord': 0, 'text': '念佛是为了念念觉照，把心安住在当下，为什么要念佛要先明白这个理。'},
      {'id': 4, 'docId': 2, 'groupId': 3, 'ord': 1, 'text': '每日定课贵在坚持，点香诵经提醒自己不忘初心。'},
    ];

    test('按意思命中且分组筛选生效', () {
      final h = rankNoteHits('执行力到底怎么才能坚持', chunks, top: 2);
      expect(h.isNotEmpty, true);
      final inG3 = rankNoteHits('念佛的重要性', chunks, groupId: 3, top: 3);
      expect(inG3.every((e) => e.groupId == 3), true);
      expect(inG3.first.chunkId, 3);
    });

    test('教一次记住：乱序给顺位、再问相似问法按 1~6 顺位直接贴这几句', () {
      final rules = [
        {'id': 10, 'query': '执行力怎么落地', 'chunkIds': '[2,1]'},
      ];
      final m1 = matchTaughtRule('执行力怎么落地', rules);
      expect(m1, [2, 1]); // 第 1 句必须是用户指定的 id=2，不被系统重排
      final m2 = matchTaughtRule('请问执行力要怎么落地呢', rules);
      expect(m2, isNotNull);
      expect(m2!.first, 2);
      expect(matchTaughtRule('今天晚饭吃什么', rules), isNull);
    });

    test('闪念进笔记库智能归组', () {
      final gs = [
        NoteGroup(id: 3, name: '念佛'),
        NoteGroup(id: 2, name: '执行力'),
        NoteGroup(id: 9, name: '闪念笔记'),
      ];
      expect(guessNoteGroup('今天念佛一百声，心里很静', gs, {}, fallbackId: 9), 3);
      expect(guessNoteGroup('随缘记录一下天气不错', gs, {}, fallbackId: 9), 9);
    });
  });

  group('一键听链接与喜马拉雅解析', () {
    test('整段分享文案提取链接与裸域名补全', () {
      final share = '我正在听"金刚经诵读"，快来听听吧！（分享自@喜马拉雅） https://www.ximalaya.com/sound/123456?_sonic=0 更多内容';
      expect(extractUrlsFromShare(share), ['https://www.ximalaya.com/sound/123456?_sonic=0']);
      expect(extractUrlsFromShare('听听看 www.ximalaya.com/album/778899。'), ['https://www.ximalaya.com/album/778899']);
      expect(isDirectAudioUrl('https://aod.cos.tx.xmcdn.com/abc.m4a'), true);
      expect(isMiniProgramToken('#小程序://某某听经/abc123'), true);
    });

    test('从喜马拉雅页面 HTML 提取曲目、标题并去重转 https', () {
      final t1 = jsonEncode({'title': '金刚经 第一品', 'playPathAacv24': 'http://aod.cos.tx.xmcdn.com/a1.m4a'});
      final t2 = jsonEncode({'title': '金刚经 第二品', 'playPathAacv24': 'http://aod.cos.tx.xmcdn.com/a2.m4a'});
      final html = '<html><head><title>金刚经诵读_喜马拉雅</title></head><script>' + t1 + ' ' + t2 + '</script></html>';
      final tracks = parseXimalayaTracksFromHtml(html);
      expect(tracks.length, 2);
      expect(tracks[0]['url'], 'https://aod.cos.tx.xmcdn.com/a1.m4a');
      expect(tracks[0]['title'], '金刚经 第一品');
      expect(tracks[1]['title'], '金刚经 第二品');
      expect(extractPageTitle(html), '金刚经诵读');
    });
  });

  group('真实 SQLite 本机数据库全流程验证', () {
    test('批量导入/按出处筛选/改字/删段/教学规则入库与命中/1~6 顺位调序', () async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final tmpDir = await Directory.systemTemp.createTemp('hx_test_db');
      await openDatabase('${tmpDir.path}/test.db', version: 7, onCreate: (d, v) async {
        await d.execute('CREATE TABLE cats(id INTEGER PRIMARY KEY AUTOINCREMENT,name TEXT, ord INTEGER, soundPath TEXT, vibrate INTEGER)');
        await d.execute('CREATE TABLE tasks(id INTEGER PRIMARY KEY AUTOINCREMENT,title TEXT, note TEXT, catId INTEGER, priority INTEGER, dueMs INTEGER,repeat TEXT, done INTEGER, doneAtMs INTEGER, deletedAtMs INTEGER, subs TEXT,color INTEGER DEFAULT 0, alertMode INTEGER DEFAULT 0, taskSound TEXT,vibProfile INTEGER DEFAULT 0, vibOnMs INTEGER DEFAULT -1,vibOffMs INTEGER DEFAULT -1, vibDurSec INTEGER DEFAULT -1, leadMin INTEGER DEFAULT 0,tags TEXT DEFAULT "", sortOrder INTEGER DEFAULT 0, quadrant INTEGER DEFAULT 0, updatedAtMs INTEGER DEFAULT 0)');
        await d.execute('CREATE TABLE docs(id INTEGER PRIMARY KEY AUTOINCREMENT, filename TEXT)');
        await d.execute('CREATE TABLE groups(id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT, ord INTEGER)');
        await d.execute('CREATE TABLE chunks(id INTEGER PRIMARY KEY AUTOINCREMENT,docId INTEGER, groupId INTEGER, text TEXT, ord INTEGER)');
        await d.execute('CREATE TABLE pins(id INTEGER PRIMARY KEY AUTOINCREMENT,taskId INTEGER, chunkId INTEGER, ord INTEGER)');
        await d.execute('CREATE TABLE catEcho(id INTEGER PRIMARY KEY AUTOINCREMENT,catId INTEGER, chunkId INTEGER, ord INTEGER)');
        await d.execute('CREATE TABLE history(id INTEGER PRIMARY KEY AUTOINCREMENT,ts INTEGER, action TEXT, detail TEXT)');
        await d.execute('CREATE TABLE ask_rules(id INTEGER PRIMARY KEY AUTOINCREMENT, query TEXT, chunkIds TEXT, createdMs INTEGER DEFAULT 0)');
      });
      // 直接把 DB._db 指向测试库不方便（私有），改为测 DB 静态方法前先设置 _resolvedPath
      await DB.closeDbForTest();
      DB.setDbPathForTest('${tmpDir.path}/test2.db');
      final docA = await DB.addDoc('执行力心法.txt');
      final list = List.generate(250, (i) => NoteChunk(docId: docA, groupId: 1, text: '执行力第$i条：马上行动不拖延。', ord: i));
      final progressSeen = <int>[];
      await DB.addChunksBatch(list, onProgress: (d, t) => progressSeen.add(d));
      expect(progressSeen.last, 250);
      final c250 = await DB.countChunksInGroup(1);
      expect(c250, 250);
      final page2 = await DB.chunksInGroup(1, limit: 60, offset: 60);
      expect(page2.length, 60);
      final filtered = await DB.chunksInGroup(1, keyword: '第199条');
      expect(filtered.length, 1);
      final firstId = filtered.first['id'] as int;
      await DB.updateChunk(firstId, '已校正的执行力原话');
      expect(await DB.chunkText(firstId), '已校正的执行力原话');

      // 教学规则入库与检索
      await DB.addAskRule('执行力怎么落地', [firstId, (page2.first['id'] as int)]);
      final rules = await DB.askRules();
      expect(matchTaughtRule('请问执行力怎么落地', rules), [firstId, page2.first['id']]);

      // pins 顺位调序 & catEcho 追加顺位
      await DB.pinChunk(99, 10, 0);
      await DB.pinChunk(99, 11, 1);
      await DB.reorderPins(99, [11, 10]);
      expect(await DB.pinnedFor(99), [11, 10]);
      await DB.bindCatEcho(5, 20, -1);
      await DB.bindCatEcho(5, 21, -1);
      expect(await DB.catEchoFor(5), [20, 21]);
      await DB.reorderCatEcho(5, [21, 20]);
      expect(await DB.catEchoFor(5), [21, 20]);

      // 删文档清理绑定
      await DB.pinChunk(99, firstId, 0);
      await DB.deleteDocChunks(docA);
      expect(await DB.docChunkCount(docA), 0);
      expect(await DB.chunkText(firstId), '');
      try { await tmpDir.delete(recursive: true); } catch (_) {}
    });
  });
}
