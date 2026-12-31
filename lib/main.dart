// main.dart —— 回响 App 入口：底部导航 B 方案（今天/清单/＋/笔记库/设置）
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'notif.dart';
import 'pages.dart';
import 'dialogs.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initNotif();
  runApp(const HuixiangApp());
}

class HuixiangApp extends StatefulWidget {
  const HuixiangApp({super.key});
  @override
  State<HuixiangApp> createState() => _HuixiangAppState();
}

class _HuixiangAppState extends State<HuixiangApp> {
  bool dark = false;
  @override
  void initState() { super.initState(); _loadTheme(); }
  Future<void> _loadTheme() async {
    final p = await SharedPreferences.getInstance();
    setState(() => dark = p.getBool('dark') ?? false);
  }
  ThemeData _theme(bool d) {
    // 夜间护眼原则：底色深而不黑、文字降对比（不近白）、色彩降饱和（参考主流阅读/清单类夜间模式）
    final bg = d ? const Color(0xFF1C221E) : const Color(0xFFEDF3EA);
    final card = d ? const Color(0xFF262D27) : const Color(0xFFFBFDF9);
    final ink = d ? const Color(0xFFC4CFBE) : const Color(0xFF24322A);
    final purple = d ? const Color(0xFF8E81B8) : const Color(0xFF5B4B8A);
    return ThemeData(
      useMaterial3: true,
      brightness: d ? Brightness.dark : Brightness.light,
      scaffoldBackgroundColor: bg,
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF5B4B8A),
        brightness: d ? Brightness.dark : Brightness.light,
      ).copyWith(
        primary: purple,
        error: d ? const Color(0xFFB97A85) : const Color(0xFFA63A50),
        surface: card,
        onSurface: ink,
        onSurfaceVariant: d ? const Color(0xFF8A968A) : const Color(0xFF7C8B7F),
        surfaceContainerHighest: d ? const Color(0xFF2F372F) : const Color(0xFFE6EDE2),
      ),
    );
  }
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '回响',
      debugShowCheckedModeBanner: false,
      theme: _theme(false),
      darkTheme: _theme(true),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: Home(onThemeChanged: (v) => setState(() => dark = v)),
    );
  }
}

class Home extends StatefulWidget {
  final ValueChanged<bool> onThemeChanged;
  const Home({super.key, required this.onThemeChanged});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  int page = 0;
  void reload() {
    rescheduleAll();
    setState(() {});
  }
  @override
  Widget build(BuildContext context) {
    // 重建页面以刷新数据
    final pages = [
      TodayPage(key: ValueKey('today$page${DateTime.now().millisecondsSinceEpoch ~/ 60000}'), onChanged: reload),
      ListsPage(key: ValueKey('lists$page'), onChanged: reload),
      const SizedBox(), // 占位：中央加号
      NotesPage(key: ValueKey('notes$page'), onChanged: reload),
      SettingsPage(key: ValueKey('set$page'), onChanged: reload,
          onTheme: widget.onThemeChanged),
    ];
    Widget body;
    if (page == 2) {
      // 点了中央加号 → 录入弹层，停留在原页面
      body = pages[0];
    } else {
      body = pages[page];
    }
    return Scaffold(
      body: body,
      floatingActionButton: SizedBox(
        width: 48, height: 48,
        child: FloatingActionButton(
          backgroundColor: Theme.of(context).colorScheme.primary,
          foregroundColor: Colors.white,
          shape: const CircleBorder(),
          child: const Icon(Icons.add, size: 24),
          onPressed: () => openQuickAdd(context, reload),
        ),
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
      bottomNavigationBar: BottomAppBar(
        color: Theme.of(context).colorScheme.surface,
        shape: const CircularNotchedRectangle(),
        notchMargin: 4,
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
          _navItem(context, 0, Icons.today_outlined, '今天'),
          _navItem(context, 1, Icons.list_alt_outlined, '清单'),
          const SizedBox(width: 52),
          _navItem(context, 3, Icons.auto_stories_outlined, '笔记库'),
          _navItem(context, 4, Icons.settings_outlined, '设置'),
        ]),
      ),
    );
  }
  Widget _navItem(BuildContext context, int idx, IconData icon, String label) {
    final on = page == idx;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => page = idx),
        child: Column(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(icon, size: 22, color: on ? Theme.of(context).colorScheme.primary
              : Theme.of(context).colorScheme.onSurfaceVariant),
          Text(label, style: TextStyle(fontSize: 11,
              color: on ? Theme.of(context).colorScheme.primary
                  : Theme.of(context).colorScheme.onSurfaceVariant,
              fontWeight: on ? FontWeight.w600 : FontWeight.w400)),
        ]),
      ),
    );
  }
}
