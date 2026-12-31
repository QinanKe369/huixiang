// one_listen_parse.dart —— 一键听链接解析纯函数（分享文案提取 URL、喜马拉雅音频列表、网页音频）
import 'dart:convert';

// 从整段微信/喜马拉雅分享文案里提取所有 http(s) 链接（自动截掉中文和标点尾巴）
List<String> extractUrlsFromShare(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return <String>[];
  final out = <String>[];
  void add(String u) {
    var s = u.trim();
    final trail = RegExp(r'[，。！？、,.!?;:；：）)\]】\x22\x27」』]+$');
    while (s.isNotEmpty && trail.hasMatch(s)) {
      s = s.substring(0, s.length - 1);
    }
    if (s.isEmpty) return;
    if (!s.startsWith('http://') && !s.startsWith('https://')) s = 'https://$s';
    final uri = Uri.tryParse(s);
    if (uri == null || uri.host.isEmpty || !uri.host.contains('.')) return;
    if (!out.contains(s)) out.add(s);
  }
  final full = RegExp(r'https?://[^\s<>\x22\x27，。！？、）)\]】\u4e00-\u9fa5]+');
  for (final m in full.allMatches(text)) { add(m.group(0)!); }
  if (out.isEmpty) {
    final bare = RegExp(r'(?:www\.|m\.)?(?:ximalaya\.com|xima\.tv|mp\.weixin\.qq\.com|wxaurl\.cn)[^\s<>\x22\x27，。！？、）)\]】\u4e00-\u9fa5]*');
    for (final m in bare.allMatches(text)) { add(m.group(0)!); }
  }
  return out;
}

bool isMiniProgramToken(String raw) {
  final t = raw.trim();
  return t.startsWith('#小程序://') || t.startsWith('小程序://') || t.contains('#小程序://');
}

String extractMiniProgramToken(String raw) {
  final i = raw.indexOf('#小程序://');
  if (i >= 0) {
    return raw.substring(i).split('\n').first.trim();
  }
  return raw.trim();
}

bool isWxShortLink(String url) {
  final u = Uri.tryParse(url);
  if (u == null) return false;
  return u.host.toLowerCase().endsWith('wxaurl.cn');
}

bool isWeixinUrl(String url) => url.startsWith('weixin://');

bool isDirectAudioUrl(String url) {
  final u = Uri.tryParse(url);
  if (u == null) return false;
  final p = u.path.toLowerCase();
  return p.endsWith('.mp3') || p.endsWith('.m4a') || p.endsWith('.aac') ||
      p.endsWith('.wav') || p.endsWith('.ogg') || p.endsWith('.flac') || p.endsWith('.wma');
}

bool isXimalayaUrl(String url) {
  final u = Uri.tryParse(url);
  if (u == null) return false;
  final h = u.host.toLowerCase();
  return h.contains('ximalaya.com') || h == 'xima.tv' || h.endsWith('.xima.tv');
}

bool isMpWeixinUrl(String url) {
  final u = Uri.tryParse(url);
  return u != null && u.host.toLowerCase() == 'mp.weixin.qq.com';
}

String? extractPageTitle(String html) {
  final m = RegExp(r'<title[^>]*>([\s\S]*?)</title>', caseSensitive: false).firstMatch(html);
  if (m == null) return null;
  var t = m.group(1) ?? '';
  t = t.replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll('&amp;', '&').replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'").replaceAll('&lt;', '<').replaceAll('&gt;', '>')
      .replaceAll('&nbsp;', ' ')
      .replaceAll(RegExp(r'\s+'), ' ').trim();
  t = t.replaceAll(RegExp(r'[_\-—|]\s*喜马拉雅.*$'), '').trim();
  return t.isEmpty ? null : t;
}

String _decodeJsonStr(String s) {
  try { return jsonDecode('"$s"') as String; } catch (_) {
    return s.replaceAll(r'\/', '/');
  }
}

String _httpsify(String u) => u.startsWith('http://') ? 'https://${u.substring(7)}' : u;

// 从喜马拉雅专辑/单集页面 HTML 中解析曲目音频地址列表
List<Map<String, String>> parseXimalayaTracksFromHtml(String html) {
  final out = <Map<String, String>>[];
  final seen = <String>{};
  final titleRe = RegExp(r'\x22(?:title|trackTitle|albumTitle)\x22\s*:\s*\x22((?:\\.|[^\x22\\])*)\x22');

  void addTrack(String rawUrl, int pos) {
    final u = _httpsify(rawUrl.replaceAll(r'\/', '/')).trim();
    if (u.isEmpty || !(u.contains('xmcdn') || u.contains('ximalaya')) || seen.contains(u)) return;
    if (!u.contains('.m4a') && !u.contains('.mp3') && !u.contains('.aac') && !u.contains('audio')) return;
    var title = '';
    final winStart = pos - 1800 < 0 ? 0 : pos - 1800;
    final winEnd = pos + 1800 > html.length ? html.length : pos + 1800;
    final win = html.substring(winStart, winEnd);
    final matches = titleRe.allMatches(win).toList();
    if (matches.isNotEmpty) {
      final relPos = pos - winStart;
      final before = matches.where((m) => m.start <= relPos).toList();
      final chosen = before.isNotEmpty ? before.last : matches.first;
      title = _decodeJsonStr(chosen.group(1)!);
    }
    if (title.isEmpty) title = '音频 ${out.length + 1}';
    seen.add(u);
    out.add({'title': title, 'url': u});
  }

  final fieldRe = RegExp(r'\x22(?:playPathAacv24|playPathAacv164|playPathHq)\x22\s*:\s*\x22((?:\\.|[^\x22\\])*)\x22');
  for (final m in fieldRe.allMatches(html)) {
    final raw = _decodeJsonStr(m.group(1)!);
    addTrack(raw, m.start);
  }
  if (out.isEmpty) {
    final urlRe = RegExp(r'https?:(?:\\/|/){2}[^\s\x22\x27<>\\]+?\.(?:m4a|mp3)(?:\?[^\s\x22\x27<>\\]*)?', caseSensitive: false);
    for (final m in urlRe.allMatches(html)) {
      final raw = _decodeJsonStr(m.group(0)!);
      addTrack(raw, m.start);
    }
  }
  return out;
}

List<Map<String, String>> parseGenericAudioFromHtml(String html) {
  final out = <Map<String, String>>[];
  final seen = <String>{};
  void add(String title, String u) {
    final url = _httpsify(u.trim());
    if (url.startsWith('http') && !seen.contains(url)) {
      seen.add(url);
      out.add({'title': title.isEmpty ? '网页音频 ${out.length + 1}' : title, 'url': url});
    }
  }
  final srcRe = RegExp(r'<audio[^>]+src=[\x22\x27]([^\x22\x27]+)[\x22\x27]', caseSensitive: false);
  for (final m in srcRe.allMatches(html)) { add('', m.group(1)!); }
  final srcAttr = RegExp(r'\bsrc=[\x22\x27](https?://[^\x22\x27]+\.(?:mp3|m4a|aac)(?:\?[^\x22\x27]*)?)[\x22\x27]', caseSensitive: false);
  for (final m in srcAttr.allMatches(html)) { add('', m.group(1)!); }
  return out;
}
