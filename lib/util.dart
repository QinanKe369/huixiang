// util.dart —— 通用小工具
import 'dart:async';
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
import 'notes_ui.dart';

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
  /// 中文时段钟点，如「上午11:00」「下午4:00」
  static String fmtCnClock(DateTime d) {
    final h = d.hour;
    final period = h < 6 ? '凌晨' : (h < 9 ? '早上' : (h < 12 ? '上午' : (h == 12 ? '中午' : (h < 18 ? '下午' : '晚上'))));
    final h12 = h % 12 == 0 ? 12 : h % 12;
    return '$period$h12:${d.minute.toString().padLeft(2, '0')}';
  }
  /// 任务时间显示：有结束时间（时间段）时显示「今天 上午11:00–下午4:00」，否则同 fmtDue
  static String fmtDueRange(DateTime? start, DateTime? end) {
    if (start == null) return '';
    if (end == null || !end.isAfter(start)) return fmtDue(start);
    final n = DateTime.now();
    final label = start.year == n.year && start.month == n.month && start.day == n.day
        ? '今天' : '${start.month}/${start.day}';
    if (start.year == end.year && start.month == end.month && start.day == end.day) {
      return '$label ${fmtCnClock(start)}–${fmtCnClock(end)}';
    }
    return '$label ${fmtCnClock(start)} – ${end.month}/${end.day} ${fmtCnClock(end)}';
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
  await Navigator.push(context, MaterialPageRoute(builder: (_) => GroupNotesPage(group: g)));
  onChanged();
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

// ---- 任务/待办专用语音原声录制组件（独立 hx/task_voice 通道，与主页闪念录音通道隔离） ----
final MethodChannel taskVoiceChannel = const MethodChannel('hx/task_voice');
final MethodChannel hxAlertVoiceChannel = const MethodChannel('hx/alert');

TaskVoiceRecorderBoxState? _activeTaskVoiceBox;
bool _taskVoiceHandlerBound = false;

void _ensureTaskVoiceHandler() {
  if (_taskVoiceHandlerBound) return;
  _taskVoiceHandlerBound = true;
  taskVoiceChannel.setMethodCallHandler((call) async {
    final st = _activeTaskVoiceBox;
    if (st == null) return null;
    await st._onVoiceEvent(call);
    return null;
  });
}

class TaskVoiceRecorderBox extends StatefulWidget {
  final String? initialTag;
  final ValueChanged<String?>? onChanged;
  final String label;
  const TaskVoiceRecorderBox({super.key, this.initialTag, this.onChanged, this.label = '录语音提醒（直接说话，不用打字）'});

  @override
  State<TaskVoiceRecorderBox> createState() => TaskVoiceRecorderBoxState();
}

class TaskVoiceRecorderBoxState extends State<TaskVoiceRecorderBox> {
  String? _tag;
  bool rec = false;
  int sec = 0;
  bool busy = false;
  Completer<void>? _stopCompleter;

  @override
  void initState() {
    super.initState();
    _tag = widget.initialTag;
    _ensureTaskVoiceHandler();
  }

  @override
  void dispose() {
    if (_activeTaskVoiceBox == this) {
      _activeTaskVoiceBox = null;
      if (rec) {
        taskVoiceChannel.invokeMethod('stopTaskVoice', {'save': true}).catchError((_) {});
      }
    }
    super.dispose();
  }

  String? get voiceTag => _tag;

  Future<void> _onVoiceEvent(MethodCall call) async {
    if (call.method == 'onTaskVoiceTick') {
      final m = call.arguments as Map?;
      final s = (m?['sec'] as num?)?.toInt() ?? 0;
      if (mounted) setState(() => sec = s);
    } else if (call.method == 'onTaskVoiceStopped') {
      final m = (call.arguments as Map?) ?? const {};
      final ok = m['ok'] == true;
      final path = (m['filePath'] as String?) ?? '';
      final dur = (m['sec'] as num?)?.toInt() ?? 1;
      final cancelled = m['cancelled'] == true;
      final msg = (m['msg'] as String?) ?? '';
      _activeTaskVoiceBox = null;
      if (mounted) {
        setState(() {
          rec = false;
          busy = false;
          sec = 0;
          if (ok && path.isNotEmpty) {
            _tag = '[hxvoice:$path|${dur < 1 ? 1 : dur}]';
          }
        });
        if (ok && _tag != null) widget.onChanged?.call(_tag);
        if (!ok && !cancelled && msg.isNotEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
        }
      }
      if (_stopCompleter != null && !_stopCompleter!.isCompleted) {
        _stopCompleter!.complete();
      }
      _stopCompleter = null;
    }
  }

  Future<bool> _ensureMic() async {
    try {
      final r = await hxAlertVoiceChannel.invokeMethod('ensureMicPermission');
      return r == true;
    } catch (_) {
      return false;
    }
  }

  Future<void> startRec() async {
    if (busy) return;
    if (!Platform.isAndroid) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('电脑版请直接打字备注（支持 #标签）')));
      return;
    }
    setState(() => busy = true);
    final okMic = await _ensureMic();
    if (!okMic) {
      if (mounted) {
        setState(() => busy = false);
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('请先允许麦克风权限再录音')));
      }
      return;
    }
    try {
      final res = await taskVoiceChannel.invokeMethod('startTaskVoice');
      final m = res is Map ? res : const {};
      if (!mounted) return;
      if (m['ok'] == true) {
        _activeTaskVoiceBox = this;
        setState(() { rec = true; busy = false; sec = 0; });
      } else {
        setState(() => busy = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${m['msg'] ?? '无法开始录音'}')));
      }
    } catch (e) {
      if (mounted) {
        setState(() => busy = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('录音启动失败：$e')));
      }
    }
  }

  Future<void> stopRec({bool save = true}) async {
    if (!rec) return;
    try {
      await taskVoiceChannel.invokeMethod('stopTaskVoice', {'save': save});
    } catch (_) {
      if (mounted) setState(() { rec = false; busy = false; });
    }
  }

  /// 保存前调用：若还在录音则先自动完成录音，并等到拿到语音标记（超时兜底）
  Future<String?> ensureStopped() async {
    if (rec) {
      _stopCompleter = Completer<void>();
      await stopRec(save: true);
      try {
        await _stopCompleter?.future.timeout(const Duration(seconds: 10));
      } catch (_) {}
      _stopCompleter = null;
    }
    return _tag;
  }

  String _fmt(int s) => '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    if (rec) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0xFFFDECEA), borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFF0B4AE)),
        ),
        child: Row(children: [
          const Icon(Icons.mic, color: Color(0xFFD93025), size: 20),
          const SizedBox(width: 6),
          Expanded(child: Text('正在录音 ${_fmt(sec)}', style: const TextStyle(color: Color(0xFFD93025), fontWeight: FontWeight.w600, fontSize: 14))),
          FilledButton(
            style: FilledButton.styleFrom(visualDensity: VisualDensity.compact, backgroundColor: const Color(0xFFD93025)),
            onPressed: () => stopRec(save: true),
            child: const Text('完成录音', style: TextStyle(fontSize: 12)),
          ),
          TextButton(
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            onPressed: () => stopRec(save: false),
            child: const Text('丢弃', style: TextStyle(fontSize: 12, color: Colors.grey)),
          ),
        ]),
      );
    }
    if (_tag != null) {
      return Row(children: [
        Expanded(child: VoiceNotePlayer(_tag!)),
        IconButton(
          tooltip: '重新录',
          visualDensity: VisualDensity.compact,
          onPressed: busy ? null : startRec,
          icon: const Icon(Icons.refresh, size: 18),
        ),
        IconButton(
          tooltip: '移除语音',
          visualDensity: VisualDensity.compact,
          onPressed: busy ? null : () { setState(() => _tag = null); widget.onChanged?.call(null); },
          icon: const Icon(Icons.close, size: 18, color: Colors.grey),
        ),
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      OutlinedButton.icon(
        style: OutlinedButton.styleFrom(
          foregroundColor: const Color(0xFF5A4694),
          side: const BorderSide(color: Color(0xFFB7A8E3)),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        ),
        icon: busy
            ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.mic, size: 18),
        label: Text(widget.label, style: const TextStyle(fontSize: 13)),
        onPressed: busy ? null : startRec,
      ),
      Padding(
        padding: const EdgeInsets.only(top: 3, left: 4),
        child: Text('原声保存不转文字，不会听错字；到点提醒时可点击播放',
            style: TextStyle(fontSize: 11, color: Util.ink2(context))),
      ),
    ]);
  }
}
