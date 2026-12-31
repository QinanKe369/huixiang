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
    } catch (_) {
      // 落到下面 inexact 兜底
    }
  }
  await plugin.zonedSchedule(
    t.id ?? 0, '该做啦 · ${t.title}', body ?? t.title,
    target,
    NotificationDetails(android: details),
    androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
    uiLocalNotificationDateInterpretation:
        UILocalNotificationDateInterpretation.absoluteTime,
  );
  return canExact ? '已排程(降级)' : '已排程(非精确)';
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
      await scheduleTask(t, body: body);
    } catch (_) {}
  }
}

// 测试提醒：N 秒后触发（设置页用，当场验证振动/铃声）
Future<void> testNotifyAfter(int seconds, {bool vibrateOnly = false}) async {
  final d = DateTime.now().add(Duration(seconds: seconds));
  final t = Task(
    id: 999001, title: '测试提醒：如果你看到这条并感到振动，说明提醒正常',
    catId: 0, alertMode: vibrateOnly ? 1 : 2,
    dueMs: d.millisecondsSinceEpoch,
  );
  await _detailsFor(null, t);
  final details = await _detailsFor(null, t);
  await plugin.zonedSchedule(
    999001, '回响 · 测试提醒', '如果你看到这条通知并感到振动，说明提醒已经通了',
    tz.TZDateTime.fromMillisecondsSinceEpoch(tz.local, d.millisecondsSinceEpoch),
    NotificationDetails(android: details),
    androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
    uiLocalNotificationDateInterpretation:
        UILocalNotificationDateInterpretation.absoluteTime,
  );
}
