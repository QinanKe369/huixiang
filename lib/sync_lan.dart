// sync_lan.dart —— 同一 Wi-Fi 双端自动同步（纯 Dart 实现：UDP 广播自动发现 + HTTP 快照双向合并 LWW）
// 一次 POST /hx/sync 往返：对方合并我方数据并把合并后的最新全量快照返回，我方再合并 → 两端收敛一致，不会互相死循环推送。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'data.dart';
import 'util.dart';
import 'notif.dart';

class LanPeer {
  final String ip;
  String name;
  final String deviceId;
  DateTime lastSeen;
  LanPeer({required this.ip, required this.name, required this.deviceId, required this.lastSeen});
}

class LanSync {
  static const int httpPort = 47832;
  static const int udpPort = 47833;
  static final LanSync instance = LanSync._();
  LanSync._();

  HttpServer? _server;
  RawDatagramSocket? _udp;
  Timer? _broadcastTimer;
  Timer? _syncTimer;
  bool running = false;
  String statusMsg = '尚未启动';
  String localIp = '';
  String deviceId = '';
  String deviceName = '回响设备';
  String lastResult = '';
  DateTime? lastSyncTime;
  final Map<String, LanPeer> peers = {}; // key = ip
  final Set<String> _connecting = {};
  DateTime? _lastAutoSyncGlobal;
  bool _merging = false;

  final Set<void Function()> listeners = <void Function()>{};
  void _emitMerged() { for (final cb in List.of(listeners)) { try { cb(); } catch (_) {} } }

  Future<void> initIdentity() async {
    final p = await SharedPreferences.getInstance();
    var id = p.getString('sync_device_id');
    if (id == null || id.isEmpty) {
      id = 'dev_${DateTime.now().millisecondsSinceEpoch}_${(1000 + DateTime.now().microsecond).toString()}';
      await p.setString('sync_device_id', id);
    }
    deviceId = id;
    deviceName = p.getString('sync_device_name') ??
        (Platform.isWindows ? 'Windows电脑' : '安卓手机');
    try {
      final ifs = await NetworkInterface.list(type: InternetAddressType.IPv4);
      for (final i in ifs) {
        for (final a in i.addresses) {
          if (!a.isLoopback) { localIp = a.address; break; }
        }
        if (localIp.isNotEmpty) break;
      }
    } catch (_) {}
    if (localIp.isEmpty) localIp = '本机IP获取中';
  }

  bool _autoStartChecked = false;
  Future<void> autoStartIfEnabled() async {
    if (_autoStartChecked) return;
    _autoStartChecked = true;
    try {
      final p = await SharedPreferences.getInstance();
      final on = p.getBool('sync_lan_enabled') ?? true;
      if (on) await start();
    } catch (_) {}
  }

  Future<bool> start() async {
    if (running && _server != null) return true;
    try {
      await initIdentity();
      _server = await HttpServer.bind(InternetAddress.anyIPv4, httpPort);
      running = true;
      statusMsg = '同步服务运行中（$localIp:$httpPort）';
      _server!.listen(_handleHttpRequest);
    } catch (e) {
      statusMsg = 'HTTP 服务启动失败：$e（端口可能被占用）';
      running = false;
      return false;
    }
    try {
      _udp = await RawDatagramSocket.bind(InternetAddress.anyIPv4, udpPort, reuseAddress: true);
      _udp!.broadcastEnabled = true;
      _udp!.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = _udp?.receive();
        if (dg == null) return;
        try {
          final m = jsonDecode(utf8.decode(dg.data)) as Map<String, dynamic>;
          if (m['app'] != 'huixiang') return;
          final did = m['deviceId'] as String? ?? '';
          if (did.isEmpty || did == deviceId) return;
          final ip = dg.address.address;
          final existed = peers.containsKey(ip);
          final peer = LanPeer(ip: ip, name: m['name'] as String? ?? '另一台设备',
              deviceId: did, lastSeen: DateTime.now());
          peers[ip] = peer;
          final now = DateTime.now();
          if (!existed || _lastAutoSyncGlobal == null ||
              now.difference(_lastAutoSyncGlobal!).inSeconds >= 25) {
            _lastAutoSyncGlobal = now;
            syncWithIp(ip, silent: true);
          }
        } catch (_) {}
      });
      _broadcastTimer?.cancel();
      _broadcastTimer = Timer.periodic(const Duration(seconds: 4), (_) => _sendUdpBroadcast());
      _sendUdpBroadcast();
      _syncTimer?.cancel();
      _syncTimer = Timer.periodic(const Duration(seconds: 30), (_) {
        for (final e in peers.values) {
          if (DateTime.now().difference(e.lastSeen).inSeconds < 90) {
            syncWithIp(e.ip, silent: true);
          }
        }
      });
    } catch (e) {
      statusMsg = '同步服务已开（UDP 自动发现受限，可手动输 IP 同步）：$e';
    }
    return true;
  }

  Future<void> stop() async {
    _broadcastTimer?.cancel(); _broadcastTimer = null;
    _syncTimer?.cancel(); _syncTimer = null;
    try { _udp?.close(); } catch (_) {}
    _udp = null;
    try { await _server?.close(force: true); } catch (_) {}
    _server = null;
    running = false;
    statusMsg = '同步服务已关闭';
  }

  Future<void> setEnabled(bool on) async {
    final p = await SharedPreferences.getInstance();
    await p.setBool('sync_lan_enabled', on);
    if (on) await start(); else await stop();
  }

  void _sendUdpBroadcast() {
    if (_udp == null) return;
    final payload = utf8.encode(jsonEncode({
      'app': 'huixiang', 'port': httpPort, 'deviceId': deviceId, 'name': deviceName,
    }));
    try { _udp!.send(payload, InternetAddress('255.255.255.255'), udpPort); } catch (_) {}
    // 同时向本网段定向广播（很多路由器会拦 255.255.255.255 全局广播）
    if (localIp.contains('.')) {
      final parts = localIp.split('.');
      if (parts.length == 4) {
        final sub = InternetAddress('${parts[0]}.${parts[1]}.${parts[2]}.255');
        try { _udp!.send(payload, sub, udpPort); } catch (_) {}
      }
    }
  }

  Future<void> _handleHttpRequest(HttpRequest req) async {
    try {
      if (req.uri.path == '/hx/ping') {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'app': 'huixiang', 'deviceId': deviceId, 'name': deviceName}));
        await req.response.close();
        return;
      }
      if (req.method == 'POST' && req.uri.path == '/hx/sync') {
        final raw = await utf8.decoder.bind(req).join();
        final body = jsonDecode(raw) as Map<String, dynamic>;
        final remotePack = (body['pack'] as Map?) ?? const {};
        final remoteDid = body['deviceId'] as String? ?? '';
        if (remoteDid == deviceId) {
          req.response.statusCode = 400;
          req.response.write('self');
          await req.response.close();
          return;
        }
        if (_merging) {
          req.response.statusCode = 503;
          req.response.write('{"error":"merging"}');
          await req.response.close();
          return;
        }
        _merging = true;
        bool changed = false;
        try {
          changed = await mergePack(remotePack);
          if (changed) {
            await DB.logHistory('Wi-Fi同步', '合并了来自「${body['name'] ?? '另一设备'}」的更新');
          }
        } finally {
          _merging = false;
        }
        final merged = await buildPack();
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'deviceId': deviceId, 'pack': merged}));
        await req.response.close();
        if (changed) _notifyMerged();
        return;
      }
      req.response.statusCode = 404;
      req.response.write('not found');
      await req.response.close();
    } catch (e) {
      try {
        req.response.statusCode = 500;
        req.response.write('{"error":"$e"}');
        await req.response.close();
      } catch (_) {}
    }
  }

  void _notifyMerged() {
    lastSyncTime = DateTime.now();
    lastResult = '已自动同步合并新数据（${DateFormatHelper.hhmm(lastSyncTime!)}）';
    _emitMerged();
  }

  Future<Map<String, dynamic>> syncWithIp(String ip, {bool silent = false}) async {
    ip = ip.trim();
    if (ip.isEmpty || ip == localIp) return {'ok': false, 'msg': '这是本机 IP'};
    if (_connecting.contains(ip)) return {'ok': false, 'msg': '正在同步中，请稍候'};
    _connecting.add(ip);
    try {
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
      try {
        final req = await client.post(ip, httpPort, '/hx/sync')
            .timeout(const Duration(seconds: 6));
        req.headers.contentType = ContentType.json;
        final pack = await buildPack();
        req.write(jsonEncode({'deviceId': deviceId, 'name': deviceName, 'pack': pack}));
        final resp = await req.close().timeout(const Duration(seconds: 10));
        final text = await utf8.decoder.bind(resp).join();
        if (resp.statusCode == 503) {
          // 对方正在合并，稍后自动重试
          return {'ok': false, 'msg': '对方正忙，稍后自动重试'};
        }
        if (resp.statusCode != 200) return {'ok': false, 'msg': '对方返回错误 ${resp.statusCode}'};
        final m = jsonDecode(text) as Map<String, dynamic>;
        final remotePack = (m['pack'] as Map?) ?? const {};
        if (_merging) return {'ok': false, 'msg': '正在处理另一笔同步'};
        _merging = true;
        bool changed = false;
        try { changed = await mergePack(remotePack); }
        finally { _merging = false; }
        lastSyncTime = DateTime.now();
        lastResult = changed
            ? '同步成功，合并了新内容（${DateFormatHelper.hhmm(lastSyncTime!)}）'
            : '同步完成，两端数据已一致（${DateFormatHelper.hhmm(lastSyncTime!)}）';
        if (!silent || changed) _emitMerged();
        // 记录对方为已知设备
        peers.putIfAbsent(ip, () => LanPeer(ip: ip, name: 'IP $ip', deviceId: m['deviceId'] as String? ?? ip, lastSeen: DateTime.now()));
        try { await rescheduleAll(); } catch (_) {}
        return {'ok': true, 'msg': lastResult, 'changed': changed};
      } finally {
        client.close(force: true);
      }
    } catch (e) {
      final msg = '连不上 $ip（请确认对方已打开回响且在同一 Wi-Fi）：$e';
      if (!silent) { lastResult = msg; }
      return {'ok': false, 'msg': msg};
    } finally {
      _connecting.remove(ip);
    }
  }

  // ---------------- 快照构建与合并 ----------------
  Future<Map<String, dynamic>> buildPack() async {
    final d = await DB.db;
    final prefs = await SharedPreferences.getInstance();
    return {
      'v': 1, 'ts': DateTime.now().millisecondsSinceEpoch,
      'cats': await d.query('cats'),
      'tasks': await d.query('tasks'),
      'docs': await d.query('docs'),
      'groups': await d.query('groups'),
      'chunks': await d.query('chunks'),
      'pins': await d.query('pins'),
      'catEcho': await d.query('catEcho'),
      'habits': await d.query('habits'),
      'habit_logs': await d.query('habit_logs'),
      'templates': await d.query('templates'),
      'focus_sessions': await d.query('focus_sessions'),
      'prefs': {
        'oneListenItems': prefs.getString('oneListenItems') ?? '',
        'flash_learn_rules': prefs.getString(kFlashLearnKey) ?? '',
      },
    };
  }

  int _rowStamp(Map m) {
    final u = (m['updatedAtMs'] as num?)?.toInt() ?? 0;
    final d = (m['doneAtMs'] as num?)?.toInt() ?? 0;
    final del = (m['deletedAtMs'] as num?)?.toInt() ?? 0;
    return [u, d, del].reduce((a, b) => a > b ? a : b);
  }

  Future<bool> mergePack(Map remote) async {
    if (remote.isEmpty) return false;
    final d = await DB.db;
    bool changed = false;

    List<Map<String, dynamic>> rList(String key) {
      final raw = remote[key];
      if (raw is! List) return const [];
      return raw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
    }

    Future<Map<int, Map<String, dynamic>>> localById(String table) async {
      final rows = await d.query(table);
      return {for (final r in rows) (r['id'] as int): Map<String, dynamic>.from(r)};
    }

    // 1. 分类按名称去重，建立 catId 映射（避免两台设备各自建同名分类导致任务挂错分类）
    final catMap = <int, int>{};
    final localCats = await d.query('cats');
    for (final rc in rList('cats')) {
      final name = rc['name'] as String? ?? '';
      final rid = rc['id'] as int;
      final match = localCats.where((c) => c['name'] == name).toList();
      if (match.isNotEmpty) {
        catMap[rid] = match.first['id'] as int;
      } else if ((await d.query('cats', where: 'id=?', whereArgs: [rid], limit: 1)).isEmpty) {
        final copy = Map<String, dynamic>.from(rc);
        await d.insert('cats', copy);
        catMap[rid] = rid;
        localCats.add(copy);
        changed = true;
      } else {
        catMap[rid] = rid;
      }
    }

    // 2. 笔记分组与文档按名称去重并映射
    final groupMap = <int, int>{};
    final localGroups = await d.query('groups');
    for (final rg in rList('groups')) {
      final name = rg['name'] as String? ?? '';
      final rid = rg['id'] as int;
      final match = localGroups.where((g) => g['name'] == name).toList();
      if (match.isNotEmpty) {
        groupMap[rid] = match.first['id'] as int;
      } else {
        final exist = await d.query('groups', where: 'id=?', whereArgs: [rid], limit: 1);
        if (exist.isEmpty) {
          final copy = Map<String, dynamic>.from(rg);
          await d.insert('groups', copy);
          groupMap[rid] = rid; localGroups.add(copy); changed = true;
        } else { groupMap[rid] = rid; }
      }
    }
    final docMap = <int, int>{};
    final localDocs = await d.query('docs');
    for (final rd in rList('docs')) {
      final fn = rd['filename'] as String? ?? '';
      final rid = rd['id'] as int;
      final match = localDocs.where((x) => x['filename'] == fn).toList();
      if (match.isNotEmpty) {
        docMap[rid] = match.first['id'] as int;
      } else {
        final exist = await d.query('docs', where: 'id=?', whereArgs: [rid], limit: 1);
        if (exist.isEmpty) {
          final copy = Map<String, dynamic>.from(rd);
          await d.insert('docs', copy);
          docMap[rid] = rid; localDocs.add(copy); changed = true;
        } else { docMap[rid] = rid; }
      }
    }

    // 3. 任务按 id 合并（updatedAtMs 大者胜出；老数据没有 updatedAtMs 时用最大可用时间戳兜底）
    final localTasks = await localById('tasks');
    for (final rt in rList('tasks')) {
      final rid = rt['id'] as int?;
      if (rid == null) continue;
      rt['catId'] = catMap[(rt['catId'] as int? ?? 0)] ?? (rt['catId'] as int? ?? 0);
      final clean = _cleanColumns(rt);
      final local = localTasks[rid];
      if (local == null) {
        // 避免新插入 id 与本地 AUTOINCREMENT 已占用冲突（不存在说明未被占用）
        await d.insert('tasks', clean);
        changed = true;
      } else {
        final rs = _rowStamp(rt), ls = _rowStamp(local);
        if (rs > ls) {
          await d.update('tasks', clean, where: 'id=?', whereArgs: [rid]);
          changed = true;
        }
      }
    }

    // 4. 笔记段落按 id 合并（映射到新 groupId / docId）
    final localChunks = await localById('chunks');
    final chunkIdMap = <int, int>{};
    for (final rc in rList('chunks')) {
      final rid = rc['id'] as int?;
      if (rid == null) continue;
      rc['groupId'] = groupMap[(rc['groupId'] as int? ?? 0)] ?? (rc['groupId'] as int? ?? 0);
      rc['docId'] = docMap[(rc['docId'] as int? ?? 0)] ?? (rc['docId'] as int? ?? 0);
      final local = localChunks[rid];
      if (local == null) {
        // 同组同文本避免重复段
        final dup = await d.query('chunks',
            where: 'groupId=? AND text=?', whereArgs: [rc['groupId'], rc['text']], limit: 1);
        if (dup.isNotEmpty) {
          chunkIdMap[rid] = dup.first['id'] as int;
          continue;
        }
        await d.insert('chunks', _cleanColumns(rc));
        chunkIdMap[rid] = rid;
        changed = true;
      } else {
        chunkIdMap[rid] = rid;
      }
    }

    // 5. 回响绑定关系（pins / catEcho）
    final localPins = await localById('pins');
    for (final rp in rList('pins')) {
      final tid = rp['taskId'] as int? ?? 0;
      final cid = chunkIdMap[(rp['chunkId'] as int? ?? 0)] ?? (rp['chunkId'] as int? ?? 0);
      final dup = await d.query('pins', where: 'taskId=? AND chunkId=?', whereArgs: [tid, cid], limit: 1);
      if (dup.isEmpty && localPins[(rp['id'] as int? ?? -1)] == null) {
        final copy = Map<String, dynamic>.from(rp)..['chunkId'] = cid;
        await d.insert('pins', _cleanColumns(copy));
        changed = true;
      }
    }
    for (final rc in rList('catEcho')) {
      final catId = catMap[(rc['catId'] as int? ?? 0)] ?? (rc['catId'] as int? ?? 0);
      final cid = chunkIdMap[(rc['chunkId'] as int? ?? 0)] ?? (rc['chunkId'] as int? ?? 0);
      final dup = await d.query('catEcho', where: 'catId=? AND chunkId=?', whereArgs: [catId, cid], limit: 1);
      if (dup.isEmpty) {
        final copy = Map<String, dynamic>.from(rc)..['catId'] = catId..['chunkId'] = cid;
        await d.insert('catEcho', _cleanColumns(copy));
        changed = true;
      }
    }

    // 6. 习惯打卡 / 模板 / 番茄记录
    final localHabits = await localById('habits');
    final habitMap = <int, int>{};
    for (final rh in rList('habits')) {
      final rid = rh['id'] as int? ?? 0;
      if (localHabits.containsKey(rid)) { habitMap[rid] = rid; continue; }
      final sameName = await d.query('habits', where: 'name=?', whereArgs: [rh['name']], limit: 1);
      if (sameName.isNotEmpty) {
        habitMap[rid] = sameName.first['id'] as int;
      } else {
        await d.insert('habits', _cleanColumns(rh));
        habitMap[rid] = rid; changed = true;
      }
    }
    for (final rl in rList('habit_logs')) {
      final hid = habitMap[(rl['habitId'] as int? ?? 0)] ?? (rl['habitId'] as int? ?? 0);
      final dk = rl['dayKey'] as String? ?? '';
      final dup = await d.query('habit_logs', where: 'habitId=? AND dayKey=?', whereArgs: [hid, dk], limit: 1);
      if (dup.isEmpty) {
        final copy = Map<String, dynamic>.from(rl)..['habitId'] = hid;
        await d.insert('habit_logs', copy);
        changed = true;
      }
    }
    for (final rt in rList('templates')) {
      final name = rt['name'] as String? ?? '';
      final dup = await d.query('templates', where: 'name=?', whereArgs: [name], limit: 1);
      if (dup.isEmpty) {
        rt['catId'] = catMap[(rt['catId'] as int? ?? 0)] ?? (rt['catId'] as int? ?? 0);
        await d.insert('templates', _cleanColumns(rt));
        changed = true;
      }
    }
    final localFocus = await localById('focus_sessions');
    for (final rf in rList('focus_sessions')) {
      final rid = rf['id'] as int? ?? 0;
      if (!localFocus.containsKey(rid)) {
        await d.insert('focus_sessions', _cleanColumns(rf));
        changed = true;
      }
    }

    // 7. 精选偏好合并（一键听收藏列表 + 闪念学习规则）
    final rp = (remote['prefs'] as Map?) ?? const {};
    final prefs = await SharedPreferences.getInstance();
    try {
      final rOne = rp['oneListenItems'] as String? ?? '';
      if (rOne.isNotEmpty) {
        final localOne = prefs.getString('oneListenItems') ?? '[]';
        final lList = (jsonDecode(localOne) as List).map((e) => Map<String, dynamic>.from(e)).toList();
        final rArr = (jsonDecode(rOne) as List).map((e) => Map<String, dynamic>.from(e)).toList();
        var oChanged = false;
        for (final ri in rArr) {
          final key = ri['id']?.toString() ?? ri['name']?.toString() ?? '';
          if (key.isNotEmpty && !lList.any((x) => (x['id']?.toString() ?? x['name']) == key)) {
            lList.add(ri); oChanged = true;
          }
        }
        if (oChanged) {
          await prefs.setString('oneListenItems', jsonEncode(lList));
          changed = true;
        }
      }
    } catch (_) {}
    try {
      final rRules = rp['flash_learn_rules'] as String? ?? '';
      if (rRules.isNotEmpty) {
        final pRules = prefs.getString(kFlashLearnKey) ?? '[]';
        final lArr = (jsonDecode(pRules) as List).map((e) => Map<String, dynamic>.from(e)).toList();
        final rArr = (jsonDecode(rRules) as List).map((e) => Map<String, dynamic>.from(e)).toList();
        var rChanged = false;
        for (final rr in rArr) {
          final kw = rr['kw'] as String? ?? '';
          final exist = lArr.where((x) => x['kw'] == kw).toList();
          if (exist.isEmpty) {
            lArr.add(rr); rChanged = true;
          } else {
            final lt = (exist.first['ts'] as num?)?.toInt() ?? 0;
            final rt = (rr['ts'] as num?)?.toInt() ?? 0;
            if (rt > lt) { lArr.removeWhere((x) => x['kw'] == kw); lArr.add(rr); rChanged = true; }
          }
        }
        if (rChanged) {
          await prefs.setString(kFlashLearnKey, jsonEncode(lArr.take(120).toList()));
          changed = true;
        }
      }
    } catch (_) {}

    return changed;
  }

  Map<String, dynamic> _cleanColumns(Map<String, dynamic> m) {
    final copy = Map<String, dynamic>.from(m);
    copy.removeWhere((k, v) => v is! int && v is! double && v is! String && v != null);
    return copy;
  }
}

class DateFormatHelper {
  static String hhmm(DateTime d) =>
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}

const String kFlashLearnKey = 'flash_learn_rules';

// ---------------- 设置页同步卡片 ----------------
class LanSyncCard extends StatefulWidget {
  final VoidCallback onSynced;
  const LanSyncCard({super.key, required this.onSynced});
  @override
  State<LanSyncCard> createState() => _LanSyncCardState();
}

class _LanSyncCardState extends State<LanSyncCard> {
  final LanSync s = LanSync.instance;
  final ipCtrl = TextEditingController();
  bool enabled = true;
  String msg = '';
  bool busy = false;

  @override
  void initState() {
    super.initState();
    _init();
    Timer.periodic(const Duration(seconds: 3), (t) {
      if (!mounted) { t.cancel(); return; }
      setState(() {});
    });
  }

  Future<void> _init() async {
    await s.initIdentity();
    final p = await SharedPreferences.getInstance();
    enabled = p.getBool('sync_lan_enabled') ?? true;
    if (enabled && !s.running) await s.start();
    s.listeners.add(_onLanMerged);
    if (mounted) setState(() {});
  }

  void _onLanMerged() { widget.onSynced(); if (mounted) setState(() {}); }
  @override
  void dispose() { s.listeners.remove(_onLanMerged); ipCtrl.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) {
    final peerList = s.peers.values.toList();
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(padding: const EdgeInsets.all(12), child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(Icons.wifi, color: Util.purple(context)),
            const SizedBox(width: 6),
            Expanded(child: Text('同一 Wi-Fi 双端自动同步（手机 ↔ 电脑）',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Util.ink(context)))),
          ]),
          SwitchListTile(dense: true, contentPadding: EdgeInsets.zero,
            title: const Text('开启局域网同步服务（推荐两台设备都打开）', style: TextStyle(fontSize: 13)),
            value: enabled, onChanged: (v) async {
              setState(() => enabled = v);
              await s.setEnabled(v);
              setState(() {});
            }),
          Text(s.statusMsg, style: TextStyle(fontSize: 12, color: Util.purple(context))),
          const SizedBox(height: 4),
          Text('本机名称：${s.deviceName}　本机 IP：${s.localIp}',
              style: TextStyle(fontSize: 12, color: Util.ink2(context))),
          if (s.lastResult.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6),
              child: Text(s.lastResult, style: TextStyle(fontSize: 12, color: Util.green(context)))),
          const SizedBox(height: 8),
          Text(peerList.isEmpty ? '已自动发现的设备：（暂无，确保两台都在同一 Wi-Fi 并打开回响）' : '已自动发现设备（点「同步」立即合并）：',
              style: TextStyle(fontSize: 12, color: Util.ink2(context))),
          for (final p in peerList) ListTile(dense: true, contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.computer, size: 20),
            title: Text('${p.name}（${p.ip}）', style: const TextStyle(fontSize: 13)),
            trailing: TextButton(onPressed: busy ? null : () => _syncOne(p.ip),
                child: const Text('立即同步')),
          ),
          Row(children: [
            Expanded(child: TextField(controller: ipCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                isDense: true, labelText: '手动输入对方 IP（自动搜不到时用）',
                hintText: '例如 192.168.0.105', border: OutlineInputBorder()),
            )),
            const SizedBox(width: 8),
            FilledButton(onPressed: busy ? null : () => _syncOne(ipCtrl.text.trim()),
                child: const Text('连接同步')),
          ]),
          Padding(padding: const EdgeInsets.only(top: 8),
            child: Text('说明：任务、分类、笔记库、闪念学习规则、一键听收藏都会双向合并，改过的内容以最新修改为准，不会互相清空。Windows 首次运行若弹「Windows 安全中心警报」，请勾选「专用网络」并点允许。',
                style: TextStyle(fontSize: 11, color: Util.ink2(context), height: 1.5))),
        ],
      )),
    );
  }

  Future<void> _syncOne(String ip) async {
    if (ip.isEmpty) return;
    setState(() => busy = true);
    final r = await s.syncWithIp(ip);
    if (mounted) {
      setState(() { busy = false; msg = r['msg'] as String? ?? ''; });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }
    widget.onSynced();
  }
}
