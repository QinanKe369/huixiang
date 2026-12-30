// echo.dart —— 回响弹窗：到点取「你笔记里的原话」
// 取话顺序：任务单独绑定 > 分类绑定 > 按意思推荐 > 兜底默认句
// 顺位规则：用户自排（1~6，最重置顶），可选随机（可锁第 1 句）
import 'dart:math' as m;
import 'data.dart';
import 'notes.dart';

class EchoResult {
  List<String> texts;
  String sourceLabel;
  EchoResult(this.texts, this.sourceLabel);
}

Future<EchoResult> resolveEcho(Task t, Cat? cat,
    {bool random = false, bool lockFirst = true}) async {
  // 1. 任务单独绑定
  var ids = await DB.pinnedFor(t.id ?? -1);
  var label = '你的笔记原话 · 本条绑定';
  // 2. 分类绑定
  if (ids.isEmpty && cat != null) {
    ids = await DB.catEchoFor(cat.id ?? -1);
    label = '你的笔记原话 · 分类「${cat.name}」';
  }
  // 3. 按意思推荐
  if (ids.isEmpty) {
    final hits = await searchNotes(t.title, top: 6);
    if (hits.isNotEmpty) {
      ids = hits.map((h) => h.chunkId).toList();
      label = '你的笔记原话 · 按意思推荐';
    }
  }
  // 4. 兜底
  if (ids.isEmpty) {
    final fallback = [
      '想到了就去做，做一点点也是开始。',
      '老板交代的事你都能按时完成，自己的事也值得同样对待。',
      '被动吃的苦很多人都能承受，主动的苦才是自己选的路。',
    ];
    return EchoResult([fallback[m.Random().nextInt(fallback.length)]], '内置提醒');
  }

  var texts = <String>[];
  for (final id in ids) {
    final txt = await DB.chunkText(id);
    if (txt.isNotEmpty) texts.add(txt);
  }
  if (random) {
    final r = m.Random();
    final first = lockFirst && texts.isNotEmpty ? texts[0] : null;
    if (first != null) texts = [first, ...texts.sublist(1)..shuffle(r)];
    else texts.shuffle(r);
  }
  if (texts.length > 6) texts = texts.sublist(0, 6);
  return EchoResult(texts, label);
}

// 组装通知正文：做什么 + 为什么（取顺位第 1 句）
Future<String> echoBody(Task t, Cat? cat) async {
  final e = await resolveEcho(t, cat);
  final quote = e.texts.isEmpty ? '' : '\n\n—— ${e.texts.first}';
  return '${t.title}$quote';
}
