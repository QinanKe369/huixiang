// main.dart —— 回响 App 入口：底部导航 + 页面左右滑动 + 全屏强提醒调度
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'notif.dart';
import 'pages.dart';
import 'dialogs.dart';
import 'data.dart';
import 'alert_page.dart';
import 'sidebar.dart';
import 'util.dart';
import 'sync_lan.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try { await initNotif(); } catch (_) {}
  runApp(const HuixiangApp());
}

class HuixiangApp extends StatefulWidget {
  const HuixiangApp({super.key});
  @override
  State<HuixiangApp> createState() => _HuixiangAppState();
}

class _HuixiangAppState extends State<HuixiangApp> {
  bool dark = false;
  @override
  void initState() { super.initState(); _loadTheme(); }
  Future<void> _loadTheme() async {
    final p = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() => dark = p.getBool('dark') ?? false);
  }
  ThemeData _theme(bool d) {
    final bg = d ? const Color(0xFF2E2E2E) : const Color(0xFFEDF3EA);
    final card = d ? const Color(0xFF383838) : const Color(0xFFFBFDF9);
    final ink = d ? const Color(0xFFDEDEDE) : const Color(0xFF24322A);
    final ink2 = d ? const Color(0xFFA6A6A6) : const Color(0xFF7C8B7F);
    final purple = d ? const Color(0xFFA99BD4) : const Color(0xFF5B4B8A);
    final red = d ? const Color(0xFFD08A96) : const Color(0xFFA63A50);
    final hi = d ? const Color(0xFF454545) : const Color(0xFFE6EDE2);
    return ThemeData(
      useMaterial3: true,
      brightness: d ? Brightness.dark : Brightness.light,
      scaffoldBackgroundColor: bg,
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF5B4B8A),
        brightness: d ? Brightness.dark : Brightness.light,
      ).copyWith(
        primary: purple, error: red, surface: card, onSurface: ink,
        onSurfaceVariant: ink2, surfaceContainerHighest: hi,
      ),
    );
  }
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '回响',
      debugShowCheckedModeBanner: false,
      theme: _theme(false),
      darkTheme: _theme(true),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: Home(onThemeChanged: (v) => setState(() => dark = v)),
    );
  }
}

class Home extends StatefulWidget {
  final ValueChanged<bool> onThemeChanged;
  const Home({super.key, required this.onThemeChanged});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with WidgetsBindingObserver {
  int page = 0; // 槽位：0 今天 1 清单 2 中央＋ 3 笔记库 4 设置
  int rev = 0;
  int? explicitCatId; // 用户在清单页明确点选的分类；null = 全部或未点选
  bool _animating = false;
  final _pc = PageController();
  Timer? _tick;
  bool _alertOpen = false;
  final List<_PendingAlert> _alertQueue = [];
  bool _draining = false;
  final Set<String> _seenRoundKeys = {};
  int _lastNativeRev = -1;
  bool _sigBusy = false;
  bool _detailOpening = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    onForegroundResponse = _onNotifResponse;
    // 前台定时器：仅在使用手机/停留在 App 内时运行 → 到点直接弹全屏强提醒
    _tick = Timer.periodic(const Duration(seconds: 5), (_) {
      _checkDueRounds();
      _checkExternalSignals();
    });
    SharedPreferences.getInstance().then((p) { _lastNativeRev = p.getInt('native_rev') ?? 0; });
    // 启动局域网 Wi-Fi 双端同步服务（默认开启，可在设置里关）；合并到新数据时只刷 UI 不重复重排闹钟
    LanSync.instance.autoStartIfEnabled().catchError((_) {});
    LanSync.instance.listeners.add(_onLanMerged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkColdStartLaunch());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 从侧边栏/通知栏速记完回到 App：立即重读数据库刷新所有页面，并同步闹钟
    if (state == AppLifecycleState.resumed) {
      reload();
      _checkDueRounds();
      _checkExternalSignals();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    LanSync.instance.listeners.remove(_onLanMerged);
    if (onForegroundResponse == _onNotifResponse) onForegroundResponse = null;
    _tick?.cancel();
    stopForegroundAlert();
    _pc.dispose();
    super.dispose();
  }

  void _onLanMerged() { if (mounted) setState(() => rev++); }

  void reload() {
    rescheduleAll().catchError((_) {});
    if (mounted) setState(() => rev++);
  }

  // 检查侧边栏/通知栏/小组件的原生改动与「点桌面任务查看详情」请求
  Future<void> _checkExternalSignals() async {
    if (_sigBusy || !mounted) return;
    _sigBusy = true;
    try {
      final p = await SharedPreferences.getInstance();
      final r = p.getInt('native_rev') ?? 0;
      if (_lastNativeRev >= 0 && r != _lastNativeRev) {
        _lastNativeRev = r;
        if (mounted) setState(() => rev++); // 原生写库已处理闹钟/取消闹钟，这里只刷新 UI 不重复重排
      } else {
        _lastNativeRev = r;
      }
      final tid = await consumePendingOpenTask();
      if (tid != null && tid > 0 && mounted && !_detailOpening) {
        final t = await _findTask(tid);
        if (t != null && mounted) {
          _detailOpening = true;
          try { await openDetail(context, t, reload); }
          finally { _detailOpening = false; }
        }
      }
    } catch (_) {} finally { _sigBusy = false; }
  }

  Future<void> _checkColdStartLaunch() async {
    try {
      final d = await plugin.getNotificationAppLaunchDetails();
      if (d != null && d.didNotificationLaunchApp && d.notificationResponse != null) {
        final r = d.notificationResponse!;
        _onNotifResponse(r.actionId ?? '', r.payload, r.id ?? 0);
      }
    } catch (_) {}
  }

  Future<Task?> _findTask(int id) async {
    try {
      final all = await DB.tasks();
      for (final t in all) { if (t.id == id) return t; }
    } catch (_) {}
    return null;
  }

  Future<void> _onNotifResponse(String actionId, String? payload, int notifId) async {
    if (actionId == 'stop') { await stopForegroundAlert(); return; }
    final tid = parseTaskIdFromPayload(payload);
    if (tid == null || tid <= 0) return;
    final t = await _findTask(tid);
    if (t == null) return;
    // 这条通知是开始提醒还是结束提醒：结束通知 id = 55000000 + taskId，开始通知 id = taskId
    final isEndNotif = notifId >= 55000000 && notifId < 60000000 && notifId - 55000000 == tid;
    final bool startTrigger = t.isRange &&
        (isEndNotif ? false : (notifId == tid ? true : isRangeStartPending(t)));
    if (actionId == 'done') {
      if (startTrigger) {
        // 时间段「开始提醒」：只确认开始，不划掉任务，任务留待办，结束提醒保留
        await ackRangeStart(t);
      } else {
        if (!t.done) await DB.toggleDone(t);
        await cancelTaskNotifications(tid);
      }
      reload();
      return;
    }
    if (actionId == 'snooze10') {
      if (startTrigger) {
        await ackRangeStart(t); // 只停开始这一次，结束提醒保留
        await snoozeTask10Min(t);
      } else {
        await cancelTaskNotifications(tid);
        await snoozeTask10Min(t);
      }
      reload();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已延后 10 分钟再提醒')));
      return;
    }
    // 点击通知正文 / 全屏 intent 拉起：打开全屏强提醒页（带上是开始还是结束通知）
    final bool? endTrigger = t.isRange ? (isEndNotif ? true : (notifId == tid ? false : null)) : null;
    await _openAlert(t, force: true, endTrigger: endTrigger);
  }

  Future<void> _checkDueRounds() async {
    if (!mounted) return;
    if (!await strongAlertEnabled()) return;
    List<Task> tasks;
    try { tasks = await DB.tasks(); } catch (_) { return; }
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final t in tasks) {
      final id = t.id;
      if (id == null || t.done || t.deletedAtMs != null || t.dueMs == null) continue;
      // 每条提醒带上触发来源：(触发时间, 是否结束提醒)
      final triggers = <(int, bool)>[(t.dueMs!, false)];
      if (t.isRange) {
        // 时间段任务：开始、结束各弹一次（不叠加补提醒）
        triggers.add((t.endMs!, true));
      } else {
        final spec = await resolveVibSpec(t);
        if (spec.gapMin > 0 && spec.repeatMax > 0) {
          final n = spec.repeatMax.clamp(0, 5);
          for (var k = 1; k <= n; k++) {
            triggers.add((t.dueMs! + k * spec.gapMin * 60000, false));
          }
        }
      }
      for (final (tr, isEnd) in triggers) {
        final key = '${id}_$tr';
        if (tr <= now && now - tr < 45000 && !_seenRoundKeys.contains(key)) {
          _seenRoundKeys.add(key);
          // 同一分钟有另一条提醒正在弹时不丢弃：排队，等当前提醒处理完立刻接着弹
          _queueAlert(id, isEnd);
        }
      }
    }
    if (!_alertOpen) await _drainAlertQueue();
  }

  void _queueAlert(int taskId, bool endTrigger) {
    if (_alertQueue.any((e) => e.taskId == taskId && e.endTrigger == endTrigger)) return;
    if (_alertQueue.length >= 12) return;
    _alertQueue.add(_PendingAlert(taskId, endTrigger));
  }

  Future<void> _drainAlertQueue() async {
    if (_draining || _alertOpen || !mounted) return;
    _draining = true;
    try {
      while (mounted && !_alertOpen && _alertQueue.isNotEmpty) {
        final item = _alertQueue.removeAt(0);
        final t = await _findTask(item.taskId);
        if (t == null || t.done || t.deletedAtMs != null) continue;
        if (item.endTrigger && !t.isRange) continue;
        await _openAlert(t, force: true, endTrigger: t.isRange ? item.endTrigger : null);
      }
    } finally { _draining = false; }
  }

  Future<void> _openAlert(Task t, {required bool force, bool? endTrigger}) async {
    if (_alertOpen) {
      // 已有提醒正在显示：这次排队，不丢（例如上一条的结束提醒 + 下一条的开始提醒同一分钟到点）
      final id = t.id;
      if (id != null) _queueAlert(id, endTrigger == true);
      return;
    }
    if (!force) {
      if (!await strongAlertEnabled()) return;
    }
    _alertOpen = true;
    try {
      await Navigator.of(context).push(MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => StrongAlertPage(task: t, endTrigger: endTrigger, onHandled: reload),
      ));
    } finally {
      _alertOpen = false;
      // 排在后面的提醒接着弹
      if (_alertQueue.isNotEmpty && mounted) {
        Future.microtask(() { if (mounted) _drainAlertQueue(); });
      }
    }
  }

  Future<void> _goto(int slot) async {
    if (slot == 2) {
      // 铁规矩：只有「清单」页明确点选了具体分类才默认带入；「今天」页录入一律未分类(0)
      final initCat = (page == 1 && explicitCatId != null && explicitCatId! > 0)
          ? explicitCatId : null;
      openQuickAdd(context, reload, initialCatId: initCat);
      return;
    }
    if (page == slot) return;
    final p = slot <= 1 ? slot : slot - 1;
    setState(() => page = slot);
    if (!_pc.hasClients) return;
    _animating = true;
    await _pc.animateToPage(p,
        duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic);
    _animating = false;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: PageView(
        controller: _pc,
        onPageChanged: (i) {
          if (_animating) return;
          setState(() => page = i <= 1 ? i : i + 1);
        },
        children: [
          TodayPage(onChanged: reload, rev: rev),
          ListsPage(onChanged: reload, rev: rev,
              onSelCat: (id) { explicitCatId = (id != null && id > 0) ? id : null; }),
          NotesPage(onChanged: reload, rev: rev),
          SettingsPage(onChanged: reload, rev: rev, onTheme: widget.onThemeChanged),
        ],
      ),
      bottomNavigationBar: _bottomBar(context),
    );
  }

  // 底部导航：保持当前已确认的齐平内嵌样式不动
  Widget _bottomBar(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final inset = MediaQuery.of(context).padding.bottom;
    Widget item(int slot, IconData icon, String label) {
      final on = page == slot;
      final col = on ? cs.primary : cs.onSurfaceVariant;
      return Expanded(child: InkWell(
        onTap: () => _goto(slot),
        child: Column(mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 24, color: col),
          const SizedBox(height: 2),
          Text(label, style: TextStyle(fontSize: 11, color: col,
              fontWeight: on ? FontWeight.w600 : FontWeight.w400)),
        ]),
      ));
    }
    return Container(
      height: 68 + inset,
      decoration: BoxDecoration(
        color: cs.surface,
        boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.08), blurRadius: 8)],
      ),
      padding: EdgeInsets.only(bottom: inset),
      child: Row(children: [
        item(0, Icons.today_outlined, '今天'),
        item(1, Icons.list_alt_outlined, '清单'),
        Expanded(child: Center(child: GestureDetector(
          onTap: () => _goto(2),
          child: Container(
            width: 46, height: 46,
            decoration: BoxDecoration(shape: BoxShape.circle, color: cs.primary),
            child: const Icon(Icons.add, color: Colors.white, size: 26),
          ),
        ))),
        item(3, Icons.auto_stories_outlined, '笔记库'),
        item(4, Icons.settings_outlined, '设置'),
      ]),
    );
  }
}

/// 待弹出的强提醒（同一分钟多条提醒排队用，避免上一条的结束提醒把下一条的开始提醒挤掉）
class _PendingAlert {
  final int taskId;
  final bool endTrigger;
  _PendingAlert(this.taskId, this.endTrigger);
}
