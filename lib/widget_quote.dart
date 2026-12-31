// widget_quote.dart —— 桌面小组件「每日一句」：从笔记库随机抽 或 手动指定，写入原生小组件可读的存储
import 'dart:convert';
import 'dart:math' as m;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:shared_preferences/shared_preferences.dart';
import 'data.dart';

const _kCur = 'widget_cur';
const _kSrc = 'widget_src';
const _kPool = 'widget_pool';
const _channel = MethodChannel('hx/alert');

String _cleanSnippet(String raw, [int maxLen = 72]) {
  final s = raw.replaceAll(RegExp(r'\s+'), ' ').replaceAll(RegExp(r'[【】]'), '').trim();
  return s.length <= maxLen ? s : '${s.substring(0, maxLen)}…';
}

String _todayStr() {
  final n = DateTime.now();
  return '${n.year.toString().padLeft(4, '0')}-${n.month.toString().padLeft(2, '0')}-${n.day.toString().padLeft(2, '0')}';
}

Future<void> _pushToDesktop(String text, String src, {List<String>? pool}) async {
  final p = await SharedPreferences.getInstance();
  await p.setString(_kCur, text);
  await p.setString(_kSrc, src);
  // 用户在 App 里主动设定的句子：今天优先保留，第二天自动恢复随机
  await p.setString('widget_manual_day', _todayStr());
  if (pool != null && pool.isNotEmpty) {
    await p.setString(_kPool, jsonEncode(pool));
  }
  try { await _channel.invokeMethod('updateWidget'); } catch (_) {}
}

Future<void> setManualQuote(String text) async {
  final t = _cleanSnippet(text, 90);
  final p = await SharedPreferences.getInstance();
  await p.reload();
  List<String> pool = [];
  final old = p.getString(_kPool);
  if (old != null && old.isNotEmpty) {
    try { pool = (jsonDecode(old) as List).map((e) => e.toString()).toList(); } catch (_) {}
  }
  pool.remove(t);
  pool.insert(0, t);
  if (pool.length > 50) pool = pool.sublist(0, 50);
  await _pushToDesktop(t, '我指定的句子', pool: pool);
}

// 从本地笔记库随机抽一批候选句组成池，当前显示其中一句；桌面小组件点「换一句」就在池里换
Future<int> randomQuoteFromLib() async {
  final rows = await DB.allChunks();
  final docs = await (await DB.db).query('docs');
  final excludedDocs = <int>{};
  for (final d in docs) {
    if ((d['filename'] as String? ?? '') == '每日摘抄') excludedDocs.add(d['id'] as int);
  }
  final valid = rows.where((r) =>
      (r['text'] as String).trim().length >= 8 &&
      !excludedDocs.contains(r['docId'] as int)).toList();
  if (valid.isEmpty) return 0;
  String docName(int id) {
    for (final d in docs) { if (d['id'] == id) return d['filename'] as String? ?? ''; }
    return '';
  }
  final rnd = m.Random();
  valid.shuffle(rnd);
  final picked = valid.take(40).toList();
  final pool = picked.map((r) => _cleanSnippet(r['text'] as String)).where((s) => s.isNotEmpty).toList();
  final first = valid.first;
  await _pushToDesktop(_cleanSnippet(first['text'] as String), '来自笔记库 · ${docName(first['docId'] as int)}', pool: pool);
  return pool.length;
}

// App 内换一句（与桌面小组件同步）
Future<String?> nextQuoteInApp() async {
  final p = await SharedPreferences.getInstance();
  await p.reload();
  final cur = p.getString(_kCur) ?? '';
  final poolStr = p.getString(_kPool);
  if (poolStr == null || poolStr.isEmpty) return null;
  try {
    final pool = (jsonDecode(poolStr) as List).map((e) => e.toString()).where((s) => s != cur).toList();
    if (pool.isEmpty) return null;
    final next = pool[m.Random().nextInt(pool.length)];
    final src = p.getString(_kSrc) ?? '';
    await _pushToDesktop(next, src);
    return next;
  } catch (_) { return null; }
}

Future<List<String>> currentWidgetQuote() async {
  final p = await SharedPreferences.getInstance();
  await p.reload();
  return [p.getString(_kCur) ?? '', p.getString(_kSrc) ?? ''];
}
