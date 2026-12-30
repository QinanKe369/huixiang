// ai.dart —— AI 拆句（可选口子，默认完全关闭）
// 只在你主动点「AI 拆句」时，把你刚输入的那一句话发给你配置的服务商。
// 本地笔记库、回响弹窗、问答检索这三个模块不经过这里，永不联网。
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class AiConfig {
  bool enabled;
  String baseUrl; // OpenAI 兼容地址，如 https://api.deepseek.com/v1
  String apiKey;
  String model;
  AiConfig({this.enabled = false, this.baseUrl = '', this.apiKey = '', this.model = ''});
  bool get ready => enabled && baseUrl.isNotEmpty && apiKey.isNotEmpty && model.isNotEmpty;

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setBool('ai_enabled', enabled);
    await p.setString('ai_base', baseUrl);
    await p.setString('ai_key', apiKey);
    await p.setString('ai_model', model);
  }
  static Future<AiConfig> load() async {
    final p = await SharedPreferences.getInstance();
    return AiConfig(
      enabled: p.getBool('ai_enabled') ?? false,
      baseUrl: p.getString('ai_base') ?? '',
      apiKey: p.getString('ai_key') ?? '',
      model: p.getString('ai_model') ?? '',
    );
  }
}

// 返回拆好的任务草稿列表 [{"title":..., "dueHint":..., "priority":...}]
Future<List<Map<String, String>>> aiSplit(String text) async {
  final cfg = await AiConfig.load();
  if (!cfg.ready) throw Exception('AI 拆句未配置：请先在设置里填入服务商地址与 API Key');
  final url = Uri.parse(cfg.baseUrl.endsWith('/')
      ? '${cfg.baseUrl}chat/completions'
      : '${cfg.baseUrl}/chat/completions');
  final resp = await http.post(url,
      headers: {
        'Authorization': 'Bearer ${cfg.apiKey}',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'model': cfg.model,
        'temperature': 0.2,
        'messages': [
          {'role': 'system', 'content': '你是待办清单助手。把用户输入的一段话拆解为若干条待办任务，'
              '只输出 JSON 数组，每项形如 {"title":"任务标题","dueHint":"时间描述或空","priority":"高|中|低"}，不要输出其他内容。'},
          {'role': 'user', 'content': text},
        ],
      }));
  if (resp.statusCode != 200) {
    throw Exception('AI 服务返回 ${resp.statusCode}');
  }
  final content = jsonDecode(utf8.decode(resp.bodyBytes))['choices'][0]['message']['content'] as String;
  final start = content.indexOf('[');
  final end = content.lastIndexOf(']');
  if (start < 0 || end <= start) throw Exception('AI 返回格式无法解析');
  final list = jsonDecode(content.substring(start, end + 1)) as List;
  return list.map((e) => {
        'title': (e['title'] ?? '').toString(),
        'dueHint': (e['dueHint'] ?? '').toString(),
        'priority': (e['priority'] ?? '中').toString(),
      }).toList();
}
