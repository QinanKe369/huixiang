// quotes_lib.dart —— 每日经典（原文+出处）/ 每日英文（原文+译文+出处+TTS发音）+ 联网补充 + 小组件三来源
// 原则：绝不 AI 现编名言。内置内容均取自公版经典原句；联网栏目只拉取公开语录接口，失败自动回退内置库。
import 'dart:convert';
import 'dart:math' as m;
import 'package:http/http.dart' as http;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'data.dart';

class ClassicItem {
  final String text; final String source;
  const ClassicItem(this.text, this.source);
}

class EnglishItem {
  final String en; final String zh; final String from;
  const EnglishItem(this.en, this.zh, this.from);
}

const List<ClassicItem> kClassics = [
  ClassicItem('学而时习之，不亦说乎？有朋自远方来，不亦乐乎？', '《论语·学而》'),
  ClassicItem('学而不思则罔，思而不学则殆。', '《论语·为政》'),
  ClassicItem('知之为知之，不知为不知，是知也。', '《论语·为政》'),
  ClassicItem('君子周而不比，小人比而不周。', '《论语·为政》'),
  ClassicItem('君子坦荡荡，小人长戚戚。', '《论语·述而》'),
  ClassicItem('三人行，必有我师焉。择其善者而从之，其不善者而改之。', '《论语·述而》'),
  ClassicItem('君子喻于义，小人喻于利。', '《论语·里仁》'),
  ClassicItem('德不孤，必有邻。', '《论语·里仁》'),
  ClassicItem('君子欲讷于言而敏于行。', '《论语·里仁》'),
  ClassicItem('见贤思齐焉，见不贤而内自省也。', '《论语·里仁》'),
  ClassicItem('己所不欲，勿施于人。', '《论语·颜渊》'),
  ClassicItem('君子和而不同，小人同而不和。', '《论语·子路》'),
  ClassicItem('士不可以不弘毅，任重而道远。', '《论语·泰伯》'),
  ClassicItem('知者不惑，仁者不忧，勇者不惧。', '《论语·子罕》'),
  ClassicItem('逝者如斯夫，不舍昼夜。', '《论语·子罕》'),
  ClassicItem('三军可夺帅也，匹夫不可夺志也。', '《论语·子罕》'),
  ClassicItem('岁寒，然后知松柏之后凋也。', '《论语·子罕》'),
  ClassicItem('工欲善其事，必先利其器。', '《论语·卫灵公》'),
  ClassicItem('人无远虑，必有近忧。', '《论语·卫灵公》'),
  ClassicItem('博学之，审问之，慎思之，明辨之，笃行之。', '《礼记·中庸》'),
  ClassicItem('凡事预则立，不预则废。', '《礼记·中庸》'),
  ClassicItem('莫见乎隐，莫显乎微，故君子慎其独也。', '《礼记·中庸》'),
  ClassicItem('大学之道，在明明德，在亲民，在止于至善。', '《礼记·大学》'),
  ClassicItem('苟日新，日日新，又日新。', '《礼记·大学》'),
  ClassicItem('玉不琢，不成器；人不学，不知道。', '《礼记·学记》'),
  ClassicItem('天行健，君子以自强不息。', '《周易·乾卦·象传》'),
  ClassicItem('地势坤，君子以厚德载物。', '《周易·坤卦·象传》'),
  ClassicItem('穷则变，变则通，通则久。', '《周易·系辞下》'),
  ClassicItem('满招损，谦受益。', '《尚书·大禹谟》'),
  ClassicItem('道可道，非常道；名可名，非常名。', '《道德经》第一章'),
  ClassicItem('致虚极，守静笃。万物并作，吾以观复。', '《道德经》第十六章'),
  ClassicItem('上善若水。水善利万物而不争，处众人之所恶，故几于道。', '《道德经》第八章'),
  ClassicItem('大器晚成，大音希声，大象无形。', '《道德经》第四十一章'),
  ClassicItem('祸兮福之所倚，福兮祸之所伏。', '《道德经》第五十八章'),
  ClassicItem('治大国若烹小鲜。', '《道德经》第六十章'),
  ClassicItem('天下难事必作于易，天下大事必作于细。', '《道德经》第六十三章'),
  ClassicItem('合抱之木，生于毫末；九层之台，起于累土；千里之行，始于足下。', '《道德经》第六十四章'),
  ClassicItem('知人者智，自知者明。胜人者有力，自胜者强。', '《道德经》第三十三章'),
  ClassicItem('人生天地之间，若白驹之过隙，忽然而已。', '《庄子·知北游》'),
  ClassicItem('井蛙不可以语于海者，拘于虚也；夏虫不可以语于冰者，笃于时也。', '《庄子·秋水》'),
  ClassicItem('君子之交淡若水，小人之交甘若醴。', '《庄子·山木》'),
  ClassicItem('哀莫大于心死，而人死亦次之。', '《庄子·田子方》'),
  ClassicItem('老吾老，以及人之老；幼吾幼，以及人之幼。', '《孟子·梁惠王上》'),
  ClassicItem('得道者多助，失道者寡助。', '《孟子·公孙丑下》'),
  ClassicItem('富贵不能淫，贫贱不能移，威武不能屈，此之谓大丈夫。', '《孟子·滕文公下》'),
  ClassicItem('穷则独善其身，达则兼善天下。', '《孟子·尽心上》'),
  ClassicItem('天将降大任于是人也，必先苦其心志，劳其筋骨，饿其体肤，空乏其身。', '《孟子·告子下》'),
  ClassicItem('一切有为法，如梦幻泡影，如露亦如电，应作如是观。', '《金刚般若波罗蜜经》（鸠摩罗什译）'),
  ClassicItem('应无所住而生其心。', '《金刚般若波罗蜜经》（鸠摩罗什译）'),
  ClassicItem('色不异空，空不异色；色即是空，空即是色。', '《般若波罗蜜多心经》'),
  ClassicItem('菩提本无树，明镜亦非台。本来无一物，何处惹尘埃。', '《六祖坛经·行由品》（惠能）'),
  ClassicItem('不是风动，不是幡动，仁者心动。', '《六祖坛经·行由品》'),
  ClassicItem('欲穷千里目，更上一层楼。', '唐·王之涣《登鹳雀楼》'),
  ClassicItem('海内存知己，天涯若比邻。', '唐·王勃《送杜少府之任蜀州》'),
  ClassicItem('会当凌绝顶，一览众山小。', '唐·杜甫《望岳》'),
  ClassicItem('长风破浪会有时，直挂云帆济沧海。', '唐·李白《行路难·其一》'),
  ClassicItem('书到用时方恨少，事非经过不知难。', '《增广贤文》'),
];

const List<EnglishItem> kEnglish = [
  EnglishItem('Knowledge is power.', '知识就是力量。', 'Francis Bacon'),
  EnglishItem('I think, therefore I am.', '我思故我在。', 'René Descartes'),
  EnglishItem('To be, or not to be, that is the question.', '生存还是毁灭，这是一个问题。', 'Shakespeare · Hamlet'),
  EnglishItem('Where there is a will, there is a way.', '有志者，事竟成。', 'English Proverb'),
  EnglishItem('He who has a why to live can bear almost any how.', '知道为什么而活的人，便能生存。', 'Friedrich Nietzsche'),
  EnglishItem('What does not kill me makes me stronger.', '凡不能杀死我的，使我更强大。', 'Friedrich Nietzsche · Twilight of the Idols'),
  EnglishItem('The journey of a thousand miles begins with one step.', '千里之行，始于足下。', 'Lao Tzu · Tao Te Ching'),
  EnglishItem('I am the master of my fate: I am the captain of my soul.', '我是命运的主宰，我是灵魂的船长。', 'W. E. Henley · Invictus'),
  EnglishItem('Imagination is more important than knowledge.', '想象力比知识更重要。', 'Albert Einstein'),
  EnglishItem('Try not to become a man of success, but rather try to become a man of value.', '不要努力成为一个成功者，要努力成为一个有价值的人。', 'Albert Einstein'),
  EnglishItem('Do what you can, with what you have, where you are.', '在你所在之处，尽你所能，用你所有。', 'Theodore Roosevelt'),
  EnglishItem('The only limit to our realization of tomorrow will be our doubts of today.', '实现明天理想的唯一障碍，是今天的疑虑。', 'Franklin D. Roosevelt'),
  EnglishItem('Darkness cannot drive out darkness; only light can do that.', '黑暗不能驱除黑暗，只有光明可以。', 'Martin Luther King Jr.'),
  EnglishItem('Happiness depends upon ourselves.', '幸福取决于我们自己。', 'Aristotle'),
  EnglishItem('The only way to do great work is to love what you do.', '成就一番伟业的唯一途径，就是热爱自己的事业。', 'Steve Jobs · 2005 Stanford'),
  EnglishItem('Life is what happens when you are busy making other plans.', '当你忙于制定其他计划时，真正的生活正在发生。', 'John Lennon'),
  EnglishItem('Life is not about finding yourself. Life is about creating yourself.', '人生不是寻找自己，而是创造自己。', 'George Bernard Shaw'),
  EnglishItem('We are what we repeatedly do. Excellence, then, is not an act, but a habit.', '我们反复做的事情造就了我们。因此，卓越不是一种行为，而是一种习惯。', 'Will Durant'),
  EnglishItem('Whether you think you can, or you think you can\'t, you\'re right.', '你认为你能，或你认为你不能——你都是对的。', 'Attributed to Henry Ford'),
  EnglishItem('The best time to plant a tree was 20 years ago. The second best time is now.', '种一棵树最好的时间是二十年前，其次是现在。', 'Chinese Proverb (English)'),
  EnglishItem('Action is the foundational key to all success.', '行动是一切成功的基石。', 'Pablo Picasso'),
  EnglishItem('Genius is one percent inspiration and ninety-nine percent perspiration.', '天才是百分之一的灵感，加上百分之九十九的汗水。', 'Thomas Edison'),
  EnglishItem('It is never too late to learn.', '学习永远不嫌晚。', 'English Proverb'),
  EnglishItem('Practice makes perfect.', '熟能生巧。', 'English Proverb'),
  EnglishItem('Every cloud has a silver lining.', '每一朵乌云背后都有银边（黑暗中总有一线光明）。', 'John Milton · Comus'),
  EnglishItem('Hope is the thing with feathers that perches in the soul.', '希望是栖息在灵魂里的一根羽毛。', 'Emily Dickinson'),
  EnglishItem('Not all those who wander are lost.', '并非所有漂泊的人都迷失了方向。', 'J. R. R. Tolkien'),
  EnglishItem('It always seems impossible until it is done.', '在事情完成之前，它看起来总是不可能的。', 'Attributed to Nelson Mandela'),
];

// ---- 英文发音 TTS（安卓走系统离线 TTS，Windows 走系统语音朗读） ----
class TtsSpeaker {
  static final FlutterTts _tts = FlutterTts();
  static bool _inited = false;
  static Future<void> _ensure() async {
    if (_inited) return;
    _inited = true;
    try {
      await _tts.setSharedInstance(true);
    } catch (_) {}
  }
  static Future<void> speakEnglish(String text) async {
    try {
      await _ensure();
      await _tts.stop();
      await _tts.setLanguage('en-US');
      await _tts.setSpeechRate(0.45);
      await _tts.setVolume(1.0);
      await _tts.speak(text);
    } catch (_) {}
  }
  static Future<void> speakChinese(String text) async {
    try {
      await _ensure();
      await _tts.stop();
      await _tts.setLanguage('zh-CN');
      await _tts.setSpeechRate(0.45);
      await _tts.setVolume(1.0);
      await _tts.speak(text);
    } catch (_) {}
  }
  static Future<void> stop() async {
    try { await _tts.stop(); } catch (_) {}
  }
}

// ---- 小组件「每日一句」三来源：0 笔记库 1 每日经典 2 每日英文 ----
const int kQuoteModeLib = 0;
const int kQuoteModeClassic = 1;
const int kQuoteModeEnglish = 2;
const String kQuoteModePref = 'widget_quote_mode';

Future<int> getQuoteMode() async {
  final p = await SharedPreferences.getInstance();
  return p.getInt(kQuoteModePref) ?? kQuoteModeLib;
}

Future<void> pushSourcePoolToWidget(List<String> poolItems, String label, {String? firstSrc}) async {
  if (poolItems.isEmpty) return;
  final p = await SharedPreferences.getInstance();
  await p.reload();
  final chosen = poolItems[m.Random().nextInt(poolItems.length)];
  await p.setString('widget_cur', chosen);
  await p.setString('widget_src', firstSrc ?? label);
  await p.setString('widget_pool', jsonEncode(poolItems));
  try {
    await const MethodChannel('hx/alert').invokeMethod('updateWidget');
  } catch (_) {}
}

Future<bool> _nativeSwitchWidgetSource(int mode) async {
  try {
    await const MethodChannel('hx/alert').invokeMethod('switchWidgetSource', {'mode': mode});
    final p = await SharedPreferences.getInstance();
    await p.remove('widget_manual_day');
    await p.remove('widget_pool');
    await p.setInt(kQuoteModePref, mode);
    return true;
  } catch (_) {
    return false;
  }
}

Future<String> syncClassicToWidget({bool useOnline = false, int count = 30}) async {
  if (await _nativeSwitchWidgetSource(kQuoteModeClassic)) return '每日经典（中华文化古籍库）';
  final items = List<ClassicItem>.from(kClassics)..shuffle(m.Random());
  String label = '每日经典（原文+出处）';
  if (useOnline) {
    try {
      final online = await fetchOnlineClassic();
      if (online != null) {
        final firstPool = <String>['${online.text} —— ${online.source}'];
        for (final c in items.take(count)) firstPool.add('${c.text} —— ${c.source}');
        await pushSourcePoolToWidget(firstPool, label, firstSrc: online.source);
        await (await SharedPreferences.getInstance()).setInt(kQuoteModePref, kQuoteModeClassic);
        return online.source;
      }
    } catch (_) {}
  }
  final pool = items.take(count).map((c) => '${c.text} —— ${c.source}').toList();
  await pushSourcePoolToWidget(pool, label);
  await (await SharedPreferences.getInstance()).setInt(kQuoteModePref, kQuoteModeClassic);
  return label;
}

Future<String> syncEnglishToWidget({bool useOnline = false, int count = 25}) async {
  if (await _nativeSwitchWidgetSource(kQuoteModeEnglish)) return '每日英文（日常口语库）';
  final items = List<EnglishItem>.from(kEnglish)..shuffle(m.Random());
  const label = '每日英文（App内可点按朗读）';
  if (useOnline) {
    try {
      final online = await fetchOnlineEnglish();
      if (online != null) {
        final firstPool = <String>['${online.en} —— ${online.from}'];
        for (final e in items.take(count)) firstPool.add('${e.en} —— ${e.from}');
        await pushSourcePoolToWidget(firstPool, label, firstSrc: online.from);
        await (await SharedPreferences.getInstance()).setInt(kQuoteModePref, kQuoteModeEnglish);
        return online.from;
      }
    } catch (_) {}
  }
  final pool = items.take(count).map((e) => '${e.en} —— ${e.from}').toList();
  await pushSourcePoolToWidget(pool, label);
  await (await SharedPreferences.getInstance()).setInt(kQuoteModePref, kQuoteModeEnglish);
  return label;
}

// ---- 联网公开接口（6 秒超时，失败返回 null，由调用方回退内置公版内容） ----
Future<ClassicItem?> fetchOnlineClassic() async {
  try {
    final r = await http.get(Uri.parse('https://v1.jinrishici.com/all.json'))
        .timeout(const Duration(seconds: 6));
    if (r.statusCode != 200) return null;
    final m = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    final content = (m['content'] as String? ?? '').trim();
    final origin = (m['origin'] as String? ?? '').trim();
    final author = (m['author'] as String? ?? '').trim();
    if (content.length < 4 || origin.isEmpty) return null;
    return ClassicItem(content, origin + (author.isNotEmpty ? ' · $author' : ''));
  } catch (_) {
    return null;
  }
}

Future<EnglishItem?> fetchOnlineEnglish() async {
  try {
    final r = await http.get(Uri.parse('https://api.quotable.io/random?tags=wisdom|inspirational'))
        .timeout(const Duration(seconds: 6));
    if (r.statusCode != 200) return null;
    final m = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    final content = (m['content'] as String? ?? '').trim();
    final author = (m['author'] as String? ?? '').trim();
    if (content.isEmpty) return null;
    return EnglishItem(content, '', author.isEmpty ? 'Quotable' : author);
  } catch (_) {
    return null;
  }
}

// 从笔记库抽一条：「把每日经典或笔记内容存进笔记库某个分组」辅助
Future<int> saveQuoteToNotes(String text, String source) async {
  final groups = await DB.groups();
  NoteGroup? g;
  for (final e in groups) { if (e.name == '每日摘抄') g = e; }
  final gid = g != null ? g.id! : await DB.addGroup('每日摘抄');
  final docs = await (await DB.db).query('docs', where: "filename='每日摘抄'", limit: 1);
  final docId = docs.isNotEmpty ? docs.first['id'] as int : await DB.addDoc('每日摘抄');
  final txt = source.isNotEmpty ? '$text\n—— $source' : text;
  final cid = await DB.addChunk(NoteChunk(docId: docId, groupId: gid, text: txt, ord: DateTime.now().millisecondsSinceEpoch % 1000000));
  await DB.logHistory('收藏摘抄', '保存到笔记库「每日摘抄」：$source');
  return cid;
}
