// util.dart —— 通用小工具
import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart' as p;
import 'package:flutter/services.dart';
import 'data.dart';
import 'notif.dart';
import 'dialogs.dart';
import 'pages.dart';

class Util {
  static Color ink(BuildContext c) => Theme.of(c).colorScheme.onSurface;
  static Color ink2(BuildContext c) => Theme.of(c).colorScheme.onSurfaceVariant;
  static Color purple(BuildContext c) => Theme.of(c).colorScheme.primary;
  static Color red(BuildContext c) => Theme.of(c).colorScheme.error;
  static Color green(BuildContext c) => Theme.of(c).brightness == Brightness.dark
      ? const Color(0xFF7FAE8B) : const Color(0xFF4C7A5A);
  static Color gold(BuildContext c) => Theme.of(c).brightness == Brightness.dark
      ? const Color(0xFFE3BC6C) : const Color(0xFFD9A441);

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

Future<String> getDbPath() async {
  final dir = await getDatabasesPath();
  return p.join(dir, 'huixiang.db');
}

Future<void> openDetail(BuildContext context, Task t, VoidCallback onChanged) =>
    showTaskDetail(context, t, onChanged);

Future<void> openGroup(BuildContext context, NoteGroup g, VoidCallback onChanged) async {
  final chunks = (await DB.allChunks()).where((c) => c['groupId'] == g.id).toList();
  if (!context.mounted) return;
  await showModalBottomSheet(context: context, isScrollControlled: true, builder: (_) =>
    SafeArea(child: SizedBox(height: 520, child: ListView(padding: const EdgeInsets.all(14), children: [
      Text('「${g.name}」${chunks.length} 段', style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 8),
      for (final c in chunks) Card(
        margin: const EdgeInsets.only(bottom: 8),
        child: Padding(padding: const EdgeInsets.all(12), child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(c['text'] as String, style: const TextStyle(fontSize: 13, height: 1.5)),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              TextButton(child: const Text('换分组'), onPressed: () async {
                final gs = await DB.groups();
                final sel = await showModalBottomSheet<int>(context: context, builder: (_) => SafeArea(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    for (final gg in gs) ListTile(title: Text('移到「${gg.name}」'),
                        onTap: () => Navigator.pop(context, gg.id)),
                  ])));
                if (sel != null) { await DB.moveChunk(c['id'] as int, sel); Navigator.pop(context); onChanged(); }
              }),
              TextButton(child: Text('删除', style: TextStyle(color: Util.red(context))), onPressed: () async {
                await DB.delChunk(c['id'] as int); Navigator.pop(context); onChanged();
              }),
            ]),
          ]))),
      if (chunks.isEmpty) Center(child: Text('这个分组还没有段落', style: TextStyle(color: Util.ink2(context)))),
    ]))));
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
  @override
  Widget build(BuildContext context) {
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
            title: const Text('提醒音（本地音频）'),
            subtitle: Text(c.soundPath == null || c.soundPath!.isEmpty ? '默认系统提示音' : '已设置本地音频'),
            trailing: c.soundPath != null && c.soundPath!.isNotEmpty
                ? TextButton(child: const Text('清除'), onPressed: () => setState(() => c.soundPath = null))
                : null,
            onTap: () async {
              // 用系统文件选择：选音频文件（mp3/m4a/ogg）
              final picked = await pickAudioPath();
              if (picked != null) setState(() => c.soundPath = picked);
            },
          ),
          const SizedBox(height: 8),
          FilledButton(onPressed: () async {
            await DB.setCatAlert(c.id!, c.soundPath, c.vibrate);
            await rescheduleAll();
            if (context.mounted) Navigator.pop(context);
          }, child: const Text('保存')),
        ])));
  }
}
