// p2_pages.dart —— P2 全功能页（四象限/番茄钟/每周回顾/习惯打卡/固定模板/每日经典英文/一键听）+ P0 全局搜索筛选
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as m;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'widget_quote.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:file_picker/file_picker.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:path_provider/path_provider.dart';
import 'data.dart';
import 'util.dart';
import 'notif.dart';
import 'quotes_lib.dart';
import 'flash.dart';

const List<String> kQuadNames = ['', 'Ⅰ 重要且紧急', 'Ⅱ 重要不紧急', 'Ⅲ 紧急不重要', 'Ⅳ 不重要不紧急'];
const List<Color> kQuadColors = [Colors.grey, Color(0xFFA63A50), Color(0xFF4C7A5A), Color(0xFFD9A441), Color(0xFF2F6F8F)];

String dayKeyOf(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

// ======================= P0 欠账：任务全局搜索与筛选 =======================
class TaskSearchPage extends StatefulWidget {
  final VoidCallback onChanged;
  const TaskSearchPage({super.key, required this.onChanged});
  @override
  State<TaskSearchPage> createState() => _TaskSearchPageState();
}

class _TaskSearchPageState extends State<TaskSearchPage> {
  final ctrl = TextEditingController();
  List<Task> all = [];
  List<Cat> cats = [];
  int priFilter = -1; // -1 全部 0/1/2
  int statusFilter = 0; // 0 未完成 1 已完成 2 全部
  int catFilter = -2; // -2 全部
  String tagFilter = '';
  bool loaded = false;

  @override
  void initState() { super.initState(); _load(); }
  @override
  void dispose() { ctrl.dispose(); super.dispose(); }

  Future<void> _load() async {
    all = await DB.tasks();
    cats = await DB.cats();
    if (mounted) setState(() => loaded = true);
  }

  String catName(int id) {
    if (id == 0) return '未分类';
    for (final c in cats) { if (c.id == id) return c.name; }
    return '未分类';
  }

  @override
  Widget build(BuildContext context) {
    final kw = ctrl.text.trim().toLowerCase();
    final allTags = <String>{for (final t in all) ...t.tags}.toList()..sort();
    final list = all.where((t) {
      if (statusFilter == 0 && t.done) return false;
      if (statusFilter == 1 && !t.done) return false;
      if (priFilter >= 0 && t.priority != priFilter) return false;
      if (catFilter != -2 && t.catId != catFilter) return false;
      if (tagFilter.isNotEmpty && !t.tags.contains(tagFilter)) return false;
      if (kw.isNotEmpty) {
        final hay = '${t.title} ${stripVoiceTag(t.note)} ${t.tags.join(' ')}'.toLowerCase();
        if (!hay.contains(kw)) return false;
      }
      return true;
    }).toList();

    return Scaffold(
      appBar: AppBar(title: const Text('全局搜索与筛选')),
      body: Column(children: [
        Padding(padding: const EdgeInsets.fromLTRB(14, 10, 14, 6), child: TextField(
          controller: ctrl, onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            hintText: '搜索所有任务（标题 / 备注 / 标签）…',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: ctrl.text.isEmpty ? null : IconButton(
                icon: const Icon(Icons.clear), onPressed: () { ctrl.clear(); setState(() {}); }),
            border: const OutlineInputBorder(), isDense: true),
        )),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 14), child: Wrap(
          spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            const Text('状态', style: TextStyle(fontSize: 11)),
            for (final e in const [(0, '未完成'), (1, '已完成'), (2, '全部状态')])
              ChoiceChip(label: Text(e.$2, style: const TextStyle(fontSize: 11)), selected: statusFilter == e.$1,
                  visualDensity: VisualDensity.compact, onSelected: (_) => setState(() => statusFilter = e.$1)),
            const SizedBox(width: 6),
            const Text('优先级', style: TextStyle(fontSize: 11)),
            for (final e in const [(-1, '不限'), (2, '高'), (1, '中'), (0, '低')])
              ChoiceChip(label: Text(e.$2, style: const TextStyle(fontSize: 11)), selected: priFilter == e.$1,
                  visualDensity: VisualDensity.compact, onSelected: (_) => setState(() => priFilter = e.$1)),
          ],
        )),
        const SizedBox(height: 6),
        SizedBox(height: 34, child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 14), children: [
          Padding(padding: const EdgeInsets.only(right: 6), child: ChoiceChip(
              label: const Text('全部分类', style: TextStyle(fontSize: 11)), selected: catFilter == -2,
              visualDensity: VisualDensity.compact, onSelected: (_) => setState(() => catFilter = -2))),
          for (final c in cats) Padding(padding: const EdgeInsets.only(right: 6), child: ChoiceChip(
              label: Text(c.name, style: const TextStyle(fontSize: 11)), selected: catFilter == c.id,
              visualDensity: VisualDensity.compact, onSelected: (_) => setState(() => catFilter = c.id!))),
          if (allTags.isNotEmpty) Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: Text('标签：', style: TextStyle(fontSize: 11, color: Util.ink2(context)))),
          for (final tg in allTags) Padding(padding: const EdgeInsets.only(right: 6), child: ChoiceChip(
              label: Text('#$tg', style: const TextStyle(fontSize: 11)), selected: tagFilter == tg,
              visualDensity: VisualDensity.compact, onSelected: (_) => setState(() => tagFilter = tagFilter == tg ? '' : tg))),
        ])),
        const Divider(height: 14),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 14), child: Align(
          alignment: Alignment.centerLeft, child: Text('共找到 ${list.length} 条', style: TextStyle(fontSize: 12, color: Util.ink2(context))))),
        Expanded(child: !loaded ? const Center(child: CircularProgressIndicator()) : ListView(
          padding: const EdgeInsets.fromLTRB(14, 6, 14, 40),
          children: [
            for (final t in list) TaskCard(color: t.color, child: ListTile(
              leading: Checkbox(value: t.done, onChanged: (_) async {
                await DB.toggleDone(t); await rescheduleAll(); widget.onChanged(); _load();
              }, activeColor: Util.green(context)),
              title: Text(t.title, style: TextStyle(
                  color: t.done ? Util.ink2(context) : (t.priority == 2 ? Util.red(context) : Util.ink(context)),
                  decoration: t.done ? TextDecoration.lineThrough : null)),
              subtitle: Text([
                catName(t.catId),
                if (t.due != null) Util.fmtDue(t.due),
                if (t.tags.isNotEmpty) t.tags.map((e) => '#$e').join(' '),
              ].join(' · '), style: const TextStyle(fontSize: 12)),
              onTap: () => openDetail(context, t, () { widget.onChanged(); _load(); }),
            )),
            if (list.isEmpty) Padding(padding: const EdgeInsets.all(32),
                child: Center(child: Text('没有匹配的任务', style: TextStyle(color: Util.ink2(context))))),
          ],
        )),
      ]),
    );
  }
}

// ======================= P2：四象限 =======================
class QuadrantPage extends StatefulWidget {
  final VoidCallback onChanged;
  const QuadrantPage({super.key, required this.onChanged});
  @override
  State<QuadrantPage> createState() => _QuadrantPageState();
}

class _QuadrantPageState extends State<QuadrantPage> {
  List<Task> all = [];
  bool showDone = false;

  @override
  void initState() { super.initState(); _load(); }
  Future<void> _load() async {
    all = await DB.tasks();
    if (mounted) setState(() {});
  }

  Future<void> _addToQuad(int q) async {
    final txt = await Util.askText(context, '添加到 $kQuadNames[q]');
    if (txt == null || txt.trim().isEmpty) return;
    final p = txt.trim();
    await DB.addTask(Task(title: p, catId: 0, quadrant: q, priority: q == 1 ? 2 : 1));
    await rescheduleAll();
    widget.onChanged();
    _load();
  }

  Widget _quadBox(BuildContext context, int q, List<Task> items) {
    final col = kQuadColors[q];
    return Expanded(child: Card(
      margin: const EdgeInsets.all(4),
      elevation: 1,
      child: Column(children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(color: col.withOpacity(0.14),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(12))),
          child: Row(children: [
            Container(width: 4, height: 16, color: col), const SizedBox(width: 6),
            Expanded(child: Text(kQuadNames[q], style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: col))),
            IconButton(padding: EdgeInsets.zero, constraints: const BoxConstraints(),
                icon: const Icon(Icons.add_circle_outline, size: 20), tooltip: '添加到此象限',
                onPressed: () => _addToQuad(q)),
          ]),
        ),
        Expanded(child: items.isEmpty
            ? Center(child: Text(q == 1 ? '紧急重要先处理' : q == 2 ? '重要不紧急多投入' : q == 3 ? '能授权就授权' : '少做或不做',
                textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: Util.ink2(context))))
            : ListView.builder(
                padding: const EdgeInsets.all(4),
                itemCount: items.length,
                itemBuilder: (ctx, i) {
                  final t = items[i];
                  return Dismissible(
                    key: ValueKey('qd${q}_${t.id}'),
                    direction: DismissDirection.endToStart,
                    confirmDismiss: (_) async {
                      return await showDialog<bool>(context: context, builder: (dctx) => AlertDialog(
                        title: const Text('删除这个任务？'),
                        content: Text('「${t.title}」将移入回收站。'),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(dctx, false), child: const Text('取消')),
                          FilledButton(onPressed: () => Navigator.pop(dctx, true), child: const Text('删除')),
                        ]));
                    },
                    onDismissed: (_) async { await DB.softDelTask(t.id!); widget.onChanged(); _load(); },
                    child: ListTile(
                      dense: true, contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                      leading: Checkbox(value: t.done, onChanged: (_) async {
                        await DB.toggleDone(t); await rescheduleAll(); widget.onChanged(); _load();
                      }),
                      title: Text(t.title, maxLines: 2, overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12.5, color: t.priority == 2 ? Util.red(context) : Util.ink(context),
                              decoration: t.done ? TextDecoration.lineThrough : null)),
                      trailing: PopupMenuButton<int>(
                        iconSize: 18, padding: EdgeInsets.zero, tooltip: '移动象限',
                        child: Padding(padding: const EdgeInsets.all(4),
                            child: Icon(Icons.drive_file_move_outline, size: 16, color: Util.ink2(context))),
                        itemBuilder: (_) => [
                          for (var k = 1; k <= 4; k++) if (k != q)
                            PopupMenuItem(value: k, child: Text('移到 ${kQuadNames[k]}', style: const TextStyle(fontSize: 12))),
                        ],
                        onSelected: (target) async {
                          t.quadrant = target;
                          await DB.updateTask(t, log: false);
                          await DB.logHistory('移动象限', '「${t.title}」→ ${kQuadNames[target]}');
                          widget.onChanged(); _load();
                        },
                      ),
                      onTap: () => openDetail(context, t, () { widget.onChanged(); _load(); }),
                    ),
                  );
                },
              )),
      ]),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final lists = {for (var q = 1; q <= 4; q++) q: all.where((t) => (showDone || !t.done) && t.effectiveQuadrant() == q).toList()};
    return Scaffold(
      appBar: AppBar(title: const Text('四象限')), 
      body: SafeArea(child: Column(children: [
        Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2), child: Row(children: [
          Expanded(child: Text('规则：任务详情可手动指定象限；未指定时按优先级与 24 小时内到期自动判断。点行尾箭头可直接换象限。',
              style: TextStyle(fontSize: 10.5, color: Util.ink2(context)))),
          TextButton(onPressed: () => setState(() => showDone = !showDone),
              child: Text(showDone ? '隐藏已完成' : '显示已完成', style: const TextStyle(fontSize: 11))),
        ])),
        Expanded(child: Row(children: [
          _quadBox(context, 1, lists[1]!), _quadBox(context, 2, lists[2]!),
        ])),
        Expanded(child: Row(children: [
          _quadBox(context, 3, lists[3]!), _quadBox(context, 4, lists[4]!),
        ])),
      ])),
    );
  }
}

// ======================= P2：番茄钟 =======================
List<int> _buildBeepWavBytes() {
  const sr = 22050;
  final out = <int>[];
  void addStr(String s) { for (final c in s.codeUnits) out.add(c); }
  void add32(int v) { out.add(v & 255); out.add((v >> 8) & 255); out.add((v >> 16) & 255); out.add((v >> 24) & 255); }
  void add16(int v) { out.add(v & 255); out.add((v >> 8) & 255); }
  final pcm = <int>[];
  for (var b = 0; b < 3; b++) {
    final n = (sr * 0.22).toInt();
    for (var i = 0; i < n; i++) {
      final v = (m.sin(2 * m.pi * 880 * (i / sr)) * 12000).round().clamp(-32768, 32767);
      pcm.add(v < 0 ? v + 65536 : v);
    }
    for (var i = 0; i < (sr * 0.14).toInt(); i++) pcm.add(0);
  }
  final dataLen = pcm.length * 2;
  addStr('RIFF'); add32(36 + dataLen); addStr('WAVE'); addStr('fmt ');
  add32(16); add16(1); add16(1); add32(sr); add32(sr * 2); add16(2); add16(16);
  addStr('data'); add32(dataLen);
  for (final v in pcm) { out.add(v & 255); out.add((v >> 8) & 255); }
  return out;
}

class PomodoroPage extends StatefulWidget {
  final Task? initialTask;
  final VoidCallback? onChanged;
  const PomodoroPage({super.key, this.initialTask, this.onChanged});
  @override
  State<PomodoroPage> createState() => _PomodoroPageState();
}

class _PomodoroPageState extends State<PomodoroPage> {
  List<Task> tasks = [];
  int? selTaskId;
  int focusMin = 25;
  bool running = false;
  bool isBreak = false;
  int remainSec = 25 * 60;
  int totalSec = 25 * 60;
  Timer? timer;
  List<Map<String, Object?>> sessions = [];
  final AudioPlayer _beepPlayer = AudioPlayer();
  bool _soundReady = false;

  @override
  void initState() {
    super.initState();
    selTaskId = widget.initialTask?.id;
    _load();
  }

  Future<void> _load() async {
    tasks = (await DB.tasks()).where((t) => !t.done).toList();
    sessions = await DB.focusSessions(limit: 50);
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    timer?.cancel();
    _beepPlayer.dispose();
    super.dispose();
  }

  String get _timeStr {
    final mm = (remainSec ~/ 60).toString().padLeft(2, '0');
    final ss = (remainSec % 60).toString().padLeft(2, '0');
    return '$mm:$ss';
  }

  void _start({bool? asBreak, int? minutes}) {
    timer?.cancel();
    final b = asBreak ?? false;
    final dur = minutes ?? (b ? 5 : focusMin);
    setState(() {
      isBreak = b;
      totalSec = dur * 60;
      remainSec = totalSec;
      running = true;
    });
    final endMs = DateTime.now().millisecondsSinceEpoch + remainSec * 1000;
    timer = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (!mounted) return;
      final left = ((endMs - DateTime.now().millisecondsSinceEpoch) / 1000).ceil();
      if (left <= 0) {
        timer?.cancel();
        setState(() { running = false; remainSec = 0; });
        await _onFinished();
      } else {
        setState(() => remainSec = left);
      }
    });
  }

  Future<void> _onFinished() async {
    // 播放提示音（跨平台合成 WAV 铃声）+ 安卓震动/系统铃声兜底
    try {
      if (!_soundReady) {
        final dir = await getTemporaryDirectory();
        final f = File('${dir.path}/hx_beep.wav');
        await f.writeAsBytes(_buildBeepWavBytes(), flush: true);
        _soundReady = true;
      }
      await _beepPlayer.stop();
      await _beepPlayer.play(DeviceFileSource('${(await getTemporaryDirectory()).path}/hx_beep.wav'));
    } catch (_) {}
    if (!isBreak) {
      final t = _selectedTask();
      await DB.addFocusSession(selTaskId, t?.title ?? '自由专注', focusMin);
      await DB.logHistory('番茄钟完成', '专注 ${focusMin} 分钟${t != null ? '：${t.title}' : ''}');
      try { await startForegroundAlert(onMs: 600, offMs: 400, sound: true); } catch (_) {}
      Future.delayed(const Duration(seconds: 8), () { stopForegroundAlert(); });
    }
    if (!mounted) return;
    final todayCount = _todayStats()[0];
    final doBreak = await showDialog<String>(context: context, builder: (_) => AlertDialog(
      title: Text(isBreak ? '休息结束！' : '🍅 番茄完成（今日第 $todayCount 个）'),
      content: Text(isBreak ? '可以开始下一个番茄了。' : '已记录 ${focusMin} 分钟专注。接下来怎么安排？'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, 'none'), child: const Text('暂不休息')),
        if (!isBreak) TextButton(onPressed: () => Navigator.pop(context, 'long'), child: const Text('长休 15 分钟')),
        FilledButton(onPressed: () => Navigator.pop(context, 'short'), child: Text(isBreak ? '再来一个' : '休息 5 分钟')),
      ],
    ));
    await _load();
    if (!mounted) return;
    if (doBreak == 'short') _start(asBreak: !isBreak, minutes: isBreak ? focusMin : 5);
    else if (doBreak == 'long') _start(asBreak: true, minutes: 15);
    else {
      setState(() { isBreak = false; remainSec = focusMin * 60; totalSec = focusMin * 60; });
    }
  }

  Task? _selectedTask() {
    for (final t in tasks) { if (t.id == selTaskId) return t; }
    return null;
  }

  List<int> _todayStats() {
    final now = DateTime.now();
    final dayStart = DateTime(now.year, now.month, now.day).millisecondsSinceEpoch;
    var cnt = 0, mins = 0;
    for (final s in sessions) {
      final ts = (s['ts'] as num? ?? 0).toInt();
      if (ts >= dayStart) { cnt++; mins += (s['minutes'] as num? ?? 0).toInt(); }
    }
    return [cnt, mins];
  }

  @override
  Widget build(BuildContext context) {
    final st = _todayStats();
    final curTask = _selectedTask();
    final selVal = (selTaskId == null || tasks.any((t) => t.id == selTaskId)) ? selTaskId : null;
    return Scaffold(
      appBar: AppBar(title: const Text('番茄钟 · 专注')),
      body: ListView(padding: const EdgeInsets.all(18), children: [
        Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(children: [
          if (!isBreak) DropdownButtonFormField<int?>(
            value: selVal,
            isExpanded: true,
            decoration: const InputDecoration(labelText: '专注哪件事（可不选）', border: OutlineInputBorder(), isDense: true),
            items: [
              const DropdownMenuItem<int?>(value: null, child: Text('自由专注（不关联具体任务）')),
              for (final t in tasks) DropdownMenuItem<int?>(value: t.id, child: Text(t.title, overflow: TextOverflow.ellipsis)),
            ],
            onChanged: running ? null : (v) => setState(() => selTaskId = v),
          ) else Align(alignment: Alignment.centerLeft, child: Text(isBreak ? '☕ 休息中：喝口水、起来活动一下' : '',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Util.green(context)))),
          if (!isBreak) Padding(padding: const EdgeInsets.only(top: 8), child: Wrap(spacing: 6, children: [
            for (final mm in const [15, 25, 45, 60]) ChoiceChip(label: Text('$mm 分钟'),
                selected: focusMin == mm, onSelected: running ? null : (_) => setState(() { focusMin = mm; remainSec = mm * 60; totalSec = mm * 60; })),
            ActionChip(label: const Text('自定义'), onPressed: running ? null : () async {
              final v = await Util.askText(context, '专注分钟数', init: '$focusMin');
              final n = int.tryParse((v ?? '').trim());
              if (n != null && n >= 1 && n <= 180) setState(() { focusMin = n; remainSec = n * 60; totalSec = n * 60; });
            }),
          ])),
          const SizedBox(height: 20),
          SizedBox(width: 200, height: 200, child: Stack(alignment: Alignment.center, children: [
            SizedBox(width: 200, height: 200, child: CircularProgressIndicator(
              value: totalSec > 0 ? (1 - remainSec / totalSec) : 0, strokeWidth: 8,
              color: isBreak ? Util.green(context) : Util.purple(context),
              backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest)),
            Column(mainAxisSize: MainAxisSize.min, children: [
              Text(_timeStr, style: TextStyle(fontSize: 46, fontWeight: FontWeight.bold,
                  fontFeatures: const [FontFeature.tabularFigures()], color: Util.ink(context))),
              Text(isBreak ? '休息' : (curTask != null ? '专注中' : (running ? '专注中' : '准备开始')),
                  style: TextStyle(fontSize: 12, color: Util.ink2(context))),
            ]),
          ])),
          const SizedBox(height: 20),
          Row(children: [
            Expanded(child: FilledButton.icon(
              icon: Icon(running ? Icons.pause : Icons.play_arrow),
              label: Text(running ? '暂停' : (remainSec < totalSec && remainSec > 0 ? '继续' : '开始专注')),
              onPressed: running ? () {
                timer?.cancel(); setState(() => running = false);
              } : () {
                if (remainSec <= 0 || remainSec >= totalSec) { _start(asBreak: isBreak, minutes: remainSec ~/ 60); }
                else {
                  final endMs = DateTime.now().millisecondsSinceEpoch + remainSec * 1000;
                  timer?.cancel();
                  setState(() => running = true);
                  timer = Timer.periodic(const Duration(seconds: 1), (_) async {
                    if (!mounted) return;
                    final left = ((endMs - DateTime.now().millisecondsSinceEpoch) / 1000).ceil();
                    if (left <= 0) { timer?.cancel(); setState(() { running = false; remainSec = 0; }); await _onFinished(); }
                    else setState(() => remainSec = left);
                  });
                }
              },
            )),
            const SizedBox(width: 10),
            Expanded(child: OutlinedButton.icon(
              icon: const Icon(Icons.restart_alt),
              label: const Text('重置'),
              onPressed: () { timer?.cancel(); setState(() { running = false; remainSec = focusMin * 60; totalSec = focusMin * 60; isBreak = false; }); },
            )),
          ]),
        ]))),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: _statChip(context, '今日番茄', '${st[0]} 个')),
          Expanded(child: _statChip(context, '今日专注', '${st[1]} 分钟')),
          Expanded(child: _statChip(context, '累计记录', '${sessions.length} 次')),
        ]),
        const SizedBox(height: 12),
        Text('最近专注记录', style: TextStyle(fontWeight: FontWeight.w600, color: Util.ink(context))),
        const SizedBox(height: 4),
        for (final s in sessions.take(20)) ListTile(dense: true,
          leading: Icon(Icons.timer, size: 18, color: Util.purple(context)),
          title: Text(s['taskTitle'] as String? ?? '专注', style: const TextStyle(fontSize: 13)),
          subtitle: Text('${Util.fmtMs((s['ts'] as num).toInt())} · ${s['minutes']} 分钟', style: const TextStyle(fontSize: 11))),
        if (sessions.isEmpty) Text('还没有专注记录，点「开始专注」来一个番茄吧', style: TextStyle(fontSize: 12, color: Util.ink2(context))),
      ]),
    );
  }

  Widget _statChip(BuildContext c, String label, String val) {
    return Card(child: Padding(padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6), child: Column(children: [
      Text(val, style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Util.purple(c))),
      const SizedBox(height: 2),
      Text(label, style: TextStyle(fontSize: 11, color: Util.ink2(c))),
    ])));
  }
}

// ======================= P2：每周回顾 =======================
class WeeklyReviewPage extends StatefulWidget {
  final VoidCallback onChanged;
  const WeeklyReviewPage({super.key, required this.onChanged});
  @override
  State<WeeklyReviewPage> createState() => _WeeklyReviewPageState();
}

class _WeeklyReviewPageState extends State<WeeklyReviewPage> {
  int weekOffset = 0; // 0 本周 -1 上周
  Map<String, dynamic>? stats;
  List<Task> pending = [];
  bool savingNote = false;

  @override
  void initState() { super.initState(); _load(); }

  DateTime get _monday {
    final n = DateTime.now();
    final today0 = DateTime(n.year, n.month, n.day);
    return today0.subtract(Duration(days: n.weekday - 1 + (-weekOffset) * 7));
  }

  Future<void> _load() async {
    final start = _monday.millisecondsSinceEpoch;
    final end = _monday.add(const Duration(days: 7)).millisecondsSinceEpoch - 1;
    final all = await DB.tasks();
    final h = await DB.history(limit: 2000);
    final fs = await DB.focusSessions(limit: 500);
    final allH = await DB.habits(includeArchived: true);
    final d = await DB.db;
    final logs = await d.query('habit_logs');

    final doneInWeek = all.where((t) => t.doneAtMs != null && t.doneAtMs! >= start && t.doneAtMs! <= end).toList();
    final newTasks = h.where((e) => (e['action'] == '新建' || e['action'] == '新建任务') &&
        (e['ts'] as num) >= start && (e['ts'] as num) <= end).length;
    final noteAdded = h.where((e) {
      final a = e['action'] as String? ?? '';
      final ts = (e['ts'] as num).toInt();
      return ts >= start && ts <= end && (a.contains('笔记') || a.contains('闪念入笔记'));
    }).length;
    var focusMin = 0, focusCnt = 0;
    for (final s in fs) {
      final ts = (s['ts'] as num? ?? 0).toInt();
      if (ts >= start && ts <= end) { focusCnt++; focusMin += (s['minutes'] as num? ?? 0).toInt(); }
    }
    var habitChecks = 0;
    for (final l in logs) {
      final ts = (l['ts'] as num? ?? 0).toInt();
      if (ts >= start && ts <= end) habitChecks++;
    }
    final cats = await DB.cats();
    String cname(int id) { if (id == 0) return '未分类'; for (final c in cats) { if (c.id == id) return c.name; } return '未分类'; }
    final byCat = <String, int>{};
    for (final t in doneInWeek) byCat[cname(t.catId)] = (byCat[cname(t.catId)] ?? 0) + 1;

    final pen = all.where((t) => !t.done && (t.dueMs == null || t.dueMs! <= end)).toList()
      ..sort((a, b) => (a.dueMs ?? 0).compareTo(b.dueMs ?? 0));

    if (mounted) setState(() {
      stats = {
        'done': doneInWeek.length, 'newTasks': newTasks, 'noteAdded': noteAdded,
        'focusMin': focusMin, 'focusCnt': focusCnt, 'habitChecks': habitChecks,
        'habitTotal': allH.length, 'byCat': byCat, 'start': start, 'end': end,
      };
      pending = pen;
    });
  }

  Future<void> _postpone(List<Task> list, int daysToAdd) async {
    if (list.isEmpty) return;
    final now = DateTime.now();
    final today9 = DateTime(now.year, now.month, now.day, 9).add(Duration(days: daysToAdd)).millisecondsSinceEpoch;
    for (final t in list) {
      t.dueMs = today9;
      await DB.updateTask(t, log: false);
    }
    await DB.logHistory('每周回顾顺延', '${list.length} 件任务顺延到 ${daysToAdd == 0 ? '今天' : '${daysToAdd}天后'}');
    await rescheduleAll();
    widget.onChanged();
    _load();
  }

  Future<void> _saveReviewNote() async {
    if (savingNote || stats == null) return;
    setState(() => savingNote = true);
    try {
      final s = stats!;
      final gs = await DB.groups();
      NoteGroup? g;
      for (final e in gs) { if (e.name == '每周回顾') g = e; }
      final gid = g != null ? g.id! : await DB.addGroup('每周回顾');
      final docRows = await (await DB.db).query('docs', where: "filename='每周回顾'", limit: 1);
      final docId = docRows.isNotEmpty ? docRows.first['id'] as int : await DB.addDoc('每周回顾');
      final st = DateTime.fromMillisecondsSinceEpoch(s['start'] as int);
      final en = DateTime.fromMillisecondsSinceEpoch(s['end'] as int);
      final byCat = (s['byCat'] as Map).entries.map((e) => '  · ${e.key}：${e.value} 件').join('\n');
      final text = '【周回顾 ${st.month}/${st.day} – ${en.month}/${en.day}】\n'
          '完成：${s['done']} 件；新建：${s['newTasks']} 件；仍未完成待安排：${pending.length} 件\n'
          '专注：${s['focusCnt']} 个番茄（${s['focusMin']} 分钟）；习惯打卡：${s['habitChecks']} 次；新增笔记/摘抄记录：${s['noteAdded']} 条\n'
          '各分类完成分布：\n${byCat.isEmpty ? '  （本周暂无完成记录）' : byCat}\n'
          '下周重点（可在这里手写补充）：\n1. \n2. \n3. ';
      await DB.addChunk(NoteChunk(docId: docId, groupId: gid, text: text, ord: DateTime.now().millisecondsSinceEpoch % 1000000));
      await DB.logHistory('生成周回顾', '写入笔记库「每周回顾」');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已生成本周回顾笔记，去「笔记库 → 每周回顾」查看并补充心得')));
      widget.onChanged();
    } finally {
      if (mounted) setState(() => savingNote = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final st = stats;
    final s1 = DateTime.fromMillisecondsSinceEpoch((st?['start'] as int?) ?? DateTime.now().millisecondsSinceEpoch);
    final s2 = DateTime.fromMillisecondsSinceEpoch((st?['end'] as int?) ?? DateTime.now().millisecondsSinceEpoch);
    final byCat = (st?['byCat'] as Map?) ?? const {};
    return Scaffold(
      appBar: AppBar(title: const Text('每周回顾')),
      body: ListView(padding: const EdgeInsets.all(14), children: [
        Wrap(spacing: 6, children: [
          for (final e in const [(-2, '上上周'), (-1, '上周'), (0, '本周')])
            ChoiceChip(label: Text(e.$2), selected: weekOffset == e.$1,
                onSelected: (_) { weekOffset = e.$1; _load(); }),
        ]),
        Text('统计区间：${s1.month}/${s1.day}（周一）– ${s2.month}/${s2.day}（周日）',
            style: TextStyle(fontSize: 12, color: Util.ink2(context))),
        const SizedBox(height: 10),
        Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('本周成绩单', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Util.purple(context))),
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 8, children: [
              _chipCard('完成任务', '${st?['done'] ?? 0} 件'),
              _chipCard('新建任务', '${st?['newTasks'] ?? 0} 件'),
              _chipCard('番茄专注', '${st?['focusCnt'] ?? 0} 个 / ${st?['focusMin'] ?? 0} 分'),
              _chipCard('习惯打卡', '${st?['habitChecks'] ?? 0} 次'),
              _chipCard('笔记/闪念记录', '${st?['noteAdded'] ?? 0} 条'),
            ]),
            const SizedBox(height: 10),
            Text('各分类完成分布：${byCat.isEmpty ? '本周暂无完成记录' : byCat.entries.map((e) => '${e.key} ${e.value}件').join('　')}',
                style: TextStyle(fontSize: 12, color: Util.ink(context))),
            const SizedBox(height: 10),
            FilledButton.icon(onPressed: savingNote ? null : _saveReviewNote,
                icon: const Icon(Icons.save_outlined, size: 18),
                label: Text(savingNote ? '生成中…' : '一键生成本周回顾笔记（存入笔记库）')),
          ],
        ))),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: Text('待收尾事项（${pending.length} 件未完成且无晚于此周日的排期）',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Util.ink(context)))),
        ]),
        Wrap(spacing: 8, children: [
          OutlinedButton(onPressed: pending.isEmpty ? null : () => _postpone(pending, 0), child: const Text('全部顺延到今天')),
          OutlinedButton(onPressed: pending.isEmpty ? null : () => _postpone(pending, 7), child: const Text('全部顺延 7 天')),
        ]),
        const SizedBox(height: 6),
        for (final t in pending.take(50)) ListTile(dense: true,
          leading: Checkbox(value: false, onChanged: (_) async {
            await DB.toggleDone(t); await rescheduleAll(); widget.onChanged(); _load();
          }),
          title: Text(t.title, style: const TextStyle(fontSize: 13)),
          subtitle: Text('截止：${Util.fmtDue(t.due)}', style: const TextStyle(fontSize: 11)),
          trailing: TextButton(onPressed: () => _postpone([t], 7), child: const Text('下周再说', style: TextStyle(fontSize: 11))),
          onTap: () => openDetail(context, t, () { widget.onChanged(); _load(); }),
        ),
      ]),
    );
  }

  Widget _chipCard(String k, String v) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    decoration: BoxDecoration(color: const Color(0xFFEDF3EA), borderRadius: BorderRadius.circular(10)),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(v, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Color(0xFF5B4B8A))),
      Text(k, style: const TextStyle(fontSize: 10, color: Color(0xFF5A6B5E))),
    ]));
}

// ======================= P2：习惯打卡 =======================
class HabitsPage extends StatefulWidget {
  const HabitsPage({super.key});
  @override
  State<HabitsPage> createState() => _HabitsPageState();
}

class _HabitsPageState extends State<HabitsPage> {
  List<Habit> habits = [];
  final Map<int, Set<String>> daySets = {};

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    final hs = await DB.habits();
    final map = <int, Set<String>>{};
    for (final h in hs) { map[h.id!] = await DB.habitDayKeys(h.id!); }
    if (mounted) setState(() { habits = hs; daySets.clear(); daySets.addAll(map); });
  }

  int _streak(Set<String> keys) {
    var d = DateTime.now();
    var cur = DateTime(d.year, d.month, d.day);
    if (!keys.contains(dayKeyOf(cur))) cur = cur.subtract(const Duration(days: 1));
    var s = 0;
    while (keys.contains(dayKeyOf(cur))) { s++; cur = cur.subtract(const Duration(days: 1)); }
    return s;
  }

  Future<void> _addHabit() async {
    final name = await Util.askText(context, '新习惯名称', init: '每天读经 10 分钟');
    if (name == null || name.trim().isEmpty) return;
    await DB.addHabit(name.trim(), (habits.length % 5) + 1);
    await DB.logHistory('新建习惯', name.trim());
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final todayStr = dayKeyOf(DateTime.now());
    final last14 = [for (var i = 13; i >= 0; i--) DateTime.now().subtract(Duration(days: i))];
    return Scaffold(
      appBar: AppBar(title: const Text('习惯打卡'), actions: [
        IconButton(icon: const Icon(Icons.add), tooltip: '新建习惯', onPressed: _addHabit),
      ]),
      body: ListView(padding: const EdgeInsets.all(14), children: [
        Text('点下方圆点可打卡或取消；点今天的大按钮一键签到。改错随时再点一次即可。', style: TextStyle(fontSize: 11, color: Util.ink2(context))),
        const SizedBox(height: 8),
        for (final h in habits) Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(child: Text(h.name, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Util.ink(context)))),
              IconButton(icon: Icon(Icons.delete_outline, size: 20, color: Util.red(context)), tooltip: '删除习惯',
                  onPressed: () async {
                    final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
                      title: Text('删除习惯「${h.name}」？'),
                      content: const Text('它的打卡记录也会一起删除（可用改动历史追溯名称）。'),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
                        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('删除')),
                      ]));
                    if (ok == true) { await DB.delHabit(h.id!); _load(); }
                  }),
            ]),
            Row(children: [
              Text('连续 ${_streak(daySets[h.id] ?? {})} 天　累计 ${(daySets[h.id] ?? {}).length} 天',
                  style: TextStyle(fontSize: 12, color: Util.purple(context))),
              const Spacer(),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                    backgroundColor: (daySets[h.id] ?? {}).contains(todayStr) ? Util.green(context) : Util.purple(context),
                    visualDensity: VisualDensity.compact),
                icon: Icon((daySets[h.id] ?? {}).contains(todayStr) ? Icons.check : Icons.check_circle_outline, size: 16),
                label: Text((daySets[h.id] ?? {}).contains(todayStr) ? '今日已打卡' : '今日打卡'),
                onPressed: () async {
                  final set = daySets[h.id] ?? {};
                  await DB.setHabitDay(h.id!, todayStr, !set.contains(todayStr));
                  _load();
                },
              ),
            ]),
            const SizedBox(height: 8),
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              for (final dt in last14) GestureDetector(
                onTap: () async {
                  final dk = dayKeyOf(dt);
                  final set = daySets[h.id] ?? {};
                  await DB.setHabitDay(h.id!, dk, !set.contains(dk));
                  _load();
                },
                child: Column(children: [
                  Text('${dt.day}', style: TextStyle(fontSize: 10, color: Util.ink2(context))),
                  const SizedBox(height: 3),
                  Container(width: 18, height: 18, decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: (daySets[h.id] ?? {}).contains(dayKeyOf(dt)) ? Util.green(context) : Theme.of(context).colorScheme.surfaceContainerHighest,
                      border: dayKeyOf(dt) == todayStr ? Border.all(color: Util.purple(context), width: 1.5) : null)),
                ]),
              ),
            ]),
          ],
        ))),
        if (habits.isEmpty) Padding(padding: const EdgeInsets.all(40), child: Column(children: [
          Icon(Icons.checklist, size: 48, color: Util.ink2(context)),
          const SizedBox(height: 10),
          Text('还没有习惯，建一个每天想坚持的小事吧', style: TextStyle(color: Util.ink2(context))),
          const SizedBox(height: 14),
          FilledButton.icon(onPressed: _addHabit, icon: const Icon(Icons.add), label: const Text('新建第一个习惯')),
        ])),
        const SizedBox(height: 10),
        OutlinedButton.icon(onPressed: _addHabit, icon: const Icon(Icons.add), label: const Text('添加新习惯')),
      ]),
    );
  }
}

// ======================= P2：固定模板 =======================
class TemplatesPage extends StatefulWidget {
  final VoidCallback onChanged;
  const TemplatesPage({super.key, required this.onChanged});
  @override
  State<TemplatesPage> createState() => _TemplatesPageState();
}

class _TemplatesPageState extends State<TemplatesPage> {
  List<TaskTemplate> list = [];
  List<Cat> cats = [];

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    cats = await DB.cats();
    list = await DB.templates();
    final p = await SharedPreferences.getInstance();
    if (list.isEmpty && !(p.getBool('tpl_seeded_v1') ?? false)) {
      await p.setBool('tpl_seeded_v1', true);
      await DB.addTemplate(TaskTemplate(name: '晨间定课流程（示例）', priority: 1,
          items: [SubItem('喝水 200ml'), SubItem('静坐 / 读经 15 分钟'), SubItem('写下今天最重要的 3 件事')]));
      await DB.addTemplate(TaskTemplate(name: '出差行李清单（示例）', priority: 1,
          items: [SubItem('身份证 / 充电器 / 耳机'), SubItem('换洗衣物与洗漱包'), SubItem('常用药'), SubItem('提前叫车去车站')]));
      list = await DB.templates();
    }
    if (mounted) setState(() {});
  }

  String _catName(int id) {
    if (id == 0) return '未分类';
    for (final c in cats) { if (c.id == id) return c.name; }
    return '未分类';
  }

  Future<void> _createTemplate() async {
    final nameCtrl = TextEditingController();
    final itemsCtrl = TextEditingController();
    int catId = 0;
    final ok = await showDialog<bool>(context: context, builder: (dctx) => StatefulBuilder(
      builder: (ctx, setD) => AlertDialog(
        title: const Text('新建固定模板'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: '模板名称（如：睡前流程）')),
          const SizedBox(height: 8),
          DropdownButtonFormField<int>(value: catId, decoration: const InputDecoration(labelText: '默认归入分类'),
            items: [const DropdownMenuItem(value: 0, child: Text('未分类')), for (final c in cats) DropdownMenuItem(value: c.id, child: Text(c.name))],
            onChanged: (v) => setD(() => catId = v ?? 0)),
          const SizedBox(height: 8),
          TextField(controller: itemsCtrl, minLines: 4, maxLines: 8,
            decoration: const InputDecoration(labelText: '清单条目（每行一条）', hintText: '第一项\n第二项\n第三项', alignLabelWithHint: true, border: OutlineInputBorder())),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(dctx, true), child: const Text('保存')),
        ])));
    if (ok != true) return;
    final items = itemsCtrl.text.split(RegExp(r'\n+')).map((e) => e.trim()).where((e) => e.isNotEmpty).map(SubItem.new).toList();
    if (nameCtrl.text.trim().isEmpty || items.isEmpty) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('模板名和至少一条清单不能为空')));
      return;
    }
    await DB.addTemplate(TaskTemplate(name: nameCtrl.text.trim(), catId: catId, items: items));
    await DB.logHistory('新建模板', '「${nameCtrl.text.trim()}」（${items.length} 条）');
    _load();
  }

  Future<void> _apply(TaskTemplate tp) async {
    int catId = tp.catId;
    int dateMode = 0; // 0 不设提醒 1 今天9点 2 明天9点 3 下周一9点
    int style = 0; // 0 独立多条任务 1 一条任务带子项
    final ok = await showDialog<bool>(context: context, builder: (dctx) => StatefulBuilder(
      builder: (ctx, setD) => AlertDialog(
        title: Text('套用「${tp.name}」'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('共 ${tp.items.length} 条：${tp.items.take(4).map((e) => e.text).join(' / ')}${tp.items.length > 4 ? ' …' : ''}',
              style: TextStyle(fontSize: 12, color: Util.ink2(ctx))),
          const SizedBox(height: 10),
          DropdownButtonFormField<int>(value: catId, decoration: const InputDecoration(labelText: '生成到哪个分类', isDense: true),
            items: [const DropdownMenuItem(value: 0, child: Text('未分类')), for (final c in cats) DropdownMenuItem(value: c.id, child: Text(c.name))],
            onChanged: (v) => setD(() => catId = v ?? 0)),
          DropdownButtonFormField<int>(value: style, decoration: const InputDecoration(labelText: '生成方式', isDense: true),
            items: const [DropdownMenuItem(value: 0, child: Text('每条生成 1 个独立任务')), DropdownMenuItem(value: 1, child: Text('生成 1 个任务，内含全部子项'))],
            onChanged: (v) => setD(() => style = v ?? 0)),
          DropdownButtonFormField<int>(value: dateMode, decoration: const InputDecoration(labelText: '提醒时间', isDense: true),
            items: const [DropdownMenuItem(value: 0, child: Text('不设提醒时间')), DropdownMenuItem(value: 1, child: Text('今天上午 9:00')), DropdownMenuItem(value: 2, child: Text('明天上午 9:00')), DropdownMenuItem(value: 3, child: Text('下周一上午 9:00'))],
            onChanged: (v) => setD(() => dateMode = v ?? 0)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(dctx, true), child: const Text('生成任务')),
        ])));
    if (ok != true) return;
    int? dueMs;
    if (dateMode > 0) {
      final n = DateTime.now();
      DateTime base = DateTime(n.year, n.month, n.day, 9);
      if (dateMode == 2) base = base.add(const Duration(days: 1));
      else if (dateMode == 3) base = base.add(Duration(days: (8 - n.weekday) % 7 == 0 ? 7 : (8 - n.weekday) % 7));
      dueMs = base.millisecondsSinceEpoch;
    }
    if (style == 0) {
      for (final it in tp.items) {
        await DB.addTask(Task(title: it.text, catId: catId, priority: tp.priority, dueMs: dueMs));
      }
    } else {
      await DB.addTask(Task(title: tp.name, catId: catId, priority: tp.priority, dueMs: dueMs,
          subs: tp.items.map((e) => SubItem(e.text)).toList()));
    }
    await DB.logHistory('套用模板', '「${tp.name}」生成任务到「${_catName(catId)}」');
    await rescheduleAll();
    widget.onChanged();
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已从模板生成任务（去「今天/清单」查看）')));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('固定模板'), actions: [
        IconButton(icon: const Icon(Icons.add), tooltip: '新建模板', onPressed: _createTemplate),
      ]),
      body: ListView(padding: const EdgeInsets.all(14), children: [
        Text('把固定流程或清单（晨间定课、出差行李、周复盘步骤…）存成模板，一键成套生成任务。', style: TextStyle(fontSize: 12, color: Util.ink2(context))),
        const SizedBox(height: 8),
        for (final tp in list) Card(child: ExpansionTile(
          leading: Icon(Icons.copy_all_outlined, color: Util.purple(context)),
          title: Text(tp.name),
          subtitle: Text('${_catName(tp.catId)} · ${tp.items.length} 条', style: const TextStyle(fontSize: 11)),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton(icon: Icon(Icons.delete_outline, size: 20, color: Util.red(context)), onPressed: () async {
              final ok = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
                title: Text('删除模板「${tp.name}」？'), content: const Text('只删模板，不会删除已生成的任务。'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
                  FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('删除')),
                ]));
              if (ok == true) { await DB.delTemplate(tp.id!); _load(); }
            }),
          ]),
          children: [
            for (final it in tp.items) ListTile(dense: true, leading: const Icon(Icons.circle_outlined, size: 14), title: Text(it.text)),
            Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 12), child: Row(children: [
              Expanded(child: FilledButton.icon(onPressed: () => _apply(tp), icon: const Icon(Icons.bolt, size: 18), label: const Text('一键套用'))),
              const SizedBox(width: 8),
              OutlinedButton(onPressed: () async {
                final items = tp.items.map((e) => e.text).toList();
                final newName = await Util.askText(context, '另存为新模板名称', init: '${tp.name}（副本）');
                if (newName != null && newName.trim().isNotEmpty) {
                  await DB.addTemplate(TaskTemplate(name: newName.trim(), catId: tp.catId, priority: tp.priority, items: items.map(SubItem.new).toList()));
                  _load();
                }
              }, child: const Text('编辑副本')),
            ])),
          ],
        )),
        const SizedBox(height: 10),
        FilledButton.tonalIcon(onPressed: _createTemplate, icon: const Icon(Icons.add), label: const Text('新建固定模板')),
      ]),
    );
  }
}

// ======================= P2：每日经典 / 每日英文 =======================
class DailyQuotesPage extends StatefulWidget {
  final VoidCallback onChanged;
  const DailyQuotesPage({super.key, required this.onChanged});
  @override
  State<DailyQuotesPage> createState() => _DailyQuotesPageState();
}

class _DailyQuotesPageState extends State<DailyQuotesPage> {
  ClassicItem classic = kClassics[0];
  EnglishItem english = kEnglish[0];
  String classicOrigin = '内置公版原文（四书五经 / 道藏 / 佛经）';
  String englishOrigin = '内置经典英文库';
  bool loadingNet = false;
  int quoteMode = 0;

  @override
  void initState() { super.initState(); _shuffleAll(); _loadMode(); }
  @override
  void dispose() { TtsSpeaker.stop(); super.dispose(); }

  Future<void> _loadMode() async {
    final m = await getQuoteMode();
    if (mounted) setState(() => quoteMode = m);
  }

  void _shuffleAll() {
    final r = m.Random();
    setState(() {
      classic = kClassics[r.nextInt(kClassics.length)];
      english = kEnglish[r.nextInt(kEnglish.length)];
    });
  }

  Future<void> _nextClassicOnline() async {
    setState(() => loadingNet = true);
    final c = await fetchOnlineClassic();
    if (!mounted) return;
    setState(() {
      loadingNet = false;
      if (c != null) { classic = c; classicOrigin = '联网今日诗词（原文+出处）'; }
      else {
        final r = m.Random(); classic = kClassics[r.nextInt(kClassics.length)];
        classicOrigin = '联网未成功，已回退内置公版原文（仍保真原文+出处）';
      }
    });
  }

  Future<void> _nextEnglishOnline() async {
    setState(() => loadingNet = true);
    final e = await fetchOnlineEnglish();
    if (!mounted) return;
    setState(() {
      loadingNet = false;
      if (e != null) { english = e; englishOrigin = '联网公开英文名言接口（Quotable）'; }
      else {
        final r = m.Random(); english = kEnglish[r.nextInt(kEnglish.length)];
        englishOrigin = '联网未成功，已回退内置英文名言库';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(length: 2, child: Scaffold(
      appBar: AppBar(title: const Text('每日经典 · 每日英文'), bottom: const TabBar(tabs: [
        Tab(text: '每日经典（原文+出处）'), Tab(text: '每日英文（发音朗读）'),
      ])),
      body: TabBarView(children: [
        ListView(padding: const EdgeInsets.all(16), children: [
          Text('内容来源：$classicOrigin。不 AI 现编，只收公版原句；联网源若超时自动回退内置库。',
              style: TextStyle(fontSize: 11, color: Util.ink2(context), height: 1.5)),
          const SizedBox(height: 14),
          Card(elevation: 2, child: Padding(padding: const EdgeInsets.all(18), child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(classic.text, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, height: 1.6, color: Util.ink(context))),
              const SizedBox(height: 14),
              Align(alignment: Alignment.centerRight, child: Text('—— ${classic.source}',
                  style: TextStyle(fontSize: 14, color: Util.purple(context), fontWeight: FontWeight.w600))),
            ],
          ))),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.icon(onPressed: () => TtsSpeaker.speakChinese(classic.text),
                icon: const Icon(Icons.volume_up, size: 18), label: const Text('朗读原文')),
            OutlinedButton(onPressed: _shuffleAll, child: const Text('本地换一句')),
            OutlinedButton(onPressed: loadingNet ? null : _nextClassicOnline, child: Text(loadingNet ? '联网中…' : '联网换一句')),
            OutlinedButton.icon(icon: const Icon(Icons.bookmark_add_outlined, size: 18), label: const Text('存进笔记库'),
                onPressed: () async {
                  await saveQuoteToNotes(classic.text, classic.source);
                  widget.onChanged();
                  if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已存入笔记库「每日摘抄」分组')));
                }),
          ]),
          const Divider(height: 32),
          _widgetSourceCard(),
        ]),
        ListView(padding: const EdgeInsets.all(16), children: [
          Text('来源：$englishOrigin。点「发音朗读」用系统离线 TTS 读出英文原声（无需联网）。',
              style: TextStyle(fontSize: 11, color: Util.ink2(context), height: 1.5)),
          const SizedBox(height: 14),
          Card(elevation: 2, child: Padding(padding: const EdgeInsets.all(18), child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(english.en, style: TextStyle(fontSize: 21, fontWeight: FontWeight.w600, height: 1.5, color: Util.ink(context))),
              if (english.zh.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 10),
                  child: Text(english.zh, style: TextStyle(fontSize: 15, color: Util.ink2(context), height: 1.5))),
              const SizedBox(height: 12),
              Align(alignment: Alignment.centerRight, child: Text('—— ${english.from}',
                  style: TextStyle(fontSize: 13, color: Util.purple(context), fontWeight: FontWeight.w600))),
            ],
          ))),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.icon(onPressed: () => TtsSpeaker.speakEnglish(english.en),
                icon: const Icon(Icons.record_voice_over, size: 18), label: const Text('🔊 发音朗读')),
            OutlinedButton(onPressed: _shuffleAll, child: const Text('换一句')),
            OutlinedButton(onPressed: loadingNet ? null : _nextEnglishOnline, child: Text(loadingNet ? '联网中…' : '联网换一句')),
            OutlinedButton.icon(icon: const Icon(Icons.bookmark_add_outlined, size: 18), label: const Text('存进笔记库'),
                onPressed: () async {
                  await saveQuoteToNotes(english.en, english.from + (english.zh.isNotEmpty ? '\n${english.zh}' : ''));
                  widget.onChanged();
                  if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已存入笔记库「每日摘抄」分组')));
                }),
          ]),
          const Divider(height: 32),
          _widgetSourceCard(),
        ]),
      ]),
    ));
  }

  Widget _widgetSourceCard() {
    return Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('桌面小组件「每日一句」内容来源', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Util.ink(context))),
        const SizedBox(height: 8),
        Wrap(spacing: 8, children: [
          ChoiceChip(label: const Text('笔记库随机'), selected: quoteMode == 0, onSelected: (_) async {
            await (await SharedPreferences.getInstance()).setInt(kQuoteModePref, kQuoteModeLib);
            final n = await randomQuoteFromLib();
            setState(() => quoteMode = 0);
            if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(n > 0 ? '已从笔记库抽句并同步到桌面小组件' : '笔记库还是空的，先去导入 txt 或写一段笔记')));
          }),
          ChoiceChip(label: const Text('每日经典'), selected: quoteMode == 1, onSelected: (_) async {
            await syncClassicToWidget();
            setState(() => quoteMode = 1);
            if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已把 30 条「原文——出处」推入桌面小组件池，桌面点「换一句」即可切换')));
          }),
          ChoiceChip(label: const Text('每日英文'), selected: quoteMode == 2, onSelected: (_) async {
            await syncEnglishToWidget();
            setState(() => quoteMode = 2);
            if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已把 25 条英文经典推入桌面小组件池，桌面切到「每日一句」标签点「换一句」查看')));
          }),
        ]),
      ],
    )));
  }
}

// ======================= P2：一键听（本地音频 / 直达喜马拉雅等栏目） =======================
class OneListenPage extends StatefulWidget {
  const OneListenPage({super.key});
  @override
  State<OneListenPage> createState() => _OneListenPageState();
}

class _OneListenPageState extends State<OneListenPage> {
  List<Map<String, dynamic>> items = [];
  final AudioPlayer _player = AudioPlayer();
  String? playingId;
  bool looping = false;

  @override
  void initState() {
    super.initState();
    _load();
    _player.onPlayerComplete.listen((_) { if (mounted && !looping) setState(() => playingId = null); });
  }
  @override
  void dispose() { _player.dispose(); super.dispose(); }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString('oneListenItems') ?? '[]';
    List<Map<String, dynamic>> l = [];
    try { l = (jsonDecode(raw) as List).map((e) => Map<String, dynamic>.from(e)).toList(); } catch (_) {}
    if (mounted) setState(() => items = l);
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('oneListenItems', jsonEncode(items));
  }

  Future<void> _addLocal() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.audio, withData: false);
    final path = res?.files.single.path;
    if (path == null) return;
    final baseName = path.split(RegExp(r'[\\/]')).last.replaceAll(RegExp(r'\.[^.]+$'), '');
    final name = await Util.askText(context, '起个名字（如：心经念诵、喜欢的歌）', init: baseName);
    final label = (name == null || name.trim().isEmpty) ? baseName : name.trim();
    items.insert(0, {'id': 'a${DateTime.now().millisecondsSinceEpoch}', 'name': label, 'kind': 'local', 'value': path});
    await _save();
    _load();
  }

  Future<void> _addChannel() async {
    final nameCtrl = TextEditingController();
    final valCtrl = TextEditingController();
    String kind = 'app';
    String presetPkg = 'com.ximalaya.ting.android';
    final ok = await showDialog<bool>(context: context, builder: (dctx) => StatefulBuilder(
      builder: (ctx, setD) => AlertDialog(
        title: const Text('添加一键听栏目'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: nameCtrl, decoration: const InputDecoration(labelText: '显示名字', hintText: '如：喜马拉雅·金刚经诵经 / 某首歌')),
          const SizedBox(height: 10),
          Wrap(spacing: 6, children: [
            ChoiceChip(label: const Text('直达 App'), selected: kind == 'app', onSelected: (_) => setD(() => kind = 'app')),
            ChoiceChip(label: const Text('打开链接'), selected: kind == 'url', onSelected: (_) => setD(() => kind = 'url')),
          ]),
          const SizedBox(height: 10),
          if (kind == 'app') ...[
            Wrap(spacing: 6, runSpacing: 4, children: [
              for (final e in const [('喜马拉雅', 'com.ximalaya.ting.android'), ('微信', 'com.tencent.mm'), ('网易云音乐', 'com.netease.cloudmusic'), ('QQ音乐', 'com.tencent.qqmusic'), ('酷狗音乐', 'com.kugou.android'), ('得到', 'com.luojilab.player')])
                ChoiceChip(label: Text(e.$1, style: const TextStyle(fontSize: 11)), selected: presetPkg == e.$2,
                    onSelected: (_) => setD(() { presetPkg = e.$2; nameCtrl.text = nameCtrl.text.isEmpty ? '打开${e.$1}' : nameCtrl.text; })),
            ]),
            TextField(controller: valCtrl, decoration: const InputDecoration(labelText: 'App 包名（点上方快捷按钮可自动填入）', hintText: 'com.ximalaya.ting.android')),
          ] else TextField(controller: valCtrl, decoration: const InputDecoration(labelText: '网址（喜马拉雅专辑链接或网页链接）', hintText: 'https://www.ximalaya.com/...')),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dctx, false), child: const Text('取消')),
          FilledButton(onPressed: () {
            if (kind == 'app' && valCtrl.text.trim().isEmpty) valCtrl.text = presetPkg;
            Navigator.pop(dctx, true);
          }, child: const Text('保存')),
        ])));
    if (ok != true) return;
    if (nameCtrl.text.trim().isEmpty) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('请先填显示名字')));
      return;
    }
    items.insert(0, {'id': 'c${DateTime.now().millisecondsSinceEpoch}', 'name': nameCtrl.text.trim(), 'kind': kind, 'value': valCtrl.text.trim()});
    await _save();
    _load();
  }

  Future<void> _tapPlay(Map<String, dynamic> it) async {
    final id = it['id'] as String;
    if (it['kind'] == 'local') {
      final path = it['value'] as String? ?? '';
      if (!File(path).existsSync()) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('音频文件已不在原位置，请删除后重新添加')));
        return;
      }
      if (playingId == id) {
        await _player.stop();
        if (mounted) setState(() => playingId = null);
        return;
      }
      await _player.stop();
      await _player.setReleaseMode(looping ? ReleaseMode.loop : ReleaseMode.release);
      await _player.play(DeviceFileSource(path));
      if (mounted) setState(() => playingId = id);
    } else if (it['kind'] == 'url') {
      final uri = Uri.tryParse(it['value'] as String? ?? '');
      if (uri == null) return;
      try {
        final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
        if (!ok && mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('打不开这个链接，请检查链接是否完整')));
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('打开链接失败：$e')));
      }
    } else {
      final pkg = it['value'] as String? ?? '';
      if (Platform.isAndroid && pkg.isNotEmpty) {
        try {
          final ok = await const MethodChannel('hx/alert').invokeMethod<bool>('launchAppByPackage', {'pkg': pkg});
          if (ok != true && mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('本机未安装包名为 $pkg 的 App（或系统限制直接拉起）')));
        } catch (_) {}
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('「直达 App」请在手机上使用；电脑端可改用「打开链接」')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final localList = items.where((e) => e['kind'] == 'local').toList();
    final chList = items.where((e) => e['kind'] != 'local').toList();
    return Scaffold(
      appBar: AppBar(title: const Text('一键听 · 我的电台与声音')),
      body: ListView(padding: const EdgeInsets.all(14), children: [
        Card(color: const Color(0xFFEDF3EA), child: Padding(padding: const EdgeInsets.all(12), child: Text(
          '把喜欢听的歌、念经音频、播客或喜马拉雅栏目放进这一页：本地音频点一下直接唱/念，外部栏目点一下直达 App 或网页。收藏会自动跟随「Wi-Fi 同步」在手机电脑间共享。',
          style: TextStyle(fontSize: 12, color: Util.ink(context), height: 1.5)))),
        SwitchListTile(dense: true, contentPadding: EdgeInsets.zero, title: const Text('本地音频循环播放', style: TextStyle(fontSize: 13)),
          value: looping, onChanged: (v) => setState(() { looping = v; _player.setReleaseMode(v ? ReleaseMode.loop : ReleaseMode.release); })),
        Row(children: [
          Expanded(child: Text('本地音频（点一下就放）', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Util.ink(context)))),
          TextButton.icon(onPressed: _addLocal, icon: const Icon(Icons.audio_file, size: 16), label: const Text('添加音频')),
        ]),
        for (final it in localList) Card(child: ListTile(
          leading: CircleAvatar(radius: 18, backgroundColor: Util.purple(context),
              child: Icon(playingId == it['id'] ? Icons.stop : Icons.play_arrow, color: Colors.white, size: 20)),
          title: Text(it['name'] as String? ?? '', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          subtitle: Text(playingId == it['id'] ? '正在播放…（再点一次停止）' : '本地音频', style: TextStyle(fontSize: 11, color: playingId == it['id'] ? Util.purple(context) : Util.ink2(context))),
          trailing: IconButton(icon: Icon(Icons.close, size: 18, color: Util.red(context)), onPressed: () async {
            if (playingId == it['id']) { await _player.stop(); playingId = null; }
            items.removeWhere((x) => x['id'] == it['id']); await _save(); _load();
          }),
          onTap: () => _tapPlay(it),
        )),
        if (localList.isEmpty) Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Text('还没有本地音频，点右上角「添加音频」选手机里的 mp3/m4a', style: TextStyle(fontSize: 11, color: Util.ink2(context)))),
        const Divider(height: 28),
        Row(children: [
          Expanded(child: Text('栏目直达（喜马拉雅 / 念经 App / 音乐）', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Util.ink(context)))),
          TextButton.icon(onPressed: _addChannel, icon: const Icon(Icons.add_link, size: 16), label: const Text('添加栏目')),
        ]),
        for (final it in chList) Card(child: ListTile(
          leading: Icon(it['kind'] == 'url' ? Icons.open_in_new : Icons.apps, color: Util.purple(context)),
          title: Text(it['name'] as String? ?? '', style: const TextStyle(fontSize: 14)),
          subtitle: Text(it['kind'] == 'url' ? (it['value'] as String? ?? '') : '直达 App：${it['value']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11)),
          trailing: IconButton(icon: Icon(Icons.close, size: 18, color: Util.red(context)), onPressed: () async {
            items.removeWhere((x) => x['id'] == it['id']); await _save(); _load();
          }),
          onTap: () => _tapPlay(it),
        )),
        if (chList.isEmpty) Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Text('例：添加「喜马拉雅·常听专辑」（填专辑网址）或「直达喜马拉雅」（点 App 图标直接跳过去，进你收藏的专辑听）。微信小程序没有对外直接跳转接口，可先点「直达微信」。', style: TextStyle(fontSize: 11, color: Util.ink2(context), height: 1.5))),
      ]),
    );
  }
}

// ======================= 今天页顶部的功能工具箱卡片 =======================
class P2ToolboxCard extends StatelessWidget {
  final VoidCallback onChanged;
  const P2ToolboxCard({super.key, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final entries = <_ToolEntry>[
      _ToolEntry('四象限', Icons.grid_view_outlined, const Color(0xFFA63A50), () => QuadrantPage(onChanged: onChanged)),
      _ToolEntry('番茄钟', Icons.timer_outlined, const Color(0xFF5B4B8A), () => PomodoroPage(onChanged: onChanged)),
      _ToolEntry('习惯打卡', Icons.task_alt, const Color(0xFF4C7A5A), () => const HabitsPage()),
      _ToolEntry('每周回顾', Icons.date_range, const Color(0xFF2F6F8F), () => WeeklyReviewPage(onChanged: onChanged)),
      _ToolEntry('每日经典', Icons.menu_book_outlined, const Color(0xFFD9A441), () => DailyQuotesPage(onChanged: onChanged)),
      _ToolEntry('一键听', Icons.headphones, const Color(0xFF5B4B8A), () => const OneListenPage()),
      _ToolEntry('固定模板', Icons.content_copy_outlined, const Color(0xFF4C7A5A), () => TemplatesPage(onChanged: onChanged)),
      _ToolEntry('全局搜索', Icons.manage_search, const Color(0xFF2F6F8F), () => TaskSearchPage(onChanged: onChanged)),
    ];
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(padding: const EdgeInsets.fromLTRB(10, 6, 6, 8), child: Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.widgets_outlined, size: 15, color: Util.ink2(context)),
            const SizedBox(width: 4),
            Text('工具箱（左右滑看全部）', style: TextStyle(fontSize: 11, color: Util.ink2(context))),
          ]),
          const SizedBox(height: 4),
          SizedBox(height: 68, child: ListView(scrollDirection: Axis.horizontal, children: [
            for (final e in entries) InkWell(
              onTap: () async {
                await Navigator.push(context, MaterialPageRoute(builder: (_) => e.pageBuilder()));
                onChanged();
              },
              borderRadius: BorderRadius.circular(10),
              child: Container(width: 68, padding: const EdgeInsets.symmetric(vertical: 4), child: Column(
                mainAxisAlignment: MainAxisAlignment.center, children: [
                  Icon(e.icon, size: 24, color: e.color),
                  const SizedBox(height: 4),
                  Text(e.label, style: TextStyle(fontSize: 11, color: Util.ink(context)), overflow: TextOverflow.ellipsis),
                ])),
            ),
          ])),
        ],
      )),
    );
  }
}

class _ToolEntry {
  final String label; final IconData icon; final Color color; final Widget Function() pageBuilder;
  _ToolEntry(this.label, this.icon, this.color, this.pageBuilder);
}


// ======================= 设置页：闪念归位学习规则管理 =======================
class LearnRulesCard extends StatefulWidget {
  const LearnRulesCard({super.key});
  @override
  State<LearnRulesCard> createState() => _LearnRulesCardState();
}

class _LearnRulesCardState extends State<LearnRulesCard> {
  List<Map<String, dynamic>> rules = [];
  List<Cat> cats = [];
  List<NoteGroup> groups = [];
  bool expanded = false;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    final r = await loadLearnRules();
    cats = await DB.cats();
    groups = await DB.groups();
    if (mounted) setState(() => rules = r);
  }

  String _destDesc(Map r) {
    final kind = r['kind'] as String? ?? '';
    final id = (r['id'] as num?)?.toInt() ?? 0;
    if (kind == 'note') {
      for (final g in groups) { if (g.id == id) return '笔记库「${g.name}」'; }
      return '笔记分组 #$id';
    }
    if (id == 0) return '任务「未分类」';
    for (final c in cats) { if (c.id == id) return '分类「${c.name}」'; }
    return '分类 #$id';
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(padding: const EdgeInsets.all(12), child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(Icons.psychology_outlined, size: 20, color: Util.purple(context)),
            const SizedBox(width: 6),
            Expanded(child: Text('闪念「归错改一次就记住」规则（${rules.length} 条）',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Util.ink(context)))),
            TextButton(onPressed: () => setState(() => expanded = !expanded),
                child: Text(expanded ? '收起' : '查看/清理', style: const TextStyle(fontSize: 12))),
          ]),
          Text('在侧边栏小胶囊点「改归位」改一次后，App 会自动记住这句话开头的关键词；下次写带这个词的闪念就优先归到你要的位置。',
              style: TextStyle(fontSize: 11, color: Util.ink2(context), height: 1.4)),
          if (expanded && rules.isNotEmpty) ...[
            const Divider(height: 16),
            for (final r in rules.take(40)) ListTile(dense: true, contentPadding: EdgeInsets.zero,
              title: Text('关键词「${r['kw']}」 → ${_destDesc(r)}', style: const TextStyle(fontSize: 12)),
              trailing: IconButton(icon: const Icon(Icons.close, size: 16), onPressed: () async {
                rules.remove(r); await saveLearnRules(rules); _load();
              })),
            TextButton(onPressed: () async {
              await saveLearnRules([]); _load();
            }, child: Text('清空全部学习规则', style: TextStyle(color: Util.red(context), fontSize: 12))),
          ],
        ],
      )),
    );
  }
}
