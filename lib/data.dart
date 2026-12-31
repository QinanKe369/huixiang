// data.dart —— 数据模型与本地数据库（数据只存本机）
import 'dart:convert';
import 'package:sqflite/sqflite.dart';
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
  int? dueMs; // 到期时间毫秒
  String repeat; // none|daily|weekly|monthly
  bool done;
  int? doneAtMs;
  int? deletedAtMs; // 非 null = 在回收站
  List<SubItem> subs;
  int color; // 任务颜色：0 无 1 紫 2 红 3 黄 4 绿 5 蓝
  int alertMode; // 提醒方式：0 跟随分类 1 仅振动 2 响铃+振动 3 静音不震动
  String? taskSound; // 任务自定义提醒音路径（优先于分类）
  int vibProfile; // 震动节奏预设：0 跟随全局 1 轻点一下 2 标准强提醒 3 急促连震 4 持久强震 5 自定义
  int vibOnMs; // 自定义：每次震多少毫秒（-1 = 跟随）
  int vibOffMs; // 自定义：每次停多少毫秒（-1 = 跟随）
  int vibDurSec; // 自定义：一次持续震多少秒（-1 = 跟随）
  int leadMin; // 提前提醒（分钟）：0 = 不提前
  Task({
    this.id, required this.title, this.note = '', required this.catId,
    this.priority = 1, this.dueMs, this.repeat = 'none', this.done = false,
    this.doneAtMs, this.deletedAtMs, List<SubItem>? subs, this.color = 0,
    this.alertMode = 0, this.taskSound, this.vibProfile = 0,
    this.vibOnMs = -1, this.vibOffMs = -1, this.vibDurSec = -1, this.leadMin = 0,
  }) : subs = subs ?? [];

  Map<String, Object?> toMap() => {
        'id': id, 'title': title, 'note': note, 'catId': catId, 'priority': priority,
        'dueMs': dueMs, 'repeat': repeat, 'done': done ? 1 : 0, 'doneAtMs': doneAtMs,
        'deletedAtMs': deletedAtMs, 'subs': jsonEncode(subs.map((s) => s.toJson()).toList()),
        'color': color, 'alertMode': alertMode, 'taskSound': taskSound,
        'vibProfile': vibProfile, 'vibOnMs': vibOnMs, 'vibOffMs': vibOffMs,
        'vibDurSec': vibDurSec, 'leadMin': leadMin,
      };
  static Task fromMap(Map m) => Task(
        id: m['id'] as int?, title: m['title'] as String, note: m['note'] as String? ?? '',
        catId: m['catId'] as int? ?? 0, priority: m['priority'] as int? ?? 1,
        dueMs: m['dueMs'] as int?, repeat: m['repeat'] as String? ?? 'none',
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
      );
  DateTime? get due => dueMs == null ? null : DateTime.fromMillisecondsSinceEpoch(dueMs!);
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

class DB {
  static Database? _db;
  static Future<Database> get db async {
    if (_db != null) return _db!;
    final dir = await getDatabasesPath();
    _db = await openDatabase(join(dir, 'huixiang.db'), version: 5,
        onCreate: (d, v) async {
      await d.execute('CREATE TABLE cats(id INTEGER PRIMARY KEY AUTOINCREMENT,'
          'name TEXT, ord INTEGER, soundPath TEXT, vibrate INTEGER)');
      await d.execute('CREATE TABLE tasks(id INTEGER PRIMARY KEY AUTOINCREMENT,'
          'title TEXT, note TEXT, catId INTEGER, priority INTEGER, dueMs INTEGER,'
          'repeat TEXT, done INTEGER, doneAtMs INTEGER, deletedAtMs INTEGER, subs TEXT,'
          'color INTEGER DEFAULT 0, alertMode INTEGER DEFAULT 0, taskSound TEXT,'
          'vibProfile INTEGER DEFAULT 0, vibOnMs INTEGER DEFAULT -1,'
          'vibOffMs INTEGER DEFAULT -1, vibDurSec INTEGER DEFAULT -1, leadMin INTEGER DEFAULT 0)');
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
      // 默认分类
      for (final n in ['每日定课', '工作', '生活', '购物']) {
        await d.insert('cats', Cat(name: n, ord: 0).toMap()..remove('id'));
      }
      await d.insert('groups', NoteGroup(name: '未分组').toMap()..remove('id'));
    }, onUpgrade: (d, oldV, newV) async {
      // v1 → v2：任务新增「颜色」列（老数据默认 0 无色）
      if (oldV < 2) {
        await d.execute('ALTER TABLE tasks ADD COLUMN color INTEGER DEFAULT 0');
      }
      // v2 → v3：任务新增「提醒方式」与「自定义提醒音」列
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
    });
    return _db!;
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
    final batch = (await d).batch();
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
    final r = await (await db).query('tasks', orderBy: 'dueMs IS NULL, dueMs, priority DESC, id');
    return r.map(Task.fromMap).where((t) => trash
        ? t.deletedAtMs != null
        : t.deletedAtMs == null).toList();
  }
  static Future<int> addTask(Task t, {bool log = true}) async {
    final id = await (await db).insert('tasks', t.toMap()..remove('id'));
    t.id = id;
    if (log) await logHistory('新建', '「${t.title}」');
    return id;
  }
  static Future<void> updateTask(Task t, {bool log = true}) async {
    await (await db).update('tasks', t.toMap(), where: 'id=?', whereArgs: [t.id]);
    if (log) await logHistory('修改', '「${t.title}」');
  }
  static Future<void> softDelTask(int id) async {
    await (await db).update('tasks', {'deletedAtMs': DateTime.now().millisecondsSinceEpoch},
        where: 'id=?', whereArgs: [id]);
    await logHistory('删除(进回收站)', '任务 #$id');
  }
  static Future<void> restoreTask(int id) async {
    await (await db).update('tasks', {'deletedAtMs': null}, where: 'id=?', whereArgs: [id]);
    await logHistory('从回收站恢复', '任务 #$id');
  }
  static Future<void> purgeTask(int id) async =>
      (await db).delete('tasks', where: 'id=?', whereArgs: [id]);
  static Future<void> toggleDone(Task t) async {
    final wasDone = t.done;
    t.done = !t.done;
    t.doneAtMs = t.done ? DateTime.now().millisecondsSinceEpoch : null;
    if (t.done && t.repeat != 'none' && t.due != null) {
      // 重复任务：完成后生成下一次
      final d = t.due!;
      DateTime next;
      switch (t.repeat) {
        case 'daily': next = d.add(const Duration(days: 1)); break;
        case 'weekly': next = d.add(const Duration(days: 7)); break;
        case 'monthly': next = DateTime(d.year, d.month + 1, d.day, d.hour, d.minute); break;
        default: next = d;
      }
      final nt = Task(
          title: t.title, note: t.note, catId: t.catId, priority: t.priority,
          dueMs: next.millisecondsSinceEpoch, repeat: t.repeat,
          subs: t.subs.map((s) => SubItem(s.text)).toList(), color: t.color);
      t.repeat = 'none'; t.dueMs = null;
      await addTask(nt, log: false);
    }
    await updateTask(t, log: false);
    await logHistory(wasDone ? '取消完成' : '完成', '「${t.title}」');
  }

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
    await d.insert('catEcho', {'catId': catId, 'chunkId': chunkId, 'ord': ord});
  }
  static Future<List<int>> catEchoFor(int catId) async {
    final r = await (await db).query('catEcho', where: 'catId=?', whereArgs: [catId],
        orderBy: 'ord, id');
    return r.map((m) => m['chunkId'] as int).toList();
  }
  static Future<String> chunkText(int chunkId) async {
    final r = await (await db).query('chunks', where: 'id=?', whereArgs: [chunkId], limit: 1);
    return r.isEmpty ? '' : (r.first['text'] as String);
  }
  static Future<String> chunkSource(int chunkId) async {
    final r = await (await db).rawQuery(
        'SELECT d.filename f FROM chunks c JOIN docs d ON c.docId=d.id WHERE c.id=?', [chunkId]);
    return r.isEmpty ? '' : (r.first['f'] as String? ?? '');
  }
}
