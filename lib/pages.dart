// pages.dart —— 今天 / 清单 / 笔记库 / 设置 / 回收站
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:file_picker/file_picker.dart';
import 'data.dart';
import 'notes.dart';
import 'notif.dart';
import 'ai.dart';
import 'dialogs.dart';
import 'util.dart';
import 'flash.dart';
import 'widget_quote.dart';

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
  @override
  void dispose() { flashCtrl.dispose(); super.dispose(); }
  @override
  void initState() { super.initState(); _load(); }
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
    final txt = flashCtrl.text.trim();
    if (txt.isEmpty || flashBusy) return;
    setState(() => flashBusy = true);
    try {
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
        title: Text(t.title, style: TextStyle(color:
            t.priority == 2 ? Util.red(context) : Util.ink(context))),
        subtitle: Row(children: [
          Expanded(child: Text(
            '${Util.fmtDue(t.due)} · $catNameStr'
            '${t.subs.isNotEmpty ? ' · 子任务 ${t.subs.where((s) => s.done).length}/${t.subs.length}' : ''}',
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
        ChoiceChip(label: const Text('今天'), selected: viewMode == 0,
            onSelected: (_) => setState(() => viewMode = 0)),
        const SizedBox(width: 8),
        ChoiceChip(label: const Text('未来 7 天'), selected: viewMode == 1,
            onSelected: (_) => setState(() => viewMode = 1)),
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
              Text('闪念速记 · 自动归位', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Util.ink(context))),
            ]),
            const SizedBox(height: 6),
            Row(children: [
              Expanded(child: TextField(
                controller: flashCtrl, minLines: 1, maxLines: 2,
                decoration: const InputDecoration(
                  isDense: true, hintText: '随手写一句，自动挂到相关任务或分类…',
                  border: OutlineInputBorder(), contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 9)),
                onSubmitted: (_) => _runFlash(),
              )),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: flashBusy ? null : _runFlash,
                child: Text(flashBusy ? '归位中' : '归位'),
              ),
            ]),
            Padding(padding: const EdgeInsets.only(top: 4),
              child: Text('相关的话会挂到现有任务子项下，其余按意思放进对应分类；放错可点「撤销」。',
                  style: TextStyle(fontSize: 10, color: Util.ink2(context)))),
          ],
        )),
      ),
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
    } else {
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
    } else if (act == 'del') {
      final fallback = cats.where((x) => x.id != c.id).toList();
      await DB.delCat(c.id!, fallback.isNotEmpty ? fallback.first.id! : 0);
    }
    widget.onChanged();
    _load();
  }
  @override
  Widget build(BuildContext context) {
    final list = all.where((t) => selCat == -1 || t.catId == selCat).toList();
    return Scaffold(
      body: SafeArea(child: Column(children: [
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
        const Divider(height: 1),
        Expanded(child: ListView(padding: const EdgeInsets.fromLTRB(14, 14, 14, 130), children: [
          for (final t in list)
            Dismissible(
              key: ValueKey('tl${t.id}'),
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
                title: Text(t.title, style: TextStyle(
                    color: t.done ? Util.ink2(context) : Util.ink(context),
                    decoration: t.done ? TextDecoration.lineThrough : null)),
                subtitle: Row(children: [
                  Text('${t.catId == 0 ? '未分类' : catLabel(t.catId)} · ${t.due == null ? '无时间' : Util.fmtDue(t.due)}',
                      style: const TextStyle(fontSize: 12)),
                  const SizedBox(width: 6),
                  CatAlertBadge(cat: _catOf(t.catId), context: context),
                ]),
                onTap: () => openDetail(context, t, () { _load(); widget.onChanged(); }),
                onLongPress: () => _del(t),
              )),
            ),
          if (list.isEmpty) Center(child: Padding(padding: const EdgeInsets.all(30),
              child: Text('没有事项，点中央 ＋ 添加\n右滑完成 · 左滑或长按删除（进回收站）',
                  textAlign: TextAlign.center, style: TextStyle(color: Util.ink2(context))))),
        ])),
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
  final qCtrl = TextEditingController();
  List<SearchHit> hits = [];
  List<NoteGroup> groups = [];
  bool asked = false;
  @override
  void initState() { super.initState(); _load(); }
  @override
  void didUpdateWidget(covariant NotesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rev != widget.rev) _load();
  }
  Future<void> _load() async { groups = await DB.groups(); if (mounted) setState(() {}); }
  Future<void> _ask() async {
    final q = qCtrl.text.trim();
    if (q.isEmpty) return;
    final g = await _pickGroupOrNull();
    hits = await searchNotes(q, groupIdName: g, top: 5);
    asked = true;
    setState(() {});
  }
  Future<String?> _pickGroupOrNull() async {
    final gs = await DB.groups();
    if (gs.length <= 1) return null;
    final sel = await showModalBottomSheet<String>(context: context, builder: (_) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(title: const Text('全库查找'), onTap: () => Navigator.pop(context, '__all__')),
        for (final g in gs) ListTile(title: Text('只在「${g.name}」组'), onTap: () => Navigator.pop(context, g.name)),
      ])));
    return (sel == null || sel == '__all__') ? null : sel;
  }
  Future<void> _import() async {
    final res = await FilePicker.platform.pickFiles(
        type: FileType.custom, allowedExtensions: ['txt']);
    if (res == null || res.files.single.path == null) return;
    final gid = await _pickGroupForImport();
    if (gid == null) return;
    final n = await importTxt(res.files.single.path!, gid);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('导入完成：拆出 $n 段')));
    }
    widget.onChanged();
    setState(() {});
  }
  Future<int?> _pickGroupForImport() async {
    final gs = await DB.groups();
    if (gs.isEmpty) return null;
    if (gs.length == 1) return gs.first.id;
    final sel = await showModalBottomSheet<int>(context: context, builder: (_) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        for (final g in gs) ListTile(title: Text('导入到「${g.name}」'), onTap: () => Navigator.pop(context, g.id)),
      ])));
    return sel;
  }
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(child: ListView(padding: const EdgeInsets.fromLTRB(14, 14, 14, 130), children: [
        Text('笔记库', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: TextField(controller: qCtrl,
              decoration: const InputDecoration(hintText: '问一句：这件事我当初怎么想的',
                  isDense: true, border: OutlineInputBorder()),
              onSubmitted: (_) => _ask())),
          const SizedBox(width: 8),
          FilledButton(onPressed: _ask, child: const Text('问')),
        ]),
        const SizedBox(height: 12),
        if (asked)
          for (final h in hits) Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: Padding(padding: const EdgeInsets.all(12), child: Column(
              crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(h.text, style: const TextStyle(fontSize: 13, height: 1.5)),
                const SizedBox(height: 6),
                Row(children: [
                  Expanded(child: Text('出自 ${h.source} · 贴合 ${(h.score * 100).toStringAsFixed(0)}%',
                      style: TextStyle(fontSize: 11, color: Util.ink2(context)))),
                  TextButton(child: const Text('就这段'), onPressed: () => _pinToCat(h)),
                ]),
              ]))),
        if (asked && hits.isEmpty) Center(child: Padding(padding: const EdgeInsets.all(20),
            child: Text('没找到贴近的段落，换个说法再问试试', style: TextStyle(color: Util.ink2(context))))),
        const Divider(height: 24),
        Row(children: [
          Text('分组', style: TextStyle(color: Util.ink2(context), fontSize: 12)),
          const Spacer(),
          TextButton.icon(onPressed: _import, icon: const Icon(Icons.upload_file, size: 18),
              label: const Text('导入 txt')),
          TextButton.icon(onPressed: () async {
            final name = await Util.askText(context, '新分组名称');
            if (name != null && name.trim().isNotEmpty) await DB.addGroup(name.trim());
            _load();
          }, icon: const Icon(Icons.add, size: 18), label: const Text('新分组')),
        ]),
        for (final g in groups) ListTile(
          leading: Icon(Icons.folder_outlined, color: Util.purple(context)),
          title: Text(g.name),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => openGroup(context, g, _load),
          onLongPress: () async {
            final act = await showModalBottomSheet<String>(context: context, builder: (_) => SafeArea(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                ListTile(leading: const Icon(Icons.edit), title: const Text('重命名'),
                    onTap: () => Navigator.pop(context, 'r')),
                ListTile(leading: Icon(Icons.delete, color: Util.red(context)),
                    title: const Text('删除分组（段落归入「未分组」）'), onTap: () => Navigator.pop(context, 'd')),
              ])));
            if (act == 'r') {
              final name = await Util.askText(context, '重命名', init: g.name);
              if (name != null && name.trim().isNotEmpty) await DB.renameGroup(g.id!, name.trim());
            } else if (act == 'd') {
              final gs = groups.where((x) => x.id != g.id).toList();
              await DB.delGroup(g.id!, gs.isNotEmpty ? gs.first.id! : 0);
            }
            _load();
          },
        ),
      ])),
    );
  }
  Future<void> _pinToCat(SearchHit h) async {
    final cats = await DB.cats();
    final sel = await showModalBottomSheet<int>(context: context, builder: (_) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Padding(padding: EdgeInsets.all(10), child: Text('把这段话绑定到哪个分类？到点提醒时优先弹它')),
        for (final c in cats) ListTile(title: Text(c.name), onTap: () => Navigator.pop(context, c.id)),
      ])));
    if (sel != null) {
      await DB.bindCatEcho(sel, h.chunkId, 0);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已固定：该分类到点优先弹这段话')));
    }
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
  bool previewing = false;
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
    aiBase.text = ai.baseUrl; aiKey.text = ai.apiKey; aiModel.text = ai.model;
    schedLog = await lastSchedLog();
    try { final q = await currentWidgetQuote(); wQuote = q[0]; wSrc = q[1]; } catch (_) {}
    if (mounted) setState(() {});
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
        Card(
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
        Card(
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
        Card(
          margin: const EdgeInsets.symmetric(vertical: 6),
          child: Padding(padding: const EdgeInsets.all(12), child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Icon(Icons.widgets_outlined, size: 20, color: Util.purple(context)),
                const SizedBox(width: 6),
                Text('桌面小组件 · 每日一句', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Util.ink(context))),
              ]),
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
                child: Text('添加到桌面：长按手机桌面空白处 → 「窗口小工具 / 小组件」→ 找到「回响」→ 拖到桌面。桌面卡片上的「换一句」离线直接换，不用打开 App。联网每日经典/英文带发音按计划在 P2 做。',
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
