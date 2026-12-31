// notes.dart —— txt 导入、切段、分组、本地「按意思」查找 + 问法教学规则
// 原理：把每段文字换算成「字符指纹」（二字组+单字向量），
// 问句同样换算后比贴合度，取最接近的几段。全程本机计算，不联网、不外传。
import 'dart:convert';
import 'dart:io';
import 'dart:math' as m;
import 'package:fast_gbk/fast_gbk.dart';
import 'data.dart';

String decodeTxtBytes(List<int> bytes) {
  try {
    final text = utf8.decode(bytes);
    if (text.contains('\uFFFD') && bytes.length > 16) {
      return gbk.decode(bytes); // Windows 常见的 GBK/ANSI 编码
    }
    return text;
  } catch (_) {
    try { return gbk.decode(bytes); } catch (_) { return latin1.decode(bytes); }
  }
}

// 切段规则：标题行（短、无句号逗号）挂到下一段开头；遇到句末标点收段；超长自动切分
List<String> splitIntoChunks(String raw) {
  final out = <String>[];
  final lines = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
  var buf = <String>[];
  String? curTitle;
  void flush() {
    final t = buf.join('\n').trim();
    if (t.length >= 2) {
      out.add(curTitle == null ? t : '$curTitle\n$t');
    }
    buf = [];
    curTitle = null;
  }
  final endPunct = RegExp(r'[。！？!?；;…」』）)]$');
  for (final line in lines) {
    final l = line.trim();
    if (l.isEmpty) {
      flush();
      continue;
    }
    final isTitle = l.length <= 22 && !endPunct.hasMatch(l) && !l.startsWith('　') &&
        !RegExp(r'^[一二三四五六七八九十百千万\d]+[、.．]\s*\S{6,}').hasMatch(l);
    if (isTitle) {
      flush();
      curTitle = l.startsWith('【') ? l : '【$l】';
      continue;
    }
    buf.add(l);
    final joinedLen = buf.join().length;
    if (endPunct.hasMatch(l) || joinedLen > 360) flush();
  }
  flush();
  return out;
}

// 准备导入：读取并解码切段（不写库，方便先询问同名/确认分组）
Future<List<String>> prepareTxtChunks(String path) async {
  final bytes = await File(path).readAsBytes();
  final text = decodeTxtBytes(bytes);
  return splitIntoChunks(text);
}

Future<int> importTxt(String path, int groupId,
    {void Function(int done, int total)? onProgress, String? fileName}) async {
  final chunks = await prepareTxtChunks(path);
  if (chunks.isEmpty) return 0;
  final name = fileName ?? path.split(RegExp(r'[\\/]')).last;
  final docId = await DB.addDoc(name);
  final list = <NoteChunk>[];
  for (var i = 0; i < chunks.length; i++) {
    list.add(NoteChunk(docId: docId, groupId: groupId, text: chunks[i], ord: i));
  }
  await DB.addChunksBatch(list, onProgress: onProgress);
  await DB.logHistory('导入txt', '《$name》拆出 ${list.length} 段 → 笔记库');
  return list.length;
}

// ---- 字符指纹（二字组 TF 向量 + 单字向量） ----
Map<String, int> fingerprint(String text) {
  final t = text.replaceAll(RegExp(r'\s+'), '').replaceAll('【', '').replaceAll('】', '');
  final f = <String, int>{};
  for (var i = 0; i < t.length - 1; i++) {
    final bi = t.substring(i, i + 2);
    f[bi] = (f[bi] ?? 0) + 1;
  }
  for (var i = 0; i < t.length; i++) {
    final c = t[i];
    f[c] = (f[c] ?? 0) + 1;
  }
  return f;
}

// 问句清洗：去掉「为什么/怎么/请问」等通用问话虚词，保留核心词
String cleanQueryWords(String q) {
  return q.replaceAll(
      RegExp(r'请问|我想知道|告诉我|关于|为什么|为啥|为何|怎么|怎样|如何|什么|哪些|哪个|的|了|吗|呢|吧|啊|呀|一下|到底|究竟|这件事|这个事情|现在'),
      ' ');
}

double similarity(Map<String, int> a, Map<String, int> b) {
  if (a.isEmpty || b.isEmpty) return 0;
  double dot = 0, na = 0, nb = 0;
  a.forEach((k, v) {
    na += v * v;
    final bv = b[k];
    if (bv != null) dot += v * bv;
  });
  b.forEach((_, v) => nb += v * v);
  if (na == 0 || nb == 0) return 0;
  return dot / (m.sqrt(na) * m.sqrt(nb));
}

class SearchHit {
  int chunkId;
  String text;
  String source;
  double score;
  bool taught; // 是否来自「你教过我的答案」
  int groupId;
  SearchHit(this.chunkId, this.text, this.source, this.score,
      {this.taught = false, this.groupId = 0});
}

// 纯检索排序函数（不碰数据库，方便本机单元测试）
List<SearchHit> rankNoteHits(
  String query,
  List<Map<String, Object?>> chunks, {
  int? groupId,
  int top = 5,
  String Function(int docId)? docNameOf,
  String Function(int groupId)? groupNameOf,
}) {
  final rawQ = fingerprint(query);
  final cleaned = cleanQueryWords(query);
  final cleanQ = fingerprint(cleaned);
  final subTerms = RegExp(r'[\u4e00-\u9fa5A-Za-z0-9]{2,}')
      .allMatches(cleaned)
      .map((e) => e.group(0)!)
      .where((s) => s.length >= 2)
      .toList();
  final hits = <SearchHit>[];
  for (final c in chunks) {
    final gid = (c['groupId'] as num?)?.toInt() ?? 0;
    if (groupId != null && groupId > 0 && gid != groupId) continue;
    final text = (c['text'] as String? ?? '');
    if (text.trim().isEmpty) continue;
    final fp = fingerprint(text);
    var score = similarity(rawQ, fp) * 0.6 + similarity(cleanQ, fp) * 0.4;
    if (subTerms.isNotEmpty) {
      var hitTerms = 0;
      for (final term in subTerms) {
        if (text.contains(term)) hitTerms++;
      }
      score += 0.28 * (hitTerms / subTerms.length);
    }
    if (score > 0.08) {
      final cid = (c['id'] as num).toInt();
      final did = (c['docId'] as num?)?.toInt() ?? 0;
      final fn = docNameOf != null ? docNameOf(did) : '';
      final gn = groupNameOf != null ? groupNameOf(gid) : '';
      final src = [if (fn.isNotEmpty) fn, if (gn.isNotEmpty) gn].join(' · ');
      hits.add(SearchHit(cid, text, src, m.min(0.99, score), groupId: gid));
    }
  }
  hits.sort((a, b) => b.score.compareTo(a.score));
  return hits.take(top).toList();
}

Future<List<SearchHit>> searchNotes(String query, {String? groupIdName, int? groupId, int top = 5}) async {
  final chunks = await DB.allChunks();
  final groups = await DB.groups();
  final gMap = {for (final g in groups) g.id!: g.name};
  final docs = await (await DB.db).query('docs');
  final dMap = {for (final d in docs) (d['id'] as num).toInt(): (d['filename'] as String? ?? '')};
  int? gid = groupId;
  if (gid == null && groupIdName != null && groupIdName.isNotEmpty) {
    for (final g in groups) { if (g.name == groupIdName) gid = g.id; }
  }
  return rankNoteHits(query, chunks, groupId: gid, top: top,
      docNameOf: (id) => dMap[id] ?? '', groupNameOf: (id) => gMap[id] ?? '');
}

// ---- 教一次记住：问法规则匹配（纯函数） ----
// rules: [{'id':..., 'query':..., 'chunkIds':'[1,2,3]'}]
// 返回按用户排好的 1~6 顺位排列的 chunkId 列表（第 1 句最重磅）
List<int>? matchTaughtRule(String query, List<Map<String, Object?>> rules) {
  final q = query.trim();
  if (q.isEmpty || rules.isEmpty) return null;
  final qFp = fingerprint(q);
  final qClean = fingerprint(cleanQueryWords(q));
  Map<String, Object?>? best;
  var bestScore = 0.0;
  for (final r in rules) {
    final rq = (r['query'] as String? ?? '').trim();
    if (rq.isEmpty) continue;
    var s = m.max(similarity(qFp, fingerprint(rq)), similarity(qClean, fingerprint(cleanQueryWords(rq))));
    if (q == rq) s = 1.0;
    else if (q.contains(rq) || rq.contains(q)) s = m.max(s, 0.85);
    if (s > bestScore) { bestScore = s; best = r; }
  }
  if (best == null || bestScore < 0.48) return null;
  try {
    final ids = (jsonDecode(best['chunkIds'] as String? ?? '[]') as List)
        .map((e) => (e as num).toInt()).where((id) => id > 0).take(6).toList();
    return ids.isEmpty ? null : ids;
  } catch (_) {
    return null;
  }
}

// ---- 闪念进笔记库智能归组（纯函数）：优先匹配组名/组内原话意思，拿不准落 fallbackId ----
int guessNoteGroup(String text, List<NoteGroup> groups, Map<int, List<String>> groupSamples,
    {int fallbackId = 0}) {
  final t = text.trim();
  if (t.isEmpty) return fallbackId;
  NoteGroup? nameHit;
  var bestNameLen = 0;
  for (final g in groups) {
    final gn = g.name.trim();
    if (gn.isEmpty || gn == '未分组' || gn == '未分类' || gn == '闪念笔记') continue;
    if (gn.length >= 2 && t.contains(gn) && gn.length > bestNameLen) {
      nameHit = g;
      bestNameLen = gn.length;
    }
  }
  if (nameHit != null) return nameHit.id!;
  final fp = fingerprint(t);
  var bestGid = fallbackId;
  var bestScore = 0.0;
  for (final g in groups) {
    if (g.name == '未分组' || g.name == '未分类' || g.name == '闪念笔记') continue;
    final samples = groupSamples[g.id] ?? const <String>[];
    if (samples.isEmpty) continue;
    var sum = 0.0;
    final n = m.min(samples.length, 30);
    for (var i = 0; i < n; i++) { sum += similarity(fp, fingerprint(samples[i])); }
    final avg = sum / n;
    if (avg > bestScore) { bestScore = avg; bestGid = g.id!; }
  }
  if (bestScore >= 0.30) return bestGid;
  return fallbackId;
}
