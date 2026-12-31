// flash.dart —— 闪念自动归位：随手记一句，按意思自动挂到最相关的任务子项，或归入最相关分类
import 'data.dart';
import 'notes.dart';
import 'nlp.dart';
import 'notif.dart';

class FlashResult {
  String whereDesc; // 给用户看的「已归到哪里」
  int? createdTaskId; // 若新建了任务，撤销时删除它
  int? parentTaskId; // 若挂到了已有任务的子任务，撤销时移除该子任务
  String subText; // 追加的子任务文本
  FlashResult(this.whereDesc, {this.createdTaskId, this.parentTaskId, this.subText = ''});
}

Future<FlashResult> placeFlash(String raw) async {
  final text = raw.trim();
  if (text.isEmpty) throw Exception('内容为空');
  final p = parseQuick(text);
  final cleanTitle = p.title.trim().isEmpty ? text : p.title.trim();
  final cats = await DB.cats();
  final openTasks = (await DB.tasks()).where((t) => !t.done).toList();

  // 1) 先尝试挂到「最相关的已有未完成任务」的子任务（意思相近且足够像）
  final qf = fingerprint(text);
  Task? bestTask;
  double bestTaskScore = 0;
  for (final t in openTasks) {
    final sc = similarity(qf, fingerprint('${t.title} ${t.note}'));
    if (sc > bestTaskScore) { bestTaskScore = sc; bestTask = t; }
  }

  // 2) 再算与各分类的贴合度（分类名 + 该分类已有任务标题）
  Cat? bestCat;
  double bestCatScore = 0;
  for (final c in cats) {
    final titles = openTasks.where((t) => t.catId == c.id).map((t) => t.title).join(' ');
    var sc = similarity(qf, fingerprint('${c.name} $titles'));
    if (c.name.length >= 2 && text.contains(c.name)) sc += 0.35; // 明说分类名优先
    if (sc > bestCatScore) { bestCatScore = sc; bestCat = c; }
  }

  String catName(int id) {
    for (final c in cats) { if (c.id == id) return c.name; }
    return '未分类';
  }

  // 带明确时间的闪念不塞进别人子任务（它有自己的提醒时刻），直接独立成任务
  if (p.due == null && bestTask != null && bestTaskScore >= 0.24) {
    final t = bestTask;
    t.subs.add(SubItem(cleanTitle));
    await DB.updateTask(t, log: false);
    await DB.logHistory('闪念归位', '「$text」→ 归入任务「${t.title}」子任务（贴合度 ${(bestTaskScore * 100).toStringAsFixed(0)}%）');
    return FlashResult('已挂到任务「${t.title}」的子任务里', parentTaskId: t.id, subText: cleanTitle);
  }

  final targetCatId = (bestCat != null && bestCatScore >= 0.12) ? bestCat.id! : 0;
  final nt = Task(
    title: cleanTitle, catId: targetCatId, priority: p.priority,
    dueMs: p.due?.millisecondsSinceEpoch, repeat: p.repeat,
  );
  final id = await DB.addTask(nt, log: false);
  final where = '新建任务到「${catName(targetCatId)}」'
      '${p.due != null ? '（${p.due!.month}月${p.due!.day}日 ${p.due!.hour.toString().padLeft(2, '0')}:${p.due!.minute.toString().padLeft(2, '0')} 提醒）' : ''}';
  await DB.logHistory('闪念归位', '「$text」→ $where');
  try { await rescheduleAll(); } catch (_) {}
  return FlashResult(where, createdTaskId: id);
}

// 撤销一次闪念归位
Future<void> undoFlash(FlashResult r) async {
  if (r.createdTaskId != null) {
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
