// dialogs.dart —— 快速录入弹层（打字/语音/AI拆句）、任务详情、语音选文件
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'data.dart';
import 'nlp.dart';
import 'notes.dart';
import 'notif.dart';
import 'ai.dart';
import 'util.dart';
import 'p2_pages.dart';

// ---- 快速录入弹层 ----
Future<void> openQuickAdd(BuildContext context, VoidCallback onChanged, {int? initialCatId}) =>
    showModalBottomSheet(context: context, isScrollControlled: true, builder: (_) =>
        _QuickAddSheet(onChanged: onChanged, initialCatId: initialCatId));

class _QuickAddSheet extends StatefulWidget {
  final VoidCallback onChanged;
  final int? initialCatId;
  const _QuickAddSheet({required this.onChanged, this.initialCatId});
  @override
  State<_QuickAddSheet> createState() => _QuickAddSheetState();
}

class _QuickAddSheetState extends State<_QuickAddSheet> {
  final ctrl = TextEditingController();
  final stt = SpeechToText();
  bool listening = false;
  List<Map<String, String>> aiDrafts = [];
  bool aiBusy = false;
  bool saving = false; // 保存中：按钮转圈并禁止重复点击，避免重复录入
  ParsedInput? parsed;
  List<Cat> cats = [];
  int selCat = 0;
  int alertMode = 0; // 0 跟随分类 1 仅振动 2 响铃+振动
  int leadMin = 0; // 提前提醒分钟数，0 不提前
  String? _voiceTag; // 录好的原声标记 [hxvoice:path|sec]
  final _voiceBoxKey = GlobalKey<TaskVoiceRecorderBoxState>();

  @override
  void initState() {
    super.initState();
    selCat = widget.initialCatId ?? 0;
    _loadCats();
  }
  Future<void> _loadCats() async {
    cats = await DB.cats();
    // 不自动改派到第一个分类！只有外部明确传入 initialCatId 才用该分类，否则保持 0（未分类）
    if (mounted) setState(() {});
  }

  void _refreshParse() => setState(() => parsed = parseQuick(ctrl.text));

  Future<void> _mic() async {
    if (!Platform.isAndroid) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('电脑版请直接打字录入（支持 #标签 自动识别）')));
      return;
    }
    if (listening) {
      await stt.stop();
      setState(() => listening = false);
      return;
    }
    final ok = await stt.initialize();
    if (!ok) {
      if (mounted) ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('语音识别不可用，请检查麦克风权限')));
      return;
    }
    setState(() => listening = true);
    await stt.listen(localeId: 'zh_CN', onResult: (r) {
      ctrl.text = r.recognizedWords;
      _refreshParse();
      if (r.finalResult && mounted) setState(() => listening = false);
    });
  }

  Future<void> _aiSplit() async {
    final text = ctrl.text.trim();
    if (text.isEmpty) return;
    setState(() => aiBusy = true);
    try {
      final drafts = await aiSplit(text);
      setState(() => aiDrafts = drafts);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('AI 拆句失败：$e')));
    }
    if (mounted) setState(() => aiBusy = false);
  }

  Future<void> _save() async {
    if (saving) return;
    setState(() => saving = true);
    try {
      // 若正在录音，先自动完成录音并拿到语音标记
      final vTag = await _voiceBoxKey.currentState?.ensureStopped() ?? _voiceTag;
      if (mounted) setState(() => _voiceTag = vTag);
      final newCat = selCat;
      if (aiDrafts.isNotEmpty) {
        // 保存 AI 拆句草稿（若有语音原声，附到第一条任务上；时间段仍是一条任务、首尾各提醒一次）
        for (var i = 0; i < aiDrafts.length; i++) {
          final d = aiDrafts[i];
          final p = parseQuick('${d['title']} ${d['dueHint']} ${d['priority']}');
          await DB.addTask(Task(title: p.title, catId: newCat,
              priority: p.priority == 1 ? 1 : p.priority, dueMs: p.due?.millisecondsSinceEpoch,
              endMs: p.isRange ? p.dueEnd!.millisecondsSinceEpoch : null,
              repeat: p.repeat, alertMode: alertMode, leadMin: leadMin,
              note: (i == 0 && vTag != null) ? vTag : ''));
        }
      } else {
        final tagMatches = RegExp(r'#([^\s#]+)').allMatches(ctrl.text).map((m) => m.group(1)!).toList();
        final cleanInput = ctrl.text.replaceAll(RegExp(r'#[^\s#]+'), '').trim();
        final p = parseQuick(cleanInput);
        final txtTitle = p.title.trim();
        if (txtTitle.isEmpty && vTag == null) {
          setState(() => saving = false);
          ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('先写点什么或录一段语音，再点保存')));
          return;
        }
        final title = txtTitle.isNotEmpty ? txtTitle : '🎙 语音提醒';
        // 时间段（如「上午11:00到下午4:00睡觉」）只存一条任务：dueMs=开始、endMs=结束，到开始/结束各提醒一次；单点时间 endMs 为空
        final noteText = vTag != null
            ? (cleanInput.isNotEmpty ? '$vTag\n$cleanInput' : vTag)
            : '';
        await DB.addTask(Task(
          title: title, catId: newCat, priority: p.priority,
          dueMs: p.due?.millisecondsSinceEpoch,
          endMs: p.isRange ? p.dueEnd!.millisecondsSinceEpoch : null,
          repeat: p.repeat,
          alertMode: alertMode, leadMin: leadMin, tags: tagMatches,
          note: noteText,
        ));
      }
      widget.onChanged(); // 先通知首页刷新（此刻已写库）
      if (!mounted) return;
      Navigator.pop(context); // 关掉弹层，首页立刻出现新任务
    } catch (e) {
      if (mounted) {
        setState(() => saving = false);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存失败：$e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom),
        child: SingleChildScrollView(padding: const EdgeInsets.all(16), child: Column(
          mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(child: TextField(
                controller: ctrl, autofocus: true, maxLines: 3, minLines: 1,
                onChanged: (_) => _refreshParse(),
                decoration: const InputDecoration(
                    hintText: '一句话记事：明早9点交周报 / 上午11点到下午4点睡觉（时间段自动两次提醒）', border: OutlineInputBorder()),
              )),
              const SizedBox(width: 8),
              CircleAvatar(radius: 22, backgroundColor:
                  listening ? Util.red(context) : Util.purple(context),
                child: IconButton(icon: Icon(listening ? Icons.stop : Icons.mic, color: Colors.white),
                    onPressed: _mic)),
            ]),
            if (parsed != null && parsed!.chips.isNotEmpty)
              Padding(padding: const EdgeInsets.only(top: 8), child: Wrap(spacing: 6, children: [
                for (final c in parsed!.chips) Chip(label: Text(c, style: const TextStyle(fontSize: 11)),
                    visualDensity: VisualDensity.compact),
              ])),
            const SizedBox(height: 10),
            TaskVoiceRecorderBox(
              key: _voiceBoxKey,
              initialTag: _voiceTag,
              onChanged: (t) => setState(() => _voiceTag = t),
            ),
            const SizedBox(height: 8),
            // 分类选择：让用户明确知道这条会存进哪个分类
            Row(children: [
              Text('分类：', style: TextStyle(fontSize: 12, color: Util.ink2(context))),
              const SizedBox(width: 6),
              Expanded(child: Wrap(spacing: 6, runSpacing: 4, children: [
                ChoiceChip(
                  label: const Text('未分类', style: TextStyle(fontSize: 11)),
                  selected: selCat == 0,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => setState(() => selCat = 0),
                ),
                for (final c in cats)
                  ChoiceChip(
                    label: Text(c.name, style: const TextStyle(fontSize: 11)),
                    selected: selCat == c.id,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() => selCat = c.id!),
                  ),
              ])),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              Text('提醒：', style: TextStyle(fontSize: 12, color: Util.ink2(context))),
              const SizedBox(width: 6),
              Expanded(child: Wrap(spacing: 6, runSpacing: 4, children: [
                for (final e in const [(0, '跟随分类'), (2, '响铃+振动'), (1, '仅振动')])
                  ChoiceChip(
                    label: Text(e.$2, style: const TextStyle(fontSize: 11)),
                    selected: alertMode == e.$1,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() => alertMode = e.$1),
                  ),
              ])),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              Text('提前：', style: TextStyle(fontSize: 12, color: Util.ink2(context))),
              const SizedBox(width: 6),
              Expanded(child: Wrap(spacing: 6, runSpacing: 4, children: [
                for (final e in const [(0, '不提前'), (5, '提前5分'), (15, '提前15分'), (60, '提前1小时')])
                  ChoiceChip(
                    label: Text(e.$2, style: const TextStyle(fontSize: 11)),
                    selected: leadMin == e.$1,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() => leadMin = e.$1),
                  ),
              ])),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: FilledButton.icon(
                  icon: aiBusy ? const SizedBox(width: 16, height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.auto_awesome, size: 18),
                  label: const Text('AI 拆句'), onPressed: aiBusy ? null : _aiSplit)),
              const SizedBox(width: 8),
              Expanded(child: FilledButton.icon(
                  icon: saving
                      ? const SizedBox(width: 16, height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.check, size: 18),
                  label: Text(saving ? '保存中…' : '保存'),
                  onPressed: saving ? null : _save)),
            ]),
            if (aiDrafts.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('AI 拆句草稿（确认无误后点保存）',
                  style: TextStyle(fontSize: 12, color: Util.ink2(context))),
              for (final d in aiDrafts) ListTile(dense: true,
                leading: const Icon(Icons.task_alt, size: 18),
                title: Text(d['title'] ?? ''),
                subtitle: Text('时间：${d['dueHint']!.isEmpty ? '未识别' : d['dueHint']} · ${d['priority']}',
                    style: const TextStyle(fontSize: 11)),
                trailing: IconButton(icon: const Icon(Icons.close, size: 16),
                    onPressed: () => setState(() => aiDrafts.remove(d))),
              ),
            ],
          ])));
  }
}

// ---- 任务详情 ----
Future<void> showTaskDetail(BuildContext context, Task t, VoidCallback onChanged) async {
  final changed = await showModalBottomSheet<bool>(
      context: context, isScrollControlled: true,
      builder: (_) => _TaskDetailSheet(task: t));
  if (changed == true) {
    await rescheduleAll();
    onChanged();
  }
}

class _TaskDetailSheet extends StatefulWidget {
  final Task task;
  const _TaskDetailSheet({required this.task});
  @override
  State<_TaskDetailSheet> createState() => _TaskDetailSheetState();
}

class _TaskDetailSheetState extends State<_TaskDetailSheet> {
  late Task t = widget.task;
  late final TextEditingController titleCtrl;
  late final TextEditingController noteCtrl;
  late final TextEditingController tagsCtrl;
  String? _voiceTag;
  final _detailVoiceKey = GlobalKey<TaskVoiceRecorderBoxState>();
  List<Cat> cats = [];
  List<int> pinned = [];
  String? echoLabel;
  int? _origDueMs;
  int? _origEndMs;
  bool _titleSynced = false;
  String _syncNote = '';

  // 改标题时识别标题里的时间（单点 / 时间段），同步下面的提醒时间
  void _onTitleChanged(String text) {
    final p = parseQuick(text);
    if (p.due == null) {
      // 标题里没有写时间：保持原来的提醒不变（若之前是标题同步出来的，还原回进入时的提醒）
      setState(() {
        if (_titleSynced) {
          t.dueMs = _origDueMs;
          t.endMs = _origEndMs;
          _titleSynced = false;
        }
        _syncNote = '';
      });
      return;
    }
    final nd = p.due!.millisecondsSinceEpoch;
    final ne = p.isRange ? p.dueEnd!.millisecondsSinceEpoch : null;
    if (nd == t.dueMs && ne == t.endMs) {
      if (_syncNote.isNotEmpty) setState(() => _syncNote = '');
      return;
    }
    setState(() {
      t.dueMs = nd;
      t.endMs = ne;
      _titleSynced = true;
      _syncNote = p.isRange
          ? '已按标题同步为时间段 ${p.rangeLabel}（开始、结束各提醒一次）'
          : '已按标题同步提醒：${Util.fmtDue(t.due)}';
    });
  }

  @override
  void initState() {
    super.initState();
    _origDueMs = widget.task.dueMs;
    _origEndMs = widget.task.endMs;
    titleCtrl = TextEditingController(text: widget.task.title);
    tagsCtrl = TextEditingController(text: widget.task.tags.join(', '));
    final rawNote = widget.task.note;
    final vm = RegExp(r'\[hxvoice:[^\]|]+\|\d+\]').firstMatch(rawNote);
    if (vm != null) {
      _voiceTag = vm.group(0);
      noteCtrl = TextEditingController(text: rawNote.replaceFirst(vm.group(0)!, '').trim());
    } else {
      noteCtrl = TextEditingController(text: rawNote);
    }
    _load();
  }
  Future<void> _load() async {
    cats = await DB.cats();
    pinned = t.id == null ? [] : await DB.pinnedFor(t.id!);
    setState(() {});
  }
  Future<void> _pickDue() async {
    final date = await showDatePicker(context: context, firstDate: DateTime(2020),
        lastDate: DateTime(2100), initialDate: t.due ?? DateTime.now());
    if (date == null) return;
    final time = await showTimePicker(context: context,
        initialTime: TimeOfDay.fromDateTime(t.due ?? DateTime.now()));
    final tt = time ?? const TimeOfDay(hour: 9, minute: 0);
    final oldDue = t.due; final oldEnd = t.end;
    final newDue = DateTime(date.year, date.month, date.day, tt.hour, tt.minute);
    setState(() {
      _titleSynced = false; // 手动选过时间后，以手动选的为准，直到标题再次改动
      _syncNote = '';
      t.dueMs = newDue.millisecondsSinceEpoch;
      // 时间段任务改时间时保持原来的时长
      if (oldEnd != null && oldDue != null && oldEnd.isAfter(oldDue)) {
        t.endMs = newDue.add(oldEnd.difference(oldDue)).millisecondsSinceEpoch;
      } else {
        t.endMs = null;
      }
    });
  }
  Future<void> _bindEcho() async {
    final q = await Util.askText(context, '输入问题或关键词，从笔记库找这段话');
    if (q == null || q.trim().isEmpty) return;
    final hits = await searchNotes(q.trim(), top: 5);
    if (!mounted) return;
    final sel = await showModalBottomSheet<int>(context: context, builder: (_) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Padding(padding: EdgeInsets.all(8), child: Text('点选「就这段」绑定到本任务')),
        for (final h in hits) ListTile(dense: true,
            title: Text(h.text, maxLines: 2, overflow: TextOverflow.ellipsis),
            subtitle: Text(h.source, style: const TextStyle(fontSize: 11)),
            onTap: () => Navigator.pop(context, h.chunkId)),
        if (hits.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('没找到贴近的段落')),
      ])));
    if (sel != null && t.id != null) {
      await DB.pinChunk(t.id!, sel, pinned.length);
      await _load();
    }
  }
  Future<void> _save() async {
    final vTag = await _detailVoiceKey.currentState?.ensureStopped() ?? _voiceTag;
    t.title = titleCtrl.text.trim().isEmpty ? (vTag != null ? '🎙 语音提醒' : t.title) : titleCtrl.text.trim();
    t.note = vTag != null ? ('$vTag\n${noteCtrl.text.trim()}') : noteCtrl.text;
    t.tags = tagsCtrl.text.split(RegExp(r'[,，、\s]+')).map((e) => e.trim().replaceFirst('#', '')).where((e) => e.isNotEmpty).toSet().toList();
    try {
      await DB.updateTask(t);
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('保存失败：$e')));
      }
    }
  }
  Widget _colorDot(BuildContext context, int idx) {
    final sel = t.color == idx;
    final col = idx == 0
        ? Theme.of(context).colorScheme.surfaceContainerHighest
        : Util.taskColor(context, idx);
    return Padding(padding: const EdgeInsets.only(right: 10), child: GestureDetector(
      onTap: () => setState(() => t.color = idx),
      child: Container(
        width: 30, height: 30,
        decoration: BoxDecoration(
          shape: BoxShape.circle, color: col,
          border: Border.all(
              color: sel ? Util.purple(context) : Colors.transparent, width: 2.5),
        ),
        child: idx == 0
            ? Icon(Icons.block, size: 14, color: Util.ink2(context))
            : (sel ? const Icon(Icons.check, size: 16, color: Colors.white) : null),
      ),
    ));
  }
  @override
  Widget build(BuildContext context) {
    return Padding(padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: SingleChildScrollView(padding: const EdgeInsets.all(16), child: Column(
          mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            TextField(controller: titleCtrl, style: const TextStyle(fontSize: 16),
                onChanged: _onTitleChanged,
                decoration: const InputDecoration(labelText: '标题')),
            Padding(padding: const EdgeInsets.only(top: 8),
              child: TaskVoiceRecorderBox(
                key: _detailVoiceKey,
                initialTag: _voiceTag,
                label: _voiceTag != null ? '重录语音备注' : '给这条待办录一段语音备注',
                onChanged: (t) => setState(() => _voiceTag = t),
              ),
            ),
            TextField(controller: noteCtrl, maxLines: 3, minLines: 1,
                decoration: const InputDecoration(labelText: '备注')),
            const SizedBox(height: 10),
            Text('任务颜色（在列表左侧显示色条）',
                style: TextStyle(fontSize: 12, color: Util.ink2(context))),
            const SizedBox(height: 6),
            Row(children: [
              for (var i = 0; i <= Util.taskPalette.length; i++) _colorDot(context, i),
            ]),
            const SizedBox(height: 10),
            Wrap(spacing: 8, children: [
              // 分类
              DropdownButton<int>(
                value: cats.any((c) => c.id == t.catId) ? t.catId : null,
                hint: const Text('分类'),
                items: [for (final c in cats) DropdownMenuItem(value: c.id, child: Text(c.name))],
                onChanged: (v) => setState(() { if (v != null) t.catId = v; }),
              ),
              // 优先级
              SegmentedButton<int>(
                segments: const [ButtonSegment(value: 0, label: Text('低')),
                    ButtonSegment(value: 1, label: Text('中')),
                    ButtonSegment(value: 2, label: Text('高'))],
                selected: {t.priority},
                onSelectionChanged: (s) => setState(() => t.priority = s.first),
              ),
              // 重复
              DropdownButton<String>(
                value: t.repeat,
                items: const [
                  DropdownMenuItem(value: 'none', child: Text('不重复')),
                  DropdownMenuItem(value: 'daily', child: Text('每天')),
                  DropdownMenuItem(value: 'weekly', child: Text('每周')),
                  DropdownMenuItem(value: 'monthly', child: Text('每月')),
                ],
                onChanged: (v) => setState(() { if (v != null) t.repeat = v; }),
              ),
            ]),
            const SizedBox(height: 8),
            TextField(controller: tagsCtrl,
                decoration: const InputDecoration(
                    labelText: '多标签（用逗号或空格分隔，如：工作, 重要）',
                    isDense: true, border: OutlineInputBorder())),
            const SizedBox(height: 10),
            Text('四象限归属', style: TextStyle(fontSize: 12, color: Util.ink2(context))),
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 4, children: [
              for (final e in const [(0, '自动判定'), (1, 'Ⅰ 重要紧急'), (2, 'Ⅱ 重要不紧急'), (3, 'Ⅲ 紧急不重要'), (4, 'Ⅳ 不重要不紧急')])
                ChoiceChip(label: Text(e.$2, style: const TextStyle(fontSize: 11)),
                    selected: t.quadrant == e.$1, visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() => t.quadrant = e.$1)),
            ]),
            if (t.id != null && !t.done)
              Padding(padding: const EdgeInsets.only(top: 10), child: OutlinedButton.icon(
                icon: const Icon(Icons.timer_outlined, size: 18),
                label: const Text('开始番茄专注这条任务'),
                onPressed: () async {
                  t.title = titleCtrl.text.trim().isEmpty ? t.title : titleCtrl.text.trim();
                  t.tags = tagsCtrl.text.split(RegExp(r'[,，、\s]+')).map((e) => e.trim().replaceFirst('#', '')).where((e) => e.isNotEmpty).toSet().toList();
                  try { await DB.updateTask(t, log: false); } catch (_) {}
                  if (!context.mounted) return;
                  Navigator.pop(context, true);
                  Navigator.push(context, MaterialPageRoute(builder: (_) => PomodoroPage(initialTask: t)));
                },
              )),
            const SizedBox(height: 8),
            Row(children: [
              Icon(Icons.schedule, size: 18, color: Util.purple(context)),
              TextButton(onPressed: _pickDue, child: Text(
                  t.due == null ? '设置提醒时间' : '提醒：${Util.fmtDueRange(t.due, t.end)}')),
              if (t.due != null) IconButton(icon: const Icon(Icons.clear, size: 16),
                  onPressed: () => setState(() { t.dueMs = null; t.endMs = null; _titleSynced = false; _syncNote = ''; })),
            ]),
            if (_syncNote.isNotEmpty)
              Padding(padding: const EdgeInsets.only(left: 4, bottom: 4),
                child: Text(_syncNote, style: TextStyle(fontSize: 12, color: Util.purple(context), fontWeight: FontWeight.w600))),
            // 提醒方式（任务级）
            const SizedBox(height: 4),
            Text('提醒方式', style: TextStyle(fontSize: 12, color: Util.ink2(context))),
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final e in const [(0, '跟随分类'), (2, '响铃+振动'), (1, '仅振动'), (3, '静音')])
                ChoiceChip(
                  label: Text(e.$2, style: const TextStyle(fontSize: 11)),
                  selected: t.alertMode == e.$1,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => setState(() => t.alertMode = e.$1),
                ),
            ]),
            Row(children: [
              Icon(Icons.music_note, size: 18, color: Util.purple(context)),
              Expanded(child: Text(
                (t.taskSound != null && t.taskSound!.isNotEmpty)
                    ? '自定义音乐：${t.taskSound!.split('/').last}'
                    : '自定义音乐：未设置（用分类/系统音）',
                style: const TextStyle(fontSize: 12), overflow: TextOverflow.ellipsis)),
              if (t.taskSound != null && t.taskSound!.isNotEmpty)
                IconButton(icon: const Icon(Icons.close, size: 16),
                    onPressed: () => setState(() => t.taskSound = null)),
              TextButton(onPressed: () async {
                final p = await pickAudioPath();
                if (p != null) {
                  final stashed = await stashAudio(p);
                  setState(() {
                    t.taskSound = stashed ?? p;
                    if (t.alertMode == 1 || t.alertMode == 3) t.alertMode = 2;
                  });
                }
              }, child: const Text('选音乐')),
            ]),
            // 震动节奏与持续（任务级覆盖）
            const Divider(height: 18),
            Text('震动节奏与持续（默认跟随全局设置）', style: TextStyle(fontSize: 12, color: Util.ink2(context))),
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final e in const [(0, '跟随全局'), (1, '轻点一下'), (2, '标准强提醒'), (3, '急促连震'), (4, '持久强震'), (5, '自定义')])
                ChoiceChip(
                  label: Text(e.$2, style: const TextStyle(fontSize: 11)),
                  selected: t.vibProfile == e.$1,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => setState(() => t.vibProfile = e.$1),
                ),
            ]),
            if (t.vibProfile == 5) ...[
              const SizedBox(height: 6),
              Wrap(spacing: 6, runSpacing: 6, children: [
                DropdownButton<int>(
                  value: t.vibOnMs > 0 ? t.vibOnMs : 1000,
                  items: const [300, 500, 1000, 1500, 2000]
                      .map((v) => DropdownMenuItem(value: v, child: Text('震${(v/1000).toStringAsFixed(v%1000==0?0:1)}秒', style: const TextStyle(fontSize: 11)))).toList(),
                  onChanged: (v) => setState(() => t.vibOnMs = v ?? 1000),
                ),
                DropdownButton<int>(
                  value: t.vibOffMs >= 0 ? t.vibOffMs : 500,
                  items: const [200, 500, 1000]
                      .map((v) => DropdownMenuItem(value: v, child: Text('停${(v/1000).toStringAsFixed(v%1000==0?0:1)}秒', style: const TextStyle(fontSize: 11)))).toList(),
                  onChanged: (v) => setState(() => t.vibOffMs = v ?? 500),
                ),
                DropdownButton<int>(
                  value: t.vibDurSec >= 0 ? t.vibDurSec : 60,
                  items: const [(0, '只震一下'), (15, '持续15秒'), (30, '持续30秒'), (60, '持续1分'), (180, '持续3分')]
                      .map((x) => DropdownMenuItem(value: x.$1, child: Text(x.$2, style: const TextStyle(fontSize: 11)))).toList(),
                  onChanged: (v) => setState(() => t.vibDurSec = v ?? 60),
                ),
                OutlinedButton(onPressed: () => previewVibrate(
                    t.vibOnMs > 0 ? t.vibOnMs : 1000,
                    t.vibOffMs >= 0 ? t.vibOffMs : 500, 3),
                    child: const Text('试震3秒', style: TextStyle(fontSize: 11))),
              ]),
            ],
            // 提前提醒（任务级）
            const SizedBox(height: 8),
            Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text('提前提醒：', style: TextStyle(fontSize: 12, color: Util.ink2(context))),
              for (final e in const [(0, '不提前'), (5, '提前5分'), (15, '提前15分'), (60, '提前1小时')])
                ChoiceChip(
                  label: Text(e.$2, style: const TextStyle(fontSize: 11)),
                  selected: t.leadMin == e.$1,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => setState(() => t.leadMin = e.$1),
                ),
            ]),
            // 子任务
            Text('子任务', style: TextStyle(fontSize: 12, color: Util.ink2(context))),
            for (var i = 0; i < t.subs.length; i++) ListTile(dense: true,
              leading: Checkbox(value: t.subs[i].done,
                  onChanged: (v) => setState(() => t.subs[i].done = v ?? false)),
              title: Text(t.subs[i].text),
              trailing: IconButton(icon: const Icon(Icons.close, size: 16),
                  onPressed: () => setState(() => t.subs.removeAt(i))),
            ),
            TextButton.icon(icon: const Icon(Icons.add, size: 16), label: const Text('添加子任务'),
                onPressed: () async {
                  final s = await Util.askText(context, '子任务内容');
                  if (s != null && s.trim().isNotEmpty) setState(() => t.subs.add(SubItem(s.trim())));
                }),
            // 回响绑定
            const Divider(height: 20),
            Text('回响绑定（1~6 顺位：第 1 句最重磅先看，越靠前越重要）',
                style: TextStyle(fontSize: 12, color: Util.ink2(context))),
            for (var pi = 0; pi < pinned.length; pi++)
              FutureBuilder<String>(
                future: DB.chunkText(pinned[pi]),
                builder: (context, snap) {
                  final cid = pinned[pi];
                  return ListTile(
                    dense: true,
                    leading: CircleAvatar(radius: 11, backgroundColor: pi == 0 ? Util.purple(context) : Util.ink2(context),
                        child: Text('${pi + 1}', style: const TextStyle(fontSize: 10, color: Colors.white))),
                    title: Text(snap.data ?? '', maxLines: 2, overflow: TextOverflow.ellipsis),
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton(visualDensity: VisualDensity.compact, icon: const Icon(Icons.arrow_upward, size: 17),
                          onPressed: pi == 0 ? null : () async {
                            final np = List<int>.of(pinned);
                            final tmp = np[pi - 1]; np[pi - 1] = np[pi]; np[pi] = tmp;
                            await DB.reorderPins(t.id!, np); _load();
                          }),
                      IconButton(visualDensity: VisualDensity.compact, icon: const Icon(Icons.arrow_downward, size: 17),
                          onPressed: pi >= pinned.length - 1 ? null : () async {
                            final np = List<int>.of(pinned);
                            final tmp = np[pi]; np[pi] = np[pi + 1]; np[pi + 1] = tmp;
                            await DB.reorderPins(t.id!, np); _load();
                          }),
                      IconButton(visualDensity: VisualDensity.compact, icon: const Icon(Icons.close, size: 16),
                          onPressed: () async { await DB.unpinChunk(t.id!, cid); _load(); }),
                    ]),
                  );
                },
              ),
            TextButton.icon(icon: const Icon(Icons.link, size: 16),
                label: const Text('绑定笔记原话'), onPressed: _bindEcho),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: OutlinedButton(
                  style: OutlinedButton.styleFrom(foregroundColor: Util.red(context)),
                  onPressed: () async {
                    await DB.softDelTask(t.id!); Navigator.pop(context, true);
                  }, child: const Text('删除'))),
              const SizedBox(width: 8),
              Expanded(child: FilledButton(onPressed: _save, child: const Text('保存'))),
            ]),
          ])));
  }
}

// ---- 选本地音频（提醒音） ----
Future<String?> pickAudioPath() async {
  final res = await FilePicker.platform.pickFiles(
      type: FileType.audio, withData: false);
  return res?.files.single.path;
}
