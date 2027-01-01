// notif.dart —— 准点系统通知 + 间隔/持续震动 + 未处理补提醒 + 提前提醒 + 通知按钮 + 前台强提醒循环
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io';
import 'dart:typed_data';
import 'data.dart';
import 'echo.dart';
import 'sidebar.dart';

final plugin = FlutterLocalNotificationsPlugin();

AndroidFlutterLocalNotificationsPlugin? get _androidImpl =>
    plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

// 前台强提醒循环震动/音乐（走原生 MainActivity MethodChannel，不受通知渠道锁死限制）
const _alertChannel = MethodChannel('hx/alert');

Future<void> startForegroundAlert({
  required int onMs, required int offMs, String? soundPath, bool sound = true,
}) async {
  if (!Platform.isAndroid) return;
  try {
    await _alertChannel.invokeMethod('startAlert', {
      'onMs': onMs, 'offMs': offMs, 'soundPath': soundPath, 'loopSound': sound,
    });
  } catch (_) {}
}

Future<void> stopForegroundAlert() async {
  try { await _alertChannel.invokeMethod('stopAlert'); } catch (_) {}
}

// 设置页「试震」：按设定节奏震指定秒数后自动停止
Future<void> previewVibrate(int onMs, int offMs, int seconds) async {
  await startForegroundAlert(onMs: onMs, offMs: offMs, soundPath: null, sound: false);
  await Future.delayed(Duration(seconds: seconds));
  await stopForegroundAlert();
}

// 通知点击/按钮回调（由 main.dart 注入前台处理逻辑）
void Function(String actionId, String? payload, int notificationId)? onForegroundResponse;

@pragma('vm:entry-point')
Future<void> bgNotifResponse(NotificationResponse r) async {
  // 后台点击「停止本次」：取消当前通知及后续补提醒（取消正在响的通知会立即停止其震动与铃声）
  if (r.actionId == 'stop') {
    try {
      final p = FlutterLocalNotificationsPlugin();
      await p.cancel(r.id ?? 0);
      final tid = parseTaskIdFromPayload(r.payload);
      if (tid != null && tid > 0) {
        await p.cancel(tid);
        for (var k = 1; k <= 5; k++) { await p.cancel(90000000 + tid * 10 + k); }
      }
    } catch (_) {}
  }
}

int? parseTaskIdFromPayload(String? payload) {
  if (payload == null || !payload.startsWith('task:')) return null;
  return int.tryParse(payload.substring(5));
}

class VibSpec {
  final String label;
  final int onMs; // 每次震动时长（毫秒）
  final int offMs; // 间隔停顿（毫秒）
  final int durSec; // 一轮持续震多少秒（0 = 只震一小下）
  final int gapMin; // 未处理每隔几分钟补提醒一次（0 = 不补）
  final int repeatMax; // 最多补几次
  const VibSpec(this.label, this.onMs, this.offMs, this.durSec, this.gapMin, this.repeatMax);
}

// 读取全局震动设置（默认滴答同款强提醒：震1秒停0.5秒、持续1分钟、每2分钟补提醒、最多补2次）
Future<VibSpec> loadGlobalVibSpec() async {
  try {
    final p = await SharedPreferences.getInstance();
    return VibSpec('全局默认',
      p.getInt('vibOnMs') ?? 1000,
      p.getInt('vibOffMs') ?? 500,
      p.getInt('vibDurSec') ?? 60,
      p.getInt('vibGapMin') ?? 2,
      p.getInt('vibMaxExtra') ?? 2,
    );
  } catch (_) {
    return const VibSpec('全局默认', 1000, 500, 60, 2, 2);
  }
}

Future<bool> strongAlertEnabled() async {
  try {
    final p = await SharedPreferences.getInstance();
    return p.getBool('strongAlert') ?? true;
  } catch (_) { return true; }
}

Future<VibSpec> resolveVibSpec(Task t) async {
  switch (t.vibProfile) {
    case 1: return const VibSpec('轻点一下', 300, 400, 0, 0, 0);
    case 2: return const VibSpec('标准强提醒', 1000, 500, 60, 2, 2);
    case 3: return const VibSpec('急促连震', 400, 200, 60, 2, 2);
    case 4: return const VibSpec('持久强震', 1500, 300, 300, 1, 8);
    case 5:
      final g = await loadGlobalVibSpec();
      return VibSpec('自定义节奏',
        t.vibOnMs > 0 ? t.vibOnMs : g.onMs,
        t.vibOffMs >= 0 ? t.vibOffMs : g.offMs,
        t.vibDurSec >= 0 ? t.vibDurSec : g.durSec,
        g.gapMin, g.repeatMax);
    default:
      return loadGlobalVibSpec();
  }
}

// 生成通知渠道波形：[0, 震, 停, 震, 停 ...] 铺满设定持续秒数
Int64List buildWaveform(int onMs, int offMs, int durSec) {
  if (durSec <= 0) return Int64List.fromList([0, onMs.clamp(100, 3000)]);
  final on = onMs.clamp(50, 10000);
  final off = offMs.clamp(50, 10000);
  final period = on + off;
  var n = (durSec * 1000) ~/ period;
  if (n < 1) n = 1;
  if (n > 90) n = 90; // 上限保护，数组不超过 180 个元素
  final list = <int>[0];
  for (var i = 0; i < n; i++) { list.add(on); list.add(off); }
  return Int64List.fromList(list);
}

String vibSpecSummary(VibSpec s) {
  final onS = (s.onMs / 1000).toStringAsFixed(s.onMs % 1000 == 0 ? 0 : 1);
  final offS = (s.offMs / 1000).toStringAsFixed(s.offMs % 1000 == 0 ? 0 : 1);
  if (s.durSec <= 0) return '${s.label}：震 ${onS} 秒一下';
  final gap = s.gapMin > 0 && s.repeatMax > 0 ? '，未处理每${s.gapMin}分钟补提醒（最多${s.repeatMax}次）' : '，不重复补提醒';
  return '${s.label}：震${onS}秒停${offS}秒，持续${s.durSec}秒$gap';
}

Future<void> initNotif() async {
  tzdata.initializeTimeZones();
  try { tz.setLocalLocation(tz.getLocation('Asia/Shanghai')); } catch (_) {}
  if (!Platform.isAndroid) return;
  try {
    tzdata.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation('Asia/Shanghai'));
    await plugin.initialize(
      const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher')),
      onDidReceiveNotificationResponse: (r) =>
          onForegroundResponse?.call(r.actionId ?? '', r.payload, r.id ?? 0),
      onDidReceiveBackgroundNotificationResponse: bgNotifResponse,
    );
    await _requestPermissions();
  } catch (_) {
    // 通知初始化失败绝不阻断 App 启动
  }
  try { await rescheduleAll(); } catch (_) {}
}

Future<void> _requestPermissions() async {
  final impl = _androidImpl;
  if (impl == null) return;
  try {
    final enabled = await impl.areNotificationsEnabled();
    if (enabled != true) await impl.requestNotificationsPermission();
  } catch (_) {}
  try {
    final canExact = await impl.canScheduleExactNotifications();
    if (canExact != true) await impl.requestExactAlarmsPermission();
  } catch (_) {}
}

Future<Map<String, bool>> notifyStatus() async {
  final impl = _androidImpl;
  bool enabled = false, exact = false;
  if (impl != null) {
    try { enabled = await impl.areNotificationsEnabled() ?? false; } catch (_) {}
    try { exact = await impl.canScheduleExactNotifications() ?? false; } catch (_) {}
  }
  return {'enabled': enabled, 'exact': exact};
}

Future<bool> requestAllNotifyPermissions() async {
  final impl = _androidImpl;
  if (impl == null) return false;
  try { await impl.requestNotificationsPermission(); } catch (_) {}
  try {
    final exact = await impl.canScheduleExactNotifications() ?? false;
    if (!exact) await impl.requestExactAlarmsPermission();
  } catch (_) {}
  final s = await notifyStatus();
  return s['enabled'] == true && s['exact'] == true;
}

Future<(String?, bool, bool)> _effectiveAlert(Task t, Cat? cat) async {
  final prefs = await SharedPreferences.getInstance();
  final vibrateGlobal = prefs.getBool('vibrate') ?? true;
  if (t.alertMode == 1) return (null, true, false); // 仅振动
  if (t.alertMode == 3) return (null, false, false); // 静音

  String? soundPath = (t.taskSound != null && t.taskSound!.isNotEmpty) ? t.taskSound : null;
  bool vibrate = vibrateGlobal;
  if (cat != null) {
    if (cat.vibrate == 1) vibrate = true;
    if (cat.vibrate == 2) vibrate = false;
    if (soundPath == null && cat.soundPath != null && cat.soundPath!.isNotEmpty) {
      soundPath = cat.soundPath;
    }
  }
  if (t.alertMode == 2) vibrate = true;
  if (soundPath != null && !File(soundPath).existsSync()) soundPath = null;
  return (soundPath, vibrate, true);
}

// 参数编码进渠道 ID：改震动/声音参数会自动换用新渠道，绕开「渠道建好后系统忽略新参数」的坑
Future<AndroidNotificationDetails> _detailsFor(
  Cat? cat, Task t, VibSpec spec, {
  required bool playSound, required bool vibrate, String? soundPath,
  bool fullScreen = true, bool gentle = false,
}) async {
  AndroidNotificationSound? sound;
  if (playSound && soundPath != null && soundPath.isNotEmpty) {
    sound = UriAndroidNotificationSound(Uri.file(soundPath).toString());
  }
  // 提前提醒用短波形，避免提前提醒也长震
  final effSpec = gentle ? const VibSpec('提前轻提醒', 300, 200, 0, 0, 0) : spec;
  final wave = buildWaveform(effSpec.onMs, effSpec.offMs, effSpec.durSec);
  final chId = 'c6_${cat?.id ?? 0}_${playSound ? 1 : 0}_${vibrate ? 1 : 0}_'
      '${sound.hashCode}_${effSpec.onMs}_${effSpec.offMs}_${effSpec.durSec}';
  final baseName = cat?.name ?? '通用提醒';
  final chName = !playSound ? '$baseName（仅振动）' : baseName;
  final impl = _androidImpl;
  if (impl != null) {
    try {
      await impl.createNotificationChannel(AndroidNotificationChannel(
        chId, chName,
        description: '回响提醒（含自定义震动节奏）',
        importance: Importance.max,
        playSound: playSound,
        sound: playSound ? sound : null,
        enableVibration: vibrate,
        vibrationPattern: vibrate ? wave : null,
      ));
    } catch (_) {}
  }
  return AndroidNotificationDetails(
    chId, chName,
    importance: Importance.max,
    priority: Priority.max,
    playSound: playSound,
    sound: playSound ? sound : null,
    enableVibration: vibrate,
    vibrationPattern: vibrate ? wave : null,
    category: AndroidNotificationCategory.alarm,
    // 锁屏界面完全不显示这条通知的任何内容（解锁后下拉通知栏可见）
    visibility: NotificationVisibility.secret,
    fullScreenIntent: fullScreen,
    timeoutAfter: effSpec.durSec > 0 ? effSpec.durSec * 1000 + 2000 : 8000,
    actions: [
      const AndroidNotificationAction('stop', '停止本次',
          showsUserInterface: false, cancelNotification: true),
      const AndroidNotificationAction('snooze10', '稍后10分钟',
          showsUserInterface: true, cancelNotification: true),
      const AndroidNotificationAction('done', '完成',
          showsUserInterface: true, cancelNotification: true),
    ],
  );
}

Future<String> _scheduleOne({
  required int id, required DateTime when, required String title, required String body,
  required Task t, required String payload, bool fullScreen = true, bool gentle = false,
}) async {
  if (!when.isAfter(DateTime.now())) return '跳过(时间已过)';
  final cats = await DB.cats();
  Cat? cat;
  for (final c in cats) { if (c.id == t.catId) cat = c; }
  final (soundPath, vibrate, playSound) = await _effectiveAlert(t, cat);
  final spec = await resolveVibSpec(t);
  final details = await _detailsFor(cat, t, spec,
      playSound: playSound, vibrate: vibrate, soundPath: soundPath,
      fullScreen: fullScreen, gentle: gentle);
  final target = tz.TZDateTime.fromMillisecondsSinceEpoch(tz.local, when.millisecondsSinceEpoch);
  final impl = _androidImpl;
  bool canExact = false;
  if (impl != null) {
    try { canExact = await impl.canScheduleExactNotifications() ?? false; } catch (_) {}
  }
  if (canExact) {
    try {
      await plugin.zonedSchedule(
        id, title, body, target, NotificationDetails(android: details),
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
        uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
        payload: payload,
      );
      return '已排程(精确)';
    } catch (_) {}
  }
  await plugin.zonedSchedule(
    id, title, body, target, NotificationDetails(android: details),
    androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
    uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
    payload: payload,
  );
  return canExact ? '已排程(降级)' : '已排程(非精确)';
}

// 调度某任务：主提醒 + 提前提醒（可选）+ 未处理补提醒（按设定间隔/次数）
String _taskNotifBody(Task t) {
  final hasVoice = t.note.contains('[hxvoice:');
  final txt = t.note.replaceAll(RegExp(r'\[hxvoice:[^\]|]+\|\d+\]'), '').trim();
  if (hasVoice && txt.isNotEmpty) return '🎙 含语音原声，点开可听：$txt';
  if (hasVoice) return '🎙 这条提醒带语音原声，点进来听录音';
  return t.title;
}

// 中文时段钟点（如 上午11:00 / 下午4:00），用于时间段提醒文案
String _cnClock(DateTime d) {
  final h = d.hour;
  final period = h < 6 ? '凌晨' : (h < 9 ? '早上' : (h < 12 ? '上午' : (h == 12 ? '中午' : (h < 18 ? '下午' : '晚上'))));
  final h12 = h % 12 == 0 ? 12 : h % 12;
  return '$period$h12:${d.minute.toString().padLeft(2, '0')}';
}

Future<String> scheduleTask(Task t, {String? body}) async {
  if (t.due == null || t.done || t.deletedAtMs != null) return '跳过(无时间/已完成)';
  final isRange = t.end != null && t.end!.isAfter(t.due!);
  final rangeText = isRange ? '${_cnClock(t.due!)}–${_cnClock(t.end!)}' : '';
  var mainRes = '跳过(时间已过)';
  if (t.due!.isAfter(DateTime.now())) {
    final spec = await resolveVibSpec(t);
    mainRes = await _scheduleOne(
      id: t.id ?? 0, when: t.due!,
      title: isRange ? '开始啦 · ${t.title}' : '该做啦 · ${t.title}',
      body: isRange
          ? '时间段 $rangeText${t.end!.month}/${t.end!.day} ${_cnClock(t.end!)} 结束时会再提醒一次（点我打开回响）'
          : (body ?? _taskNotifBody(t)),
      t: t, payload: 'task:${t.id ?? 0}',
    );
    // 提前提醒（不弹全屏，轻震）
    if (t.leadMin > 0) {
      final leadTime = t.due!.subtract(Duration(minutes: t.leadMin));
      await _scheduleOne(
        id: 50000000 + (t.id ?? 0), when: leadTime,
        title: '提前提醒 · ${t.title}', body: '距离「${t.title}」还有 ${t.leadMin} 分钟',
        t: t, payload: 'task:${t.id ?? 0}', fullScreen: false, gentle: true,
      );
    }
    // 未处理补提醒：每隔 gapMin 分钟再提醒一轮，最多 repeatMax 次（时间段任务只在开始/结束各提醒一次，不叠加补提醒）
    if (!isRange && spec.gapMin > 0 && spec.repeatMax > 0) {
      final n = spec.repeatMax.clamp(0, 5);
      for (var k = 1; k <= n; k++) {
        final at = t.due!.add(Duration(minutes: spec.gapMin * k));
        await _scheduleOne(
          id: 90000000 + (t.id ?? 0) * 10 + k, when: at,
          title: '还没处理 · ${t.title}', body: '第 $k 次补提醒｜${body ?? t.title}',
          t: t, payload: 'task:${t.id ?? 0}',
        );
      }
    }
  }
  // 时间段任务：结束时间到点再提醒一次（同一个任务、同一条卡片，不新建任务）
  if (isRange && t.end!.isAfter(DateTime.now())) {
    await _scheduleOne(
      id: 55000000 + (t.id ?? 0), when: t.end!,
      title: '结束啦 · ${t.title}', body: '时间段 $rangeText 已到结束时间（点我打开回响）',
      t: t, payload: 'task:${t.id ?? 0}', gentle: false,
    );
  }
  return mainRes;
}

Future<void> cancelTaskNotifications(int taskId) async {
  try {
    await stopForegroundAlert();
    await cancelNativeAlarm(taskId); // 同步取消原生侧边速记排的闹钟
    await plugin.cancel(taskId);
    await plugin.cancel(50000000 + taskId);
    await plugin.cancel(55000000 + taskId);
    await plugin.cancel(70000000 + taskId);
    for (var k = 1; k <= 5; k++) { await plugin.cancel(90000000 + taskId * 10 + k); }
  } catch (_) {}
}

/// 时间段任务是否正处在「已开始、未结束」的进行中状态（此刻响的是开始提醒）
bool isRangeStartPending(Task t, {DateTime? now}) {
  if (t.dueMs == null || t.endMs == null || t.endMs! <= t.dueMs!) return false;
  final n = now ?? DateTime.now();
  return n.isBefore(DateTime.fromMillisecondsSinceEpoch(t.endMs!));
}

/// 时间段任务在「开始提醒」上点完成/知道了：绝不把整条任务标成已完成。
/// 只停掉开始这一次的铃声、震动和开始通知；任务留在待办里，结束提醒原样保留。
Future<void> ackRangeStart(Task t) async {
  final id = t.id ?? 0;
  await stopForegroundAlert();
  if (id <= 0) return;
  try { await plugin.cancel(id); } catch (_) {}
  try { await plugin.cancel(50000000 + id); } catch (_) {}
  for (var k = 1; k <= 5; k++) { try { await plugin.cancel(90000000 + id * 10 + k); } catch (_) {} }
  // 原生侧：只取消开始闹钟/开始通知，保留结束闹钟（结束时间未到）
  try { await _alertChannel.invokeMethod('ackNativeStart', {'id': id}); } catch (_) {}
  // 兜底重排：确保结束提醒（原生结束闹钟 / Flutter 结束通知）一定在
  await rescheduleAll();
}

Future<void> snoozeTask10Min(Task t) async {
  try {
    final when = DateTime.now().add(const Duration(minutes: 10));
    await _scheduleOne(
      id: 70000000 + (t.id ?? 0), when: when,
      title: '稍后提醒 · ${t.title}', body: t.title,
      t: t, payload: 'task:${t.id ?? 0}',
    );
  } catch (_) {}
}

// 应用启动 / 数据变化后：重排全部未完成任务的提醒（含补提醒与提前提醒）
// 注意：侧边速记里带时间录入的任务由原生闹钟直接接管（不开 App 也能准点震），这里同步并跳过，绝不重复响两次。
Future<void> rescheduleAll() async {
  if (!Platform.isAndroid) return;
  List<Task> tasks;
  List<Cat> cats;
  try {
    tasks = await DB.tasks();
    cats = await DB.cats();
  } catch (_) { return; }
  // 只清掉「还没弹出来」的待发通知再重排；已经弹在通知栏里的旧通知不动，
  // 避免把同一分钟另一条任务刚弹出来的开始提醒一起抹掉（以前用 plugin.cancelAll() 会全清）
  final nowD = DateTime.now();
  for (final t in tasks) {
    final id = t.id;
    if (id == null) continue;
    if (t.due != null && t.due!.isAfter(nowD)) {
      try { await plugin.cancel(id); } catch (_) {}
      if (t.leadMin > 0) { try { await plugin.cancel(50000000 + id); } catch (_) {} }
    }
    if (t.end != null && t.end!.isAfter(nowD)) {
      try { await plugin.cancel(55000000 + id); } catch (_) {}
    }
    try { await plugin.cancel(70000000 + id); } catch (_) {}
    for (var k = 1; k <= 5; k++) {
      try { await plugin.cancel(90000000 + id * 10 + k); } catch (_) {}
    }
  }
  final nativeCandidates = <Map<String, dynamic>>[];
  for (final t in tasks) {
    if (t.id != null && t.dueMs != null) nativeCandidates.add({'id': t.id, 'dueMs': t.dueMs});
  }
  final nativeIds = await syncNativeAlarms(nativeCandidates);
  int scheduled = 0;
  String lastResult = '';
  for (final t in tasks) {
    if (nativeIds.contains(t.id)) continue;
    if (t.due == null || t.done || t.deletedAtMs != null) continue;
    final endFuture = t.end != null && t.end!.isAfter(DateTime.now());
    if (t.due!.isBefore(DateTime.now()) && !endFuture) continue;
    Cat? cat;
    for (final c in cats) { if (c.id == t.catId) cat = c; }
    String body;
    try { body = await echoBody(t, cat); } catch (_) { body = t.title; }
    try {
      lastResult = await scheduleTask(t, body: body);
      if (lastResult.startsWith('已排程')) scheduled++;
    } catch (e) {
      lastResult = '异常：$e';
    }
  }
  await saveSchedLog('本次共排上 $scheduled 个主提醒（含各自补提醒/提前提醒，末条：$lastResult）');
}

Future<void> saveSchedLog(String s) async {
  try {
    final p = await SharedPreferences.getInstance();
    final now = DateTime.now();
    final stamp = '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
    await p.setString('lastSchedLog', '$stamp  $s');
  } catch (_) {}
}
Future<String> lastSchedLog() async {
  try {
    final p = await SharedPreferences.getInstance();
    return p.getString('lastSchedLog') ?? '还没有排程记录';
  } catch (e) { return '读取记录失败：$e'; }
}

// 自检①：立刻发一条振动通知（短震 3 秒波形，验证马达/权限）
Future<String> showTestNow({bool vibrateOnly = true}) async {
  try {
    const spec = VibSpec('自检短震', 600, 300, 4, 0, 0);
    final details = await _detailsFor(null, Task(id: -1, title: '测试', catId: 0), spec,
        playSound: !vibrateOnly, vibrate: true, soundPath: null, fullScreen: false);
    await plugin.show(
      999010, '回响 · 立即测试通知', '看到这条并震动 = 通知权限和振动都正常',
      NotificationDetails(android: details),
      payload: 'test',
    );
    const s = '已立即发送一条测试通知';
    await saveSchedLog(s);
    return s;
  } catch (e) {
    await saveSchedLog('立即测试失败：$e');
    return '立即测试失败：$e';
  }
}

// 自检②：N 秒后精确闹钟测试（用当前全局震动节奏与持续时长）
Future<String> testNotifyAfter(int seconds, {bool vibrateOnly = true}) async {
  try {
    final d = DateTime.now().add(Duration(seconds: seconds));
    final fake = Task(id: 999011, title: '测试提醒', catId: 0,
        alertMode: vibrateOnly ? 1 : 2, dueMs: d.millisecondsSinceEpoch);
    final r = await _scheduleOne(
      id: 999011, when: d, title: '回响 · 定时测试提醒',
      body: '如果你感到持续间隔震动，说明新提醒已生效',
      t: fake, payload: 'test', fullScreen: false,
    );
    await saveSchedLog(r);
    return '$r（${seconds}秒后触发，请退回桌面等）';
  } catch (e) {
    await saveSchedLog('测试排程失败：$e');
    return '测试排程失败：$e';
  }
}
