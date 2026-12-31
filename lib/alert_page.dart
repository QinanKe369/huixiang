// alert_page.dart —— 全屏强提醒页（仅解锁使用手机时弹；锁屏不弹、不显示内容）
import 'package:flutter/material.dart';
import 'package:audioplayers/audioplayers.dart';
import 'data.dart';
import 'util.dart';
import 'echo.dart';
import 'notif.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'quotes_lib.dart';

class StrongAlertPage extends StatefulWidget {
  final Task task;
  final VoidCallback onHandled;
  const StrongAlertPage({super.key, required this.task, required this.onHandled});

  @override
  State<StrongAlertPage> createState() => _StrongAlertPageState();
}

class _StrongAlertPageState extends State<StrongAlertPage> {
  List<String> quotes = [];
  int quoteIdx = 0;
  String echoSource = '';
  VibSpec? spec;
  bool busy = false;
  final AudioPlayer _voicePlayer = AudioPlayer();
  bool _voicePlaying = false;

  @override
  void initState() {
    super.initState();
    _voicePlayer.onPlayerComplete.listen((_) {
      if (mounted) setState(() => _voicePlaying = false);
    });
    _start();
  }

  Future<void> _playVoiceNote(String tagRaw) async {
    final path = voicePathOf(tagRaw);
    if (path == null || path.isEmpty) return;
    try {
      if (_voicePlaying) {
        await _voicePlayer.stop();
        if (mounted) setState(() => _voicePlaying = false);
        return;
      }
      // 先停掉闹铃和震动，保证用户能听清自己的语音
      await stopForegroundAlert();
      try { await plugin.cancel(widget.task.id ?? 0); } catch (_) {}
      await _voicePlayer.stop();
      await _voicePlayer.play(DeviceFileSource(path));
      if (mounted) setState(() => _voicePlaying = true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('语音播放失败：$e')));
      }
    }
  }

  Future<void> _start() async {
    final t = widget.task;
    final s = await resolveVibSpec(t);
    // 关掉刚弹出的系统通知（避免系统渠道震动与我们的循环节奏叠加）
    try { await plugin.cancel(t.id ?? 0); } catch (_) {}
    // 取生效声音：跟随分类时也读一下分类音乐
    String? soundPath = t.taskSound;
    Cat? cat;
    try {
      final cats = await DB.cats();
      for (final c in cats) { if (c.id == t.catId) cat = c; }
    } catch (_) {}
    if ((soundPath == null || soundPath.isEmpty) && cat?.soundPath != null) {
      soundPath = cat!.soundPath;
    }
    final playSound = t.alertMode != 1 && t.alertMode != 3;
    spec = s;
    try {
      final p = await SharedPreferences.getInstance();
      final shuffleRest = p.getBool('echoShuffleRest') ?? false;
      final e = await resolveEcho(t, cat, random: shuffleRest, lockFirst: true);
      quotes = e.texts.where((s) => s.trim().isNotEmpty).take(6).toList();
      echoSource = e.sourceLabel;
      quoteIdx = 0;
    } catch (_) {}
    if (!mounted) return;
    setState(() {});
    await startForegroundAlert(onMs: s.onMs, offMs: s.offMs, soundPath: soundPath, sound: playSound);
  }

  @override
  void dispose() {
    _voicePlayer.dispose();
    stopForegroundAlert();
    super.dispose();
  }

  Future<void> _finish(String kind) async {
    if (busy) return;
    setState(() => busy = true);
    await stopForegroundAlert();
    try {
      if (kind == 'done') {
        final tasks = await DB.tasks();
        final fresh = tasks.where((x) => x.id == widget.task.id).firstOrNull;
        if (fresh != null && !fresh.done) await DB.toggleDone(fresh);
        await cancelTaskNotifications(widget.task.id!); // 完成：取消所有后续补提醒
      } else if (kind == 'snooze') {
        await cancelTaskNotifications(widget.task.id!);
        await snoozeTask10Min(widget.task); // 10 分钟后重新提醒
      } else {
        // 知道了：只停本次震动/音乐，后续若排了补提醒仍按设定执行
        try { await plugin.cancel(widget.task.id ?? 0); } catch (_) {}
      }
    } catch (_) {}
    if (mounted) Navigator.of(context).pop(kind);
    widget.onHandled();
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.task;
    final s = spec ?? const VibSpec('强提醒', 1000, 500, 60, 2, 2);
    return PopScope(
      onPopInvoked: (didPop) { if (didPop) stopForegroundAlert(); },
      child: Scaffold(
        backgroundColor: const Color(0xFF4B3D78),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                const Icon(Icons.notifications_active, color: Color(0xFFFFD97D), size: 26),
                const SizedBox(width: 8),
                Text('回响 · 到点提醒', style: TextStyle(color: Colors.white.withOpacity(0.9), fontSize: 16)),
              ]),
              const Spacer(),
              Text(t.title, style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w700, height: 1.3)),
              if (voiceTagMatchOf(t.note) != null) ...[
                const SizedBox(height: 22),
                Material(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () => _playVoiceNote(voiceTagMatchOf(t.note)!),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
                      child: Row(children: [
                        CircleAvatar(
                          radius: 24,
                          backgroundColor: const Color(0xFF4B3D78),
                          child: Icon(_voicePlaying ? Icons.stop : Icons.play_arrow, color: Colors.white, size: 30),
                        ),
                        const SizedBox(width: 14),
                        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(_voicePlaying ? '正在播放你的语音…（点按停止）' : '▶ 播放我的语音提醒（${voiceDurOf(t.note)}秒）',
                              style: const TextStyle(color: Color(0xFF2E234D), fontSize: 18, fontWeight: FontWeight.w700)),
                          const SizedBox(height: 3),
                          const Text('点一下会暂停闹铃声，专心听原声', style: TextStyle(color: Colors.black54, fontSize: 12)),
                        ])),
                      ]),
                    ),
                  ),
                ),
              ],
              if (stripVoiceTag(t.note).isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(stripVoiceTag(t.note),
                    style: const TextStyle(color: Color(0xFFF6F2FF), fontSize: 19, height: 1.5)),
              ],
              if (quotes.isNotEmpty) ...[
                const SizedBox(height: 20),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.white.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('第 ${quoteIdx + 1} / ${quotes.length} 句${quotes.length > 1 && quoteIdx == 0 ? '（第 1 句最重磅）' : ''} · $echoSource',
                        maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: Colors.white.withOpacity(0.78), fontSize: 12)),
                    const SizedBox(height: 8),
                    Text(stripVoiceTag(quotes[quoteIdx]), style: const TextStyle(color: Color(0xFFF6F2FF), fontSize: 19, height: 1.6)),
                    if (quotes.length > 1) Padding(padding: const EdgeInsets.only(top: 10), child: Row(children: [
                      TextButton(onPressed: quoteIdx > 0 ? () => setState(() => quoteIdx--) : null,
                          child: const Text('上一句', style: TextStyle(color: Colors.white))),
                      const Spacer(),
                      TextButton(onPressed: () async {
                        final body = stripVoiceTag(quotes[quoteIdx]);
                        if (body.isNotEmpty) await TtsSpeaker.speakChinese(body);
                      }, child: const Text('🔊 朗读', style: TextStyle(color: Color(0xFFFFD97D)))),
                      const Spacer(),
                      TextButton(onPressed: quoteIdx + 1 < quotes.length ? () => setState(() => quoteIdx++) : null,
                          child: const Text('下一句', style: TextStyle(color: Colors.white))),
                    ])),
                  ]),
                ),
              ],
              const Spacer(),
              Text(vibSpecSummary(s), textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white.withOpacity(0.72), fontSize: 13)),
              const SizedBox(height: 18),
              SizedBox(height: 56, child: FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: const Color(0xFF8ED0A5), foregroundColor: const Color(0xFF18301F)),
                icon: const Icon(Icons.check, size: 26),
                label: Text(busy ? '处理中…' : '完成', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                onPressed: busy ? null : () => _finish('done'),
              )),
              const SizedBox(height: 12),
              SizedBox(height: 52, child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Colors.white54, width: 1.5)),
                icon: const Icon(Icons.snooze, size: 22),
                label: const Text('稍后 10 分钟再提醒', style: TextStyle(fontSize: 17)),
                onPressed: busy ? null : () => _finish('snooze'),
              )),
              const SizedBox(height: 8),
              TextButton(
                onPressed: busy ? null : () => _finish('know'),
                child: const Text('知道了（只停本次震动和铃声）', style: TextStyle(color: Colors.white70, fontSize: 15)),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
