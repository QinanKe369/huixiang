// main.dart —— 回响 App 入口：底部导航（今天/清单/＋/笔记库/设置）+ 页面左右滑动
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'notif.dart';
import 'pages.dart';
import 'dialogs.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 通知初始化绝不阻塞 App 启动：即使它抛异常也要照常 runApp，避免白屏
  try {
    await initNotif();
  } catch (_) {}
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
    if (!mounted) return;
    setState(() => dark = p.getBool('dark') ?? false);
  }
  ThemeData _theme(bool d) {
    // 夜间模式：中性深灰（微信/系统同款路数），不用深绿；卡片浅一档、文字柔灰降刺眼
    final bg = d ? const Color(0xFF2E2E2E) : const Color(0xFFEDF3EA);
    final card = d ? const Color(0xFF383838) : const Color(0xFFFBFDF9);
    final ink = d ? const Color(0xFFDEDEDE) : const Color(0xFF24322A);
    final ink2 = d ? const Color(0xFFA6A6A6) : const Color(0xFF7C8B7F);
    final purple = d ? const Color(0xFFA99BD4) : const Color(0xFF5B4B8A);
    final red = d ? const Color(0xFFD08A96) : const Color(0xFFA63A50);
    final hi = d ? const Color(0xFF454545) : const Color(0xFFE6EDE2);
    return ThemeData(
      useMaterial3: true,
      brightness: d ? Brightness.dark : Brightness.light,
      scaffoldBackgroundColor: bg,
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF5B4B8A),
        brightness: d ? Brightness.dark : Brightness.light,
      ).copyWith(
        primary: purple,
        error: red,
        surface: card,
        onSurface: ink,
        onSurfaceVariant: ink2,
        surfaceContainerHighest: hi,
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
  int page = 0; // 导航槽位：0 今天 1 清单 2 中央＋ 3 笔记库 4 设置
  int rev = 0; // 数据版本号：数据一变 +1，各页在 didUpdateWidget 里重新读库 → 立刻刷新
  bool _animating = false;
  final _pc = PageController();

  void reload() {
    rescheduleAll().catchError((_) {});
    if (mounted) setState(() => rev++);
  }

  Future<void> _goto(int slot) async {
    if (slot == 2) { openQuickAdd(context, reload); return; }
    if (page == slot) return;
    final p = slot <= 1 ? slot : slot - 1; // 槽位 → 页序号(0..3)
    setState(() => page = slot);
    if (!_pc.hasClients) return;
    _animating = true;
    await _pc.animateToPage(p,
        duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic);
    _animating = false;
  }

  @override
  void dispose() { _pc.dispose(); super.dispose(); }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: PageView(
        controller: _pc,
        onPageChanged: (i) {
          if (_animating) return;
          setState(() => page = i <= 1 ? i : i + 1);
        },
        children: [
          TodayPage(onChanged: reload, rev: rev),
          ListsPage(onChanged: reload, rev: rev),
          NotesPage(onChanged: reload, rev: rev),
          SettingsPage(onChanged: reload, rev: rev, onTheme: widget.onThemeChanged),
        ],
      ),
      bottomNavigationBar: _bottomBar(context),
    );
  }

  // 底部导航：栏内四个图标按内嵌加号居中排布；加号半嵌进栏里（带一圈卡槽色边）
  Widget _bottomBar(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final inset = MediaQuery.of(context).padding.bottom;
    Widget item(int slot, IconData icon, String label) {
      final on = page == slot;
      final col = on ? cs.primary : cs.onSurfaceVariant;
      return Expanded(child: InkWell(
        onTap: () => _goto(slot),
        child: Column(mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(icon, size: 22, color: col),
          const SizedBox(height: 2),
          Text(label, style: TextStyle(fontSize: 11, color: col,
              fontWeight: on ? FontWeight.w600 : FontWeight.w400)),
        ]),
      ));
    }
    return SizedBox(
      height: 94 + inset,
      child: Stack(clipBehavior: Clip.none, children: [
        Positioned(left: 0, right: 0, top: 26, bottom: 0, child: Material(
          color: cs.surface,
          elevation: 8,
          shadowColor: Colors.black26,
          child: Padding(padding: EdgeInsets.only(bottom: inset), child: Row(children: [
            item(0, Icons.today_outlined, '今天'),
            item(1, Icons.list_alt_outlined, '清单'),
            const Expanded(child: SizedBox()),
            item(3, Icons.auto_stories_outlined, '笔记库'),
            item(4, Icons.settings_outlined, '设置'),
          ])),
        )),
        Positioned(top: 0, left: 0, right: 0, child: Center(child: _centerAdd(context))),
      ]),
    );
  }

  Widget _centerAdd(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return GestureDetector(
      onTap: () => _goto(2),
      behavior: HitTestBehavior.opaque,
      child: Container(
        width: 62, height: 62,
        padding: const EdgeInsets.all(5),
        decoration: BoxDecoration(
          shape: BoxShape.circle, color: cs.surface,
          boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.22),
              blurRadius: 8, offset: const Offset(0, 3))],
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(shape: BoxShape.circle, color: cs.primary),
          child: const Icon(Icons.add, color: Colors.white, size: 28),
        ),
      ),
    );
  }
}
