// notif.dart —— 安卓准点系统通知 + 分类/任务自定义提醒音 + 振动
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io';
import 'dart:typed_data';
import 'data.dart';
import 'echo.dart';
import 'ai.dart';

final plugin = FlutterLocalNotificationsPlugin();

AndroidFlutterLocalNotificationsPlugin? get _androidImpl =>
    plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

// 渠道版本号：每次提醒参数大改 +1，强制安卓重建渠道，避免「改了振动设置但系统忽略」
const _channelVer = 'v4';

Future<void> initNotif() async {
  try {
    tzdata.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation('Asia/Shanghai'));
    await plugin.initialize(const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher')));
    await _requestPermissions();
  } catch (_) {
    // 通知初始化失败不阻断 App 启动
  }
  try {
    await rescheduleAll();
  } catch (_) {}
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

// 权限自检（设置页用）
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

// 计算某任务生效的（提醒音路径, 是否振动, 是否响铃）
Future<(String?, bool, bool)> _effectiveAlert(Task t, Cat? cat) async {
  final prefs = await SharedPreferences.getInstance();
  final vibrateGlobal = prefs.getBool('vibrate') ?? true;

  // 任务级优先：1 仅振动 2 响铃+振动 3 静音
  if (t.alertMode == 1) return (null, true, false);
  if (t.alertMode == 3) return (null, false, false);

  // 否则看自定义提醒音 / 分类
  String? soundPath = (t.taskSound != null && t.taskSound!.isNotEmpty) ? t.taskSound : null;
  bool vibrate = vibrateGlobal;
  bool playSound = t.alertMode == 2 ? true : true; // 默认都响铃（除非下面选了仅振动）
  if (cat != null) {
    if (cat.vibrate == 1) vibrate = true;
    if (cat.vibrate == 2) vibrate = false;
    if (soundPath == null && cat.soundPath != null && cat.soundPath!.isNotEmpty) {
      soundPath = cat.soundPath;
    }
  }
  if (t.alertMode == 2) vibrate = true;
  // 任务自定义声音文件不存在就退回默认铃声
  if (soundPath != null && !File(soundPath).existsSync()) soundPath = null;
  if (!playSound) soundPath = null;
  return (soundPath, vibrate, true);
}

// 每个分类一个通知渠道（带版本后缀），挂各自的提醒音与振动
Future<AndroidNotificationDetails> _detailsFor(Cat? cat, Task t) async {
  final (soundPath, vibrate, playSound) = await _effectiveAlert(t, cat);
  AndroidNotificationSound? sound;
  if (soundPath != null && soundPath.isNotEmpty) {
    sound = UriAndroidNotificationSound(Uri.file(soundPath).toString());
  }
  final channel = cat == null ? 'default_${_channelVer}' : 'cat_${cat.id}_${_channelVer}';
  final name = cat?.name ?? '通用提醒';
  final impl = _androidImpl;
  // 仅振动渠道单独区分，避免系统复用旧渠道的声音设置
  final chId = playSound ? channel : '${channel}_vibonly';
  final chName = playSound ? name : '$name（仅振动）';
  if (impl != null) {
    try {
      await impl.createNotificationChannel(AndroidNotificationChannel(
        chId, chName,
        description: '回响 · $chName 提醒',
        importance: Importance.max,
        playSound: playSound,
        sound: playSound ? sound : null,
        enableVibration: vibrate,
        vibrationPattern: vibrate ? Int64List.fromList([0, 500, 200, 500]) : null,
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
    vibrationPattern: vibrate ? Int64List.fromList([0, 500, 200, 500]) : null,
    category: AndroidNotificationCategory.reminder,
    styleInformation: BigTextStyleInformation(''),
  );
}

// 调度某任务的下一次提醒；返回实际使用的模式（用于提示诊断）
Future<String> scheduleTask(Task t, {String? body}) async {
  if (t.due == null || t.done || t.deletedAtMs != null) return '跳过(无时间/已完成)';
  if (!t.due!.isAfter(DateTime.now())) return '跳过(时间已过)';
  final cats = await DB.cats();
  Cat? cat;
  for (final c in cats) { if (c.id == t.catId) cat = c; }
  final details = await _detailsFor(cat, t);
  final target = tz.TZDateTime.fromMillisecondsSinceEpoch(tz.local, t.dueMs!);

  // 精确闹钟权限：有就用 exact；没有或失败就降级 inexact（至少保证能提醒）
  final impl = _androidImpl;
  bool canExact = false;
  if (impl != null) {
    try { canExact = await impl.canScheduleExactNotifications() ?? false; } catch (_) {}
  }
  if (canExact) {
    try {
      await plugin.zonedSchedule(
        t.id ?? 0, '该做啦 · ${t.title}', body ?? t.title,
        target,
        NotificationDetails(android: details),
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
        uiLocalNotificationDateInterpretation:
            UILocalNotificationDateInterpretation.absoluteTime,
      );
      return '已排程(精确)';
    } catch (e) {
      await saveSchedLog('任务「${t.title}」精确排程报错：$e（改走非精确）');
    }
  }
  try {
    await plugin.zonedSchedule(
      t.id ?? 0, '该做啦 · ${t.title}', body ?? t.title,
      target,
      NotificationDetails(android: details),
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
    );
    return canExact ? '已排程(降级)' : '已排程(非精确·权限缺)';
  } catch (e) {
    await saveSchedLog('任务「${t.title}」排程失败：$e');
    return '排程失败：$e';
  }
}

Future<void> cancelTask(int id) async => plugin.cancel(id);

// 应用启动 / 数据变化后：重排全部未完成任务的提醒
Future<void> rescheduleAll() async {
  try { await plugin.cancelAll(); } catch (_) {}
  List<Task> tasks;
  List<Cat> cats;
  try {
    tasks = await DB.tasks();
    cats = await DB.cats();
  } catch (_) {
    return; // 数据库还没就绪（首次冷启动），先不排
  }
  int scheduled = 0;
  String lastResult = '';
  for (final t in tasks) {
    if (t.due == null || t.done) continue;
    if (t.due!.isBefore(DateTime.now())) continue;
    Cat? cat;
    for (final c in cats) {
      if (c.id == t.catId) cat = c;
    }
    String body;
    try {
      body = await echoBody(t, cat);
    } catch (_) {
      body = t.title; // 回响取话失败就退回纯标题，绝不让它中断提醒调度
    }
    try {
      lastResult = await scheduleTask(t, body: body);
      if (lastResult.startsWith('已排程')) scheduled++;
    } catch (e) {
      lastResult = '异常：$e';
      await saveSchedLog('任务「${t.title}」调度异常：$e');
    }
  }
  await saveSchedLog('本次共排上 $scheduled 条未来提醒（末条结果：$lastResult）');
}

// 把排程结果/报错写进本地，设置页直接显示出来（不再静默失败）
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
    return p.getString('lastSchedLog') ?? '还没有排程记录（点下面的测试按钮生成一条）';
  } catch (e) {
    return '读取记录失败：$e';
  }
}

// 立刻发一条通知（不经闹钟），用于判断通知权限与渠道振动是否正常
Future<String> showTestNow({bool vibrateOnly = true}) async {
  try {
    final details = await _buildDetails(vibrateOnly: vibrateOnly, channelId: 'test_now_v1', channelName: '测试通知');
    await plugin.show(
      999010, '回响 · 立即测试通知',
      vibrateOnly ? '看到这条并震动 = 通知权限和振动都正常' : '看到这条并响铃 = 声音和振动都正常',
      NotificationDetails(android: details),
    );
    final s = vibrateOnly ? '已立即发送一条【仅振动】测试通知' : '已立即发送一条【响铃+振动】测试通知';
    await saveSchedLog(s);
    return s;
  } catch (e) {
    await saveSchedLog('立即测试失败：$e');
    return '立即测试失败：$e';
  }
}

Future<AndroidNotificationDetails> _buildDetails({required bool vibrateOnly, required String channelId, required String channelName}) async {
  final prefs = await SharedPreferences.getInstance();
  final vibGlobal = prefs.getBool('vibrate') ?? true;
  final vibrate = vibrateOnly ? true : vibGlobal;
  final pattern = Int64List.fromList([0, 600, 200, 600, 200, 600]);
  try {
    await _androidImpl?.createNotificationChannel(AndroidNotificationChannel(
      channelId, channelName,
      description: '回响自检测试渠道',
      importance: Importance.max,
      playSound: !vibrateOnly,
      enableVibration: vibrate,
      vibrationPattern: pattern,
    ));
  } catch (_) {}
  return AndroidNotificationDetails(
    channelId, channelName,
    importance: Importance.max,
    priority: Priority.max,
    playSound: !vibrateOnly,
    enableVibration: vibrate,
    vibrationPattern: pattern,
    category: AndroidNotificationCategory.reminder,
    styleInformation: const BigTextStyleInformation(''),
  );
}

// 定时测试：优先用精确闹钟（准点），失败则降级并记录原因
Future<String> testNotifyAfter(int seconds, {bool vibrateOnly = true}) async {
  final d = DateTime.now().add(Duration(seconds: seconds));
  final details = await _buildDetails(
      vibrateOnly: vibrateOnly,
      channelId: vibrateOnly ? 'test_timer_vib' : 'test_timer_sound',
      channelName: vibrateOnly ? '定时振动测试' : '定时铃声测试');
  final target = tz.TZDateTime.fromMillisecondsSinceEpoch(tz.local, d.millisecondsSinceEpoch);
  final impl = _androidImpl;
  bool canExact = false;
  try { canExact = await impl?.canScheduleExactNotifications() ?? false; } catch (_) {}
  try {
    if (canExact) {
      await plugin.zonedSchedule(
        999011, '回响 · 定时测试提醒', vibrateOnly ? '定时测试：这条到了并震动 = 准点提醒已打通' : '定时测试：这条到了并响铃 = 准点提醒已打通',
        target, NotificationDetails(android: details),
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
        uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
      );
      final s = '已排程【精确】${seconds}秒后的测试，请退回桌面等待';
      await saveSchedLog(s);
      return s;
    }
  } catch (e) {
    await saveSchedLog('精确排程报错，尝试降级：$e');
  }
  try {
    await plugin.zonedSchedule(
      999011, '回响 · 定时测试提醒', '定时测试（非精确模式）',
      target, NotificationDetails(android: details),
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
    );
    final s = canExact ? '精确排程失败，已降级为非精确（可能延迟几分钟）' : '精确闹钟权限未授予，已降级为非精确（会延迟几分钟才响！请点「授权精确闹钟」）';
    await saveSchedLog(s);
    return s;
  } catch (e) {
    final s = '排程失败：$e';
    await saveSchedLog(s);
    return s;
  }
}
