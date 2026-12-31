// one_listen.dart —— 一键听：粘贴链接/整段分享文案 → App 内嵌页面直接听 + 音频列表连播与续播记录
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:http/http.dart' as http;
import 'util.dart';
import 'dialogs.dart';
import 'one_listen_parse.dart';

const _kListenPrefsKey = 'oneListenItems';

Future<List<Map<String, dynamic>>> loadListenItems() async {
  final p = await SharedPreferences.getInstance();
  final raw = p.getString(_kListenPrefsKey) ?? '[]';
  try {
    return (jsonDecode(raw) as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
  } catch (_) {
    return [];
  }
}

Future<void> saveListenItems(List<Map<String, dynamic>> items) async {
  final p = await SharedPreferences.getInstance();
  await p.setString(_kListenPrefsKey, jsonEncode(items));
}

Future<void> updateListenItem(Map<String, dynamic> updated) async {
  final all = await loadListenItems();
  final i = all.indexWhere((e) => e['id'] == updated['id']);
  if (i >= 0) all[i] = updated; else all.insert(0, updated);
  await saveListenItems(all);
}

String listenHostLabel(String url) {
  final u = Uri.tryParse(url);
  if (u == null) return url;
  final h = u.host.toLowerCase();
  if (h.contains('ximalaya') || h == 'xima.tv') return '喜马拉雅';
  if (h.endsWith('wxaurl.cn')) return '微信小程序短链';
  if (h == 'mp.weixin.qq.com') return '微信公众号文章';
  if (h.contains('weixin')) return '微信链接';
  return h.isEmpty ? url : h.replaceFirst('www.', '').replaceFirst('m.', '');
}

String fmtListenTime(dynamic ms) {
  final v = (ms is num) ? ms.toInt() : 0;
  if (v <= 0) return '还没听过';
  final d = DateTime.fromMillisecondsSinceEpoch(v);
  return '${d.month}月${d.day}日 ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}

String _defaultNameForUrl(String url) {
  if (isXimalayaUrl(url)) return '喜马拉雅 · 我的收听';
  if (isWxShortLink(url)) return '微信小程序链接';
  if (isMpWeixinUrl(url)) return '公众号 · 听经文章';
  return listenHostLabel(url);
}

// 拉取网页 HTML（跟随短链跳转），带浏览器 UA
Future<http.Response> fetchPage(String url) async {
  return http.get(Uri.parse(url), headers: {
    'User-Agent': 'Mozilla/5.0 (Linux; Android 10; Mobile) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
    'Accept-Language': 'zh-CN,zh;q=0.9',
  }).timeout(const Duration(seconds: 14));
}

// 尝试解析出可直接播放的曲目列表（喜马拉雅优先，其次普通网页直链）
Future<List<Map<String, String>>> resolveTracksForUrl(String rawUrl) async {
  var url = rawUrl;
  // 短链（如 xima.tv）先跳转到真实地址
  if (Uri.tryParse(url)?.host.contains('xima.tv') == true || isWxShortLink(url)) {
    try {
      final r = await fetchPage(url);
      if (r.request?.url != null) url = r.request!.url.toString();
      if (!url.startsWith('http')) return [];
      if (isDirectAudioUrl(url)) return [{'title': _defaultNameForUrl(url), 'url': url}];
      if (isXimalayaUrl(url)) {
        final tracks = parseXimalayaTracksFromHtml(utf8.decode(r.bodyBytes, allowMalformed: true));
        if (tracks.isNotEmpty) return tracks;
      }
    } catch (_) {}
  }
  try {
    final r = await fetchPage(url);
    final html = utf8.decode(r.bodyBytes, allowMalformed: true);
    if (isXimalayaUrl(url)) {
      var tracks = parseXimalayaTracksFromHtml(html);
      if (tracks.isEmpty) tracks = await _resolveXimalayaViaApi(url);
      return tracks;
    }
    final tracks = parseGenericAudioFromHtml(html);
    if (tracks.isNotEmpty) return tracks;
  } catch (_) {}
  return [];
}

Future<List<Map<String, String>>> _resolveXimalayaViaApi(String url) async {
  final m = RegExp(r'/album/(\d+)').firstMatch(url);
  if (m == null) return [];
  final albumId = m.group(1)!;
  try {
    final r = await http.get(
      Uri.parse('https://www.ximalaya.com/revision/album/v1/simple?albumId=$albumId&pageNum=1'),
      headers: {'User-Agent': 'Mozilla/5.0 (Linux; Android 10) AppleWebKit/537.36 Chrome/120.0 Mobile Safari/537.36'},
    ).timeout(const Duration(seconds: 10));
    final j = jsonDecode(utf8.decode(r.bodyBytes, allowMalformed: true)) as Map<String, dynamic>;
    final data = j['data'] as Map<String, dynamic>?;
    final rawTracks = (data?['tracks'] ?? data?['tracksAudioPlay']) as List?;
    if (rawTracks == null || rawTracks.isEmpty) return [];
    final out = <Map<String, String>>[];
    // 并行取前 20 集的播放地址，避免逐集慢等
    final sub = rawTracks.take(20).toList();
    final fetched = await Future.wait(sub.map((t) async {
      final tm = Map<String, dynamic>.from(t as Map);
      final tid = tm['trackId']?.toString() ?? '';
      final title = (tm['trackName'] ?? tm['title'] ?? '音频').toString();
      if (tid.isEmpty) return null;
      try {
        final ar = await http.get(
          Uri.parse('https://www.ximalaya.com/revision/play/v1/audio?id=$tid&ptype=1'),
          headers: {'User-Agent': 'Mozilla/5.0 (Linux; Android 10) AppleWebKit/537.36 Chrome/120.0 Mobile Safari/537.36'},
        ).timeout(const Duration(seconds: 8));
        final aj = jsonDecode(utf8.decode(ar.bodyBytes, allowMalformed: true)) as Map<String, dynamic>;
        final src = (aj['data'] as Map<String, dynamic>?)?['src']?.toString() ?? '';
        if (src.isNotEmpty) return {'title': title, 'url': src.startsWith('http://') ? 'https://${src.substring(7)}' : src};
      } catch (_) {}
      return null;
    }));
    for (final f in fetched) { if (f != null) out.add(f); }
    return out;
  } catch (_) {
    return [];
  }
}

// ======================= 一键听主页 =======================
class OneListenPage extends StatefulWidget {
  const OneListenPage({super.key});
  @override
  State<OneListenPage> createState() => _OneListenPageState();
}

class _OneListenPageState extends State<OneListenPage> {
  List<Map<String, dynamic>> items = [];
  bool busy = false;
  final pasteCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    var l = await loadListenItems();
    if (!(p.getBool('oneListenSeededV102') ?? false)) {
      await p.setBool('oneListenSeededV102', true);
      if (l.where((e) => e['id'] == 'preset_ximalaya_web').isEmpty) {
        l.insert(0, {
          'id': 'preset_ximalaya_web',
          'name': '喜马拉雅有声电台（网页直达 · 免 App）',
          'kind': 'url',
          'value': 'https://www.ximalaya.com/',
          'note': '点我直接在回响内打开喜马拉雅网页听书，不用装喜马拉雅 App',
          'tracks': [],
        });
        await saveListenItems(l);
      }
    }
    l.sort((a, b) {
      final am = (a['lastListenMs'] as num?)?.toInt() ?? 0;
      final bm = (b['lastListenMs'] as num?)?.toInt() ?? 0;
      return bm.compareTo(am);
    });
    if (mounted) setState(() => items = l);
  }

  Future<void> _pasteFromClipboard() async {
    final c = await Clipboard.getData(Clipboard.kTextPlain);
    if (c?.text != null && c!.text!.trim().isNotEmpty) {
      pasteCtrl.text = c.text!.trim();
      setState(() {});
    }
  }

  // 贴进来点一下：自动挑链接 → 存成收听卡片 → 后台抓声音列表 → 抓到就直接进播放器播；抓不到就开内置网页帮点播放
  Future<void> _savePasteAndListen() async {
    final raw = pasteCtrl.text.trim();
    if (raw.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('先把链接粘贴进上面的框里')));
      return;
    }
    if (isMiniProgramToken(raw)) {
      final tok = extractMiniProgramToken(raw);
      await Clipboard.setData(ClipboardData(text: tok));
      if (!mounted) return;
      final go = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
        title: const Text('这是小程序「口令」，已帮你复制'),
        content: const Text('微信规定「#小程序://」口令只能在微信里打开。我已复制好，点「去微信」后在聊天框粘贴点开即可。\n\n以后想省事，建议在喜马拉雅里点「分享→复制链接」，把链接贴到这里，以后点卡片直接听。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('知道了')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('去微信粘贴')),
        ]));
      if (go == true) await launchUrl(Uri.parse('weixin://'), mode: LaunchMode.externalApplication);
      return;
    }
    final urls = extractUrlsFromShare(raw);
    if (urls.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('没在里面找到网址（要含 http/https 或 ximalaya.com 等域名）')));
      return;
    }
    var url = urls.first;
    if (urls.length > 1 && mounted) {
      final sel = await showDialog<String>(context: context, builder: (_) => SimpleDialog(
        title: const Text('这段文字里有多个链接，存哪一个？'),
        children: [for (final u in urls) SimpleDialogOption(onPressed: () => Navigator.pop(context, u),
          child: Text(u, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)))],
      ));
      if (sel != null) url = sel;
    }
    final it = <String, dynamic>{
      'id': 'l${DateTime.now().millisecondsSinceEpoch}',
      'name': _defaultNameForUrl(url),
      'kind': 'url', 'value': url, 'note': '', 'tracks': [],
    };
    items.insert(0, it);
    pasteCtrl.clear();
    setState(() => busy = true);
    await saveListenItems(List.of(items));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('已存成卡片，正在后台读取声音列表…'), duration: Duration(seconds: 3)));
    }

    // 直链音频 / 已能确定播放的，直接进播放器
    if (isDirectAudioUrl(url)) {
      it['tracks'] = [{'title': it['name'], 'url': url}];
      await updateListenItem(it);
      await _touchListen(it);
      if (mounted) setState(() => busy = false);
      if (mounted) await _openItem(it);
      return;
    }

    try {
      final tracks = await resolveTracksForUrl(url).timeout(const Duration(seconds: 25));
      if (tracks.isNotEmpty) {
        it['tracks'] = tracks.map((e) => {'title': e['title'], 'url': e['url']}).toList();
        it['trackIndex'] = 0;
        it['posSec'] = 0;
        await updateListenItem(it);
      }
    } catch (_) {}
    await _touchListen(it);
    if (mounted) setState(() => busy = false);
    if (mounted) await _openItem(it);
  }

  Future<void> _touchListen(Map<String, dynamic> it) async {
    it['lastListenMs'] = DateTime.now().millisecondsSinceEpoch;
    it['listenCount'] = ((it['listenCount'] as num?)?.toInt() ?? 0) + 1;
    await updateListenItem(it);
    await _load();
  }

  Future<void> _addLocal() async {
    // 本地音频走 audio_file 选择器（复用项目里的 pickAudioPath）
    final path = await pickAudioPath();
    if (path == null) return;
    final baseName = path.split(RegExp(r'[\\/]')).last.replaceAll(RegExp(r'\.[^.]+$'), '');
    final name = await Util.askText(context, '起个名字（如：心经念诵、喜欢的歌）', init: baseName);
    final label = (name == null || name.trim().isEmpty) ? baseName : name.trim();
    items.insert(0, {'id': 'a${DateTime.now().millisecondsSinceEpoch}', 'name': label, 'kind': 'local', 'value': path});
    await saveListenItems(items);
    _load();
  }

  Future<void> _addLink() async {
    final linkCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (dctx) {
        return AlertDialog(
          title: const Text('粘贴链接 · 直接听'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('把小程序链接、喜马拉雅分享出来的整段文字，或网页链接直接粘贴到下面：',
                    style: TextStyle(fontSize: 12, height: 1.5)),
                const SizedBox(height: 8),
                TextField(
                  controller: linkCtrl,
                  minLines: 2,
                  maxLines: 4,
                  decoration: InputDecoration(
                    hintText: '粘贴整段分享文案或网址均可，会自动找出链接',
                    border: const OutlineInputBorder(),
                    isDense: true,
                    suffixIcon: IconButton(
                      icon: const Icon(Icons.content_paste, size: 20),
                      tooltip: '粘贴剪贴板',
                      onPressed: () async {
                        final c = await Clipboard.getData(Clipboard.kTextPlain);
                        if (c?.text != null) linkCtrl.text = c!.text!;
                      },
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(controller: nameCtrl,
                    decoration: const InputDecoration(labelText: '显示名字（可不填，自动识别标题）', isDense: true)),
                const SizedBox(height: 8),
                Text('支持：喜马拉雅专辑/单集链接（自动抓曲目连播）、公众号文章链接、网页链接、微信小程序短链。',
                    style: TextStyle(fontSize: 11, color: Util.ink2(context), height: 1.4)),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dctx, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(dctx, true), child: const Text('保存并打开')),
          ],
        );
      },
    );
    if (ok != true) return;
    final raw = linkCtrl.text.trim();
    if (raw.isEmpty) return;

    if (isMiniProgramToken(raw)) {
      final tok = extractMiniProgramToken(raw);
      await Clipboard.setData(ClipboardData(text: tok));
      if (!mounted) return;
      final go = await showDialog<bool>(context: context, builder: (_) => AlertDialog(
        title: const Text('这是小程序「口令」'),
        content: const Text('微信只给自家开放「#小程序://」口令的直达，外部 App 打不开它。\n\n我已把口令复制好，点「去微信」粘贴发送后就能点开。\n\n小提示：若你能拿到对应网页链接（如喜马拉雅或公众号链接），贴进回响就能不用微信直接听。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('知道了')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('去微信')),
        ]));
      if (go == true) {
        await launchUrl(Uri.parse('weixin://'), mode: LaunchMode.externalApplication);
      }
      return;
    }

    final urls = extractUrlsFromShare(raw);
    if (urls.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('没在里面找到网址链接，请检查是不是链接本身（含 http/https）')));
      return;
    }
    String url = urls.first;
    if (urls.length > 1 && mounted) {
      final sel = await showDialog<String>(context: context, builder: (_) => SimpleDialog(
        title: const Text('这段文字里有多个链接，存哪一个？'),
        children: [for (final u in urls) SimpleDialogOption(onPressed: () => Navigator.pop(context, u),
          child: Text(u, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)))],
      ));
      if (sel != null) url = sel;
    }
    final name = nameCtrl.text.trim().isEmpty ? _defaultNameForUrl(url) : nameCtrl.text.trim();
    final it = {
      'id': 'l${DateTime.now().millisecondsSinceEpoch}',
      'name': name, 'kind': 'url', 'value': url, 'note': '', 'tracks': [],
    };
    items.insert(0, it);
    await saveListenItems(items);
    await _load();
    if (mounted) await _openItem(it);
  }

  Future<void> _openItem(Map<String, dynamic> it) async {
    if (it['kind'] == 'app') {
      // 旧版「直达 App」卡片仍可用（用户主动点才拉起）
      final pkg = it['value'] as String? ?? '';
      if (Platform.isAndroid && pkg.isNotEmpty) {
        const MethodChannel('hx/alert').invokeMethod<bool>('launchAppByPackage', {'pkg': pkg});
      }
      return;
    }
    await _touchListen(it);
    if (!mounted) return;

    if (it['kind'] == 'local') {
      final path = it['value'] as String? ?? '';
      if (!File(path).existsSync()) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('音频文件已不在原位置，请删除后重新添加')));
        return;
      }
      await Navigator.push(context, MaterialPageRoute(builder: (_) => StreamPlayerPage(
        itemId: it['id'] as String,
        title: it['name'] as String? ?? '本地音频',
        tracks: [{'title': it['name'] as String? ?? '本地音频', 'url': path, 'local': '1'}],
        initialIndex: (it['trackIndex'] as num?)?.toInt() ?? 0,
        initialPosSec: (it['posSec'] as num?)?.toInt() ?? 0,
      )));
      await _load();
      return;
    }

    final tracksRaw = (it['tracks'] as List? ?? []);
    if (tracksRaw.isNotEmpty) {
      final tl = tracksRaw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
      final startIdx = ((it['trackIndex'] as num?)?.toInt() ?? 0).clamp(0, tl.length - 1);
      final posSec = (it['posSec'] as num?)?.toInt() ?? 0;
      await Navigator.push(context, MaterialPageRoute(builder: (_) => StreamPlayerPage(
        itemId: it['id'] as String,
        title: it['name'] as String? ?? '我的收藏',
        tracks: tl, initialIndex: startIdx, initialPosSec: posSec,
        sourceUrl: it['value'] as String?,
      )));
      await _load();
      return;
    }
    if (isDirectAudioUrl(it['value'] as String? ?? '')) {
      final u = it['value'] as String;
      await Navigator.push(context, MaterialPageRoute(builder: (_) => StreamPlayerPage(
        itemId: it['id'] as String,
        title: it['name'] as String? ?? '在线音频',
        tracks: [{'title': it['name'] as String? ?? '在线音频', 'url': u}],
        initialIndex: 0, initialPosSec: (it['posSec'] as num?)?.toInt() ?? 0,
      )));
      await _load();
      return;
    }

    await Navigator.push(context, MaterialPageRoute(builder: (_) => LinkListenPage(
      item: Map<String, dynamic>.from(it),
      onSaved: () => _load(),
    )));
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final localList = items.where((e) => e['kind'] == 'local').toList();
    final linkList = items.where((e) => e['kind'] != 'local').toList();
    return Scaffold(
      appBar: AppBar(title: const Text('一键听 · 我的电台与声音')),
      body: ListView(padding: const EdgeInsets.all(14), children: [
        Card(color: const Color(0xFFEDF3EA), elevation: 0, shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16), side: BorderSide(color: Util.purple(context).withOpacity(0.25))),
          child: Padding(padding: const EdgeInsets.all(14), child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Icon(Icons.link, size: 20, color: Util.purple(context)),
              const SizedBox(width: 6),
              Text('把想听的声音链接贴到这里', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Util.purple(context))),
            ]),
            const SizedBox(height: 8),
            TextField(controller: pasteCtrl, minLines: 2, maxLines: 4,
              decoration: InputDecoration(
                hintText: '粘贴喜马拉雅「分享→复制链接」的整段文字、小程序短链或网页链接，自动识别里面的网址',
                filled: true, fillColor: Colors.white, border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                isDense: true,
              )),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: OutlinedButton.icon(onPressed: _pasteFromClipboard,
                icon: const Icon(Icons.content_paste, size: 17), label: const Text('从剪贴板粘贴'),
                style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 11)))),
              const SizedBox(width: 8),
              Expanded(flex: 2, child: FilledButton.icon(onPressed: busy ? null : _savePasteAndListen,
                icon: busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : const Icon(Icons.play_arrow, size: 20),
                label: Text(busy ? '正在读取声音列表…' : '保存并直接听', style: const TextStyle(fontSize: 15)),
                style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 11)))),
            ]),
            Padding(padding: const EdgeInsets.only(top: 8), child: Text(
              '贴一次存成下面的卡片：以后想听只要点卡片，能抓出音频的直接在回响里顺着连播、记听到第几集；网页类的在回响内打开直接听，不用去开喜马拉雅 App。',
              style: TextStyle(fontSize: 11, color: Util.ink2(context), height: 1.45))),
          ]))),
        const SizedBox(height: 10),
        Align(alignment: Alignment.centerLeft, child: OutlinedButton.icon(
          onPressed: _addLocal,
          icon: const Icon(Icons.audio_file_outlined, size: 18),
          label: const Text('添加手机本地音频'),
        )),
        const Divider(height: 28),
        Text('我的收听卡片（想听时点一下卡片，自动接着播）', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Util.ink(context))),
        const SizedBox(height: 8),
        for (final it in linkList) _linkCard(it),
        if (linkList.isEmpty) Padding(padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text('还没有收藏链接，把链接贴进上方框里点「保存并直接听」就会出现卡片。', style: TextStyle(fontSize: 12, color: Util.ink2(context)))),
        const SizedBox(height: 14),
        Text('本地音频', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Util.ink(context))),
        const SizedBox(height: 4),
        for (final it in localList) Card(child: ListTile(
          leading: CircleAvatar(radius: 18, backgroundColor: Util.purple(context),
              child: const Icon(Icons.play_arrow, color: Colors.white, size: 20)),
          title: Text(it['name'] as String? ?? '', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          subtitle: Text('听过 ${(it['listenCount'] as num?)?.toInt() ?? 0} 次 · ${fmtListenTime(it['lastListenMs'])}',
              style: TextStyle(fontSize: 11, color: Util.ink2(context))),
          trailing: IconButton(icon: Icon(Icons.close, size: 18, color: Util.red(context)), onPressed: () async {
            items.removeWhere((x) => x['id'] == it['id']);
            await saveListenItems(items);
            _load();
          }),
          onTap: () => _openItem(it),
        )),
      ]),
    );
  }

  Widget _linkCard(Map<String, dynamic> it) {
    final value = it['value'] as String? ?? '';
    final tracks = (it['tracks'] as List? ?? []);
    final note = (it['note'] as String? ?? '').trim();
    final ti = (it['trackIndex'] as num?)?.toInt() ?? 0;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _openItem(it),
        child: Padding(padding: const EdgeInsets.fromLTRB(12, 10, 6, 10), child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            CircleAvatar(radius: 18, backgroundColor: Util.purple(context),
                child: Icon(tracks.isNotEmpty ? Icons.queue_music : Icons.public, color: Colors.white, size: 19)),
            const SizedBox(width: 10),
            Expanded(child: Text(it['name'] as String? ?? '', maxLines: 2, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Util.ink(context)))),
            IconButton(tooltip: '改名/备注', icon: const Icon(Icons.edit_outlined, size: 18),
                onPressed: () => _editItemNote(it)),
            IconButton(tooltip: '删除', icon: Icon(Icons.close, size: 18, color: Util.red(context)),
                onPressed: () async {
                  items.removeWhere((x) => x['id'] == it['id']);
                  await saveListenItems(items);
                  _load();
                }),
          ]),
          Padding(padding: const EdgeInsets.only(left: 46), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${listenHostLabel(value)} · ${tracks.isNotEmpty ? '已解析 ${tracks.length} 集 · ' : ''}听过 ${(it['listenCount'] as num?)?.toInt() ?? 0} 次 · 上次：${fmtListenTime(it['lastListenMs'])}',
                style: TextStyle(fontSize: 11, color: Util.ink2(context))),
            if (tracks.isNotEmpty && (it['lastListenMs'] != null))
              Padding(padding: const EdgeInsets.only(top: 2), child: Text('进度记忆：第 ${ti + 1} 集 · ${it['posSec'] ?? 0} 秒（点卡片自动接着放）',
                  style: TextStyle(fontSize: 11, color: Util.purple(context)))),
            if (note.isNotEmpty)
              Padding(padding: const EdgeInsets.only(top: 3), child: Text('📝 听到哪：$note',
                  style: TextStyle(fontSize: 12, color: Util.ink(context)))),
            Padding(padding: const EdgeInsets.only(top: 2), child: Text(value, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 10, color: Util.ink2(context)))),
          ])),
        ])),
      ),
    );
  }

  Future<void> _editItemNote(Map<String, dynamic> it) async {
    final name = await Util.askText(context, '栏目名字', init: it['name'] as String? ?? '');
    if (name != null && name.trim().isNotEmpty) {
      it['name'] = name.trim();
      await updateListenItem(it);
    }
    if (!mounted) return;
    final note = await Util.askText(context, '记一笔听到哪（如：第3品、第12集）', init: it['note'] as String? ?? '');
    if (note != null) it['note'] = note.trim();
    await updateListenItem(it);
    _load();
  }
}

// ======================= 应用内嵌网页直接听 =======================
class LinkListenPage extends StatefulWidget {
  final Map<String, dynamic> item;
  final VoidCallback onSaved;
  final List<Map<String, dynamic>>? initialPlayTracks;
  const LinkListenPage({super.key, required this.item, required this.onSaved, this.initialPlayTracks});

  @override
  State<LinkListenPage> createState() => _LinkListenPageState();
}

class _LinkListenPageState extends State<LinkListenPage> {
  late final WebViewController _wc;
  bool _loading = true;
  bool _parsing = false;
  bool _triedAutoParse = false;
  bool _triedAutoPlayJs = false;
  bool _useDesktopUa = false;
  String _curUrl = '';
  String _pageTitle = '';
  String? _hintMsg;

  @override
  void initState() {
    super.initState();
    final url = widget.item['value'] as String? ?? 'https://www.ximalaya.com';
    _curUrl = url;
    _useDesktopUa = isXimalayaUrl(url);
    _wc = WebViewController()
      ..setUserAgent(_useDesktopUa
          ? 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36'
          : 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36')
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.white)
      ..setNavigationDelegate(NavigationDelegate(
        onNavigationRequest: (req) {
          final u = Uri.tryParse(req.url);
          if (u == null) return NavigationDecision.prevent;
          final s = u.scheme.toLowerCase();
          if (s == 'http' || s == 'https' || s == 'about' || s == 'data' || s == 'blob') {
            return NavigationDecision.navigate;
          }
          // 拦截网页自己跳喜马拉雅 App / 微信等外部 App 的行为（除非用户点我们的「去外部打开」按钮）
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('网页想自动拉起别的 App，已帮你拦下（想手动去微信可点下方按钮）'),
              duration: Duration(seconds: 2)));
          }
          return NavigationDecision.prevent;
        },
        onPageStarted: (_) { if (mounted) setState(() => _loading = true); },
        onPageFinished: (u) async {
          if (!mounted) return;
          setState(() => _loading = false);
          try {
            final t = await _wc.getTitle();
            if (t != null && t.trim().isNotEmpty) {
              _pageTitle = t.trim();
              final curName = (widget.item['name'] as String? ?? '');
              if (curName.isEmpty || curName == _defaultNameForUrl(widget.item['value'] as String)) {
                widget.item['name'] = _pageTitle.replaceAll(RegExp(r'[_\-—|]\s*喜马拉雅.*$'), '').trim();
                await updateListenItem(widget.item);
                widget.onSaved();
              }
              setState(() {});
            }
          } catch (_) {}
          // 喜马拉雅网页第一次打开时自动尝试后台解析一次音频列表，方便直接连播
          if (!_triedAutoParse && isXimalayaUrl(widget.item['value'] as String? ?? url)) {
            _triedAutoParse = true;
            _resolveAndPlay(silent: true);
          }
          await _hideAppBanners();
          Future.delayed(const Duration(seconds: 2), () { if (mounted) _hideAppBanners(); });
          if (!_triedAutoPlayJs) {
            _triedAutoPlayJs = true;
            Future.delayed(const Duration(milliseconds: 1600), () { if (mounted) _jsTryPlay(true); });
          }
        },
      ));
    final plat = _wc.platform;
    if (plat is AndroidWebViewController) {
      // 必须在首个网页请求前设置，否则首个播放器仍可能被系统拦截自动播放。
      plat.setMediaPlaybackRequiresUserGesture(false);
    }
    _wc.loadRequest(Uri.parse(url));
  }

  Future<void> _resolveAndPlay({bool silent = false}) async {
    if (_parsing) return;
    setState(() { _parsing = true; if (!silent) _hintMsg = '正在解析音频列表…'; });
    var list = <Map<String, String>>[];
    try {
      list = await resolveTracksForUrl(widget.item['value'] as String? ?? '');
    } catch (_) {}
    if (!mounted) return;
    setState(() => _parsing = false);
    if (list.isEmpty) {
      setState(() => _hintMsg = '网页受平台保护没抓到静态音频直链。你直接点下方网页里的播放键就能听；响了以后再点上方「接本页声音连播」，就能接进回响播放器自动连着听、记进度。');
      return;
    }
    widget.item['tracks'] = list.map((e) => {'title': e['title'], 'url': e['url']}).toList();
    await updateListenItem(widget.item);
    widget.onSaved();
    setState(() { _hintMsg = '已抓出 ${list.length} 段音频，正在打开回响连播播放器（自动记进度）…'; });
    final startIdx = ((widget.item['trackIndex'] as num?)?.toInt() ?? 0).clamp(0, list.length - 1);
    final posSec = (widget.item['posSec'] as num?)?.toInt() ?? 0;
    await Navigator.push(context, MaterialPageRoute(builder: (_) => StreamPlayerPage(
      itemId: widget.item['id'] as String,
      title: widget.item['name'] as String? ?? '我的收藏',
      tracks: widget.item['tracks'] as List<Map<String, dynamic>>,
      initialIndex: startIdx,
      initialPosSec: posSec,
      sourceUrl: widget.item['value'] as String?,
    )));
    if (mounted) setState(() { _hintMsg = null; });
  }

  Future<void> _jsTryPlay(bool play) async {
    final js = play
        ? "(function(){try{var a=document.querySelectorAll('audio,video');for(var i=0;i<a.length;i++){a[i].play();} "
          "var s=['.play-btn','.playBtn','.icon-play','.btn-play','[class*=\"playBtn\"]','[class*=\"play-btn\"]','[class*=\"play_btn\"]'];"
          "for(var j=0;j<s.length;j++){var e=document.querySelectorAll(s[j]);for(var k=0;k<e.length;k++){if(e[k].offsetParent!==null){e[k].click();break;}}}}catch(e){}})();"
        : "(function(){try{var a=document.querySelectorAll('audio,video');for(var i=0;i<a.length;i++){a[i].pause();}}catch(e){}})();";
    try { await _wc.runJavaScript(js); } catch (_) {}
  }

  Future<void> _grabAudioFromWeb() async {
    try {
      final js = r"""(function(){
        var out = [];
        function push(u){ if(u && u.indexOf('http')===0 && out.indexOf(u)===-1) out.push(u); }
        var a = document.querySelectorAll('audio,video');
        for(var i=0;i<a.length;i++){ if(a[i].currentSrc) push(a[i].currentSrc); if(a[i].src) push(a[i].src); }
        try {
          var r = performance.getEntriesByType('resource');
          for(var k=0;k<r.length;k++){
            var n = r[k].name || '';
            if(/\.(m4a|mp3|aac)(\?|$)/i.test(n) || (n.indexOf('xmcdn')>=0 && n.indexOf('.m4a')>=0)) push(n);
          }
        } catch(e){}
        return JSON.stringify(out);
      })();""";
      final res = await _wc.runJavaScriptReturningResult(js);
      var raw = res.toString();
      if (raw.startsWith('"') && raw.endsWith('"')) raw = jsonDecode(raw) as String;
      final urls = (jsonDecode(raw) as List).map((e) => e.toString()).where((u) => u.startsWith('http')).toList();
      if (urls.isEmpty) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(duration: Duration(seconds: 4),
            content: Text('还没探测到音频流。请先点一下网页上的播放键让它响起来，播放几秒后再点这个按钮，就能把声音接进播放器连播记进度。')));
        return;
      }
      final tracks = [for (final u in urls) {'title': widget.item['name'] as String? ?? '网页声音', 'url': u}];
      widget.item['tracks'] = tracks;
      await updateListenItem(widget.item);
      widget.onSaved();
      if (!mounted) return;
      await Navigator.push(context, MaterialPageRoute(builder: (_) => StreamPlayerPage(
        itemId: widget.item['id'] as String,
        title: widget.item['name'] as String? ?? '网页声音',
        tracks: tracks, initialIndex: 0, initialPosSec: 0,
        sourceUrl: widget.item['value'] as String?,
      )));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('抓取失败：$e')));
    }
  }

  // 清掉网页「去 App 听 / 下载 App」浮层遮罩，露出底下的网页播放器
  Future<void> _hideAppBanners() async {
    const js = r"""(function(){
      try {
        document.body.style.overflow = 'auto';
        document.documentElement.style.overflow = 'auto';
        var els = document.querySelectorAll('div,section,aside');
        for (var i=0;i<els.length;i++){
          var e = els[i];
          var st = window.getComputedStyle(e);
          var z = parseInt(st.zIndex || '0');
          var txt = (e.innerText || '').trim();
          if ((st.position === 'fixed' || st.position === 'sticky') && z >= 50 && txt.length > 0 && txt.length < 200 &&
              (txt.indexOf('打开App')>=0 || txt.indexOf('打开 App')>=0 || txt.indexOf('下载App')>=0 || txt.indexOf('去App')>=0 || txt.indexOf('APP内')>=0 || txt.indexOf('App内')>=0)) {
            e.style.display = 'none';
          }
        }
      } catch(e){}
    })();""";
    try { await _wc.runJavaScript(js); } catch (_) {}
  }

  Future<void> _openExternal() async {
    final url = widget.item['value'] as String? ?? '';
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    // 用户明确点按钮才外部拉起（微信短链交给微信处理）
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('外部应用打不开此链接，可点「复制链接」去微信里粘贴打开')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final url = widget.item['value'] as String? ?? '';
    final isWx = isWxShortLink(url) || isMpWeixinUrl(url);
    return Scaffold(
      appBar: AppBar(title: Text(widget.item['name'] as String? ?? '直接听', overflow: TextOverflow.ellipsis),
        actions: [
          TextButton(onPressed: () {
            setState(() => _useDesktopUa = !_useDesktopUa);
            _wc.setUserAgent(_useDesktopUa
                ? 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36'
                : 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36');
            _wc.loadRequest(Uri.parse(_curUrl));
          }, child: Text(_useDesktopUa ? '电脑网页' : '手机网页', style: TextStyle(fontSize: 12, color: Util.purple(context)))),
          IconButton(tooltip: '刷新页面', icon: const Icon(Icons.refresh), onPressed: () => _wc.reload()),
        ]),
      body: Column(children: [
        Material(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: Padding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 10), child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(child: Text('${listenHostLabel(url)} · 在回响内直接打开页面',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Util.purple(context)))),
              if (_loading) const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
            ]),
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 6, children: [
              FilledButton.tonalIcon(
                onPressed: _parsing ? null : () => _resolveAndPlay(),
                icon: _parsing ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.playlist_play, size: 18),
                label: Text(_parsing ? '解析中' : (isXimalayaUrl(url) ? '解析曲目连播' : '抓音频列表')),
              ),
              OutlinedButton.icon(onPressed: () => _jsTryPlay(true), icon: const Icon(Icons.play_arrow, size: 17), label: const Text('点本页播放')),
              OutlinedButton.icon(onPressed: () => _jsTryPlay(false), icon: const Icon(Icons.pause, size: 17), label: const Text('暂停')),
              OutlinedButton.icon(onPressed: _grabAudioFromWeb, icon: const Icon(Icons.graphic_eq, size: 17), label: const Text('接本页声音连播')),
              OutlinedButton.icon(onPressed: () async {
                await Clipboard.setData(ClipboardData(text: url));
                if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('链接已复制')));
              }, icon: const Icon(Icons.copy, size: 16), label: const Text('复制')),
              OutlinedButton.icon(
                onPressed: () async {
                  if (isWxShortLink(url)) {
                    // 小程序短链：尝试拉起微信；失败则提示复制
                    try {
                      final ok = await launchUrl(Uri.parse('weixin://'), mode: LaunchMode.externalApplication);
                      if (!ok) await _openExternal();
                    } catch (_) {
                      await _openExternal();
                    }
                  } else {
                    await _openExternal();
                  }
                },
                icon: const Icon(Icons.open_in_new, size: 16),
                label: Text(isWx ? '去微信打开' : '外部打开'),
              ),
            ]),
            if (isWx) Padding(padding: const EdgeInsets.only(top: 6), child: Text(
              '微信小程序有微信官方限制，外部 App 无法直接钻进小程序内部播放页。上方网页若提示「打开小程序」，点按钮即可去微信听；若有网页版/喜马拉雅链接，贴进回响就能免微信直接听。',
              style: TextStyle(fontSize: 11, color: Util.ink2(context), height: 1.4))),
            if (_hintMsg != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text(_hintMsg!,
                style: TextStyle(fontSize: 11, color: Util.purple(context), height: 1.4))),
          ])),
        ),
        Expanded(child: WebViewWidget(controller: _wc)),
      ]),
    );
  }
}

// ======================= 连播播放器（顺着合集听 + 自动记忆进度 + 定时停止） =======================
class StreamPlayerPage extends StatefulWidget {
  final String itemId;
  final String title;
  final List<Map<String, dynamic>> tracks; // {'title':..., 'url':..., 'local'?:'1'}
  final int initialIndex;
  final int initialPosSec;
  final String? sourceUrl;
  const StreamPlayerPage({super.key, required this.itemId, required this.title, required this.tracks,
    this.initialIndex = 0, this.initialPosSec = 0, this.sourceUrl});

  @override
  State<StreamPlayerPage> createState() => _StreamPlayerPageState();
}

class _StreamPlayerPageState extends State<StreamPlayerPage> {
  final AudioPlayer _player = AudioPlayer();
  late List<Map<String, dynamic>> tracks = List.of(widget.tracks);
  int curIndex = 0;
  bool playing = false;
  bool loopAll = false;
  bool busyLoading = false;
  Duration pos = Duration.zero;
  Duration dur = Duration.zero;
  int _lastSavedSecBucket = -1;
  Timer? _sleepTimer;
  int _sleepMin = 0;
  DateTime? _sleepAt;

  @override
  void initState() {
    super.initState();
    curIndex = widget.initialIndex.clamp(0, tracks.isEmpty ? 0 : tracks.length - 1);
    _player.onPlayerStateChanged.listen((s) {
      if (mounted) setState(() => playing = s == PlayerState.playing);
    });
    _player.onPositionChanged.listen((p) {
      pos = p;
      final sec = p.inSeconds;
      if (sec ~/ 4 != _lastSavedSecBucket) {
        _lastSavedSecBucket = sec ~/ 4;
        _persistProgress();
      }
      if (mounted) setState(() {});
    });
    _player.onDurationChanged.listen((d) { if (mounted) setState(() => dur = d); });
    _player.onPlayerComplete.listen((_) async {
      if (curIndex + 1 < tracks.length) {
        _playIndex(curIndex + 1, 0);
      } else if (loopAll && tracks.isNotEmpty) {
        _playIndex(0, 0);
      } else {
        _persistProgress(posSec: 0);
        if (mounted) setState(() => playing = false);
      }
    });
    if (tracks.isNotEmpty) {
      _playIndex(curIndex, widget.initialPosSec);
    }
  }

  Future<void> _persistProgress({int? posSec}) async {
    if (widget.itemId.startsWith('local_tmp')) return;
    final all = await loadListenItems();
    final i = all.indexWhere((e) => e['id'] == widget.itemId);
    if (i < 0) return;
    all[i]['trackIndex'] = curIndex;
    all[i]['posSec'] = posSec ?? pos.inSeconds;
    all[i]['lastListenMs'] = DateTime.now().millisecondsSinceEpoch;
    await saveListenItems(all);
  }

  Future<void> _playIndex(int idx, int startSec) async {
    if (idx < 0 || idx >= tracks.length) return;
    setState(() { curIndex = idx; busyLoading = true; _lastSavedSecBucket = -1; });
    try {
      final t = tracks[idx];
      final url = t['url'] as String? ?? '';
      await _player.stop();
      await _player.setReleaseMode(ReleaseMode.release);
      if (t['local'] == '1' || File(url).existsSync() && !url.startsWith('http')) {
        await _player.play(DeviceFileSource(url));
      } else {
        await _player.play(UrlSource(url));
      }
      if (startSec > 0) {
        await Future.delayed(const Duration(milliseconds: 600));
        await _player.seek(Duration(seconds: startSec));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('本集播放失败：$e')));
      }
    } finally {
      if (mounted) setState(() => busyLoading = false);
      _persistProgress();
    }
  }

  String _fmtDur(Duration d) {
    final s = d.inSeconds;
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  @override
  void dispose() {
    _sleepTimer?.cancel();
    _persistProgress();
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final curTitle = tracks.isEmpty ? '' : (tracks[curIndex]['title'] as String? ?? '');
    return Scaffold(
      appBar: AppBar(title: Text(widget.title, overflow: TextOverflow.ellipsis), actions: [
        if (widget.sourceUrl != null) IconButton(tooltip: '打开网页版页面', icon: const Icon(Icons.public),
            onPressed: () {
              Navigator.push(context, MaterialPageRoute(builder: (_) => LinkListenPage(
                item: {'id': widget.itemId, 'name': widget.title, 'kind': 'url', 'value': widget.sourceUrl},
                onSaved: () {},
              )));
            }),
        IconButton(tooltip: '记听到哪文字备注', icon: const Icon(Icons.edit_note),
            onPressed: () async {
              final n = await Util.askText(context, '记一笔听到哪（如：第3品、金刚般若）');
              if (n != null && n.trim().isNotEmpty) {
                final all = await loadListenItems();
                final i = all.indexWhere((e) => e['id'] == widget.itemId);
                if (i >= 0) { all[i]['note'] = n.trim(); await saveListenItems(all); }
                if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('已记下：$n')));
              }
            }),
      ]),
      body: Column(children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 4), child: Column(children: [
          Text('第 ${curIndex + 1} / ${tracks.length} 集', style: TextStyle(fontSize: 12, color: Util.purple(context), fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text(curTitle, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: Util.ink(context))),
          if (_sleepAt != null) Padding(padding: const EdgeInsets.only(top: 4),
              child: Text('定时停止：${_sleepAt!.hour}:${_sleepAt!.minute.toString().padLeft(2, '0')} 自动停',
                  style: TextStyle(fontSize: 11, color: Util.red(context)))),
          const SizedBox(height: 6),
          Slider(
            value: dur.inMilliseconds > 0 ? pos.inMilliseconds.clamp(0, dur.inMilliseconds).toDouble() : 0,
            max: dur.inMilliseconds > 0 ? dur.inMilliseconds.toDouble() : 1,
            onChanged: (v) { _player.seek(Duration(milliseconds: v.toInt())); },
          ),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text(_fmtDur(pos), style: const TextStyle(fontSize: 11)),
            Text(dur.inMilliseconds > 0 ? _fmtDur(dur) : '--:--', style: const TextStyle(fontSize: 11)),
          ]),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            IconButton(iconSize: 32, onPressed: curIndex > 0 ? () => _playIndex(curIndex - 1, 0) : null,
                icon: const Icon(Icons.skip_previous)),
            const SizedBox(width: 12),
            FilledButton(
              style: FilledButton.styleFrom(shape: const CircleBorder(), padding: const EdgeInsets.all(16)),
              onPressed: busyLoading ? null : () async {
                if (playing) { await _player.pause(); await _persistProgress(); }
                else { await _player.resume(); }
              },
              child: busyLoading
                  ? const SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : Icon(playing ? Icons.pause : Icons.play_arrow, size: 32),
            ),
            const SizedBox(width: 12),
            IconButton(iconSize: 32, onPressed: curIndex + 1 < tracks.length ? () => _playIndex(curIndex + 1, 0) : null,
                icon: const Icon(Icons.skip_next)),
          ]),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Row(mainAxisSize: MainAxisSize.min, children: [
              Switch(value: loopAll, onChanged: (v) => setState(() => loopAll = v)),
              const Text('整单循环', style: TextStyle(fontSize: 12)),
            ]),
            Wrap(spacing: 4, children: [
              for (final m in const [(0, '不定时'), (15, '15分'), (30, '30分')])
                ChoiceChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(m.$2, style: const TextStyle(fontSize: 11)),
                  selected: _sleepMin == m.$1,
                  onSelected: (_) {
                    _sleepTimer?.cancel();
                    setState(() {
                      _sleepMin = m.$1;
                      _sleepAt = m.$1 == 0 ? null : DateTime.now().add(Duration(minutes: m.$1));
                    });
                    if (_sleepAt != null) {
                      _sleepTimer = Timer(Duration(minutes: m.$1), () async {
                        await _player.pause();
                        await _persistProgress();
                        if (mounted) setState(() { _sleepAt = null; _sleepMin = 0; });
                      });
                    }
                  },
                ),
            ]),
          ]),
        ])),
        const Divider(height: 8),
        Expanded(child: ListView.builder(
          itemCount: tracks.length,
          itemBuilder: (ctx, i) {
            final sel = i == curIndex;
            return ListTile(
              dense: true,
              selected: sel,
              leading: Icon(sel ? (playing ? Icons.volume_up : Icons.pause_circle_outline) : Icons.radio_button_unchecked,
                  size: 18, color: sel ? Util.purple(context) : Util.ink2(context)),
              title: Text(tracks[i]['title'] as String? ?? '第 ${i + 1} 集', maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, fontWeight: sel ? FontWeight.w700 : FontWeight.normal)),
              onTap: () => _playIndex(i, 0),
            );
          },
        )),
      ]),
    );
  }
}
