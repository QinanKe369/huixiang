// sidebar.dart —— 闪念胶囊侧边栏（原生悬浮窗 + 通知栏速记）通道封装
import 'package:flutter/services.dart';

const _ch = MethodChannel('hx/alert');

Future<Map<String, dynamic>> getOverlayState() async {
  try {
    final r = await _ch.invokeMethod<dynamic>('getOverlayState');
    if (r is Map) return Map<String, dynamic>.from(r);
  } catch (_) {}
  return {
    'canOverlay': false, 'running': false, 'enabled': false,
    'handleEnabled': true, 'quickBarEnabled': true, 'side': 0,
    'alpha': 0.86, 'autoClose': false, 'micGranted': false,
  };
}

Future<bool> setOverlayConfig(Map<String, dynamic> cfg) async {
  try {
    await _ch.invokeMethod('setOverlayConfig', cfg);
    return true;
  } catch (_) { return false; }
}

Future<bool> openOverlaySettings() async {
  try { return await _ch.invokeMethod<bool>('openOverlaySettings') ?? false; }
  catch (_) { return false; }
}

Future<bool> openAppDetailsSettings() async {
  try { return await _ch.invokeMethod<bool>('openAppDetails') ?? false; }
  catch (_) { return false; }
}

Future<bool> openBatterySettings() async {
  try { return await _ch.invokeMethod<bool>('openBatterySettings') ?? false; }
  catch (_) { return false; }
}

Future<bool> ensureMicPermission() async {
  try { return await _ch.invokeMethod<bool>('ensureMicPermission') ?? false; }
  catch (_) { return false; }
}

Future<bool> showOverlayPanelNow() async {
  try { await _ch.invokeMethod('showOverlayPanelNow'); return true; }
  catch (_) { return false; }
}

Future<Set<int>> syncNativeAlarms(List<Map<String, dynamic>> tasks) async {
  try {
    final r = await _ch.invokeMethod<List<dynamic>>('syncNativeAlarms', {'tasks': tasks});
    return (r ?? const []).map((e) => (e as num).toInt()).toSet();
  } catch (_) { return <int>{}; }
}

Future<void> cancelNativeAlarm(int taskId) async {
  try { await _ch.invokeMethod('cancelNativeAlarm', {'id': taskId}); } catch (_) {}
}

// 重启侧边栏把手（清残留窗口、重启服务）
Future<bool> restartOverlayService() async {
  try { await _ch.invokeMethod('restartSidebar'); return true; }
  catch (_) { return false; }
}

// 消费小组件传来的「要打开的任务 id」（读取后清空）
Future<int?> consumePendingOpenTask() async {
  try {
    final r = await _ch.invokeMethod<dynamic>('consumePendingOpenTask');
    if (r is num) return r.toInt();
  } catch (_) {}
  return null;
}
