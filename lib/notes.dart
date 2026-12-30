// notes.dart —— txt 导入、切段、分组、本地「按意思」查找
// 原理：把每段文字换算成「字符指纹」（二字组加权向量），
// 问句同样换算后比贴合度，取最接近的几段。全程本机计算。
import 'dart:convert';
import 'dart:io';
import 'dart:math' as m;
import 'package:fast_gbk/fast_gbk.dart';
import 'data.dart';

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
  }
  for (final line in lines) {
    final l = line.trim();
    if (l.isEmpty) {
      flush();
      curTitle = null;
      continue;
    }
    final isTitle = l.length <= 20 &&
        !RegExp(r'[。！？，；、,.!?;]$').hasMatch(l) &&
        !l.startsWith('　');
    if (isTitle && buf.isEmpty) {
      curTitle = l.startsWith('《') ? l : '【$l】';
      continue;
    }
    buf.add(l);
    if (buf.join().length > 500) flush();
  }
  flush();
  return out;
}

Future<int> importTxt(String path, int groupId) async {
  final bytes = await File(path).readAsBytes();
  String text;
  try {
    text = utf8.decode(bytes);
    if (text.contains('\uFFFD') && bytes.length > 64) {
      text = gbk.decode(bytes); // Windows 常见的 GBK/ANSI 编码
    }
  } catch (_) {
    text = gbk.decode(bytes);
  }
  final name = path.split(Platform.pathSeparator).last;
  final docId = await DB.addDoc(name);
  final chunks = splitIntoChunks(text);
  var ord = 0;
  for (final c in chunks) {
    await DB.addChunk(NoteChunk(docId: docId, groupId: groupId, text: c, ord: ord++));
  }
  return chunks.length;
}

// ---- 字符指纹（二字组 TF 向量 + 余弦相似度） ----
Map<String, int> fingerprint(String text) {
  final t = text.replaceAll(RegExp(r'\s+'), '');
  final f = <String, int>{};
  for (var i = 0; i < t.length - 1; i++) {
    final bi = t.substring(i, i + 2);
    f[bi] = (f[bi] ?? 0) + 1;
  }
  // 单字也计入，短词也能命中
  for (var i = 0; i < t.length; i++) {
    final c = t[i];
    f[c] = (f[c] ?? 0) + 1;
  }
  return f;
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
  SearchHit(this.chunkId, this.text, this.source, this.score);
}

Future<List<SearchHit>> searchNotes(String query, {String? groupIdName, int top = 5}) async {
  final q = fingerprint(query);
  final chunks = await DB.allChunks();
  final groups = await DB.groups();
  final docs = await (await DB.db).query('docs');
  String docName(int id) {
    final r = docs.where((d) => d['id'] == id);
    return r.isEmpty ? '' : (r.first['filename'] as String? ?? '');
  }
  int gidOf(int id) {
    final r = chunks.where((c) => c['id'] == id);
    return r.isEmpty ? -1 : (r.first['groupId'] as int? ?? -1);
  }
  String gName(int id) {
    final r = groups.where((g) => g.id == id);
    return r.isEmpty ? '' : r.first.name;
  }
  final hits = <SearchHit>[];
  for (final c in chunks) {
    final text = c['text'] as String;
    if (groupIdName != null && gName(gidOf(c['id'] as int)) != groupIdName) continue;
    final score = similarity(q, fingerprint(text));
    if (score > 0.08) {
      hits.add(SearchHit(c['id'] as int, text,
          '${docName(c['docId'] as int)} · ${gName(gidOf(c['id'] as int))}', score));
    }
  }
  hits.sort((a, b) => b.score.compareTo(a.score));
  return hits.take(top).toList();
}
