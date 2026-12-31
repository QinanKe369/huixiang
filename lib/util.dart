// util.dart —— 通用小工具
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart' as p;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:audioplayers/audioplayers.dart';
import 'data.dart';
import 'notif.dart';
import 'dialogs.dart';
import 'pages.dart';

// 把选中的音频复制进 App 专属目录（App 卸载前一直在，系统播提醒音时可读）
Future<String?> stashAudio(String? pickedPath) async {
  if (pickedPath == null || pickedPath.isEmpty) return null;
  final src = File(pickedPath);
  if (!src.existsSync()) return pickedPath;
  try {
    final ext = p.extension(pickedPath).isEmpty ? '.audio' : p.extension(pickedPath);
    Directory? base;
    try { base = await getExternalStorageDirectory(); } catch (_) {}
    base ??= await getApplicationSupportDirectory();
    final dir = Directory(p.join(base.path, 'sounds'));
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final dest = p.join(dir.path, 'cat_${DateTime.now().millisecondsSinceEpoch}$ext');
    await src.copy(dest);
    return dest;
  } catch (_) {
    return pickedPath;
  }
}

class Util {
  static Color ink(BuildContext c) => Theme.of(c).colorScheme.onSurface;
  static Color ink2(BuildContext c) => Theme.of(c).colorScheme.onSurfaceVariant;
  static Color purple(BuildContext c) => Theme.of(c).colorScheme.primary;
  static Color red(BuildContext c) => Theme.of(c).colorScheme.error;
  static Color green(BuildContext c) => Theme.of(c).brightness == Brightness.dark
      ? const Color(0xFF7FAE8B) : const Color(0xFF4C7A5A);
  static Color gold(BuildContext c) => Theme.of(c).brightness == Brightness.dark
      ? const Color(0xFFE3BC6C) : const Color(0xFFD9A441);
  // 任务颜色色板（1~5 对应索引，0 = 无色）
  static const List<Color> taskPalette = [
    Color(0xFF5B4B8A), Color(0xFFA63A50), Color(0xFFD9A441), Color(0xFF4C7A5A),
    Color(0xFF2F6F8F),
  ];
  static Color? taskColor(BuildContext c, int idx) {
    if (idx < 1 || idx > taskPalette.length) return null;
    final base = taskPalette[idx - 1];
    return Theme.of(c).brightness == Brightness.dark
        ? Color.lerp(base, Colors.white, 0.28)! : base;
  }

  static String fmtDue(DateTime? d) {
    if (d == null) return '';
    final n = DateTime.now();
    final label = d.year == n.year && d.month == n.month && d.day == n.day
        ? '今天' : '${d.month}/${d.day}';
    return '$label ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }
  static String fmtMs(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.month}/${d.day} ${d.hour}:${d.minute}';
  }
  static String priLabel(int p) => p == 2 ? '高' : (p == 0 ? '低' : '中');

  static Future<String?> askText(BuildContext context, String title, {String? init}) async {
    final ctrl = TextEditingController(text: init ?? '');
    final r = await showDialog<String>(context: context, builder: (_) => AlertDialog(
      title: Text(title),
      content: TextField(controller: ctrl, autofocus: true),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(context, ctrl.text), child: const Text('确定')),
      ],
    ));
    return r;
  }
}

Future<String> getDbPath() async => DB.dbFilePath();

// 任务卡片：可选左侧颜色条（任务颜色），今日/清单共用
class TaskCard extends StatelessWidget {
  final int color;
  final Widget child;
  const TaskCard({super.key, required this.color, required this.child});
  @override
  Widget build(BuildContext context) {
    final col = Util.taskColor(context, color);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      color: Theme.of(context).colorScheme.surface,
      clipBehavior: Clip.antiAlias,
      child: IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (col != null) Container(width: 6, color: col),
        Expanded(child: child),
      ])),
    );
  }
}

// 某个分类的提醒方式小标签：振动 / 音乐图标（供卡片副标题用）
class CatAlertBadge extends StatelessWidget {
  final Cat? cat;
  final BuildContext context;
  const CatAlertBadge({super.key, required this.cat, required this.context});
  @override
  Widget build(BuildContext context) {
    if (cat == null) return const SizedBox.shrink();
    final hasSound = cat!.soundPath != null && cat!.soundPath!.isNotEmpty;
    final vibrateOff = cat!.vibrate == 2;
    if (!hasSound && !vibrateOff) return const SizedBox.shrink();
    final c = this.context;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      if (hasSound) Icon(Icons.music_note, size: 14, color: Util.purple(c)),
      if (hasSound && vibrateOff) const SizedBox(width: 4),
      if (vibrateOff) Icon(Icons.vibration, size: 14,
          color: Util.ink2(c)),
      if (vibrateOff) const Text('关振动', style: TextStyle(fontSize: 10)),
    ]);
  }
}

// 任务左右滑时的背景条（右滑=完成，左滑=删除）
Widget swipeBackground(BuildContext c, IconData icon, String label, Color color, Alignment align) {
  return Container(
    alignment: align,
    margin: const EdgeInsets.only(bottom: 8),
    padding: const EdgeInsets.symmetric(horizontal: 18),
    decoration: BoxDecoration(color: color.withOpacity(0.88), borderRadius: BorderRadius.circular(12)),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(icon, color: Colors.white, size: 20),
      const SizedBox(width: 6),
      Text(label, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
    ]),
  );
}

Future<void> openDetail(BuildContext context, Task t, VoidCallback onChanged) =>
    showTaskDetail(context, t, onChanged);

// ---- 闪念语音标记（与原生 FlashStore.voiceTagOf 格式一致：[hxvoice:路径|秒数]） ----
final RegExp voiceTagReg = RegExp(r'\[hxvoice:([^\]|]+)\|(\d+)\]');

String? voiceTagMatchOf(String s) => voiceTagReg.firstMatch(s)?.group(0);
String? voicePathOf(String s) => voiceTagReg.firstMatch(s)?.group(1);
int voiceDurOf(String s) => int.tryParse(voiceTagReg.firstMatch(s)?.group(2) ?? '') ?? 0;
String stripVoiceTag(String s) => s.replaceAll(voiceTagReg, '').trim();

// 语音播放小条（任务备注/笔记段落通用）
class VoiceNotePlayer extends StatefulWidget {
  final String tagRaw;
  const VoiceNotePlayer(this.tagRaw, {super.key});
  @override
  State<VoiceNotePlayer> createState() => _VoiceNotePlayerState();
}

class _VoiceNotePlayerState extends State<VoiceNotePlayer> {
  final AudioPlayer player = AudioPlayer();
  bool playing = false;
  late final String path = voicePathOf(widget.tagRaw) ?? '';
  late final int sec = voiceDurOf(widget.tagRaw);

  @override
  void initState() {
    super.initState();
    player.onPlayerComplete.listen((_) { if (mounted) setState(() => playing = false); });
  }

  @override
  void dispose() { player.dispose(); super.dispose(); }

  Future<void> _toggle() async {
    if (path.isEmpty) return;
    if (playing) {
      try { await player.stop(); } catch (_) {}
      if (mounted) setState(() => playing = false);
      return;
    }
    try {
      await player.play(DeviceFileSource(path));
      if (mounted) setState(() => playing = true);
    } catch (e) {
      if (mounted) {
        setState(() => playing = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('音频播放失败：$e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xFFE8F0F7), borderRadius: BorderRadius.circular(10)),
      child: Row(children: [
        const Icon(Icons.mic, size: 16, color: Color(0xFF2F6F8F)),
        const SizedBox(width: 5),
        Expanded(child: Text('语音原声（$sec 秒）', style: const TextStyle(fontSize: 12, color: Color(0xFF2F6F8F)))),
        TextButton(
          style: TextButton.styleFrom(visualDensity: VisualDensity.compact, foregroundColor: const Color(0xFF2F6F8F)),
          onPressed: _toggle,
          child: Text(playing ? '■ 停止' : '▶ 播放', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600))),
      ]),
    );
  }
}

Future<void> openGroup(BuildContext context, NoteGroup g, VoidCallback onChanged) async {
  Future<List<Map<String, Object?>>> loadItems() async =>
      (await DB.allChunks()).where((c) => c['groupId'] == g.id).toList();
  var items = await loadItems();
  if (!context.mounted) return;

  Future<void> addHandNote(void Function(void Function()) setSb) async {
    final ctrl = TextEditingController();
    final txt = await showDialog<String>(context: context, builder: (dctx) => AlertDialog(
      title: Text('写一段到「${g.name}」'),
      content: TextField(controller: ctrl, autofocus: true, minLines: 3, maxLines: 7,
          decoration: const InputDecoration(hintText: '输入笔记内容…')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dctx), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(dctx, ctrl.text.trim()), child: const Text('保存')),
      ]));
    if (txt == null || txt.isEmpty) return;
    try {
      final docId = items.isNotEmpty ? (items.first['docId'] as int) : await DB.addDoc('手记笔记');
      var maxOrd = 0;
      for (final e in items) { final o = (e['ord'] as int?) ?? 0; if (o > maxOrd) maxOrd = o; }
      await DB.addChunk(NoteChunk(docId: docId, groupId: g.id!, text: txt, ord: maxOrd + 1));
      await DB.logHistory('手写笔记', '「${txt.length > 30 ? txt.substring(0, 30) : txt}」→ 笔记库「${g.name}」');
      items = await loadItems();
      setSb(() {});
      onChanged();
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('保存失败：$e')));
      }
    }
  }

  await showModalBottomSheet(context: context, isScrollControlled: true, builder: (_) =>
    StatefulBuilder(builder: (ctx, setSb) => SafeArea(child: SizedBox(height: 540, child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(14, 12, 8, 4), child: Row(children: [
          Expanded(child: Text('「${g.name}」${items.length} 段', style: Theme.of(context).textTheme.titleMedium)),
          TextButton.icon(
            icon: const Icon(Icons.add, size: 16),
            label: const Text('写一段', style: TextStyle(fontSize: 12)),
            onPressed: () => addHandNote(setSb),
          ),
        ])),
        Expanded(child: ListView(padding: const EdgeInsets.fromLTRB(14, 4, 14, 14), children: [
          for (final c in items) Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: Padding(padding: const EdgeInsets.all(12), child: Column(
              crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (voiceTagMatchOf(c['text'] as String) != null)
                  VoiceNotePlayer(voiceTagMatchOf(c['text'] as String)!),
                if (stripVoiceTag(c['text'] as String).isNotEmpty)
                  Text(stripVoiceTag(c['text'] as String), style: const TextStyle(fontSize: 13, height: 1.5)),
                Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                  TextButton(child: const Text('换分组'), onPressed: () async {
                    final gs = await DB.groups();
                    if (!ctx.mounted) return;
                    final sel = await showModalBottomSheet<int>(context: ctx, builder: (_) => SafeArea(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        for (final gg in gs) ListTile(title: Text('移到「${gg.name}」'),
                            onTap: () => Navigator.pop(ctx, gg.id)),
                      ])));
                    if (sel != null) {
                      await DB.moveChunk(c['id'] as int, sel);
                      items = await loadItems();
                      setSb(() {});
                      onChanged();
                    }
                  }),
                  TextButton(child: Text('删除', style: TextStyle(color: Util.red(context))), onPressed: () async {
                    await DB.delChunk(c['id'] as int);
                    items = await loadItems();
                    setSb(() {});
                    onChanged();
                  }),
                ]),
              ]))),
          if (items.isEmpty) Center(child: Padding(padding: const EdgeInsets.all(24),
            child: Text('这个分组还没有段落，点右上角「写一段」或从闪念归位进来',
              style: TextStyle(color: Util.ink2(context))))),
        ])),
      ],
    )))));
}

Future<void> openTrash(BuildContext context, VoidCallback onChanged) =>
    Navigator.push(context, MaterialPageRoute(builder: (_) => TrashPage(onChanged: onChanged)));

// 分类提醒音 / 振动设置
Future<void> editCatAlert(BuildContext context, Cat c) async {
  await showModalBottomSheet(context: context, builder: (_) => _CatAlertSheet(c));
}

class _CatAlertSheet extends StatefulWidget {
  final Cat cat;
  const _CatAlertSheet(this.cat);
  @override
  State<_CatAlertSheet> createState() => _CatAlertSheetState();
}

class _CatAlertSheetState extends State<_CatAlertSheet> {
  late Cat c = widget.cat;
  final player = AudioPlayer();
  String? previewing;

  @override
  void dispose() { player.dispose(); super.dispose(); }

  Future<void> _togglePreview() async {
    final path = c.soundPath;
    if (path == null || path.isEmpty) return;
    if (previewing == path) {
      await player.stop();
      setState(() => previewing = null);
    } else {
      await player.play(DeviceFileSource(path));
      setState(() => previewing = path);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasSound = c.soundPath != null && c.soundPath!.isNotEmpty;
    return SafeArea(child: Padding(padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom),
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.all(16), children: [
          Text('「${c.name}」的提醒方式', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          RadioListTile<int>(title: const Text('振动跟随全局设置'), value: 0, groupValue: c.vibrate,
              onChanged: (v) => setState(() => c.vibrate = v!)),
          RadioListTile<int>(title: const Text('总是振动'), value: 1, groupValue: c.vibrate,
              onChanged: (v) => setState(() => c.vibrate = v!)),
          RadioListTile<int>(title: const Text('不振动'), value: 2, groupValue: c.vibrate,
              onChanged: (v) => setState(() => c.vibrate = v!)),
          const Divider(height: 20),
          ListTile(
            leading: const Icon(Icons.music_note),
            title: const Text('提醒音（本地音频，如念佛音频/音乐）'),
            subtitle: Text(hasSound ? c.soundPath!.split('/').last : '默认系统提示音'),
            trailing: hasSound ? Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(
                icon: Icon(previewing == c.soundPath ? Icons.stop : Icons.play_arrow,
                    color: Util.purple(context)),
                tooltip: previewing == c.soundPath ? '停止' : '试听',
                onPressed: _togglePreview,
              ),
              TextButton(child: const Text('清除'), onPressed: () async {
                await player.stop(); setState(() { previewing = null; c.soundPath = null; });
              }),
            ]) : null,
            onTap: () async {
              // 用系统文件选择：选音频文件（mp3/m4a/ogg）
              final picked = await pickAudioPath();
              if (picked != null) setState(() { previewing = null; c.soundPath = picked; });
            },
          ),
          const SizedBox(height: 8),
          FilledButton(onPressed: () async {
            final stashed = await stashAudio(c.soundPath);
            await DB.setCatAlert(c.id!, stashed, c.vibrate);
            await rescheduleAll();
            if (context.mounted) Navigator.pop(context);
          }, child: const Text('保存')),
        ])));
  }
}

// 分类顺序拖动排序页
class CategoryOrderPage extends StatefulWidget {
  const CategoryOrderPage({super.key});
  @override
  State<CategoryOrderPage> createState() => _CategoryOrderPageState();
}

class _CategoryOrderPageState extends State<CategoryOrderPage> {
  List<Cat> cats = [];
  @override
  void initState() { super.initState(); _load(); }
  Future<void> _load() async { cats = await DB.cats(); setState(() {}); }
  Future<void> _onReorder(int oldI, int newI) async {
    if (newI > oldI) newI -= 1;
    final moved = cats.removeAt(oldI);
    cats.insert(newI, moved);
    setState(() {});
    await DB.reorderCats(cats.map((c) => c.id!).toList());
  }
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('拖动调整分类顺序')),
      body: ReorderableListView(
        header: Padding(padding: const EdgeInsets.all(14), child: Text(
          '按住分类拖动到想要的位置，松手即保存。上面的分类在「今天」里排前面。',
          style: TextStyle(color: Util.ink2(context), fontSize: 13))),
        children: [
          for (final c in cats) ListTile(
            key: ValueKey(c.id),
            leading: const Icon(Icons.drag_handle),
            title: Text(c.name),
            trailing: c.soundPath != null && c.soundPath!.isNotEmpty
                ? const Icon(Icons.music_note, size: 18) : null,
          ),
        ],
        onReorder: _onReorder,
      ),
    );
  }
}
