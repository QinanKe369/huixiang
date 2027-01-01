// data.dart —— 数据模型与本地数据库（数据只存本机，DB v6 支持 Windows ffi 与新增功能表）
import 'dart:convert';
import 'dart:io';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart';

class Cat {
  int? id;
  String name;
  int ord;
  String? soundPath; // 分类自定义提醒音（本机文件路径）
  int vibrate; // 0 跟随全局 1 开 2 关
  Cat({this.id, required this.name, this.ord = 0, this.soundPath, this.vibrate = 0});
  Map<String, Object?> toMap() => {
        'id': id, 'name': name, 'ord': ord, 'soundPath': soundPath, 'vibrate': vibrate,
      };
  static Cat fromMap(Map m) => Cat(
      id: m['id'] as int?, name: m['name'] as String, ord: m['ord'] as int? ?? 0,
      soundPath: m['soundPath'] as String?, vibrate: m['vibrate'] as int? ?? 0);
}

class SubItem {
  String text;
  bool done;
  SubItem(this.text, [this.done = false]);
  Map<String, dynamic> toJson() => {'t': text, 'd': done};
  static SubItem fromJson(dynamic j) => SubItem(j['t'] as String, j['d'] as bool? ?? false);
}

class Task {
  int? id;
  String title;
  String note;
  int catId;
  int priority; // 0 低 1 中 2 高
  int? dueMs; // 到期时间毫秒（时间段时 = 开始时间）
  int? endMs; // 时间段结束时间毫秒（单点提醒为 null）
  String repeat; // none|daily|weekly|monthly
  bool done;
  int? doneAtMs;
  int? deletedAtMs; // 非 null = 在回收站
  List<SubItem> subs;
  int color; // 任务颜色：0 无 1 紫 2 红 3 黄 4 绿 5 蓝
  int alertMode; // 提醒方式：0 跟随分类 1 仅振动 2 响铃+振动 3 静音不震动
  String? taskSound; // 任务自定义提醒音路径（优先于分类）
  int vibProfile; // 震动节奏预设
  int vibOnMs;
  int vibOffMs;
  int vibDurSec;
  int leadMin; // 提前提醒（分钟）：0 = 不提前
  List<String> tags; // 多标签
  int sortOrder; // 手动拖拽排序序号
  int quadrant; // 四象限：0 自动判定 1 重要紧急 2 重要不紧急 3 紧急不重要 4 不重要不紧急
  int updatedAtMs; // 最后修改毫秒时间（用于双端同步 LWW）
  Task({
    this.id, required this.title, this.note = '', required this.catId,
    this.priority = 1, this.dueMs, this.endMs, this.repeat = 'none', this.done = false,
    this.doneAtMs, this.deletedAtMs, List<SubItem>? subs, this.color = 0,
    this.alertMode = 0, this.taskSound, this.vibProfile = 0,
    this.vibOnMs = -1, this.vibOffMs = -1, this.vibDurSec = -1, this.leadMin = 0,
    List<String>? tags, this.sortOrder = 0, this.quadrant = 0, this.updatedAtMs = 0,
  }) : subs = subs ?? [], tags = tags ?? [];

  List<String> get tagList => tags;

  Map<String, Object?> toMap() => {
        'id': id, 'title': title, 'note': note, 'catId': catId, 'priority': priority,
        'dueMs': dueMs, 'endMs': endMs, 'repeat': repeat, 'done': done ? 1 : 0, 'doneAtMs': doneAtMs,
        'deletedAtMs': deletedAtMs, 'subs': jsonEncode(subs.map((s) => s.toJson()).toList()),
        'color': color, 'alertMode': alertMode, 'taskSound': taskSound,
        'vibProfile': vibProfile, 'vibOnMs': vibOnMs, 'vibOffMs': vibOffMs,
        'vibDurSec': vibDurSec, 'leadMin': leadMin,
        'tags': tags.join(','), 'sortOrder': sortOrder, 'quadrant': quadrant,
        'updatedAtMs': updatedAtMs,
      };
  static Task fromMap(Map m) => Task(
        id: m['id'] as int?, title: m['title'] as String? ?? '', note: m['note'] as String? ?? '',
        catId: m['catId'] as int? ?? 0, priority: m['priority'] as int? ?? 1,
        dueMs: m['dueMs'] as int?, endMs: m['endMs'] as int?, repeat: m['repeat'] as String? ?? 'none',
        done: (m['done'] as int? ?? 0) == 1, doneAtMs: m['doneAtMs'] as int?,
        deletedAtMs: m['deletedAtMs'] as int?,
        subs: ((jsonDecode(m['subs'] as String? ?? '[]') as List))
            .map(SubItem.fromJson).toList(),
        color: m['color'] as int? ?? 0,
        alertMode: m['alertMode'] as int? ?? 0,
        taskSound: m['taskSound'] as String?,
        vibProfile: m['vibProfile'] as int? ?? 0,
        vibOnMs: m['vibOnMs'] as int? ?? -1,
        vibOffMs: m['vibOffMs'] as int? ?? -1,
        vibDurSec: m['vibDurSec'] as int? ?? -1,
        leadMin: m['leadMin'] as int? ?? 0,
        tags: (m['tags'] as String? ?? '').split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList(),
        sortOrder: m['sortOrder'] as int? ?? 0,
        quadrant: m['quadrant'] as int? ?? 0,
        updatedAtMs: m['updatedAtMs'] as int? ?? 0,
      );
  DateTime? get due => dueMs == null ? null : DateTime.fromMillisecondsSinceEpoch(dueMs!);
  DateTime? get end => endMs == null ? null : DateTime.fromMillisecondsSinceEpoch(endMs!);
  /// 是否为时间段任务（有开始也有结束，且结束晚于开始）
  bool get isRange => dueMs != null && endMs != null && endMs! > dueMs!;

  // 象限自动判定：手动指定(1~4)优先；未指定时 高优/24h内=重要或紧急 组合
  int effectiveQuadrant() {
    if (quadrant >= 1 && quadrant <= 4) return quadrant;
    final now = DateTime.now().millisecondsSinceEpoch;
    final urgent = (dueMs != null && dueMs! - now <= 86400000) || priority == 2;
    final important = priority >= 1 || quadrant != 0;
    if (important && urgent) return 1;
    if (important && !urgent) return 2;
    if (!important && urgent) return 3;
    return 4;
  }
}

class NoteDoc { int? id; String filename; NoteDoc({this.id, required this.filename}); }
class NoteGroup {
  int? id; String name; int ord;
  NoteGroup({this.id, required this.name, this.ord = 0});
  Map<String, dynamic> toMap() => {'id': id, 'name': name, 'ord': ord};
}
class NoteChunk {
  int? id; int docId; int groupId; String text; int ord;
  NoteChunk({this.id, required this.docId, required this.groupId, required this.text, this.ord = 0});
}

class Habit {
  int? id; String name; int color; int createdMs; int archived;
  Habit({this.id, required this.name, this.color = 1, this.createdMs = 0, this.archived = 0});
  Map<String, Object?> toMap() => {
    'id': id, 'name': name, 'color': color, 'createdMs': createdMs, 'archived': archived,
  };
  static Habit fromMap(Map m) => Habit(
    id: m['id'] as int?, name: m['name'] as String? ?? '',
    color: m['color'] as int? ?? 1, createdMs: m['createdMs'] as int? ?? 0,
    archived: m['archived'] as int? ?? 0);
}

class TaskTemplate {
  int? id; String name; int catId; int priority; List<SubItem> items; int createdMs;
  TaskTemplate({this.id, required this.name, this.catId = 0, this.priority = 1,
    List<SubItem>? items, this.createdMs = 0}) : items = items ?? [];
  Map<String, Object?> toMap() => {
    'id': id, 'name': name, 'catId': catId, 'priority': priority,
    'itemsJson': jsonEncode(items.map((e) => {'t': e.text}).toList()), 'createdMs': createdMs,
  };
  static TaskTemplate fromMap(Map m) => TaskTemplate(
    id: m['id'] as int?, name: m['name'] as String? ?? '',
    catId: m['catId'] as int? ?? 0, priority: m['priority'] as int? ?? 1,
    items: ((jsonDecode(m['itemsJson'] as String? ?? '[]') as List)).map(SubItem.fromJson).toList(),
    createdMs: m['createdMs'] as int? ?? 0);
}

class DB {
  static Database? _db;
  static String? _resolvedPath;

  static bool get isDesktop =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  static Future<void> closeDbForTest() async {
    try { await _db?.close(); } catch (_) {}
    _db = null;
    _resolvedPath = null;
  }
  static void setDbPathForTest(String path) {
    _resolvedPath = path;
  }

  static Future<String> dbFilePath() async {
    if (_resolvedPath != null) return _resolvedPath!;
    if (isDesktop) {
      final dir = await getApplicationSupportDirectory();
      _resolvedPath = join(dir.path, 'huixiang.db');
    } else {
      final dir = await getDatabasesPath();
      _resolvedPath = join(dir, 'huixiang.db');
    }
    return _resolvedPath!;
  }

  static Future<Database> get db async {
    if (_db != null) return _db!;
    if (isDesktop) {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    }
    final path = await dbFilePath();
    _db = await openDatabase(path, version: 8,
        onCreate: (d, v) async {
      await d.execute('CREATE TABLE cats(id INTEGER PRIMARY KEY AUTOINCREMENT,'
          'name TEXT, ord INTEGER, soundPath TEXT, vibrate INTEGER)');
      await d.execute('CREATE TABLE tasks(id INTEGER PRIMARY KEY AUTOINCREMENT,'
          'title TEXT, note TEXT, catId INTEGER, priority INTEGER, dueMs INTEGER, endMs INTEGER,'
          'repeat TEXT, done INTEGER, doneAtMs INTEGER, deletedAtMs INTEGER, subs TEXT,'
          'color INTEGER DEFAULT 0, alertMode INTEGER DEFAULT 0, taskSound TEXT,'
          'vibProfile INTEGER DEFAULT 0, vibOnMs INTEGER DEFAULT -1,'
          'vibOffMs INTEGER DEFAULT -1, vibDurSec INTEGER DEFAULT -1, leadMin INTEGER DEFAULT 0,'
          "tags TEXT DEFAULT '', sortOrder INTEGER DEFAULT 0, quadrant INTEGER DEFAULT 0, updatedAtMs INTEGER DEFAULT 0)");
      await d.execute('CREATE TABLE docs(id INTEGER PRIMARY KEY AUTOINCREMENT, filename TEXT)');
      await d.execute('CREATE TABLE groups(id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT, ord INTEGER)');
      await d.execute('CREATE TABLE chunks(id INTEGER PRIMARY KEY AUTOINCREMENT,'
          'docId INTEGER, groupId INTEGER, text TEXT, ord INTEGER)');
      await d.execute('CREATE TABLE pins(id INTEGER PRIMARY KEY AUTOINCREMENT,'
          'taskId INTEGER, chunkId INTEGER, ord INTEGER)');
      await d.execute('CREATE TABLE catEcho(id INTEGER PRIMARY KEY AUTOINCREMENT,'
          'catId INTEGER, chunkId INTEGER, ord INTEGER)');
      await d.execute('CREATE TABLE history(id INTEGER PRIMARY KEY AUTOINCREMENT,'
          'ts INTEGER, action TEXT, detail TEXT)');
      await _createV6Tables(d);
      await _createV7Tables(d);
      for (final n in ['每日定课', '工作', '生活', '购物']) {
        await d.insert('cats', Cat(name: n, ord: 0).toMap()..remove('id'));
      }
      await d.insert('groups', NoteGroup(name: '未分组').toMap()..remove('id'));
    }, onUpgrade: (d, oldV, newV) async {
      if (oldV < 2) {
        await d.execute('ALTER TABLE tasks ADD COLUMN color INTEGER DEFAULT 0');
      }
      if (oldV < 3) {
        await d.execute('ALTER TABLE tasks ADD COLUMN alertMode INTEGER DEFAULT 0');
        await d.execute('ALTER TABLE tasks ADD COLUMN taskSound TEXT');
      }
      if (oldV < 4) {
        await d.execute('ALTER TABLE tasks ADD COLUMN vibProfile INTEGER DEFAULT 0');
        await d.execute('ALTER TABLE tasks ADD COLUMN vibOnMs INTEGER DEFAULT -1');
        await d.execute('ALTER TABLE tasks ADD COLUMN vibOffMs INTEGER DEFAULT -1');
        await d.execute('ALTER TABLE tasks ADD COLUMN vibDurSec INTEGER DEFAULT -1');
        await d.execute('ALTER TABLE tasks ADD COLUMN leadMin INTEGER DEFAULT 0');
      }
      if (oldV < 5) {
        await d.execute('CREATE TABLE IF NOT EXISTS history('
            'id INTEGER PRIMARY KEY AUTOINCREMENT, ts INTEGER, action TEXT, detail TEXT)');
      }
      if (oldV < 6) {
        for (final col in const [
          "tags TEXT DEFAULT ''",
          'sortOrder INTEGER DEFAULT 0',
          'quadrant INTEGER DEFAULT 0',
          'updatedAtMs INTEGER DEFAULT 0',
        ]) {
          try { await d.execute('ALTER TABLE tasks ADD COLUMN $col'); } catch (_) {}
        }
        await _createV6Tables(d);
      }
      if (oldV < 7) {
        await _createV7Tables(d);
      }
      if (oldV < 8) {
        try { await d.execute('ALTER TABLE tasks ADD COLUMN endMs INTEGER'); } catch (_) {}
      }
    });
    return _db!;
  }

  static Future<void> _createV7Tables(Database d) async {
    await d.execute('CREATE TABLE IF NOT EXISTS ask_rules('
        'id INTEGER PRIMARY KEY AUTOINCREMENT, query TEXT, chunkIds TEXT, createdMs INTEGER DEFAULT 0)');
  }

  static Future<void> _createV6Tables(Database d) async {
    await d.execute('CREATE TABLE IF NOT EXISTS habits(id INTEGER PRIMARY KEY AUTOINCREMENT,'
        'name TEXT, color INTEGER DEFAULT 1, createdMs INTEGER DEFAULT 0, archived INTEGER DEFAULT 0)');
    await d.execute('CREATE TABLE IF NOT EXISTS habit_logs(id INTEGER PRIMARY KEY AUTOINCREMENT,'
        'habitId INTEGER, dayKey TEXT, ts INTEGER DEFAULT 0)');
    await d.execute('CREATE TABLE IF NOT EXISTS templates(id INTEGER PRIMARY KEY AUTOINCREMENT,'
        'name TEXT, catId INTEGER DEFAULT 0, priority INTEGER DEFAULT 1, itemsJson TEXT, createdMs INTEGER DEFAULT 0)');
    await d.execute('CREATE TABLE IF NOT EXISTS focus_sessions(id INTEGER PRIMARY KEY AUTOINCREMENT,'
        'taskId INTEGER, taskTitle TEXT, minutes INTEGER DEFAULT 0, ts INTEGER DEFAULT 0)');
  }


  // ---- 分类 ----
  static Future<List<Cat>> cats() async {
    final r = await (await db).query('cats', orderBy: 'ord, id');
    return r.map(Cat.fromMap).toList();
  }
  static Future<int> addCat(String name) async {
    final all = await cats();
    final id = await (await db).insert('cats', Cat(name: name, ord: all.length).toMap()..remove('id'));
    await logHistory('新建分类', '「$name」');
    return id;
  }
  static Future<void> renameCat(int id, String name) async {
    await (await db).update('cats', {'name': name}, where: 'id=?', whereArgs: [id]);
    await logHistory('重命名分类', '改为「$name」');
  }
  static Future<void> reorderCats(List<int> ids) async {
    final d = await db;
    final batch = d.batch();
    for (var i = 0; i < ids.length; i++) {
      batch.update('cats', {'ord': i}, where: 'id=?', whereArgs: [ids[i]]);
    }
    await batch.commit();
  }
  static Future<void> delCat(int id, int fallbackCatId) async {
    final d = await db;
    await d.update('tasks', {'catId': fallbackCatId}, where: 'catId=?', whereArgs: [id]);
    await d.delete('catEcho', where: 'catId=?', whereArgs: [id]);
    await d.delete('cats', where: 'id=?', whereArgs: [id]);
  }
  static Future<void> setCatAlert(int id, String? soundPath, int vibrate) async {
    await (await db).update('cats', {'soundPath': soundPath, 'vibrate': vibrate},
        where: 'id=?', whereArgs: [id]);
  }

  // ---- 改动历史（只记录，绝不外传） ----
  static Future<void> logHistory(String action, String detail) async {
    try {
      await (await db).insert('history', {
        'ts': DateTime.now().millisecondsSinceEpoch,
        'action': action,
        'detail': detail.length > 300 ? detail.substring(0, 300) : detail,
      });
    } catch (_) {}
  }
  static Future<List<Map<String, Object?>>> history({int limit = 500}) async =>
      (await db).query('history', orderBy: 'ts DESC, id DESC', limit: limit);
  static Future<void> clearHistory() async =>
      (await db).delete('history');

  // ---- 任务 ----
  static Future<List<Task>> tasks({bool trash = false}) async {
    final r = await (await db).query('tasks', orderBy: 'sortOrder ASC, id ASC');
    return r.map(Task.fromMap).where((t) => trash
        ? t.deletedAtMs != null
        : t.deletedAtMs == null).toList();
  }
  static Future<int> addTask(Task t, {bool log = true}) async {
    if (t.updatedAtMs == 0) t.updatedAtMs = DateTime.now().millisecondsSinceEpoch;
    final d = await db;
    if (t.sortOrder == 0) {
      final r = await d.rawQuery('SELECT COALESCE(MAX(sortOrder), 0) + 1 FROM tasks');
      if (r.isNotEmpty) t.sortOrder = (r.first.values.first as num?)?.toInt() ?? 1;
    }
    final id = await d.insert('tasks', t.toMap()..remove('id'));
    t.id = id;
    if (log) await logHistory('新建', '「${t.title}」');
    return id;
  }
  static Future<void> updateTask(Task t, {bool log = true}) async {
    t.updatedAtMs = DateTime.now().millisecondsSinceEpoch;
    await (await db).update('tasks', t.toMap(), where: 'id=?', whereArgs: [t.id]);
    if (log) await logHistory('修改', '「${t.title}」');
  }
  static Future<void> reorderTasks(List<int> orderedIds) async {
    final d = await db;
    final now = DateTime.now().millisecondsSinceEpoch;
    final batch = d.batch();
    for (var i = 0; i < orderedIds.length; i++) {
      batch.update('tasks', {'sortOrder': i + 1, 'updatedAtMs': now},
          where: 'id=?', whereArgs: [orderedIds[i]]);
    }
    await batch.commit();
  }
  static Future<void> softDelTask(int id) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await (await db).update('tasks', {'deletedAtMs': now, 'updatedAtMs': now},
        where: 'id=?', whereArgs: [id]);
    await logHistory('删除(进回收站)', '任务 #$id');
  }
  static Future<void> restoreTask(int id) async {
    await (await db).update('tasks', {'deletedAtMs': null, 'updatedAtMs': DateTime.now().millisecondsSinceEpoch},
        where: 'id=?', whereArgs: [id]);
    await logHistory('从回收站恢复', '任务 #$id');
  }
  static Future<void> purgeTask(int id) async =>
      (await db).delete('tasks', where: 'id=?', whereArgs: [id]);
  static Future<void> toggleDone(Task t) async {
    final wasDone = t.done;
    t.done = !t.done;
    t.doneAtMs = t.done ? DateTime.now().millisecondsSinceEpoch : null;
    if (t.done && t.repeat != 'none' && t.due != null) {
      final d = t.due!;
      DateTime next;
      switch (t.repeat) {
        case 'daily': next = d.add(const Duration(days: 1)); break;
        case 'weekly': next = d.add(const Duration(days: 7)); break;
        case 'monthly': next = DateTime(d.year, d.month + 1, d.day, d.hour, d.minute); break;
        default: next = d;
      }
      final endDelta = (t.end != null && t.due != null) ? t.end!.difference(t.due!) : null;
      final nt = Task(
          title: t.title, note: t.note, catId: t.catId, priority: t.priority,
          dueMs: next.millisecondsSinceEpoch, repeat: t.repeat,
          endMs: endDelta != null ? next.add(endDelta).millisecondsSinceEpoch : null,
          subs: t.subs.map((s) => SubItem(s.text)).toList(), color: t.color,
          tags: List<String>.from(t.tags), quadrant: t.quadrant, alertMode: t.alertMode,
          leadMin: t.leadMin, taskSound: t.taskSound);
      t.repeat = 'none'; t.dueMs = null; t.endMs = null;
      await addTask(nt, log: false);
    }
    await updateTask(t, log: false);
    await logHistory(wasDone ? '取消完成' : '完成', '「${t.title}」');
  }

  // ---- 习惯打卡 ----
  static Future<List<Habit>> habits({bool includeArchived = false}) async {
    final r = await (await db).query('habits',
        where: includeArchived ? null : 'archived=0', orderBy: 'createdMs, id');
    return r.map(Habit.fromMap).toList();
  }
  static Future<int> addHabit(String name, int color) async {
    return (await db).insert('habits', Habit(
        name: name, color: color, createdMs: DateTime.now().millisecondsSinceEpoch).toMap()..remove('id'));
  }
  static Future<void> archiveHabit(int id) async {
    await (await db).update('habits', {'archived': 1}, where: 'id=?', whereArgs: [id]);
  }
  static Future<void> delHabit(int id) async {
    final d = await db;
    await d.delete('habit_logs', where: 'habitId=?', whereArgs: [id]);
    await d.delete('habits', where: 'id=?', whereArgs: [id]);
  }
  static Future<Set<String>> habitDayKeys(int habitId) async {
    final r = await (await db).query('habit_logs', where: 'habitId=?', whereArgs: [habitId]);
    return r.map((m) => m['dayKey'] as String).toSet();
  }
  static Future<void> setHabitDay(int habitId, String dayKey, bool on) async {
    final d = await db;
    if (on) {
      final exist = await d.query('habit_logs', where: 'habitId=? AND dayKey=?', whereArgs: [habitId, dayKey], limit: 1);
      if (exist.isEmpty) {
        await d.insert('habit_logs', {'habitId': habitId, 'dayKey': dayKey, 'ts': DateTime.now().millisecondsSinceEpoch});
      }
    } else {
      await d.delete('habit_logs', where: 'habitId=? AND dayKey=?', whereArgs: [habitId, dayKey]);
    }
  }

  // ---- 固定模板 ----
  static Future<List<TaskTemplate>> templates() async {
    final r = await (await db).query('templates', orderBy: 'createdMs DESC, id DESC');
    return r.map(TaskTemplate.fromMap).toList();
  }
  static Future<int> addTemplate(TaskTemplate t) async {
    final m = t.toMap()..remove('id');
    if (t.createdMs == 0) m['createdMs'] = DateTime.now().millisecondsSinceEpoch;
    return (await db).insert('templates', m);
  }
  static Future<void> delTemplate(int id) async =>
      (await db).delete('templates', where: 'id=?', whereArgs: [id]);

  // ---- 番茄专注记录 ----
  static Future<void> addFocusSession(int? taskId, String taskTitle, int minutes) async {
    await (await db).insert('focus_sessions', {
      'taskId': taskId, 'taskTitle': taskTitle, 'minutes': minutes,
      'ts': DateTime.now().millisecondsSinceEpoch,
    });
  }
  static Future<List<Map<String, Object?>>> focusSessions({int limit = 200}) async =>
      (await db).query('focus_sessions', orderBy: 'ts DESC, id DESC', limit: limit);

  // ---- 笔记库 ----
  static Future<List<NoteGroup>> groups() async {
    final r = await (await db).query('groups', orderBy: 'ord, id');
    return r.map((m) => NoteGroup(id: m['id'] as int?, name: m['name'] as String,
        ord: m['ord'] as int? ?? 0)).toList();
  }
  static Future<int> addGroup(String name) async {
    final all = await groups();
    return (await db).insert('groups', NoteGroup(name: name, ord: all.length).toMap()..remove('id'));
  }
  static Future<void> delGroup(int id, int fallback) async {
    final d = await db;
    await d.update('chunks', {'groupId': fallback}, where: 'groupId=?', whereArgs: [id]);
    await d.delete('groups', where: 'id=?', whereArgs: [id]);
  }
  static Future<void> renameGroup(int id, String name) async {
    await (await db).update('groups', {'name': name}, where: 'id=?', whereArgs: [id]);
  }
  static Future<int> addDoc(String filename) async {
    final id = await (await db).insert('docs', {'filename': filename});
    return id;
  }
  static Future<int> addChunk(NoteChunk c) async =>
      (await db).insert('chunks', {'docId': c.docId, 'groupId': c.groupId, 'text': c.text, 'ord': c.ord});
  static Future<void> moveChunk(int chunkId, int groupId) async =>
      (await db).update('chunks', {'groupId': groupId}, where: 'id=?', whereArgs: [chunkId]);
  static Future<void> delChunk(int chunkId) async {
    final d = await db;
    await d.delete('pins', where: 'chunkId=?', whereArgs: [chunkId]);
    await d.delete('catEcho', where: 'chunkId=?', whereArgs: [chunkId]);
    await d.delete('chunks', where: 'id=?', whereArgs: [chunkId]);
  }
  static Future<List<Map<String, Object?>>> allChunks() async =>
      (await db).query('chunks', orderBy: 'docId, ord');

  // 大批量导入：分批事务写入，界面不卡死，支持进度回调
  static Future<void> addChunksBatch(List<NoteChunk> list,
      {void Function(int done, int total)? onProgress}) async {
    final d = await db;
    const step = 200;
    var done = 0;
    for (var i = 0; i < list.length; i += step) {
      final end = (i + step < list.length) ? i + step : list.length;
      final batch = d.batch();
      for (final c in list.sublist(i, end)) {
        batch.insert('chunks',
            {'docId': c.docId, 'groupId': c.groupId, 'text': c.text, 'ord': c.ord});
      }
      await batch.commit(noResult: true);
      done = end;
      onProgress?.call(done, list.length);
      await Future<void>.delayed(Duration.zero); // 让出 UI 帧
    }
  }

  static Future<void> updateChunk(int chunkId, String text) async {
    await (await db).update('chunks', {'text': text}, where: 'id=?', whereArgs: [chunkId]);
  }

  static Future<int> countChunksInGroup(int groupId, {int? docId, String keyword = ''}) async {
    final d = await db;
    final cond = StringBuffer('groupId=?');
    final args = <Object?>[groupId];
    if (docId != null) { cond.write(' AND docId=?'); args.add(docId); }
    if (keyword.trim().isNotEmpty) { cond.write(' AND instr(text, ?) > 0'); args.add(keyword.trim()); }
    final r = await d.rawQuery('SELECT COUNT(*) c FROM chunks WHERE $cond', args);
    return (r.first['c'] as num?)?.toInt() ?? 0;
  }

  static Future<List<Map<String, Object?>>> chunksInGroup(int groupId,
      {int? docId, String keyword = '', int limit = 60, int offset = 0}) async {
    final d = await db;
    final cond = StringBuffer('c.groupId=?');
    final args = <Object?>[groupId];
    if (docId != null) { cond.write(' AND c.docId=?'); args.add(docId); }
    if (keyword.trim().isNotEmpty) { cond.write(' AND instr(c.text, ?) > 0'); args.add(keyword.trim()); }
    return d.rawQuery(
        'SELECT c.id id, c.docId docId, c.groupId groupId, c.text text, c.ord ord, '
        'COALESCE(d.filename, \'\') filename FROM chunks c LEFT JOIN docs d ON c.docId=d.id '
        'WHERE $cond ORDER BY c.docId, c.ord LIMIT ? OFFSET ?',
        [...args, limit, offset]);
  }

  static Future<Map<int, int>> groupChunkCounts() async {
    final r = await (await db).rawQuery('SELECT groupId, COUNT(*) c FROM chunks GROUP BY groupId');
    return {for (final m in r) (m['groupId'] as num).toInt(): (m['c'] as num).toInt()};
  }

  // 某分组内按来源文件（书/txt）拆分统计
  static Future<List<Map<String, Object?>>> docBreakdown(int groupId) async {
    return (await db).rawQuery(
        'SELECT c.docId docId, COALESCE(d.filename, \'未命名来源\') filename, COUNT(*) cnt '
        'FROM chunks c LEFT JOIN docs d ON c.docId=d.id WHERE c.groupId=? '
        'GROUP BY c.docId ORDER BY MIN(c.id)', [groupId]);
  }

  static Future<Map<String, Object?>?> findDocByName(String filename) async {
    final r = await (await db).query('docs', where: 'filename=?', whereArgs: [filename], limit: 1);
    return r.isEmpty ? null : r.first;
  }

  static Future<int> docChunkCount(int docId) async {
    final r = await (await db).rawQuery('SELECT COUNT(*) c FROM chunks WHERE docId=?', [docId]);
    return (r.first['c'] as num?)?.toInt() ?? 0;
  }

  static Future<void> deleteDocChunks(int docId) async {
    final d = await db;
    final r = await d.query('chunks', columns: ['id'], where: 'docId=?', whereArgs: [docId]);
    final ids = [for (final m in r) m['id'] as int];
    for (final id in ids) {
      await d.delete('pins', where: 'chunkId=?', whereArgs: [id]);
      await d.delete('catEcho', where: 'chunkId=?', whereArgs: [id]);
    }
    await d.delete('chunks', where: 'docId=?', whereArgs: [docId]);
  }

  // ---- 问法教学规则（教一次就记住：以后这样问直接按 1~6 顺位贴这几句） ----
  static Future<List<Map<String, Object?>>> askRules() async =>
      (await db).query('ask_rules', orderBy: 'id DESC');
  static Future<int> addAskRule(String query, List<int> chunkIds) async {
    final d = await db;
    final old = await d.query('ask_rules', where: 'query=?', whereArgs: [query], limit: 1);
    if (old.isNotEmpty) {
      final id = old.first['id'] as int;
      await d.update('ask_rules',
          {'chunkIds': jsonEncode(chunkIds), 'createdMs': DateTime.now().millisecondsSinceEpoch},
          where: 'id=?', whereArgs: [id]);
      return id;
    }
    return d.insert('ask_rules', {
      'query': query, 'chunkIds': jsonEncode(chunkIds),
      'createdMs': DateTime.now().millisecondsSinceEpoch,
    });
  }
  static Future<void> delAskRule(int id) async {
    await (await db).delete('ask_rules', where: 'id=?', whereArgs: [id]);
  }

  static Future<void> reorderPins(int taskId, List<int> orderedChunkIds) async {
    final d = await db;
    final b = d.batch();
    for (var i = 0; i < orderedChunkIds.length; i++) {
      b.update('pins', {'ord': i}, where: 'taskId=? AND chunkId=?', whereArgs: [taskId, orderedChunkIds[i]]);
    }
    await b.commit(noResult: true);
  }
  static Future<void> reorderCatEcho(int catId, List<int> orderedChunkIds) async {
    final d = await db;
    final b = d.batch();
    for (var i = 0; i < orderedChunkIds.length; i++) {
      b.update('catEcho', {'ord': i}, where: 'catId=? AND chunkId=?', whereArgs: [catId, orderedChunkIds[i]]);
    }
    await b.commit(noResult: true);
  }
  static Future<void> unbindCatEcho(int catId, int chunkId) async {
    await (await db).delete('catEcho', where: 'catId=? AND chunkId=?', whereArgs: [catId, chunkId]);
  }
  static Future<List<int>> catEchoForOrderedIds(int catId) async {
    final r = await (await db).query('catEcho', columns: ['id', 'chunkId'],
        where: 'catId=?', whereArgs: [catId], orderBy: 'ord, id');
    return [for (final m in r) m['chunkId'] as int];
  }

  // ---- 回响绑定 ----
  static Future<void> pinChunk(int taskId, int chunkId, int ord) async {
    final d = await db;
    await d.delete('pins', where: 'taskId=? AND chunkId=?', whereArgs: [taskId, chunkId]);
    await d.insert('pins', {'taskId': taskId, 'chunkId': chunkId, 'ord': ord});
  }
  static Future<void> unpinChunk(int taskId, int chunkId) async =>
      (await db).delete('pins', where: 'taskId=? AND chunkId=?', whereArgs: [taskId, chunkId]);
  static Future<List<int>> pinnedFor(int taskId) async {
    final r = await (await db).query('pins', where: 'taskId=?', whereArgs: [taskId],
        orderBy: 'ord, id');
    return r.map((m) => m['chunkId'] as int).toList();
  }
  static Future<void> bindCatEcho(int catId, int chunkId, int ord) async {
    final d = await db;
    await d.delete('catEcho', where: 'catId=? AND chunkId=?', whereArgs: [catId, chunkId]);
    var o = ord;
    if (ord < 0) {
      final cur = await catEchoFor(catId);
      o = cur.length; // 追加到末尾顺位，不顶掉前面排好的 1~6 句
    }
    await d.insert('catEcho', {'catId': catId, 'chunkId': chunkId, 'ord': o});
  }
  static Future<List<int>> catEchoFor(int catId) async {
    final r = await (await db).query('catEcho', where: 'catId=?', whereArgs: [catId],
        orderBy: 'ord, id');
    return r.map((m) => m['chunkId'] as int).toList();
  }
  static Future<String> chunkText(int chunkId) async {
    final r = await (await db).query('chunks', where: 'id=?', whereArgs: [chunkId], limit: 1);
    return r.isEmpty ? '' : (r.first['text'] as String? ?? '');
  }
  static Future<String> chunkSource(int chunkId) async {
    final r = await (await db).rawQuery(
        'SELECT d.filename f FROM chunks c JOIN docs d ON c.docId=d.id WHERE c.id=?', [chunkId]);
    return r.isEmpty ? '' : (r.first['f'] as String? ?? '');
  }
}
