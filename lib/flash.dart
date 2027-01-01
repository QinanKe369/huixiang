// flash.dart —— 闪念自动归位（含「归错改一次就记住」学习规则，与原生侧边栏共享同一份规则）
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'data.dart';
import 'notes.dart';
import 'nlp.dart';
import 'notif.dart';

const String kFlashLearnKey = 'flash_learn_rules'; // 原生侧对应 flutter.flash_learn_rules

class FlashResult {
  String whereDesc;
  int? createdTaskId;
  List<int> createdTaskIds;
  int? parentTaskId;
  String subText;
  bool toNote;
  int? createdChunkId;
  FlashResult(this.whereDesc, {this.createdTaskId, List<int>? createdTaskIds,
      this.parentTaskId, this.subText = '', this.toNote = false, this.createdChunkId})
      : createdTaskIds = createdTaskIds ?? const [];
}

String learnKeywordOf(String raw) {
  var s = raw.trim();
  s = s.replaceFirst(RegExp(r'^(笔记：|笔记:|#笔记)\s*'), '').trim();
  final segs = s.split(RegExp(r'[：:，,。！？!?.。、\s（）()【】\[\]]'))
      .map((e) => e.trim()).where((e) => e.length >= 2).toList();
  if (segs.isNotEmpty) {
    final f = segs.first;
    return f.length > 6 ? f.substring(0, 6) : f;
  }
  final clean = s.replaceAll(RegExp(r'[^\u4e00-\u9fa5a-zA-Z0-9]'), '');
  return clean.length > 6 ? clean.substring(0, 6) : clean;
}

Future<List<Map<String, dynamic>>> loadLearnRules() async {
  try {
    final p = await SharedPreferences.getInstance();
    await p.reload();
    final raw = p.getString(kFlashLearnKey) ?? '[]';
    return (jsonDecode(raw) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  } catch (_) {
    return [];
  }
}

Future<void> saveLearnRules(List<Map<String, dynamic>> rules) async {
  final p = await SharedPreferences.getInstance();
  await p.setString(kFlashLearnKey, jsonEncode(rules.take(120).toList()));
}

// 用户手动把闪念改放到分类或笔记分组时：记住「关键词 → 目标」，下次自动命中
Future<void> learnFromManualMove(String rawText, String kind, int id) async {
  final kw = learnKeywordOf(rawText);
  if (kw.length < 2) return;
  final rules = await loadLearnRules();
  rules.removeWhere((r) => r['kw'] == kw);
  rules.insert(0, {'kw': kw, 'kind': kind, 'id': id, 'ts': DateTime.now().millisecondsSinceEpoch});
  await saveLearnRules(rules);
  await DB.logHistory('学习归位规则', '以后带「$kw」的闪念优先归到${kind == 'note' ? '笔记分组' : '任务分类'}#$id');
}

Future<Map<String, dynamic>?> _matchLearnRule(String text) async {
  final rules = await loadLearnRules();
  Map<String, dynamic>? best;
  var bestLen = 0;
  for (final r in rules) {
    final kw = (r['kw'] as String? ?? '').trim();
    if (kw.length >= 2 && text.contains(kw) && kw.length > bestLen) {
      best = r; bestLen = kw.length;
    }
  }
  return best;
}

Future<FlashResult> placeFlash(String raw) async {
  final text = raw.trim();
  if (text.isEmpty) throw Exception('内容为空');
  final p = parseQuick(text);
  final cleanTitle = p.title.trim().isEmpty ? text : p.title.trim();

  // 0) 先查「归错学习规则」（不覆盖带明确时间的任务提醒）
  if (p.due == null) {
    final rule = await _matchLearnRule(text);
    if (rule != null) {
      final kind = rule['kind'] as String? ?? '';
      final id = (rule['id'] as num?)?.toInt() ?? 0;
      if (kind == 'note') {
        final gs = await DB.groups();
        final match = gs.where((g) => g.id == id).toList();
        if (match.isNotEmpty) {
          final docId = await _defaultFlashDocId();
          final cid = await DB.addChunk(NoteChunk(docId: docId, groupId: id, text: text, ord: DateTime.now().millisecondsSinceEpoch % 1000000));
          await DB.logHistory('闪念归位(已学习)', '「$text」→ 按学习规则入笔记库「${match.first.name}」');
          return FlashResult('按记忆规则入笔记库「${match.first.name}」', toNote: true, createdChunkId: cid);
        }
      } else if (kind == 'cat') {
        final cats = await DB.cats();
        if (id == 0 || cats.any((c) => c.id == id)) {
          final tid = await DB.addTask(Task(title: cleanTitle, catId: id, priority: p.priority));
          final cname = _catName(cats, id);
          await DB.logHistory('闪念归位(已学习)', '「$text」→ 按学习规则入「$cname」');
          try { await rescheduleAll(); } catch (_) {}
          return FlashResult('按记忆规则归入「$cname」', createdTaskId: tid);
        }
      }
    }
  }

  final cats = await DB.cats();
  final openTasks = (await DB.tasks()).where((t) => !t.done).toList();

  final qf = fingerprint(text);
  Task? bestTask;
  double bestTaskScore = 0;
  for (final t in openTasks) {
    final sc = similarity(qf, fingerprint('${t.title} ${t.note}'));
    if (sc > bestTaskScore) { bestTaskScore = sc; bestTask = t; }
  }

  Cat? bestCat;
  double bestCatScore = 0;
  for (final c in cats) {
    final titles = openTasks.where((t) => t.catId == c.id).map((t) => t.title).join(' ');
    var sc = similarity(qf, fingerprint('${c.name} $titles'));
    if (c.name.length >= 2 && text.contains(c.name)) sc += 0.35;
    if (sc > bestCatScore) { bestCatScore = sc; bestCat = c; }
  }

  if (p.due == null && bestTask != null && bestTaskScore >= 0.24) {
    final t = bestTask;
    t.subs.add(SubItem(cleanTitle));
    await DB.updateTask(t, log: false);
    await DB.logHistory('闪念归位', '「$text」→ 归入任务「${t.title}」子任务（贴合度 ${(bestTaskScore * 100).toStringAsFixed(0)}%）');
    return FlashResult('已挂到任务「${t.title}」的子任务里', parentTaskId: t.id, subText: cleanTitle);
  }

  final targetCatId = (bestCat != null && bestCatScore >= 0.12) ? bestCat.id! : 0;
  // 时间段（如「上午11:00到下午4:00睡觉」）自动拆成「开始」「结束」两条提醒；单点时间仍是一条
  final parts = expandRangeTasks(p);
  final createdIds = <int>[];
  for (final it in parts) {
    final tTitle = it.title.trim().isEmpty ? text : it.title.trim();
    final nt = Task(
      title: tTitle, catId: targetCatId, priority: it.priority,
      dueMs: it.due?.millisecondsSinceEpoch, repeat: it.repeat,
    );
    createdIds.add(await DB.addTask(nt, log: false));
  }
  final id = createdIds.first;
  final where = p.isRange
      ? '新建任务到「${_catName(cats, targetCatId)}」（${p.rangeLabel}，开始与结束各一次提醒）'
      : '新建任务到「${_catName(cats, targetCatId)}」'
          '${p.due != null ? '（${p.due!.month}月${p.due!.day}日 ${p.due!.hour.toString().padLeft(2, '0')}:${p.due!.minute.toString().padLeft(2, '0')} 提醒）' : ''}';
  await DB.logHistory('闪念归位', '「$text」→ $where');
  try { await rescheduleAll(); } catch (_) {}
  return FlashResult(where, createdTaskId: id, createdTaskIds: createdIds);
}

String _catName(List<Cat> cats, int id) {
  if (id == 0) return '未分类';
  for (final c in cats) { if (c.id == id) return c.name; }
  return '未分类';
}

Future<int> _defaultFlashDocId() async {
  final docs = await (await DB.db).query('docs', where: "filename='闪念速记'", limit: 1);
  if (docs.isNotEmpty) return docs.first['id'] as int;
  return DB.addDoc('闪念速记');
}

// 撤销一次闪念归位
Future<void> undoFlash(FlashResult r) async {
  if (r.toNote && r.createdChunkId != null) {
    await DB.delChunk(r.createdChunkId!);
    await DB.logHistory('撤销闪念归位', '从笔记库撤回闪念');
  } else if (r.createdTaskIds.isNotEmpty) {
    for (final id in r.createdTaskIds) {
      await DB.purgeTask(id);
    }
    await DB.logHistory('撤销闪念归位', '删除刚建的任务 ${r.createdTaskIds.map((e) => '#$e').join(' ')}');
    try { await rescheduleAll(); } catch (_) {}
  } else if (r.createdTaskId != null) {
    await DB.purgeTask(r.createdTaskId!);
    await DB.logHistory('撤销闪念归位', '删除刚建的任务 #${r.createdTaskId}');
    try { await rescheduleAll(); } catch (_) {}
  } else if (r.parentTaskId != null) {
    final all = await DB.tasks();
    for (final t in all) {
      if (t.id == r.parentTaskId) {
        t.subs.removeWhere((s) => s.text == r.subText);
        await DB.updateTask(t, log: false);
        await DB.logHistory('撤销闪念归位', '从任务「${t.title}」移除子任务「${r.subText}」');
        break;
      }
    }
  }
}
