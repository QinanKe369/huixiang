// notes_ui.dart —— 笔记库问答/教一次记住/1~6顺位、分组段落浏览编辑、批量导入流程
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'data.dart';
import 'notes.dart';
import 'util.dart';

// ======================= 问答面板（笔记库内嵌 + 清单页弹窗共用） =======================
class NotesAskPanel extends StatefulWidget {
  final String initialQuery;
  final bool autoAsk;
  const NotesAskPanel({super.key, this.initialQuery = '', this.autoAsk = false});
  @override
  State<NotesAskPanel> createState() => _NotesAskPanelState();
}

class _NotesAskPanelState extends State<NotesAskPanel> {
  late final TextEditingController qCtrl = TextEditingController(text: widget.initialQuery);
  List<NoteGroup> groups = [];
  int filterGroupId = 0; // 0 全库，>0 指定分组 id（用筛选片，不再每次弹窗逼选）
  List<SearchHit> hits = [];
  List<int> selectedIds = []; // 顺序即 1~6 顺位（第 1 句最重磅）
  bool asked = false;
  bool loading = false;
  bool fromTaughtRule = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    groups = await DB.groups();
    if (mounted) setState(() {});
    if (widget.autoAsk && widget.initialQuery.trim().isNotEmpty) _ask();
  }

  Future<void> _ask() async {
    final q = qCtrl.text.trim();
    if (q.isEmpty || loading) return;
    setState(() => loading = true);
    try {
      final rules = await DB.askRules();
      final taughtIds = matchTaughtRule(q, rules);
      final baseHits = await searchNotes(q, groupId: filterGroupId > 0 ? filterGroupId : null, top: 8);
      final list = <SearchHit>[];
      var hasTaught = false;
      if (taughtIds != null) {
        for (final id in taughtIds) {
          final text = await DB.chunkText(id);
          if (text.isEmpty) continue;
          final src = await DB.chunkSource(id);
          // 若当前限定了分组且教过的句子不在该组，仍优先贴出用户指定答案
          list.add(SearchHit(id, text, src, 1.0, taught: true));
          hasTaught = true;
        }
      }
      final taughtSet = list.map((e) => e.chunkId).toSet();
      for (final h in baseHits) {
        if (!taughtSet.contains(h.chunkId)) list.add(h);
      }
      if (mounted) setState(() {
        hits = list;
        asked = true;
        fromTaughtRule = hasTaught;
        selectedIds = [];
      });
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  void _toggleSelect(int chunkId) {
    setState(() {
      if (selectedIds.contains(chunkId)) {
        selectedIds.remove(chunkId);
      } else {
        if (selectedIds.length >= 6) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('最多选 6 句（顺位 1~6），先去掉一句再选')));
          return;
        }
        selectedIds.add(chunkId);
      }
    });
  }

  void _moveSel(int idx, int dir) {
    final ni = idx + dir;
    if (ni < 0 || ni >= selectedIds.length) return;
    setState(() {
      final t = selectedIds.removeAt(idx);
      selectedIds.insert(ni, t);
    });
  }

  Future<void> _saveRule() async {
    final q = qCtrl.text.trim();
    if (q.isEmpty || selectedIds.isEmpty) return;
    await DB.addAskRule(q, List.of(selectedIds));
    await DB.logHistory('教一次记住', '问法「$q」→ 固定贴 ${selectedIds.length} 句（已排 1~6 顺位）');
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('已教会回响！下次这样问（或意思相近地问）会直接按你排好的顺序贴这几句')));
    setState(() => selectedIds = []);
  }

  Future<void> _bindSelectedToCat() async {
    if (selectedIds.isEmpty) return;
    final cats = await DB.cats();
    if (!mounted) return;
    final sel = await showModalBottomSheet<Cat>(context: context, builder: (_) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Padding(padding: EdgeInsets.all(12), child: Text('按当前顺序绑到哪个分类的回响弹窗？（追加到末尾，不顶掉原句）')),
        for (final c in cats) ListTile(leading: Icon(Icons.notifications_active, color: Util.purple(context)),
            title: Text(c.name), onTap: () => Navigator.pop(context, c)),
      ])));
    if (sel == null || sel.id == null) return;
    for (final cid in selectedIds) {
      await DB.bindCatEcho(sel.id!, cid, -1);
    }
    await DB.logHistory('绑定分类回响', '${selectedIds.length} 句笔记 → 分类「${sel.name}」');
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('已按你排好的顺序绑到「${sel.name}」分类回响，到点提醒依次弹出')));
    setState(() => selectedIds = []);
  }

  Future<void> _showRulesManager() async {
    var rules = await DB.askRules();
    if (!mounted) return;
    await showModalBottomSheet(context: context, isScrollControlled: true, builder: (bctx) => StatefulBuilder(
      builder: (ctx, setSb) {
        return SafeArea(child: SizedBox(height: 480, child: Column(children: [
          Padding(padding: const EdgeInsets.all(12), child: Row(children: [
            Expanded(child: Text('我教过的问法规则（${rules.length} 条）', style: Theme.of(ctx).textTheme.titleMedium)),
            IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(bctx)),
          ])),
          Expanded(child: rules.isEmpty
              ? const Center(child: Text('还没有规则。问一句 → 勾选 1~6 句 → 点「记住这次问法」'))
              : ListView(padding: const EdgeInsets.symmetric(horizontal: 12), children: [
                  for (final r in rules) Card(child: Padding(padding: const EdgeInsets.all(10), child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Expanded(child: Text('问：「${r['query']}」', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13))),
                      IconButton(icon: Icon(Icons.delete_outline, size: 20, color: Util.red(context)), onPressed: () async {
                        await DB.delAskRule((r['id'] as num).toInt());
                        rules = await DB.askRules();
                        setSb(() {});
                        if (mounted) setState(() {});
                      }),
                    ]),
                    FutureBuilder<String>(future: _rulePreview(r), builder: (_, snap) => Text(snap.data ?? '读取中…',
                        style: TextStyle(fontSize: 12, color: Util.ink2(context), height: 1.4))),
                  ]))),
                ])),
        ])));
      },
    ));
  }

  Future<String> _rulePreview(Map<String, Object?> r) async {
    try {
      final ids = (jsonDecode(r['chunkIds'] as String? ?? '[]') as List).map((e) => (e as num).toInt()).toList();
      final parts = <String>[];
      for (var i = 0; i < ids.length; i++) {
        final t = stripVoiceTag(await DB.chunkText(ids[i])).replaceAll('\n', ' ');
        parts.add('第${i + 1}句：${t.length > 22 ? '${t.substring(0, 22)}…' : t}');
      }
      return parts.join('\n');
    } catch (_) { return ''; }
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(child: TextField(controller: qCtrl,
            decoration: const InputDecoration(hintText: '问一句：如「念佛有什么重要性」「执行力底层逻辑」',
                isDense: true, border: OutlineInputBorder()),
            onSubmitted: (_) => _ask())),
        const SizedBox(width: 8),
        FilledButton(onPressed: loading ? null : _ask, child: Text(loading ? '…' : '问')),
      ]),
      const SizedBox(height: 8),
      SizedBox(height: 34, child: ListView(scrollDirection: Axis.horizontal, children: [
        ChoiceChip(label: const Text('全库', style: TextStyle(fontSize: 11)), selected: filterGroupId == 0,
            visualDensity: VisualDensity.compact,
            onSelected: (_) { setState(() => filterGroupId = 0); if (asked) _ask(); }),
        const SizedBox(width: 6),
        for (final g in groups) Padding(padding: const EdgeInsets.only(right: 6), child: ChoiceChip(
          label: Text(g.name, style: const TextStyle(fontSize: 11)), selected: filterGroupId == g.id,
          visualDensity: VisualDensity.compact,
          onSelected: (_) { setState(() => filterGroupId = g.id ?? 0); if (asked) _ask(); },
        )),
      ])),
      Padding(padding: const EdgeInsets.symmetric(vertical: 2), child: Row(children: [
        TextButton.icon(onPressed: _showRulesManager, icon: const Icon(Icons.school_outlined, size: 16),
            label: const Text('教过的规则', style: TextStyle(fontSize: 12))),
        const Spacer(),
        Text('勾选下方结果 1~6 句可教它记住', style: TextStyle(fontSize: 11, color: Util.ink2(context))),
      ])),
      if (selectedIds.isNotEmpty) Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: Theme.of(context).colorScheme.primaryContainer.withOpacity(0.35),
            borderRadius: BorderRadius.circular(12), border: Border.all(color: Util.purple(context).withOpacity(0.35))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('已选 ${selectedIds.length} 句 · 顺位 ${selectedIds.length}→1（第 1 句最重磅放最前，可上下调）',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Util.purple(context))),
          const SizedBox(height: 6),
          for (var i = 0; i < selectedIds.length; i++) _selectedRow(i),
          const SizedBox(height: 6),
          Wrap(spacing: 8, runSpacing: 6, children: [
            FilledButton.icon(onPressed: _saveRule, icon: const Icon(Icons.school, size: 16),
                label: const Text('记住这次问法', style: TextStyle(fontSize: 12))),
            OutlinedButton.icon(onPressed: _bindSelectedToCat, icon: const Icon(Icons.notifications_active_outlined, size: 16),
                label: const Text('绑到分类回响弹窗', style: TextStyle(fontSize: 12))),
          ]),
        ]),
      ),
      if (asked && fromTaughtRule) Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(
        '★ 命中了你教过的问法：下面「你教过我的答案」按你排好的 1~6 顺位优先贴出',
        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Util.purple(context)))),
      if (asked && hits.isEmpty) Padding(padding: const EdgeInsets.all(18), child: Center(
          child: Text('没找到贴近的段落，换个说法再问试试（或先导入/写一段笔记）', style: TextStyle(color: Util.ink2(context))))),
      for (final h in hits) _hitCard(h),
    ]);
  }

  Widget _selectedRow(int i) {
    final id = selectedIds[i];
    final h = hits.where((e) => e.chunkId == id).firstOrNull;
    final preview = h == null ? '段落 #$id' : stripVoiceTag(h.text).replaceAll('\n', ' ');
    return Padding(padding: const EdgeInsets.symmetric(vertical: 1), child: Row(children: [
      SizedBox(width: 54, child: Text('第${i + 1}句', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Util.purple(context)))),
      Expanded(child: Text(preview, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12))),
      InkWell(onTap: i > 0 ? () => _moveSel(i, -1) : null, child: const Padding(padding: EdgeInsets.all(4), child: Icon(Icons.arrow_upward, size: 16))),
      InkWell(onTap: i < selectedIds.length - 1 ? () => _moveSel(i, 1) : null, child: const Padding(padding: EdgeInsets.all(4), child: Icon(Icons.arrow_downward, size: 16))),
      InkWell(onTap: () => setState(() => selectedIds.remove(id)), child: const Padding(padding: EdgeInsets.all(4), child: Icon(Icons.close, size: 15))),
    ]));
  }

  Widget _hitCard(SearchHit h) {
    final pos = selectedIds.indexOf(h.chunkId);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(padding: const EdgeInsets.all(12), child: Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (h.taught) Padding(padding: const EdgeInsets.only(bottom: 4), child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(color: Util.purple(context).withOpacity(0.12), borderRadius: BorderRadius.circular(8)),
          child: Text('★ 你教过我的答案（固定顺位）', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Util.purple(context))),
        )),
        if (voiceTagMatchOf(h.text) != null) Padding(padding: const EdgeInsets.only(bottom: 6),
            child: VoiceNotePlayer(voiceTagMatchOf(h.text)!)),
        if (stripVoiceTag(h.text).isNotEmpty)
          Text(stripVoiceTag(h.text), style: const TextStyle(fontSize: 14, height: 1.55)),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: Text('出自 ${h.source}${h.taught ? '' : ' · 贴合 ${(h.score * 100).toStringAsFixed(0)}%'}',
              maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: Util.ink2(context)))),
          pos >= 0
              ? FilledButton.tonal(onPressed: () => _toggleSelect(h.chunkId),
                  style: FilledButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 8)),
                  child: Text('已选·第${pos + 1}句', style: const TextStyle(fontSize: 11)))
              : OutlinedButton(onPressed: () => _toggleSelect(h.chunkId),
                  style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 8)),
                  child: const Text('选这句', style: TextStyle(fontSize: 11))),
        ]),
      ])));
  }
}

extension _FO<T> on Iterable<T> { T? get firstOrNull => isEmpty ? null : first; }

// 清单页里弹出的「问笔记」窗口
Future<void> openNotesAskSheet(BuildContext context, {String initialQuery = ''}) async {
  await showModalBottomSheet(context: context, isScrollControlled: true, builder: (bctx) => SafeArea(
    child: Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(bctx).viewInsets.bottom, left: 14, right: 14, top: 12),
      child: FractionallySizedBox(
        heightFactor: 0.88,
        child: Column(children: [
          Row(children: [
            Icon(Icons.psychology_outlined, color: Util.purple(context)),
            const SizedBox(width: 6),
            Expanded(child: Text('想不明白？问问你的笔记库（纯本地，不外传）',
                style: Theme.of(context).textTheme.titleSmall)),
            IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(bctx)),
          ]),
          const SizedBox(height: 8),
          Expanded(child: SingleChildScrollView(child: NotesAskPanel(initialQuery: initialQuery, autoAsk: initialQuery.trim().isNotEmpty))),
        ]),
      ),
    ),
  ));
}

// ======================= 分组详情页（按来源筛选 + 关键词 + 编辑 + 删除确认 + 懒加载） =======================
class GroupNotesPage extends StatefulWidget {
  final NoteGroup group;
  const GroupNotesPage({super.key, required this.group});
  @override
  State<GroupNotesPage> createState() => _GroupNotesPageState();
}

class _GroupNotesPageState extends State<GroupNotesPage> {
  List<Map<String, Object?>> breakdown = [];
  List<Map<String, Object?>> items = [];
  int? selDocId;
  int totalAll = 0;
  int filteredTotal = 0;
  final kwCtrl = TextEditingController();
  String appliedKw = '';
  static const int _pageSize = 50;
  bool loading = false;

  @override
  void initState() { super.initState(); _reload(reset: true); }

  Future<void> _reload({bool reset = false}) async {
    if (loading) return;
    loading = true;
    try {
      final gid = widget.group.id!;
      if (reset) {
        breakdown = await DB.docBreakdown(gid);
        totalAll = await DB.countChunksInGroup(gid);
      }
      filteredTotal = await DB.countChunksInGroup(gid, docId: selDocId, keyword: appliedKw);
      final offset = reset ? 0 : items.length;
      final batch = await DB.chunksInGroup(gid, docId: selDocId, keyword: appliedKw, limit: _pageSize, offset: offset);
      if (mounted) setState(() {
        if (reset) items = batch; else items.addAll(batch);
      });
    } finally {
      loading = false;
    }
  }

  Future<void> _editChunk(Map<String, Object?> c) async {
    final raw = c['text'] as String? ?? '';
    final tag = voiceTagMatchOf(raw);
    final bodyInit = stripVoiceTag(raw);
    final ctrl = TextEditingController(text: bodyInit);
    final newBody = await showDialog<String>(context: context, builder: (dctx) => AlertDialog(
      title: const Text('编辑校正这一段'),
      content: TextField(controller: ctrl, autofocus: true, minLines: 4, maxLines: 12,
          decoration: const InputDecoration(border: OutlineInputBorder(), hintText: '修改成你认可的原话…')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dctx), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(dctx, ctrl.text.trim()), child: const Text('保存')),
      ]));
    if (newBody == null || newBody.isEmpty) return;
    final newText = tag != null ? '$tag\n$newBody' : newBody;
    await DB.updateChunk((c['id'] as num).toInt(), newText);
    await DB.logHistory('校正笔记段落', '「$newBody」');
    await _reload(reset: true);
  }

  Future<void> _moveGroup(Map<String, Object?> c) async {
    final gs = await DB.groups();
    if (!mounted) return;
    final sel = await showModalBottomSheet<int>(context: context, builder: (bctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        for (final g in gs.where((x) => x.id != (c['groupId'] as num).toInt()))
          ListTile(title: Text('移到「${g.name}」'), onTap: () => Navigator.pop(bctx, g.id)),
      ])));
    if (sel == null) return;
    await DB.moveChunk((c['id'] as num).toInt(), sel);
    await _reload(reset: true);
  }

  Future<void> _del(Map<String, Object?> c) async {
    final preview = stripVoiceTag(c['text'] as String? ?? '');
    final ok = await showDialog<bool>(context: context, builder: (dctx) => AlertDialog(
      title: const Text('删除这一段？'),
      content: Text('确定删掉「${preview.length > 50 ? '${preview.substring(0, 50)}…' : preview}」吗？\n删除后不可恢复（也会解除它的提醒绑定）。'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dctx, false), child: const Text('取消')),
        FilledButton(style: FilledButton.styleFrom(backgroundColor: Util.red(context)),
            onPressed: () => Navigator.pop(dctx, true), child: const Text('删除')),
      ]));
    if (ok != true) return;
    await DB.delChunk((c['id'] as num).toInt());
    await _reload(reset: true);
  }

  Future<void> _addHand() async {
    final txt = await Util.askText(context, '写一段到「${widget.group.name}」（多行）');
    if (txt == null || txt.trim().isEmpty) return;
    final existing = await DB.findDocByName('手记笔记');
    final docId = existing != null ? (existing['id'] as num).toInt() : await DB.addDoc('手记笔记');
    final cur = await DB.countChunksInGroup(widget.group.id!);
    await DB.addChunk(NoteChunk(docId: docId, groupId: widget.group.id!, text: txt.trim(), ord: cur + 1));
    await DB.logHistory('手写笔记', '「${txt.trim()}」→ 笔记库「${widget.group.name}」');
    await _reload(reset: true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('${widget.group.name}（$totalAll 段）'), actions: [
        IconButton(tooltip: '写一段', icon: const Icon(Icons.add), onPressed: _addHand),
      ]),
      body: Column(children: [
        Padding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 4), child: Column(children: [
          Row(children: [
            Expanded(child: TextField(controller: kwCtrl,
                decoration: InputDecoration(hintText: '在本组内筛选关键词…', isDense: true,
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(icon: const Icon(Icons.search, size: 18), onPressed: () {
                      appliedKw = kwCtrl.text; _reload(reset: true);
                    })),
                onSubmitted: (v) { appliedKw = v; _reload(reset: true); })),
            if (appliedKw.isNotEmpty) TextButton(onPressed: () { kwCtrl.clear(); appliedKw = ''; _reload(reset: true); }, child: const Text('清空')),
          ]),
          if (breakdown.length > 1) Padding(padding: const EdgeInsets.only(top: 6), child: SizedBox(
            height: 32, child: ListView(scrollDirection: Axis.horizontal, children: [
              Padding(padding: const EdgeInsets.only(right: 6), child: ChoiceChip(
                label: Text('全部来源 ($totalAll)', style: const TextStyle(fontSize: 11)), selected: selDocId == null,
                visualDensity: VisualDensity.compact,
                onSelected: (_) { selDocId = null; _reload(reset: true); })),
              for (final d in breakdown) Padding(padding: const EdgeInsets.only(right: 6), child: ChoiceChip(
                label: Text('${d['filename']} (${d['cnt']})', style: const TextStyle(fontSize: 11),
                    overflow: TextOverflow.ellipsis),
                selected: selDocId == (d['docId'] as num).toInt(), visualDensity: VisualDensity.compact,
                onSelected: (_) { selDocId = (d['docId'] as num).toInt(); _reload(reset: true); })),
            ])),
          ),
        ])),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2), child: Align(alignment: Alignment.centerLeft,
            child: Text('当前筛选出 $filteredTotal 段（先显示 50 段，往下拉到底自动加载）', style: TextStyle(fontSize: 11, color: Util.ink2(context))))),
        Expanded(child: ListView.builder(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
          itemCount: items.length + (items.length < filteredTotal ? 1 : 0),
          itemBuilder: (ctx, i) {
            if (i >= items.length) {
              return Padding(padding: const EdgeInsets.all(12), child: Center(child: OutlinedButton(
                  onPressed: () => _reload(), child: Text('加载更多（已显示 ${items.length}/$filteredTotal）'))));
            }
            final c = items[i];
            final txt = c['text'] as String? ?? '';
            final tag = voiceTagMatchOf(txt);
            final body = stripVoiceTag(txt);
            return Card(margin: const EdgeInsets.only(bottom: 8), child: Padding(padding: const EdgeInsets.all(12), child: Column(
              crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (selDocId == null) Padding(padding: const EdgeInsets.only(bottom: 4), child: Text('出自：${c['filename']}',
                  style: TextStyle(fontSize: 10, color: Util.ink2(context)))),
              if (tag != null) Padding(padding: const EdgeInsets.only(bottom: 6), child: VoiceNotePlayer(tag)),
              if (body.isNotEmpty) Text(body, style: const TextStyle(fontSize: 14, height: 1.55)),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                TextButton(onPressed: () => _editChunk(c), child: const Text('编辑', style: TextStyle(fontSize: 12))),
                TextButton(onPressed: () => _moveGroup(c), child: const Text('换分组', style: TextStyle(fontSize: 12))),
                TextButton(onPressed: () => _del(c), child: Text('删除', style: TextStyle(fontSize: 12, color: Util.red(context)))),
              ]),
            ])));
          },
        )),
      ]),
    );
  }
}

// ======================= 批量导入 txt 流程（进度 + 防重复 + 覆盖选项） =======================
Future<void> runImportTxtFlow(BuildContext context, VoidCallback onDone) async {
  final res = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['txt']);
  final path = res?.files.single.path;
  if (path == null) return;
  final fileName = res!.files.single.name;

  if (!context.mounted) return;
  List<String>? chunks;
  showDialog(context: context, barrierDismissible: false, builder: (_) => const AlertDialog(
      content: Row(children: [CircularProgressIndicator(), SizedBox(width: 16), Text('正在读取并拆分 txt…')])));
  try {
    chunks = await prepareTxtChunks(path);
  } catch (e) {
    chunks = null;
  }
  if (!context.mounted) return;
  Navigator.pop(context); // 关读取中
  final cs = chunks;
  if (cs == null || cs.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('没从这个 txt 里读出有效段落，请检查文件编码或内容')));
    return;
  }

  // 选目标分组
  final gs = await DB.groups();
  if (!context.mounted) return;
  int? gid;
  if (gs.length == 1) {
    gid = gs.first.id;
  } else {
    gid = await showModalBottomSheet<int>(context: context, builder: (_) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Padding(padding: EdgeInsets.all(12), child: Text('导入到哪个笔记分组？（如：执行力、念佛）')),
        for (final g in gs) ListTile(title: Text(g.name), onTap: () => Navigator.pop(context, g.id)),
      ])));
  }
  if (gid == null) return;

  // 同名文件防重复
  int? overwriteDocId;
  var stillDuplicate = false;
  final oldDoc = await DB.findDocByName(fileName);
  if (oldDoc != null) {
    final oldDocId = (oldDoc['id'] as num).toInt();
    final oldCnt = await DB.docChunkCount(oldDocId);
    if (oldCnt > 0) {
      final choice = await showDialog<String>(context: context, builder: (dctx) => AlertDialog(
        title: const Text('这个文件之前导过了'),
        content: Text('《$fileName》之前已导入过 $oldCnt 段。\n直接再导会出现两份重复段落。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dctx, 'skip'), child: const Text('取消不导')),
          TextButton(onPressed: () => Navigator.pop(dctx, 'again'), child: const Text('仍然再导一份')),
          FilledButton(onPressed: () => Navigator.pop(dctx, 'replace'), child: const Text('清掉旧的，重新导')),
        ]));
      if (choice == null || choice == 'skip') return;
      if (choice == 'replace') overwriteDocId = oldDocId;
      if (choice == 'again') stillDuplicate = true;
    }
  }

  if (!context.mounted) return;
  final progress = ValueNotifier<int>(0);
  bool dialogOpen = true;
  showDialog(context: context, barrierDismissible: false, builder: (dctx) => ValueListenableBuilder<int>(
      valueListenable: progress,
      builder: (_, done, __) => AlertDialog(
        title: Text('正在导入《$fileName》'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          LinearProgressIndicator(value: done / cs.length),
          const SizedBox(height: 10),
          Text('已写入 $done / ${cs.length} 段…'),
        ]),
      )));
  try {
    if (overwriteDocId != null) await DB.deleteDocChunks(overwriteDocId);
    final docId = await DB.addDoc(fileName);
    final list = <NoteChunk>[];
    for (var i = 0; i < cs.length; i++) {
      list.add(NoteChunk(docId: docId, groupId: gid, text: cs[i], ord: i));
    }
    await DB.addChunksBatch(list, onProgress: (done, total) { progress.value = done; });
    await DB.logHistory('导入txt', '《$fileName》${stillDuplicate ? '(再导一份)' : ''}拆出 ${list.length} 段');
  } finally {
    if (dialogOpen && context.mounted) { Navigator.pop(context); dialogOpen = false; }
    progress.dispose();
  }
  onDone();
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('《$fileName》导入完成：共 ${cs.length} 段。点进分组即可查看或按出处筛选。'),
        duration: const Duration(seconds: 4)));
  }
}


// 分类回响原话（1~6 顺位）管理：查看、上下调序、移除、追加
Future<void> openCatEchoManager(BuildContext context, Cat cat) async {
  Future<List<Widget>> buildRows(void Function() refresh) async {
    final ids = await DB.catEchoFor(cat.id!);
    final out = <Widget>[];
    for (var i = 0; i < ids.length; i++) {
      final cid = ids[i];
      final raw = await DB.chunkText(cid);
      final body = stripVoiceTag(raw);
      out.add(Card(child: Padding(padding: const EdgeInsets.all(10), child: Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('第 ${i + 1} 位${i == 0 ? '（最重磅，弹窗先看这句）' : ''}',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Util.purple(context))),
        const SizedBox(height: 4),
        Text(body.isEmpty ? raw : body, style: const TextStyle(fontSize: 13, height: 1.45)),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          IconButton(visualDensity: VisualDensity.compact, icon: const Icon(Icons.arrow_upward, size: 18),
              onPressed: i == 0 ? null : () async {
                ids[i] = ids[i - 1]; ids[i - 1] = cid;
                await DB.reorderCatEcho(cat.id!, ids); refresh();
              }),
          IconButton(visualDensity: VisualDensity.compact, icon: const Icon(Icons.arrow_downward, size: 18),
              onPressed: i >= ids.length - 1 ? null : () async {
                ids[i] = ids[i + 1]; ids[i + 1] = cid;
                await DB.reorderCatEcho(cat.id!, ids); refresh();
              }),
          TextButton(onPressed: () async {
            await DB.unbindCatEcho(cat.id!, cid); refresh();
          }, child: Text('移除', style: TextStyle(color: Util.red(context), fontSize: 12))),
        ]),
      ]))));
    }
    return out;
  }
  if (!context.mounted) return;
  await showModalBottomSheet(context: context, isScrollControlled: true, builder: (bctx) => StatefulBuilder(
    builder: (ctx, setSb) {
      void refresh() => setSb(() {});
      return SafeArea(child: SizedBox(height: 540, child: Column(children: [
        Padding(padding: const EdgeInsets.fromLTRB(14, 12, 6, 4), child: Row(children: [
          Expanded(child: Text('「${cat.name}」回响原话（最多前 6 位生效）', style: Theme.of(ctx).textTheme.titleSmall)),
          IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(bctx)),
        ])),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 14), child: Text(
          '第 1 位最重要放最前。到点提醒按顺位依次展示；想只绑某一条任务，可在任务详情里「绑定笔记原话」。',
          style: TextStyle(fontSize: 11, color: Util.ink2(ctx), height: 1.4))),
        Expanded(child: FutureBuilder<List<Widget>>(
          future: buildRows(refresh),
          builder: (_, snap) => snap.data == null
              ? const Center(child: CircularProgressIndicator())
              : ListView(padding: const EdgeInsets.all(12), children: [
                  ...snap.data!,
                  if (snap.data!.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('还没绑原话，点下方按钮搜笔记加进来'))),
                ]))),
        Padding(padding: const EdgeInsets.all(10), child: SizedBox(width: double.infinity, child: FilledButton.tonalIcon(
          icon: const Icon(Icons.add, size: 18), label: const Text('从笔记库找一句加进来'),
          onPressed: () async {
            final q = await Util.askText(context, '输入问题或关键词，从笔记库找原话');
            if (q == null || q.trim().isEmpty) return;
            final hits = await searchNotes(q.trim(), top: 6);
            if (!ctx.mounted) return;
            final sel = await showModalBottomSheet<int>(context: ctx, builder: (c2) => SafeArea(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                for (final h in hits) ListTile(dense: true, title: Text(stripVoiceTag(h.text), maxLines: 2, overflow: TextOverflow.ellipsis),
                    onTap: () => Navigator.pop(c2, h.chunkId)),
                if (hits.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('没找到贴近的段落')),
              ])));
            if (sel != null) { await DB.bindCatEcho(cat.id!, sel, -1); refresh(); }
          },
        ))),
      ])));
    }));
}
