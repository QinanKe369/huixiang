// pages.dart —— 今天 / 清单 / 笔记库 / 设置 / 回收站
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'data.dart';
import 'notes.dart';
import 'notes_ui.dart';
import 'notif.dart';
import 'ai.dart';
import 'dialogs.dart';
import 'util.dart';
import 'flash.dart';
import 'widget_quote.dart';
import 'sidebar.dart';
import 'p2_pages.dart';
import 'sync_lan.dart';

class TodayPage extends StatefulWidget {
  final VoidCallback onChanged;
  final int rev; // 数据版本号：变化时立刻重新读库
  const TodayPage({super.key, required this.onChanged, this.rev = 0});
  @override
  State<TodayPage> createState() => _TodayPageState();
}

class _TodayPageState extends State<TodayPage> {
  List<Task> all = [];
  List<Cat> cats = [];
  int viewMode = 0; // 0 今天 1 未来7天
  final flashCtrl = TextEditingController();
  bool flashBusy = false;
  bool flashToNote = false;
  static const _hxCh = MethodChannel('hx/alert');
  bool homeVoiceRec = false;
  int homeVoiceSec = 0;
  bool homeVoiceStopping = false;

  String _fmtVoiceSec(int s) => '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';

  @override
  void dispose() {
    if (homeVoiceRec) {
      _hxCh.invokeMethod('stopHomeVoice', {'save': true}).catchError((_) {});
    }
    _hxCh.setMethodCallHandler(null);
    flashCtrl.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _hxCh.setMethodCallHandler(_onHomeVoiceChannelCall);
    _load();
  }

  Future<dynamic> _onHomeVoiceChannelCall(MethodCall call) async {
    if (call.method == 'onHomeVoiceTick') {
      final m = call.arguments as Map?;
      final sec = (m?['sec'] as num?)?.toInt() ?? 0;
      if (mounted) setState(() => homeVoiceSec = sec);
    } else if (call.method == 'onHomeVoiceStopped') {
      final m = (call.arguments as Map?) ?? const {};
      final ok = m['ok'] == true;
      final cancelled = m['cancelled'] == true;
      final msg = (m['msg'] as String?) ?? '';
      if (!mounted) return;
      setState(() {
        homeVoiceRec = false;
        homeVoiceStopping = false;
        homeVoiceSec = 0;
        if (ok) flashCtrl.clear();
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        backgroundColor: ok ? null : (cancelled ? Colors.grey.shade700 : Colors.red.shade700),
        content: Text(ok ? '✓ $msg' : msg),
      ));
      if (ok) {
        await _load();
        widget.onChanged();
      }
    }
    return null;
  }

  Future<void> _toggleHomeVoice({bool discard = false}) async {
    if (homeVoiceStopping) return;
    if (homeVoiceRec) {
      setState(() => homeVoiceStopping = true);
      try {
        await _hxCh.invokeMethod('stopHomeVoice', {'save': !discard});
      } catch (e) {
        if (mounted) setState(() => homeVoiceStopping = false);
      }
      return;
    }
    if (!Platform.isAndroid) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('电脑版请直接在上方打字录入')));
      return;
    }
    try {
      final perm = await _hxCh.invokeMethod('ensureMicPermission');
      if (perm != true) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('请先允许麦克风权限再录音')));
        return;
      }
      FocusScope.of(context).unfocus();
      final res = await _hxCh.invokeMethod('startHomeVoice', {'text': flashCtrl.text.trim(), 'forceNote': flashToNote});
      final m = res is Map ? res : const {};
      if (m['ok'] == true) {
        if (mounted) setState(() { homeVoiceRec = true; homeVoiceSec = 0; homeVoiceStopping = false; });
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${m['msg'] ?? '无法开始录音'}')));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('录音启动失败：$e')));
    }
  }
  @override
  void didUpdateWidget(covariant TodayPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rev != widget.rev) _load();
  }
  Future<void> _load() async {
    all = await DB.tasks();
    cats = await DB.cats();
    if (mounted) setState(() {});
  }
  Future<void> _toggle(Task t) async {
    try {
      await DB.toggleDone(t);
      if (mounted) setState(() {}); // 立即反映：条目移入/移出「已完成」
      widget.onChanged();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('操作失败：$e')));
    }
  }
  Future<void> _del(Task t) async {
    try {
      await DB.softDelTask(t.id!);
      widget.onChanged();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('删除失败：$e')));
    }
  }
  Future<void> _runFlash() async {
    var txt = flashCtrl.text.trim();
    if (txt.isEmpty || flashBusy) return;
    setState(() => flashBusy = true);
    try {
      // 「笔记：」开头强制进笔记库，与原生侧边栏规则一致
      var toNote = flashToNote;
      if (txt.startsWith('笔记：') || txt.startsWith('笔记:') || txt.startsWith('#笔记')) {
        toNote = true;
        txt = txt.replaceFirst(RegExp(r'^(笔记：|笔记:|#笔记)\s*'), '').trim();
      }
      if (toNote) {
        if (txt.isEmpty) throw Exception('笔记内容为空');
        final gs = await DB.groups();
        NoteGroup? found;
        for (final g in gs) { if (g.name == '闪念笔记') found = g; }
        final defaultGid = found != null ? found.id! : await DB.addGroup('闪念笔记');
        final allChunks = await DB.allChunks();
        final samples = <int, List<String>>{};
        for (final c in allChunks) {
          final gId = (c['groupId'] as num).toInt();
          (samples[gId] ??= <String>[]).add(c['text'] as String? ?? '');
        }
        final gid = guessNoteGroup(txt, gs, samples, fallbackId: defaultGid);
        String gname = '闪念笔记';
        for (final g in gs) { if (g.id == gid) gname = g.name; }
        final docs = (await DB.allChunks()).map((c) => c['docId'] as int).toList();
        final docId = docs.isNotEmpty ? docs.first : await DB.addDoc('闪念速记');
        final chunkId = await DB.addChunk(NoteChunk(docId: docId, groupId: gid, text: txt, ord: DateTime.now().millisecondsSinceEpoch % 100000));
        await DB.logHistory('闪念入笔记', '「$txt」→ 笔记库「$gname」');
        flashCtrl.clear();
        _load();
        widget.onChanged();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('已存进笔记库「$gname」'),
          duration: const Duration(seconds: 5),
          action: SnackBarAction(label: '撤销', onPressed: () async {
            await DB.delChunk(chunkId);
            await DB.logHistory('撤销闪念归位', '从笔记库撤回「$txt」');
            _load();
            widget.onChanged();
          }),
        ));
        return;
      }
      final r = await placeFlash(txt);
      flashCtrl.clear();
      _load();
      widget.onChanged();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(r.whereDesc),
        duration: const Duration(seconds: 5),
        action: SnackBarAction(label: '撤销', onPressed: () async {
          await undoFlash(r);
          _load();
          widget.onChanged();
        }),
      ));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('归位失败：$e')));
    } finally {
      if (mounted) setState(() => flashBusy = false);
    }
  }

  Widget _taskCard(Task t, String prefix, String catNameStr, Cat? catObj) {
    return Dismissible(
      key: ValueKey('$prefix${t.id}'),
      direction: DismissDirection.horizontal,
      background: swipeBackground(context, Icons.check_circle, '右滑完成', Util.green(context), Alignment.centerLeft),
      secondaryBackground: swipeBackground(context, Icons.delete_outline, '左滑删除', Util.red(context), Alignment.centerRight),
      confirmDismiss: (dir) async {
        if (dir == DismissDirection.startToEnd) return true;
        final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
          title: const Text('删除这个任务？'),
          content: Text('「${t.title}」将移入回收站，可随时恢复。'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('删除')),
          ],
        ));
        return ok == true;
      },
      onDismissed: (dir) async {
        setState(() => all.removeWhere((x) => x.id == t.id));
        if (dir == DismissDirection.startToEnd) {
          await _toggle(t);
        } else {
          await _del(t);
        }
      },
      child: TaskCard(color: t.color, child: ListTile(
        leading: Checkbox(value: t.done, onChanged: (_) => _toggle(t),
            activeColor: Util.green(context)),
        title: Text('${t.note.contains('[hxvoice:') ? '🎙 ' : ''}${t.title}', style: TextStyle(color:
            t.priority == 2 ? Util.red(context) : Util.ink(context))),
        subtitle: Row(children: [
          Expanded(child: Text(
            '${Util.fmtDueRange(t.due, t.end)} · $catNameStr'
            '${t.subs.isNotEmpty ? ' · 子任务 ${t.subs.where((s) => s.done).length}/${t.subs.length}' : ''}'
            '${t.tags.isNotEmpty ? '\n${t.tags.map((e) => '#$e').join(' ')}' : ''}',
            maxLines: 3,
            style: const TextStyle(fontSize: 12))),
          const SizedBox(width: 4),
          CatAlertBadge(cat: catObj, context: context),
        ]),
        trailing: t.repeat != 'none' ? Icon(Icons.repeat, size: 16, color: Util.ink2(context)) : null,
        onTap: () => openDetail(context, t, () { _load(); widget.onChanged(); }),
      )),
    );
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);
    final todayEnd = DateTime(now.year, now.month, now.day, 23, 59, 59);
    final today = all.where((t) =>
        t.due != null && t.due!.isBefore(todayEnd) && !t.done).toList()
      ..sort((a, b) => (a.dueMs ?? 0).compareTo(b.dueMs ?? 0));
    final doneToday = all.where((t) => t.done &&
        t.doneAtMs != null &&
        DateTime.fromMillisecondsSinceEpoch(t.doneAtMs!).day == now.day &&
        t.due != null && t.due!.isBefore(todayEnd)).toList();
    String catName(int id) { for (final c in cats) { if (c.id == id) return c.name; } return '未分类'; }
    Cat? catOf(int id) { for (final c in cats) { if (c.id == id) return c; } return null; }
    const weekNames = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

    final children = <Widget>[
      Row(children: [
        Expanded(child: SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: [
          ChoiceChip(label: const Text('今天'), selected: viewMode == 0,
              onSelected: (_) => setState(() => viewMode = 0)),
          const SizedBox(width: 6),
          ChoiceChip(label: const Text('未来 7 天'), selected: viewMode == 1,
              onSelected: (_) => setState(() => viewMode = 1)),
          const SizedBox(width: 6),
          ChoiceChip(label: const Text('即将到来'), selected: viewMode == 2,
              onSelected: (_) => setState(() => viewMode = 2)),
          const SizedBox(width: 6),
          ChoiceChip(label: const Text('已完成'), selected: viewMode == 3,
              onSelected: (_) => setState(() => viewMode = 3)),
        ]))),
        IconButton(tooltip: '全局搜索筛选', icon: Icon(Icons.manage_search, color: Util.purple(context)),
          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => TaskSearchPage(onChanged: () { widget.onChanged(); _load(); })))),
      ]),
      const SizedBox(height: 8),
      // 闪念速记自动归位
      Card(
        margin: const EdgeInsets.only(bottom: 10),
        child: Padding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 10), child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(Icons.bolt, size: 18, color: Util.gold(context)),
              const SizedBox(width: 4),
              Expanded(child: Text('闪念速记', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Util.ink(context)))),
              ChoiceChip(label: const Text('自动归位', style: TextStyle(fontSize: 10)), selected: !flashToNote,
                  visualDensity: VisualDensity.compact, onSelected: (_) => setState(() => flashToNote = false)),
              const SizedBox(width: 4),
              ChoiceChip(label: const Text('进笔记库', style: TextStyle(fontSize: 10)), selected: flashToNote,
                  visualDensity: VisualDensity.compact, onSelected: (_) => setState(() => flashToNote = true)),
            ]),
            const SizedBox(height: 6),
            Row(children: [
              Expanded(child: TextField(
                controller: flashCtrl, minLines: 1, maxLines: 2,
                decoration: InputDecoration(
                  isDense: true, hintText: flashToNote ? '写进笔记库「闪念笔记」…' : '随手写一句，自动挂任务或分类…',
                  border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 9)),
                onSubmitted: (_) => _runFlash(),
              )),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: flashBusy ? null : _runFlash,
                child: Text(flashBusy ? '处理中' : (flashToNote ? '存笔记' : '归位')),
              ),
            ]),
            const SizedBox(height: 6),
            Row(children: [
              if (!homeVoiceRec)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Util.purple(context),
                    side: BorderSide(color: Util.purple(context)),
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6)),
                  onPressed: homeVoiceStopping ? null : () => _toggleHomeVoice(),
                  icon: const Icon(Icons.mic, size: 18),
                  label: Text(homeVoiceStopping ? '处理中…' : '录音',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                )
              else
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.red.shade600,
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6)),
                  onPressed: homeVoiceStopping ? null : () => _toggleHomeVoice(),
                  icon: const Icon(Icons.stop, size: 18),
                  label: Text(homeVoiceStopping ? '正在保存…' : '停止并保存 ${_fmtVoiceSec(homeVoiceSec)}',
                      style: const TextStyle(fontSize: 12)),
                ),
              if (homeVoiceRec) ...[
                const SizedBox(width: 8),
                TextButton(
                  onPressed: homeVoiceStopping ? null : () => _toggleHomeVoice(discard: true),
                  child: const Text('丢弃', style: TextStyle(fontSize: 12, color: Colors.grey)),
                ),
              ],
              const SizedBox(width: 8),
              Expanded(child: Text(
                homeVoiceRec ? '正在录原声，说完点「停止并保存」' : '和侧边栏一样录原声，录完自动入库',
                style: TextStyle(fontSize: 10, color: homeVoiceRec ? Colors.red.shade700 : Util.ink2(context)),
                maxLines: 2)),
            ]),
            Padding(padding: const EdgeInsets.only(top: 4),
              child: Text(flashToNote ? '直接存进笔记库分组，不建任务；分组页右上角「写一段」也能直接手写笔记。' : '相关的话挂任务子项，其余进对应分类，拿不准进未分类（开头写「笔记：」可直接入笔记库）；侧边把手与三合一桌面小组件也能速记。',
                  style: TextStyle(fontSize: 10, color: Util.ink2(context)))),
          ],
        )),
      ),
      P2ToolboxCard(onChanged: () { widget.onChanged(); _load(); }),
    ];

    if (viewMode == 0) {
      children.add(Text('今天 · 还有 ${today.length} 件事', style: Theme.of(context).textTheme.titleMedium));
      children.add(const SizedBox(height: 8));
      for (final t in today) {
        children.add(_taskCard(t, 'td', catName(t.catId), catOf(t.catId)));
      }
      if (today.isEmpty) {
        children.add(Padding(padding: const EdgeInsets.all(24),
            child: Center(child: Text('今天没有待办，点中央 ＋ 添加\n右滑任务完成 · 左滑删除 · 左右滑动切换页面',
                textAlign: TextAlign.center, style: TextStyle(color: Util.ink2(context))))));
      }
      if (doneToday.isNotEmpty) {
        children.add(const SizedBox(height: 10));
        children.add(Text('已完成', style: TextStyle(color: Util.ink2(context), fontSize: 12)));
        for (final t in doneToday) {
          children.add(ListTile(dense: true,
            leading: Icon(Icons.check_circle, size: 20, color: Util.green(context)),
            title: Text(t.title, style: TextStyle(
                color: Util.ink2(context), decoration: TextDecoration.lineThrough)),
            onTap: () => _toggle(t),
          ));
        }
      }
    } else if (viewMode == 1) {
      // 未来 7 天：明天起往后 7 天按天分节 + 无日期任务
      var totalFuture = 0;
      for (var d = 1; d <= 7; d++) {
        final dayStart = todayStart.add(Duration(days: d));
        final dayEnd = todayStart.add(Duration(days: d + 1));
        final list = all.where((t) =>
            !t.done && t.dueMs != null &&
            t.dueMs! >= dayStart.millisecondsSinceEpoch &&
            t.dueMs! < dayEnd.millisecondsSinceEpoch).toList()
          ..sort((a, b) => (a.dueMs ?? 0).compareTo(b.dueMs ?? 0));
        totalFuture += list.length;
        children.add(Padding(padding: const EdgeInsets.fromLTRB(2, 10, 2, 6), child: Text(
          '${dayStart.month}月${dayStart.day}日 ${weekNames[dayStart.weekday - 1]} · ${list.length} 件',
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Util.purple(context)))));
        for (final t in list) {
          children.add(_taskCard(t, 'fw${d}_', catName(t.catId), catOf(t.catId)));
        }
      }
      final noDate = all.where((t) => !t.done && t.dueMs == null).toList();
      if (noDate.isNotEmpty) {
        children.add(Padding(padding: const EdgeInsets.fromLTRB(2, 12, 2, 6), child: Text(
          '未排日期 · ${noDate.length} 件（不在未来 7 天内，仅列在这里方便你安排）',
          style: TextStyle(fontSize: 12, color: Util.ink2(context)))));
        for (final t in noDate) {
          children.add(_taskCard(t, 'fwnd_', catName(t.catId), catOf(t.catId)));
        }
      }
      if (totalFuture == 0) {
        children.add(Padding(padding: const EdgeInsets.all(20),
            child: Center(child: Text('明天起 7 天内还没有排定日期的任务\n在任务详情里设个提醒时间就会出现在对应那天',
                textAlign: TextAlign.center, style: TextStyle(color: Util.ink2(context), fontSize: 12)))));
      }
    } else if (viewMode == 2) {
      // 即将到来：明天起所有未来未完成汇总（不限 7 天）按日期分节
      final upcomingStart = todayStart.add(const Duration(days: 1));
      final futureAll = all.where((t) => !t.done && t.dueMs != null &&
          t.dueMs! >= upcomingStart.millisecondsSinceEpoch).toList()
        ..sort((a, b) => (a.dueMs ?? 0).compareTo(b.dueMs ?? 0));
      final byDay = <String, List<Task>>{};
      for (final t in futureAll) {
        final d = t.due!;
        final k = dayKeyOf(d);
        byDay.putIfAbsent(k, () => []).add(t);
      }
      final keys = byDay.keys.toList()..sort();
      children.add(Text('即将到来 · 明天起共 ${futureAll.length} 件事', style: Theme.of(context).textTheme.titleMedium));
      for (final k in keys) {
        final first = byDay[k]!.first.due!;
        children.add(Padding(padding: const EdgeInsets.fromLTRB(2, 12, 2, 6), child: Text(
          '${first.month}月${first.day}日 ${weekNames[first.weekday - 1]} · ${byDay[k]!.length} 件',
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Util.purple(context)))));
        for (final t in byDay[k]!) children.add(_taskCard(t, 'up_$k', catName(t.catId), catOf(t.catId)));
      }
      final noDate = all.where((t) => !t.done && t.dueMs == null).toList();
      if (noDate.isNotEmpty) {
        children.add(Padding(padding: const EdgeInsets.fromLTRB(2, 12, 2, 6),
            child: Text('无日期未排期 · ${noDate.length} 件（可在清单页拖拽排序安排）', style: TextStyle(fontSize: 12, color: Util.ink2(context)))));
        for (final t in noDate) children.add(_taskCard(t, 'upnd_', catName(t.catId), catOf(t.catId)));
      }
      if (futureAll.isEmpty && noDate.isEmpty) {
        children.add(Padding(padding: const EdgeInsets.all(24),
            child: Center(child: Text('还没有排期的未来任务', style: TextStyle(color: Util.ink2(context))))));
      }
    } else {
      // 已完成视图：所有已完成任务按完成时间倒序
      final doneAll = all.where((t) => t.done).toList()
        ..sort((a, b) => (b.doneAtMs ?? 0).compareTo(a.doneAtMs ?? 0));
      children.add(Text('已完成 · 共 ${doneAll.length} 件', style: Theme.of(context).textTheme.titleMedium));
      for (final t in doneAll) {
        children.add(TaskCard(color: t.color, child: ListTile(dense: true,
          leading: IconButton(icon: Icon(Icons.check_circle, color: Util.green(context)),
              tooltip: '取消完成（恢复未完成）', onPressed: () => _toggle(t)),
          title: Text(t.title, style: TextStyle(color: Util.ink2(context), decoration: TextDecoration.lineThrough)),
          subtitle: Text('完成于 ${t.doneAtMs != null ? Util.fmtMs(t.doneAtMs!) : ''} · ${catName(t.catId)}', style: const TextStyle(fontSize: 11)),
          onTap: () => openDetail(context, t, () { _load(); widget.onChanged(); }),
        )));
      }
      if (doneAll.isEmpty) {
        children.add(Padding(padding: const EdgeInsets.all(24),
            child: Center(child: Text('还没有完成过任务', style: TextStyle(color: Util.ink2(context))))));
      }
    }

    return Scaffold(
      body: SafeArea(child: ListView(padding: const EdgeInsets.fromLTRB(14, 14, 14, 130), children: children)),
    );
  }
}

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key});
  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  List<Map<String, Object?>> items = [];
  @override
  void initState() { super.initState(); _load(); }
  Future<void> _load() async {
    final h = await DB.history(limit: 500);
    if (mounted) setState(() => items = h);
  }
  String _fmtTs(int ts) {
    final d = DateTime.fromMillisecondsSinceEpoch(ts);
    String p(int v) => v.toString().padLeft(2, '0');
    return '${d.month}-${p(d.day)} ${p(d.hour)}:${p(d.minute)}:${p(d.second)}';
  }
  Color _actColor(String a) {
    if (a.contains('完成') && !a.contains('取消')) return Util.green(context);
    if (a.contains('删除')) return Util.red(context);
    if (a.contains('闪念')) return Util.gold(context);
    return Util.purple(context);
  }
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('改动历史'), actions: [
        IconButton(icon: const Icon(Icons.cleaning_services_outlined), tooltip: '清空历史记录',
            onPressed: () async {
              final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
                title: const Text('清空改动历史？'),
                content: const Text('只清空这条操作日志，不会删除你的任务和笔记。'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
                  FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('清空')),
                ],
              ));
              if (ok == true) { await DB.clearHistory(); _load(); }
            }),
      ]),
      body: items.isEmpty
          ? const Center(child: Text('还没有操作记录，去新建或修改一条任务试试'))
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 40),
              itemCount: items.length,
              separatorBuilder: (_, __) => Divider(height: 1, color: Theme.of(context).dividerColor.withOpacity(0.4)),
              itemBuilder: (_, i) {
                final m = items[i];
                final act = m['action'] as String? ?? '';
                return ListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.symmetric(vertical: 2),
                  leading: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(color: _actColor(act).withOpacity(0.14),
                        borderRadius: BorderRadius.circular(6)),
                    child: Text(act, style: TextStyle(fontSize: 11, color: _actColor(act), fontWeight: FontWeight.w600)),
                  ),
                  title: Text(m['detail'] as String? ?? '', style: const TextStyle(fontSize: 13)),
                  subtitle: Text(_fmtTs(m['ts'] as int? ?? 0), style: TextStyle(fontSize: 11, color: Util.ink2(context))),
                );
              }),
    );
  }
}

class ListsPage extends StatefulWidget {
  final VoidCallback onChanged;
  final int rev;
  final ValueChanged<int?>? onSelCat;
  const ListsPage({super.key, required this.onChanged, this.rev = 0, this.onSelCat});
  @override
  State<ListsPage> createState() => _ListsPageState();
}

class _ListsPageState extends State<ListsPage> {
  List<Task> all = [];
  List<Cat> cats = [];
  int selCat = -1; // -1 = 全部
  String tagFilter = '';
  final askCtrl = TextEditingController();
  @override
  void initState() { super.initState(); _load(); }
  @override
  void didUpdateWidget(covariant ListsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rev != widget.rev) _load();
  }
  Future<void> _load() async {
    all = await DB.tasks();
    cats = await DB.cats();
    if (mounted) setState(() {});
  }
  Future<void> _toggle(Task t) async {
    try {
      await DB.toggleDone(t);
      if (mounted) setState(() {});
      widget.onChanged();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('操作失败：$e')));
    }
  }
  Future<void> _del(Task t) async {
    try {
      await DB.softDelTask(t.id!);
      widget.onChanged();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('删除失败：$e')));
    }
  }
  Cat? _catOf(int id) { for (final c in cats) { if (c.id == id) return c; } return null; }
  String catLabel(int id) { if (id == 0) return '未分类'; for (final c in cats) { if (c.id == id) return c.name; } return '未分类'; }
  Future<void> _addCat() async {
    final name = await Util.askText(context, '新分类名称');
    if (name == null || name.trim().isEmpty) return;
    await DB.addCat(name.trim());
    widget.onChanged();
    _load();
  }
  Future<void> _editCat(Cat c) async {
    final act = await showModalBottomSheet<String>(context: context, builder: (_) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(leading: const Icon(Icons.edit), title: const Text('重命名'),
            onTap: () => Navigator.pop(context, 'rename')),
        ListTile(leading: Icon(Icons.notifications_active, color: Util.purple(context)),
            title: const Text('设置分类提醒音 / 振动'), onTap: () => Navigator.pop(context, 'alert')),
        ListTile(leading: Icon(Icons.swap_vert, color: Util.gold(context)),
            title: const Text('拖动调整分类顺序'), onTap: () => Navigator.pop(context, 'order')),
        ListTile(leading: Icon(Icons.format_quote, color: Util.purple(context)),
            title: const Text('回响弹窗原话（1~6 顺位自排）'), onTap: () => Navigator.pop(context, 'echo')),
        ListTile(leading: Icon(Icons.delete, color: Util.red(context)),
            title: const Text('删除分类（其中任务移入「生活」）'), onTap: () => Navigator.pop(context, 'del')),
      ])));
    if (act == 'rename') {
      final name = await Util.askText(context, '重命名', init: c.name);
      if (name != null && name.trim().isNotEmpty) await DB.renameCat(c.id!, name.trim());
    } else if (act == 'alert') {
      await editCatAlert(context, c);
    } else if (act == 'order') {
      await Navigator.push(context, MaterialPageRoute(builder: (_) => CategoryOrderPage()));
    } else if (act == 'echo') {
      if (mounted) await openCatEchoManager(context, c);
    } else if (act == 'del') {
      final fallback = cats.where((x) => x.id != c.id).toList();
      await DB.delCat(c.id!, fallback.isNotEmpty ? fallback.first.id! : 0);
    }
    widget.onChanged();
    _load();
  }
  Future<void> _confirmDel(Task t) async {
    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
      title: const Text('删除这个任务？'),
      content: Text('「${t.title}」将移入回收站，可随时恢复。'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('删除')),
      ],
    ));
    if (ok != true) return;
    setState(() => all.removeWhere((x) => x.id == t.id));
    await _del(t);
  }

  @override
  Widget build(BuildContext context) {
    final list = all.where((t) => (selCat == -1 || t.catId == selCat) &&
        (tagFilter.isEmpty || t.tags.contains(tagFilter))).toList();
    final allTags = <String>{for (final t in all) ...t.tags}.toList()..sort();
    return Scaffold(
      body: SafeArea(child: Column(children: [
        Padding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 2), child: Row(children: [
          Expanded(child: TextField(controller: askCtrl,
              decoration: const InputDecoration(
                hintText: '清单里想不明白？输入一句问你的笔记库…',
                isDense: true, border: OutlineInputBorder(),
              ),
              onSubmitted: (v) { if (v.trim().isNotEmpty) openNotesAskSheet(context, initialQuery: v.trim()); })),
          const SizedBox(width: 6),
          FilledButton.tonal(onPressed: () {
            final q = askCtrl.text.trim();
            if (q.isEmpty) { openNotesAskSheet(context); } else { openNotesAskSheet(context, initialQuery: q); }
          }, child: const Text('问', style: TextStyle(fontSize: 12))),
        ])),
        SizedBox(height: 44, child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6), children: [
          Padding(padding: const EdgeInsets.only(right: 6), child: ChoiceChip(
            label: const Text('全部'), selected: selCat == -1,
            onSelected: (_) { setState(() => selCat = -1); widget.onSelCat?.call(null); })),
          Padding(padding: const EdgeInsets.only(right: 6), child: ChoiceChip(
            label: const Text('未分类'), selected: selCat == 0,
            onSelected: (_) { setState(() => selCat = 0); widget.onSelCat?.call(0); })),
          for (final c in cats)
            Padding(padding: const EdgeInsets.only(right: 6), child: GestureDetector(
              onLongPress: () => _editCat(c),
              child: ChoiceChip(
                label: Text(c.name),
                selected: selCat == c.id,
                onSelected: (_) {
                  setState(() => selCat = c.id!);
                  widget.onSelCat?.call(c.id!);
                },
              ),
            )),
          const Padding(padding: EdgeInsets.only(right: 6)),
          ActionChip(label: const Text('＋ 分类'), onPressed: _addCat),
        ])),
        if (allTags.isNotEmpty) SizedBox(height: 34, child: ListView(scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12), children: [
          Padding(padding: const EdgeInsets.only(right: 8), child: Center(child: Text('标签筛选：', style: TextStyle(fontSize: 11, color: Util.ink2(context))))),
          for (final tg in allTags) Padding(padding: const EdgeInsets.only(right: 6), child: ChoiceChip(
            label: Text('#$tg', style: const TextStyle(fontSize: 11)), selected: tagFilter == tg,
            visualDensity: VisualDensity.compact,
            onSelected: (_) => setState(() => tagFilter = tagFilter == tg ? '' : tg))),
        ])),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4), child: Row(children: [
          Text('${list.length} 件 · 按住右侧 ≡ 拖动排序', style: TextStyle(fontSize: 11, color: Util.ink2(context))),
          const Spacer(),
          Text('右滑完成 · 左滑删除', style: TextStyle(fontSize: 10, color: Util.ink2(context))),
        ])),
        const Divider(height: 1),
        Expanded(child: list.isEmpty
          ? Center(child: Padding(padding: const EdgeInsets.all(30),
              child: Text(tagFilter.isNotEmpty ? '没有带 #$tagFilter 标签的任务' : '没有事项，点中央 ＋ 添加\n右滑完成 · 左滑或长按删除（进回收站）',
                  textAlign: TextAlign.center, style: TextStyle(color: Util.ink2(context)))))
          : ReorderableListView.builder(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 130),
              itemCount: list.length,
              buildDefaultDragHandles: false,
              onReorder: (oldI, newI) async {
                setState(() {
                  if (newI > oldI) newI -= 1;
                  final item = list.removeAt(oldI);
                  list.insert(newI, item);
                });
                await DB.reorderTasks([for (final x in list) x.id!]);
                widget.onChanged();
              },
              itemBuilder: (ctx, idx) {
                final t = list[idx];
                return Dismissible(
                  key: ValueKey('tl${t.id}'),
                  direction: DismissDirection.horizontal,
                  background: swipeBackground(context, Icons.check_circle, '右滑完成', Util.green(context), Alignment.centerLeft),
                  secondaryBackground: swipeBackground(context, Icons.delete_outline, '左滑删除', Util.red(context), Alignment.centerRight),
                  confirmDismiss: (dir) async {
                    if (dir == DismissDirection.startToEnd) return true;
                    final ok = await showDialog<bool>(context: context, builder: (dctx) => AlertDialog(
                      title: const Text('删除这个任务？'),
                      content: Text('「${t.title}」将移入回收站，可随时恢复。'),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(dctx, false), child: const Text('取消')),
                        FilledButton(onPressed: () => Navigator.pop(dctx, true), child: const Text('删除')),
                      ],
                    ));
                    return ok == true;
                  },
                  onDismissed: (dir) async {
                    setState(() => all.removeWhere((x) => x.id == t.id));
                    if (dir == DismissDirection.startToEnd) await _toggle(t);
                    else await _del(t);
                  },
                  child: TaskCard(color: t.color, child: ListTile(
                    leading: Checkbox(value: t.done, onChanged: (_) => _toggle(t),
                        activeColor: Util.green(context)),
                    title: Text('${t.note.contains('[hxvoice:') ? '🎙 ' : ''}${t.title}', style: TextStyle(
                        color: t.done ? Util.ink2(context) : Util.ink(context),
                        decoration: t.done ? TextDecoration.lineThrough : null)),
                    subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                      Text('${t.catId == 0 ? '未分类' : catLabel(t.catId)} · ${t.due == null ? '无时间' : Util.fmtDueRange(t.due, t.end)}',
                          style: const TextStyle(fontSize: 12)),
                      if (t.tags.isNotEmpty) Text(t.tags.map((e) => '#$e').join('  '),
                          style: TextStyle(fontSize: 11, color: Util.purple(context))),
                    ]),
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      CatAlertBadge(cat: _catOf(t.catId), context: context),
                      ReorderableDragStartListener(index: idx, child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                        child: Icon(Icons.drag_handle, color: Util.ink2(context)),
                      )),
                    ]),
                    onTap: () => openDetail(context, t, () { _load(); widget.onChanged(); }),
                    onLongPress: () => _confirmDel(t),
                  )),
                );
              },
            ),
        ),
      ])),
    );
  }
}

class NotesPage extends StatefulWidget {
  final VoidCallback onChanged;
  final int rev;
  const NotesPage({super.key, required this.onChanged, this.rev = 0});
  @override
  State<NotesPage> createState() => _NotesPageState();
}

class _NotesPageState extends State<NotesPage> {
  List<NoteGroup> groups = [];
  Map<int, int> counts = {};

  @override
  void initState() { super.initState(); _load(); }
  @override
  void didUpdateWidget(covariant NotesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rev != widget.rev) _load();
  }

  Future<void> _load() async {
    final gs = await DB.groups();
    final cs = await DB.groupChunkCounts();
    if (mounted) setState(() { groups = gs; counts = cs; });
  }

  @override
  Widget build(BuildContext context) {
    final totalChunks = counts.values.fold<int>(0, (a, b) => a + b);
    return Scaffold(
      body: SafeArea(child: ListView(padding: const EdgeInsets.fromLTRB(14, 14, 14, 130), children: [
        Text('笔记库', style: Theme.of(context).textTheme.headlineSmall),
        Padding(padding: const EdgeInsets.only(top: 4, bottom: 10), child: Text(
          '共 ${groups.length} 个分组 · $totalChunks 段笔记 · txt 纯本地导入保存，不联网、不外传给任何软件',
          style: TextStyle(fontSize: 11, color: Util.ink2(context)))),
        Card(child: Padding(padding: const EdgeInsets.all(12), child: const NotesAskPanel())),
        const SizedBox(height: 12),
        Row(children: [
          Text('分组（点进分组可看原文/按书筛选/改字）', style: TextStyle(color: Util.ink2(context), fontSize: 12)),
          const Spacer(),
          TextButton.icon(onPressed: () => runImportTxtFlow(context, () { _load(); widget.onChanged(); }),
              icon: const Icon(Icons.upload_file, size: 18), label: const Text('导入 txt')),
          TextButton.icon(onPressed: () async {
            final name = await Util.askText(context, '新分组名称（如：执行力、念佛）');
            if (name != null && name.trim().isNotEmpty) await DB.addGroup(name.trim());
            _load(); widget.onChanged();
          }, icon: const Icon(Icons.add, size: 18), label: const Text('新分组')),
        ]),
        const SizedBox(height: 4),
        for (final g in groups) Card(
          margin: const EdgeInsets.only(bottom: 6),
          child: ListTile(
            leading: Icon(Icons.folder_outlined, color: Util.purple(context)),
            title: Text(g.name),
            subtitle: Text('${counts[g.id] ?? 0} 段', style: TextStyle(fontSize: 11, color: Util.ink2(context))),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => openGroup(context, g, () { _load(); widget.onChanged(); }),
            onLongPress: () async {
              final act = await showModalBottomSheet<String>(context: context, builder: (bctx) => SafeArea(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  ListTile(leading: const Icon(Icons.edit), title: const Text('重命名'),
                      onTap: () => Navigator.pop(bctx, 'r')),
                  ListTile(leading: Icon(Icons.delete, color: Util.red(context)),
                      title: const Text('删除分组（段落归入其他分组）'), onTap: () => Navigator.pop(bctx, 'd')),
                ])));
              if (act == 'r') {
                final name = await Util.askText(context, '重命名', init: g.name);
                if (name != null && name.trim().isNotEmpty) await DB.renameGroup(g.id!, name.trim());
              } else if (act == 'd') {
                final others = groups.where((x) => x.id != g.id).toList();
                if (others.isEmpty) {
                  if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('至少保留一个分组')));
                } else {
                  final fallback = others.where((x) => x.name != g.name).first.id!;
                  await DB.delGroup(g.id!, fallback);
                }
              }
              _load(); widget.onChanged();
            },
          ),
        ),
      ])),
    );
  }
}

class SettingsPage extends StatefulWidget {
  final VoidCallback onChanged;
  final ValueChanged<bool> onTheme;
  final int rev;
  const SettingsPage({super.key, required this.onChanged, required this.onTheme, this.rev = 0});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  AiConfig ai = AiConfig();
  bool vibrate = true;
  bool darkMode = false;
  String schedLog = '加载中…';
  String wQuote = '';
  String wSrc = '';
  final wQuoteCtrl = TextEditingController();
  bool wBusy = false;
  int vibOnMs = 1000, vibOffMs = 500, vibDurSec = 60, vibGapMin = 2, vibMaxExtra = 2;
  bool strongAlert = true;
  bool echoShuffleRest = false;
  bool previewing = false;
  bool ovCanDraw = false, ovRunning = false, ovEnabled = false, ovHandle = true, ovQuickBar = true, ovAutoClose = false, ovMic = false;
  int ovMaxRecMin = 5;
  int ovSide = 0;
  double ovAlpha = 0.86;
  final aiBase = TextEditingController();
  final aiKey = TextEditingController();
  final aiModel = TextEditingController();
  @override
  void initState() { super.initState(); _load(); }
  @override
  void didUpdateWidget(covariant SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rev != widget.rev) _load();
  }
  Future<void> _refreshLog() async {
    final l = await lastSchedLog();
    if (mounted) setState(() => schedLog = l);
  }
  Future<void> _runTest(Future<String> Function() fn) async {
    try {
      final msg = await fn();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('测试失败：$e')));
    }
    await _refreshLog();
  }
  Future<void> _load() async {
    ai = await AiConfig.load();
    final p = await SharedPreferences.getInstance();
    vibrate = p.getBool('vibrate') ?? true;
    darkMode = p.getBool('dark') ?? false;
    vibOnMs = p.getInt('vibOnMs') ?? 1000;
    vibOffMs = p.getInt('vibOffMs') ?? 500;
    vibDurSec = p.getInt('vibDurSec') ?? 60;
    vibGapMin = p.getInt('vibGapMin') ?? 2;
    vibMaxExtra = p.getInt('vibMaxExtra') ?? 2;
    strongAlert = p.getBool('strongAlert') ?? true;
    echoShuffleRest = p.getBool('echoShuffleRest') ?? false;
    aiBase.text = ai.baseUrl; aiKey.text = ai.apiKey; aiModel.text = ai.model;
    schedLog = await lastSchedLog();
    try { final q = await currentWidgetQuote(); wQuote = q[0]; wSrc = q[1]; } catch (_) {}
    await _loadOv();
    if (mounted) setState(() {});
  }
  Future<void> _loadOv() async {
    final s = await getOverlayState();
    if (!mounted) return;
    setState(() {
      ovCanDraw = s['canOverlay'] == true;
      ovRunning = s['running'] == true;
      ovEnabled = s['enabled'] == true;
      ovHandle = s['handleEnabled'] != false;
      ovQuickBar = s['quickBarEnabled'] != false;
      ovAutoClose = s['autoClose'] == true;
      ovMaxRecMin = (s['maxRecMin'] as num?)?.toInt() ?? 5;
      ovMic = s['micGranted'] == true;
      ovSide = (s['side'] as num?)?.toInt() ?? 0;
      ovAlpha = (s['alpha'] as num?)?.toDouble() ?? 0.86;
    });
  }
  Future<void> _applyOv(Map<String, dynamic> patch) async {
    final ok = await setOverlayConfig(patch);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('侧边栏设置保存失败')));
    }
    await _loadOv();
  }
  void _showOvGuide() {
    showDialog(context: context, builder: (_) => AlertDialog(
      title: const Text('闪念胶囊怎么用 & 华为保活'),
      content: SingleChildScrollView(child: Text(
        '【侧边面板】\n'
        '1. 点屏幕边缘紫色「闪记」胶囊打开速记面板，再点一下（或点「收起」、点面板外空白、按手机返回键）都能关闭。把手始终留在屏幕边缘不会消失。\n'
        '2. 按住把手能上下拖到顺手位置；按住面板顶部「闪念胶囊」横栏能上下移动面板位置。\n'
        '3. 打字变文字：点输入框后用你自己输入法键盘上的话筒键，最稳。\n'
        '4. 「● 录音」是录声音原声（不做语音转文字），点巨大的「■ 停止」结束，录完出现在下方小胶囊里，点「▶ 试听」就能播放；录音默认进未分类，可点「改归位」挪走。\n'
        '5. 去向切换：「自动归位」= 挂子任务/进分类/未分类（带时间建提醒）；「进笔记库」= 不管带不带时间都只存成笔记，不建任务。打字开头写「笔记：」也能直接进笔记库。\n'
        '6. 小胶囊点「改归位」可换任务分类或笔记库分组；点「撤回改动」退回上一次位置，「撤销」撤回整条闪念（新建任务进回收站可找回）。\n'
        '7. 说话变文字交给键盘话筒；「笔记：」前缀随时可用。\n\n'
        '【三合一桌面小组件】\n'
        '长按桌面 → 窗口小工具 → 添加「回响」（若桌面已有旧的每日一句卡片，先删掉旧的再加）。顶部点「写一句/速记」弹出输入窗可打字或录音；下方在「今日待办」和「每日一句」间切换；点圆圈打勾、右上角可撤销打勾。\n\n'
        '【通知栏双保险】\n'
        '下拉通知栏找「回响 · 闪念速记」→ 展开点「写一句」直接打字发送（写「笔记：」进笔记库）。\n\n'
        '【自救与华为保活】\n'
        '若把手感觉异常，直接点本卡片下方「重启侧边栏把手」一键恢复，无需强行停止。\n'
        '防系统清理：最近任务给回响卡片加锁；应用启动管理允许自启动/后台活动；电池优化设为不允许。\n\n'
        '【隐私】熄屏或锁屏时把手和面板自动隐藏，锁屏绝不弹窗、不显示任务内容。',
        style: const TextStyle(fontSize: 12, height: 1.5))),
      actions: [
        TextButton(onPressed: () async { await openBatterySettings(); }, child: const Text('去电池设置')),
        TextButton(onPressed: () async { await openAppDetailsSettings(); }, child: const Text('应用详情')),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('知道了')),
      ],
    ));
  }
  Widget _buildFlashSidebarCard() {
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(padding: const EdgeInsets.all(12), child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(Icons.bolt, size: 20, color: Util.purple(context)),
            const SizedBox(width: 6),
            Expanded(child: Text('闪念胶囊 · 侧边栏速记', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Util.ink(context)))),
            TextButton(onPressed: _showOvGuide, child: const Text('用法说明', style: TextStyle(fontSize: 11))),
          ]),
          Text('不用打开 App：屏幕边缘的胶囊把手或下拉通知栏随时记，录完自动归位到笔记任务体系并写历史。',
              style: TextStyle(fontSize: 11, color: Util.ink2(context), height: 1.4)),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: Theme.of(context).colorScheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(8)),
            child: Text(
              '悬浮窗权限：${ovCanDraw ? "已开" : "未开"}    侧边服务：${ovRunning ? "运行中" : "未运行"}    麦克风：${ovMic ? "已开" : "未开"}',
              style: TextStyle(fontSize: 11, color: Util.ink(context))),
          ),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: OutlinedButton.icon(
              icon: const Icon(Icons.open_in_new, size: 15),
              label: Text(ovCanDraw ? '重设悬浮窗权限' : '① 去开悬浮窗权限', style: const TextStyle(fontSize: 12)),
              onPressed: () async {
                await openOverlaySettings();
                await Future.delayed(const Duration(milliseconds: 600));
                await _loadOv();
              },
            )),
            const SizedBox(width: 6),
            Expanded(child: OutlinedButton(
              onPressed: () async {
                await ensureMicPermission();
                await _loadOv();
              },
              child: Text(ovMic ? '麦克风已授权' : '授权麦克风', style: const TextStyle(fontSize: 12)),
            )),
          ]),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('开启闪念胶囊速记（侧边把手 + 通知栏）', style: TextStyle(fontSize: 13)),
            subtitle: Text(ovEnabled
                ? '已开启：在桌面或其他 App 上点侧边紫色「闪记」胶囊试试'
                : '开启时会引导悬浮窗权限；服务常驻一条低调通知作速记兜底',
                style: const TextStyle(fontSize: 11)),
            value: ovEnabled,
            onChanged: (v) async {
              await _applyOv({'enabled': v});
              if (v) {
                if (!ovCanDraw) {
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                    content: Text('请把回响的「悬浮窗 / 在其他应用上层显示」权限打开，返回后把手自动出现'),
                    duration: Duration(seconds: 5)));
                  await openOverlaySettings();
                } else {
                  await showOverlayPanelNow();
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                    content: Text('侧边把手已开启！已为你弹出一次测试面板，点外面收起即可')));
                }
              }
            },
          ),
          if (ovEnabled) ...[
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('显示屏幕边缘胶囊把手', style: TextStyle(fontSize: 13)),
              value: ovHandle,
              onChanged: (v) => _applyOv({'handleEnabled': v}),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('通知栏「写一句」下拉直接录入', style: TextStyle(fontSize: 13)),
              subtitle: const Text('不怕侧边把手被系统清理，下拉通知直接打字发送自动归位', style: TextStyle(fontSize: 11)),
              value: ovQuickBar,
              onChanged: (v) => _applyOv({'quickBarEnabled': v}),
            ),
            Text('把手贴哪边', style: TextStyle(fontSize: 11, color: Util.ink2(context))),
            Wrap(spacing: 6, children: [
              ChoiceChip(label: const Text('屏幕右侧', style: TextStyle(fontSize: 11)), selected: ovSide == 0,
                  visualDensity: VisualDensity.compact, onSelected: (_) => _applyOv({'side': 0})),
              ChoiceChip(label: const Text('屏幕左侧', style: TextStyle(fontSize: 11)), selected: ovSide == 1,
                  visualDensity: VisualDensity.compact, onSelected: (_) => _applyOv({'side': 1})),
            ]),
            const SizedBox(height: 6),
            Text('把手明显程度（也可按住把手上下拖动位置）', style: TextStyle(fontSize: 11, color: Util.ink2(context))),
            Wrap(spacing: 6, children: [
              ChoiceChip(label: const Text('半透低调', style: TextStyle(fontSize: 11)), selected: (ovAlpha - 0.5).abs() < 0.05,
                  visualDensity: VisualDensity.compact, onSelected: (_) => _applyOv({'alpha': 0.5})),
              ChoiceChip(label: const Text('适中', style: TextStyle(fontSize: 11)), selected: (ovAlpha - 0.72).abs() < 0.06,
                  visualDensity: VisualDensity.compact, onSelected: (_) => _applyOv({'alpha': 0.72})),
              ChoiceChip(label: const Text('醒目', style: TextStyle(fontSize: 11)), selected: ovAlpha >= 0.85,
                  visualDensity: VisualDensity.compact, onSelected: (_) => _applyOv({'alpha': 0.88})),
            ]),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('每存一条后自动收起面板', style: TextStyle(fontSize: 13)),
              subtitle: const Text('默认关：方便一口气连记好几条；关闭时点面板外任意处也能收起', style: TextStyle(fontSize: 11)),
              value: ovAutoClose,
              onChanged: (v) => _applyOv({'autoClose': v}),
            ),
            const SizedBox(height: 6),
            Text('单段录音最长时长（录满自动保存）', style: TextStyle(fontSize: 11, color: Util.ink2(context))),
            Wrap(spacing: 6, children: [
              for (final m in [1, 3, 5])
                ChoiceChip(label: Text('$m 分钟', style: const TextStyle(fontSize: 11)), selected: ovMaxRecMin == m,
                    visualDensity: VisualDensity.compact, onSelected: (_) => _applyOv({'maxRecMin': m})),
            ]),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              icon: const Icon(Icons.restart_alt, size: 16),
              label: const Text('重启侧边栏把手（卡住/异常时点这里自救）'),
              onPressed: () async {
                if (!ovCanDraw) { await openOverlaySettings(); return; }
                await restartOverlayService();
                await Future.delayed(const Duration(milliseconds: 900));
                await _loadOv();
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                    content: Text('侧边把手已重新拉起（已自动清理残留窗口）')));
                }
              },
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.bolt, size: 16),
              label: const Text('立刻弹出一次速记面板（测试）'),
              onPressed: () async {
                if (!ovCanDraw) {
                  await openOverlaySettings();
                  return;
                }
                await showOverlayPanelNow();
              },
            ),
          ],
        ])),
    );
  }
  Future<void> _saveAi() async {
    ai.baseUrl = aiBase.text.trim(); ai.apiKey = aiKey.text.trim(); ai.model = aiModel.text.trim();
    await ai.save();
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('AI 配置已保存在本机')));
    setState(() {});
  }
  Future<void> _export() async {
    try {
      final dir = await getDbPath();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('数据文件在：$dir\n可直接复制留底')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('导出失败：$e')));
    }
  }
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(child: ListView(padding: const EdgeInsets.fromLTRB(14, 14, 14, 130), children: [
        Text('设置', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 10),
        SwitchListTile(title: const Text('夜间模式（中性深灰护眼）'), value: darkMode, onChanged: (v) async {
          final p = await SharedPreferences.getInstance(); await p.setBool('dark', v);
          widget.onTheme(v); setState(() => darkMode = v);
        }),
        SwitchListTile(title: const Text('提醒振动（全局）'), value: vibrate, onChanged: (v) async {
          final p = await SharedPreferences.getInstance(); await p.setBool('vibrate', v);
          setState(() => vibrate = v); await rescheduleAll();
        }),
        SwitchListTile(
          title: const Text('解锁使用手机时弹全屏强提醒'),
          subtitle: const Text('锁屏时不弹窗，也不在锁屏界面显示任务内容；只在你解锁用手机时弹强提醒页', style: TextStyle(fontSize: 11)),
          value: strongAlert, onChanged: (v) async {
            final p = await SharedPreferences.getInstance(); await p.setBool('strongAlert', v);
            setState(() => strongAlert = v);
          },
        ),
        SwitchListTile(
          title: const Text('回响弹窗：锁定第 1 句，其余句随机换着看'),
          subtitle: const Text('默认关：严格按你排好的 1~6 顺位依次展示（第 1 句最重磅）；打开后每次翻后面的句子不重复',
              style: TextStyle(fontSize: 11)),
          value: echoShuffleRest, onChanged: (v) async {
            final p = await SharedPreferences.getInstance(); await p.setBool('echoShuffleRest', v);
            setState(() => echoShuffleRest = v);
          },
        ),
        if (Platform.isAndroid) _buildFlashSidebarCard(),
        LanSyncCard(onSynced: widget.onChanged),
        const LearnRulesCard(),
        if (Platform.isAndroid) Card(
          margin: const EdgeInsets.symmetric(vertical: 6),
          child: Padding(padding: const EdgeInsets.all(12), child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('震动节奏与持续（全局默认）', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Util.ink(context))),
              const SizedBox(height: 4),
              Text(vibSpecSummary(VibSpec('当前设置', vibOnMs, vibOffMs, vibDurSec, vibGapMin, vibMaxExtra)),
                  style: TextStyle(fontSize: 12, color: Util.purple(context), height: 1.5)),
              const SizedBox(height: 8),
              Text('每次震多久', style: TextStyle(fontSize: 11, color: Util.ink2(context))),
              Wrap(spacing: 6, children: [
                for (final v in const [300, 500, 1000, 1500, 2000])
                  ChoiceChip(label: Text('${(v / 1000).toStringAsFixed(v % 1000 == 0 ? 0 : 1)}秒', style: const TextStyle(fontSize: 11)),
                      selected: vibOnMs == v, visualDensity: VisualDensity.compact,
                      onSelected: (_) => setState(() => vibOnMs = v)),
              ]),
              const SizedBox(height: 4),
              Text('停多久再震', style: TextStyle(fontSize: 11, color: Util.ink2(context))),
              Wrap(spacing: 6, children: [
                for (final v in const [200, 500, 1000])
                  ChoiceChip(label: Text('停${(v / 1000).toStringAsFixed(v % 1000 == 0 ? 0 : 1)}秒', style: const TextStyle(fontSize: 11)),
                      selected: vibOffMs == v, visualDensity: VisualDensity.compact,
                      onSelected: (_) => setState(() => vibOffMs = v)),
              ]),
              const SizedBox(height: 4),
              Text('一次持续多久（未处理会自动停）', style: TextStyle(fontSize: 11, color: Util.ink2(context))),
              Wrap(spacing: 6, children: [
                for (final v in const [15, 30, 60, 180, 300])
                  ChoiceChip(label: Text('${v < 60 ? '${v}秒' : '${v ~/ 60}分钟'}', style: const TextStyle(fontSize: 11)),
                      selected: vibDurSec == v, visualDensity: VisualDensity.compact,
                      onSelected: (_) => setState(() => vibDurSec = v)),
              ]),
              const SizedBox(height: 4),
              Text('没处理它，后续补提醒（每几分钟再来一轮）', style: TextStyle(fontSize: 11, color: Util.ink2(context))),
              Wrap(spacing: 6, children: [
                for (final x in const [(0, 0, '不补'), (1, 3, '隔1分补3次'), (2, 2, '隔2分补2次'), (5, 2, '隔5分补2次')])
                  ChoiceChip(label: Text(x.$3, style: const TextStyle(fontSize: 11)),
                      selected: vibGapMin == x.$1 && vibMaxExtra == x.$2, visualDensity: VisualDensity.compact,
                      onSelected: (_) => setState(() { vibGapMin = x.$1; vibMaxExtra = x.$2; })),
              ]),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(child: OutlinedButton.icon(
                  icon: Icon(previewing ? Icons.stop : Icons.vibration, size: 18),
                  label: Text(previewing ? '停止试震' : '试震 5 秒'),
                  onPressed: previewing ? () async {
                    await stopForegroundAlert();
                    if (mounted) setState(() => previewing = false);
                  } : () async {
                    setState(() => previewing = true);
                    await previewVibrate(vibOnMs, vibOffMs, 5);
                    if (mounted) setState(() => previewing = false);
                  },
                )),
                const SizedBox(width: 8),
                Expanded(child: FilledButton(
                  onPressed: () async {
                    final p = await SharedPreferences.getInstance();
                    await p.setInt('vibOnMs', vibOnMs);
                    await p.setInt('vibOffMs', vibOffMs);
                    await p.setInt('vibDurSec', vibDurSec);
                    await p.setInt('vibGapMin', vibGapMin);
                    await p.setInt('vibMaxExtra', vibMaxExtra);
                    await rescheduleAll();
                    if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('震动设置已保存，并应用到所有未来提醒')));
                  },
                  child: const Text('保存并应用'),
                )),
              ]),
            ])),
        ),
        ListTile(leading: const Icon(Icons.music_note),
            title: const Text('分类提醒音与振动'),
            subtitle: const Text('每个分类单独设提醒音（本地音频/系统音）与振动，长按清单页分类也可'),
            onTap: () async {
              final cats = await DB.cats();
              if (!mounted) return;
              final sel = await showModalBottomSheet<Cat>(context: context, builder: (_) => SafeArea(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Padding(padding: const EdgeInsets.all(12), child: Text('选一个分类设置它的提醒方式',
                      style: Theme.of(context).textTheme.titleSmall)),
                  for (final c in cats) ListTile(leading: const Icon(Icons.label_outline),
                      title: Text(c.name), onTap: () => Navigator.pop(context, c)),
                ])));
              if (sel != null && mounted) await editCatAlert(context, sel);
            }),
        if (Platform.isAndroid) Card(
          margin: const EdgeInsets.symmetric(vertical: 6),
          child: Padding(padding: const EdgeInsets.all(12), child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('提醒自检（按顺序点①②③，结果会直接显示）', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Util.ink(context))),
              const SizedBox(height: 8),
              FilledButton(onPressed: () => _runTest(() => showTestNow(vibrateOnly: true)),
                  child: const Text('① 立刻发一条振动通知（不等，现在就看）')),
              const SizedBox(height: 6),
              OutlinedButton(onPressed: () => _runTest(() => testNotifyAfter(15, vibrateOnly: true)),
                  child: const Text('② 15秒后用精确闹钟再测一次（退回桌面等）')),
              const SizedBox(height: 6),
              OutlinedButton(onPressed: () async {
                final ok = await requestAllNotifyPermissions();
                final st = await notifyStatus();
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    content: Text('通知权限:${st['enabled'] == true ? '已开' : '未开'}  精确闹钟权限:${st['exact'] == true ? '已开' : '未开'}'),
                    duration: const Duration(seconds: 4)));
              }, child: const Text('③ 申请通知权限 + 精确闹钟权限')),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8)),
                child: Text('最近排程结果：\n$schedLog',
                    style: TextStyle(fontSize: 11, color: Util.ink(context), height: 1.5)),
              ),
              const SizedBox(height: 8),
              Text(
                '华为 Mate 30 后台限制（必须手动放行，否则定时唤醒会被系统拦住）：\n'
                '①「设置 → 应用和服务 → 应用启动管理」→ 找到回响 → 关掉「自动管理」，三个开关（自启动/关联启动/后台活动）全勾上\n'
                '②「设置 → 应用和服务 → 特殊应用权限（或电池优化）」→ 找到回响 → 电池优化选「不优化」；「闹钟和提醒」里允许回响\n'
                '③「设置 → 应用管理 → 回响 → 通知管理」允许通知，「回响·xxx」分类里振动打开、重要性选「重要」\n'
                '④ 先不用锁屏，退回桌面等；若①②都不到通知，是通知权限或渠道被系统关了，到手机通知管理里手动开',
                style: TextStyle(fontSize: 11, color: Util.ink2(context), height: 1.6)),
            ]))),
        const Divider(height: 24),
        if (Platform.isAndroid) Card(
          margin: const EdgeInsets.symmetric(vertical: 6),
          child: Padding(padding: const EdgeInsets.all(12), child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Icon(Icons.widgets_outlined, size: 20, color: Util.purple(context)),
                const SizedBox(width: 6),
                Text('三合一桌面小组件（速记 + 今日待办 + 每日一句）', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Util.ink(context))),
              ]),
              Text('已合并为一个组件：顶部点「速记」弹窗速记，下方切换「今日待办 / 每日一句」。升级后请长按桌面删掉旧的每日一句卡片，到「窗口小工具」里重新添加一次「回响」。',
                  style: TextStyle(fontSize: 11, color: Util.ink2(context), height: 1.4)),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: const Color(0xFFEDF3EA), borderRadius: BorderRadius.circular(10)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('回响 · 每日一句（小组件预览）', style: const TextStyle(fontSize: 11, color: Color(0xFF5B4B8A), fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Text(wQuote.isEmpty ? '点下方按钮，从笔记库抽一句或自己写一句' : wQuote,
                      style: const TextStyle(fontSize: 13, color: Color(0xFF2E3A2E), height: 1.4)),
                  if (wSrc.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4),
                      child: Text(wSrc, style: const TextStyle(fontSize: 10, color: Color(0xFF7A887A)))),
                ]),
              ),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(child: OutlinedButton.icon(
                  icon: const Icon(Icons.shuffle, size: 16),
                  label: Text(wBusy ? '抽取中' : '从笔记库随机一句'),
                  onPressed: wBusy ? null : () async {
                    setState(() => wBusy = true);
                    try {
                      final n = await randomQuoteFromLib();
                      if (!mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(n == 0
                          ? '笔记库还是空的，先去「笔记库」导入 txt 文件'
                          : '已抽一句并同步桌面（备好 $n 句候选，桌面点「换一句」即可切换）')));
                    } finally {
                      if (mounted) {
                        final q = await currentWidgetQuote();
                        setState(() { wQuote = q[0]; wSrc = q[1]; wBusy = false; });
                      }
                    }
                  },
                )),
                const SizedBox(width: 8),
                OutlinedButton(onPressed: () async {
                  final next = await nextQuoteInApp();
                  final q = await currentWidgetQuote();
                  setState(() { wQuote = q[0]; wSrc = q[1]; });
                  if (next == null && mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('还没有候选句池，先点左边「从笔记库随机一句」')));
                  }
                }, child: const Text('换一句')),
              ]),
              const SizedBox(height: 6),
              Row(children: [
                Expanded(child: TextField(
                  controller: wQuoteCtrl, minLines: 1, maxLines: 2,
                  decoration: const InputDecoration(
                    isDense: true, hintText: '手动指定一句（填入后点「设为今日一句」）',
                    border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 9)),
                )),
                const SizedBox(width: 8),
                FilledButton(onPressed: () async {
                  final t = wQuoteCtrl.text.trim();
                  if (t.isEmpty) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('先写一句内容')));
                    return;
                  }
                  await setManualQuote(t);
                  wQuoteCtrl.clear();
                  final q = await currentWidgetQuote();
                  setState(() { wQuote = q[0]; wSrc = q[1]; });
                  if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('已设为小组件当前句，并加入「换一句」候选池')));
                }, child: const Text('设为今日一句')),
              ]),
              Padding(padding: const EdgeInsets.only(top: 8),
                child: Text('添加到桌面：长按手机桌面空白处 → 「窗口小工具 / 小组件」→ 找到「回响」→ 拖到桌面。桌面卡片上的「换一句」离线直接换，不用打开 App。想换成「每日经典（原文+出处）」或「每日英文」请到「今天页顶部工具箱 → 每日经典」里一键设为小组件来源。',
                    style: TextStyle(fontSize: 11, color: Util.ink2(context), height: 1.5))),
            ])),
        ),
        ListTile(leading: Icon(Icons.history, color: Util.purple(context)),
            title: const Text('改动历史'),
            subtitle: const Text('查看新建/修改/完成/删除/闪念归位的操作记录'),
            onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const HistoryPage()))),
        ListTile(leading: Icon(Icons.delete_outline, color: Util.red(context)),
            title: const Text('回收站'), onTap: () => openTrash(context, widget.onChanged)),
        ListTile(leading: const Icon(Icons.backup_outlined),
            title: const Text('导出备份'), onTap: _export),
        const Divider(height: 24),
        Text('AI 拆句（可选口子，默认关闭）', style: TextStyle(color: Util.ink2(context), fontSize: 12)),
        SwitchListTile(
            subtitle: const Text('只在主动点击时发送当次输入的一句话；笔记库永远不经过这里'),
            title: const Text('启用 AI 拆句'), value: ai.enabled,
            onChanged: (v) async { ai.enabled = v; await ai.save(); setState(() {}); }),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Column(children: [
          TextField(controller: aiBase, decoration: const InputDecoration(
              labelText: '服务商地址（OpenAI 兼容）', hintText: 'https://api.deepseek.com/v1')),
          TextField(controller: aiKey, obscureText: true, decoration: const InputDecoration(
              labelText: 'API Key（只存本机）')),
          TextField(controller: aiModel, decoration: const InputDecoration(
              labelText: '模型名', hintText: 'deepseek-chat')),
          const SizedBox(height: 8),
          OutlinedButton(onPressed: _saveAi, child: const Text('保存 AI 配置')),
        ])),
      ])),
    );
  }
}

class TrashPage extends StatefulWidget {
  final VoidCallback onChanged;
  const TrashPage({super.key, required this.onChanged});
  @override
  State<TrashPage> createState() => _TrashPageState();
}

class _TrashPageState extends State<TrashPage> {
  List<Task> items = [];
  @override
  void initState() { super.initState(); _load(); }
  Future<void> _load() async { items = await DB.tasks(trash: true); setState(() {}); }
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('回收站')),
      body: ListView(padding: const EdgeInsets.fromLTRB(14, 14, 14, 96), children: [
        for (final t in items) ListTile(
          title: Text(t.title),
          subtitle: Text(t.deletedAtMs == null ? '' :
              '删除于 ${Util.fmtMs(t.deletedAtMs!)}', style: const TextStyle(fontSize: 12)),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            TextButton(child: const Text('恢复'), onPressed: () async {
              await DB.restoreTask(t.id!); await rescheduleAll(); widget.onChanged(); _load();
            }),
            TextButton(child: Text('彻底删除', style: TextStyle(color: Util.red(context))),
                onPressed: () async { await DB.purgeTask(t.id!); _load(); }),
          ]),
        ),
        if (items.isEmpty) Center(child: Padding(padding: const EdgeInsets.all(30),
            child: Text('回收站是空的', style: TextStyle(color: Util.ink2(context))))),
      ]),
    );
  }
}
