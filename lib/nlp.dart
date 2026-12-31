// nlp.dart —— 一句话录入解析（离线规则，0 联网 0 消耗）
class ParsedInput {
  String title;
  int priority;
  DateTime? due;
  String repeat;
  List<String> chips; // 命中提示，用于录入预览
  ParsedInput(this.title, this.priority, this.due, this.repeat, this.chips);
}

const _weekMap = {
  '周一': 1, '周二': 2, '周三': 3, '周四': 4, '周五': 5, '周六': 6, '周日': 7,
  '星期一': 1, '星期二': 2, '星期三': 3, '星期四': 4, '星期五': 5, '星期六': 6, '星期日': 7, '星期天': 7,
};

ParsedInput parseQuick(String raw, {DateTime? now}) {
  final n = now ?? DateTime.now();
  var s = raw.trim();
  final chips = <String>[];
  int priority = 1;
  String repeat = 'none';
  DateTime? due;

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

  // 时间点：X点[半|X分] / X:XX / X点半
  int? hh; int mm = 0;
  final t1 = RegExp(r'(早上|上午|中午|下午|晚上|凌晨)?\s*(\d{1,2})[点时:：]\s*(半|(\d{1,2})分?)?').firstMatch(s);
  if (t1 != null) {
    hh = int.parse(t1.group(2)!);
    if (t1.group(3) == '半') mm = 30;
    if (t1.group(4) != null) mm = int.parse(t1.group(4)!);
    final period = t1.group(1);
    if (hh < 12 && period != null) {
      if (period == '下午' || period == '晚上') hh = hh == 12 ? 12 : hh + 12;
      if (period == '中午' && hh < 12) hh += 12;
    } else if (hh <= 8 && period == null && RegExp('早|上午').hasMatch(raw)) {
      // 保持原值
    }
    if (hh >= 0 && hh < 24) {
      s = s.replaceFirst(t1.group(0)!, '');
    } else {
      hh = null;
    }
  }

  if (hh != null) {
    var d = DateTime(day.year, day.month, day.day, hh, mm);
    // 只说了时间点（没写哪天）且今天这个点已过 → 自动顺延到明天同一时刻
    if (!hasDate && d.isBefore(n)) {
      d = d.add(const Duration(days: 1));
      chips.add('明天');
    }
    due = d;
    chips.add('时间 ${hh.toString().padLeft(2, '0')}:${mm.toString().padLeft(2, '0')}');
  } else if (hasDate) {
    due = DateTime(day.year, day.month, day.day, 9, 0); // 只有日期时默认早上9点
  }

  // 清理残留
  var title = s
      .replaceAll(RegExp(r'(每天|每日|每周|每星期|每月|重要|紧急|立刻|马上|不重要|随便|有空)'), '')
      .replaceAll(RegExp(r'(^|\s)[pP][0-3](\s|$)'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (title.isEmpty) title = raw.trim();
  return ParsedInput(title, priority, due, repeat, chips);
}
