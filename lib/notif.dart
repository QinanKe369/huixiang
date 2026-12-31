// notif.dart —— 安卓准点系统通知 + 分类自定义提醒音 + 振动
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
  // 重排放最后，且单独 try，避免它抛异常把 App 卡在白屏
  try {
    await rescheduleAll();
  } catch (_) {}
}

Future<void> _requestPermissions() async {
  final impl = plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
  await impl?.requestNotificationsPermission();
  // Android 12+ 精确闹钟权限：若未授予，跳转设置
  final canExact = await impl?.canScheduleExactNotifications();
  if (canExact != true) {
    await impl?.requestExactAlarmsPermission();
  }
}

// 每个分类一个通知渠道，可挂各自的提醒音与振动
Future<AndroidNotificationDetails> _detailsFor(Cat? cat) async {
  final prefs = await SharedPreferences.getInstance();
  final vibrateGlobal = prefs.getBool('vibrate') ?? true;
  bool vibrate = vibrateGlobal;
  String? soundPath;
  if (cat != null) {
    if (cat.vibrate == 1) vibrate = true;
    if (cat.vibrate == 2) vibrate = false;
    soundPath = cat.soundPath;
  }
  AndroidNotificationSound? sound;
  if (soundPath != null && soundPath.isNotEmpty && File(soundPath).existsSync()) {
    sound = UriAndroidNotificationSound(Uri.file(soundPath).toString());
  }
  final channel = cat == null ? 'default' : 'cat_${cat.id}';
  final name = cat?.name ?? '通用提醒';
  final impl = plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
  await impl?.createNotificationChannel(AndroidNotificationChannel(
    channel, name,
    description: '回响 · $name 提醒',
    importance: Importance.max,
    sound: sound,
    enableVibration: vibrate,
  ));
  return AndroidNotificationDetails(
    channel, name,
    importance: Importance.max,
    priority: Priority.max,
    sound: sound,
    enableVibration: vibrate,
    vibrationPattern: vibrate ? Int64List.fromList([0, 400, 200, 400]) : null,
    category: AndroidNotificationCategory.reminder,
    styleInformation: BigTextStyleInformation(''),
  );
}

// 调度某任务的下一次提醒
Future<void> scheduleTask(Task t, {String? body}) async {
  if (t.due == null || t.done || t.deletedAtMs != null) return;
  if (!t.due!.isAfter(DateTime.now())) return;
  try {
    final cats = await DB.cats();
    Cat? cat;
    for (final c in cats) { if (c.id == t.catId) cat = c; }
    final details = await _detailsFor(cat);
    await plugin.zonedSchedule(
      t.id ?? 0, '该做啦', body ?? t.title,
      tz.TZDateTime.fromMillisecondsSinceEpoch(tz.local, t.dueMs!),
      NotificationDetails(android: details),
      androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
    );
  } catch (_) {
    // 单个任务调度失败不影响其它
  }
}

Future<void> cancelTask(int id) async =>
    plugin.cancel(id);

// 应用启动 / 数据变化后：重排全部未完成任务的提醒
Future<void> rescheduleAll() async {
  try {
    await plugin.cancelAll();
  } catch (_) {}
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
    await scheduleTask(t, body: body);
  }
}
