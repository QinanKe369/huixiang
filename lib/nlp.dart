// nlp.dart —— 一句话录入解析（离线规则，0 联网 0 消耗）
class ParsedInput {
  String title;
  int priority;
  DateTime? due;
  String repeat;
  List<String> chips; // 命中提示，用于录入预览
  DateTime? dueEnd; // 时间段结束（说「A 到 B」时才有）
  String rangeLabel = ''; // 例如 上午11:00–下午4:00
  ParsedInput(this.title, this.priority, this.due, this.repeat, this.chips);

  /// 是否为时间段（开始 + 结束两次提醒）
  bool get isRange => due != null && dueEnd != null;
}

const _weekMap = {
  '周一': 1, '周二': 2, '周三': 3, '周四': 4, '周五': 5, '周六': 6, '周日': 7,
  '星期一': 1, '星期二': 2, '星期三': 3, '星期四': 4, '星期五': 5, '星期六': 6, '星期日': 7, '星期天': 7,
};

const String _periodPat = r'(?:凌晨|早上|上午|中午|下午|晚上|夜里)?';
// 时:分 / 时：分 / 时.分 / 时。分（语音输入法常把冒号写成点）
const String _hmPat = r'(?:[:：]\s*\d{1,2}|[.。]\s*\d{2})';
// 时钟标记（分钟可省略）
const String _tokenPat =
    '$_periodPat\\s*\\d{1,2}\\s*(?:$_hmPat|(?:点|时)\\s*(?:半|\\d{1,2}\\s*分?)?)?';
// 带分钟精度的时钟标记（用于逗号/顿号/空格分隔的语音写法，避免「9点开会，10点吃饭」被误判）
const String _minuteTokenPat =
    '$_periodPat\\s*\\d{1,2}\\s*(?:$_hmPat|(?:点|时)\\s*(?:半|\\d{1,2}\\s*分?))';

// 显式分隔符：到 / 至 / ~ / ～ / — / – / － / -
// 语音转文字常在「到」前后多出逗号/顿号/空格：「上午6:49，到上午6:50睡觉」「6:49 到，6:50」
const String _sepPunct = r'[\s，,、；;]*';
final _rangeRe = RegExp(
    '(从|自)?$_sepPunct($_tokenPat)\\s*(?:睡|上班|工作|学习|开会|上课|休息|值班)?$_sepPunct'
    '(?:一直|直接)?$_sepPunct(?:到|至|~|～|—|–|－|-)$_sepPunct($_tokenPat)');
// 语音输入把「到」识别成逗号/顿号/空格：6:21，6:22睡觉、6.21、6.22睡觉、6:21 6:22睡觉
// 两边都必须带分钟，防止把两条独立的事误当成时间段
final _commaRangeRe = RegExp(
    '(从|自)?\\s*($_minuteTokenPat)\\s*(?:[，,、；;]|\\s+)\\s*($_minuteTokenPat)');
// 单点时间：下午3点 / 9点半 / 6:21 / 6.21
final _clockRe = RegExp(
    '(凌晨|早上|上午|中午|下午|晚上|夜里)?\\s*(\\d{1,2})\\s*(?:[:：]\\s*\\d{1,2}|[.。]\\s*\\d{2}|(?:点|时)\\s*(?:半|\\d{1,2}\\s*分?)?)');

({int h, int m, String? period})? _parseClock(String token) {
  final s = token.trim();
  final m0 = RegExp(r'^(凌晨|早上|上午|中午|下午|晚上|夜里)?\s*(\d{1,2})\s*(.*)$').firstMatch(s);
  if (m0 == null) return null;
  final period = m0.group(1);
  final h = int.parse(m0.group(2)!);
  final tail = m0.group(3)!.trim();
  var mi = 0;
  if (tail.isNotEmpty) {
    if (tail.startsWith(':') || tail.startsWith('：')) {
      final mm = RegExp(r'^\d{1,2}').firstMatch(tail.substring(1).trim());
      if (mm == null) return null;
      mi = int.parse(mm.group(0)!);
    } else if (tail.startsWith('.') || tail.startsWith('。')) {
      final mm = RegExp(r'^\d{2}').firstMatch(tail.substring(1).trim());
      if (mm == null) return null;
      mi = int.parse(mm.group(0)!);
    } else if (tail.startsWith('点') || tail.startsWith('时')) {
      final rest = tail.substring(1).trim();
      if (rest.startsWith('半')) {
        mi = 30;
      } else {
        final mm = RegExp(r'^\d{1,2}').firstMatch(rest);
        if (mm != null) mi = int.parse(mm.group(0)!);
      }
    } else {
      return null;
    }
  }
  if (h > 23 || mi > 59) return null;
  return (h: h, m: mi, period: period);
}

int _applyPeriod(int h, String? period) {
  switch (period) {
    case '下午':
    case '晚上':
    case '夜里':
      if (h < 12) h += 12;
      break;
    case '中午':
      if (h >= 1 && h <= 5) h += 12;
      break;
    case '凌晨':
      if (h == 12) h = 0;
      break;
    case '早上':
    case '上午':
      if (h == 12) h = 0;
      break;
  }
  return h;
}

/// 把 24 小时制时间写成中文习惯的叫法：上午11:00 / 下午4:00 / 晚上8:00
String fmtClockCn(int h, int m) {
  final mm = m.toString().padLeft(2, '0');
  if (h < 6) return '凌晨$h:$mm';
  if (h < 9) return '早上$h:$mm';
  if (h < 12) return '上午$h:$mm';
  if (h == 12) return '中午12:$mm';
  if (h < 18) return '下午${h - 12}:$mm';
  return '晚上${h - 12}:$mm';
}

/// 推算时间段的开始/结束：
/// - 结束时刻晚于或等于开始（同一天内）：按同一时段处理，如 6:21~6:22 就是早上 6:22 结束；
/// - 只有结束时间真的早于开始时间才往后推：
///   晚上10点到2点 → 次日凌晨2点；上午11点到4点 → 下午4点(16:00)。
({DateTime start, DateTime end, String label})? _resolveRange(
    ({int h, int m, String? period}) a, ({int h, int m, String? period}) b,
    DateTime day, DateTime n, bool hasDate) {
  var h1 = _applyPeriod(a.h, a.period);
  var h2 = _applyPeriod(b.h, b.period);
  if (b.period == null) {
    // 关键修复：按「时+分」比较，不能只比小时（否则 6:21~6:22 会被当成 6:21~18:22）
    final m1 = h1 * 60 + a.m;
    final m2 = h2 * 60 + b.m;
    if (m2 <= m1) {
      if (h1 >= 18 && h2 <= 6) {
        h2 += 24; // 晚上10点到2点 → 次日凌晨2点
      } else if (h2 < 12) {
        h2 += 12; // 上午11点到4点 → 下午4点
      }
    }
  }
  var sd = DateTime(day.year, day.month, day.day, h1, a.m);
  var ed = DateTime(day.year, day.month, day.day, h2, b.m);
  if (!ed.isAfter(sd)) ed = ed.add(const Duration(days: 1));
  // 只有结束时间也过去了才顺延到明天；如果时间段正在进行中（已开始、还没结束），保持今天不动
  if (!hasDate && ed.isBefore(n)) {
    sd = sd.add(const Duration(days: 1));
    ed = ed.add(const Duration(days: 1));
  }
  final crossDay = ed.year != sd.year || ed.month != sd.month || ed.day != sd.day;
  final lbl = '${fmtClockCn(sd.hour, sd.minute)}–${crossDay ? '次日' : ''}${fmtClockCn(ed.hour, ed.minute)}';
  return (start: sd, end: ed, label: lbl);
}

/// 把解析结果展开成要入库的任务列表：
/// - 单点时间 / 无时间：原样 1 条；
/// - 时间段（如「上午11:00到下午4:00睡觉」）：自动拆成「开始」和「结束」各 1 条，两条都标上时间段。
List<ParsedInput> expandRangeTasks(ParsedInput p) {
  if (!p.isRange) return [p];
  final lbl = p.rangeLabel;
  final a = ParsedInput('开始 · ${p.title}（$lbl）', p.priority, p.due, p.repeat, p.chips);
  final b = ParsedInput('结束 · ${p.title}（$lbl）', p.priority, p.dueEnd, p.repeat, p.chips);
  return [a, b];
}

ParsedInput parseQuick(String raw, {DateTime? now}) {
  final n = now ?? DateTime.now();
  var s = raw.trim();
  final chips = <String>[];
  int priority = 1;
  String repeat = 'none';
  DateTime? due;
  DateTime? dueEnd;
  String rangeLabel = '';

  // 重复
  if (RegExp(r'每天|每日').hasMatch(s)) { repeat = 'daily'; chips.add('重复 · 每天'); }
  else if (RegExp(r'每周|每星期').hasMatch(s)) { repeat = 'weekly'; chips.add('重复 · 每周'); }
  else if (RegExp(r'每月').hasMatch(s)) { repeat = 'monthly'; chips.add('重复 · 每月'); }

  // 优先级
  if (RegExp(r'(^|\s)p0(\s|$)|p1|重要|紧急|立刻|马上', caseSensitive: false).hasMatch(s)) {
    priority = 2; chips.add('优先级 高');
  } else if (RegExp(r'(^|\s)p3(\s|$)|不重要|随便|有空', caseSensitive: false).hasMatch(s)) {
    priority = 0; chips.add('优先级 低');
  } else if (RegExp(r'(^|\s)p2(\s|$)', caseSensitive: false).hasMatch(s)) {
    priority = 1;
  }

  // 日期基础：起点
  DateTime day = DateTime(n.year, n.month, n.day);
  bool hasDate = false; // 是否明确提到了日期词（修 bug：不能用 identical 比较新构造的 DateTime）
  if (RegExp('明早|明天早上|明天上午').hasMatch(s)) {
    day = day.add(const Duration(days: 1)); chips.add('明天'); hasDate = true;
    s = s.replaceAll(RegExp('明早|明天早上|明天上午'), '');
  } else if (RegExp('明晚|明天下午').hasMatch(s)) {
    day = day.add(const Duration(days: 1)); chips.add('明天'); hasDate = true;
    s = s.replaceAll(RegExp('明晚|明天下午'), '');
  } else if (RegExp('明天').hasMatch(s)) {
    day = day.add(const Duration(days: 1)); chips.add('明天'); hasDate = true;
    s = s.replaceAll('明天', '');
  } else if (RegExp('大后天').hasMatch(s)) {
    day = day.add(const Duration(days: 3)); chips.add('大后天'); hasDate = true;
    s = s.replaceAll('大后天', '');
  } else if (RegExp('后天').hasMatch(s)) {
    day = day.add(const Duration(days: 2)); chips.add('后天'); hasDate = true;
    s = s.replaceAll('后天', '');
  } else if (RegExp('今天|今晚').hasMatch(s)) {
    chips.add('今天'); hasDate = true; s = s.replaceAll(RegExp('今天|今晚'), '');
  }

  // 星期
  for (final e in _weekMap.entries) {
    if (s.contains(e.key)) {
      final diff = (e.value - day.weekday + 7) % 7;
      day = day.add(Duration(days: diff == 0 ? 7 : diff));
      chips.add(e.key); hasDate = true;
      s = s.replaceAll(e.key, '');
      break;
    }
  }

  // X月X日
  final md = RegExp(r'(\d{1,2})月(\d{1,2})[日号]').firstMatch(s);
  if (md != null) {
    var dt = DateTime(n.year, int.parse(md.group(1)!), int.parse(md.group(2)!));
    if (dt.isBefore(day)) dt = DateTime(n.year + 1, dt.month, dt.day);
    day = dt; chips.add('${md.group(1)}月${md.group(2)}日'); hasDate = true;
    s = s.replaceAll(md.group(0)!, '');
  }

  // 时间段：如「从上午11:00到下午4:00睡觉」「6:21，6:22睡觉」「6.21到6.22睡觉」→ 开始 & 结束各一次提醒
  bool isRange = false;
  final rm = _rangeRe.firstMatch(s) ?? _commaRangeRe.firstMatch(s);
  if (rm != null) {
    final a = _parseClock(rm.group(2)!);
    final b = _parseClock(rm.group(3)!);
    if (a != null && b != null) {
      final r = _resolveRange(a, b, day, n, hasDate);
      if (r != null) {
        due = r.start;
        dueEnd = r.end;
        rangeLabel = r.label;
        isRange = true;
        if (!hasDate && (r.start.year != n.year || r.start.month != n.month || r.start.day != n.day)) {
          chips.add('明天');
        }
        chips.add('时间段 ${r.label}');
        chips.add('开始 ${fmtClockCn(r.start.hour, r.start.minute)} / 结束 ${fmtClockCn(r.end.hour, r.end.minute)} 各一次提醒');
        s = s.replaceFirst(rm.group(0)!, '');
      }
    }
  }

  // 时间点：X点[半|X分] / X:XX / X.XX / X点半（单点时间才走这里）
  if (!isRange) {
    final t1 = _clockRe.firstMatch(s);
    final c = t1 == null ? null : _parseClock(t1.group(0)!);
    if (t1 != null && c != null) {
      final hh = _applyPeriod(c.h, c.period);
      var d = DateTime(day.year, day.month, day.day, hh, c.m);
      // 只说了时间点（没写哪天）且今天这个点已过 → 自动顺延到明天同一时刻
      if (!hasDate && d.isBefore(n)) {
        d = d.add(const Duration(days: 1));
        chips.add('明天');
      }
      due = d;
      s = s.replaceFirst(t1.group(0)!, '');
      chips.add('时间 ${hh.toString().padLeft(2, '0')}:${c.m.toString().padLeft(2, '0')}');
    } else if (hasDate) {
      due = DateTime(day.year, day.month, day.day, 9, 0); // 只有日期时默认早上9点
    }
  }

  // 清理残留
  var title = s
      .replaceAll(RegExp(r'(每天|每日|每周|每星期|每月|重要|紧急|立刻|马上|不重要|随便|有空)'), '')
      .replaceAll(RegExp(r'(^|\s)[pP][0-3](\s|$)'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (title.isEmpty) title = raw.trim();
  final out = ParsedInput(title, priority, due, repeat, chips);
  out.dueEnd = dueEnd;
  out.rangeLabel = rangeLabel;
  return out;
}
