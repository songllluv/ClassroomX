import 'package:material_ui/material_ui.dart';

import 'pages/broadcast_page.dart';
import 'pages/overview_page.dart';
import 'pages/process_page.dart';
import 'pages/protection_page.dart';
import 'pages/settings_page.dart';
import 'pages/window_page.dart';
import 'services/app_settings.dart';
import 'services/protection_service.dart';
import 'services/sandbox_service.dart';
import 'services/window_hotkey_controller.dart';

void main() {
  runApp(const ClassroomXApp());
}

const accentColor = Color(0xFF4778F5);
const backgroundColor = Color(0xFFF5F7FB);
const sidebarColor = Color(0xFFFFFFFF);

const double _sidebarWidth = 230;
const double _sidebarCollapsedWidth = 68;
const double _sidebarAutoCollapseBreakpoint = 900;

class ClassroomXApp extends StatelessWidget {
  const ClassroomXApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'ClassroomX',
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: accentColor,
          brightness: Brightness.light,
        ),
        scaffoldBackgroundColor: backgroundColor,
        fontFamily: 'Microsoft YaHei',
      ),
      home: const MainPage(),
    );
  }
}

class MainPage extends StatefulWidget {
  const MainPage({super.key});

  @override
  State<MainPage> createState() => _MainPageState();
}

class _MainPageState extends State<MainPage> {
  int selectedIndex = 0;

  final pages = const ['概览', '窗口管理', '防窥保护', '广播管理', '进程管理', '设置'];

  final icons = const [
    Icons.dashboard_rounded,
    Icons.push_pin_rounded,
    Icons.shield_rounded,
    Icons.desktop_windows_rounded,
    Icons.memory_rounded,
    Icons.settings_rounded,
  ];

  final WindowHotkeyController _hotkeyController =
      WindowHotkeyController();
  final ProtectionService _protectionService = ProtectionService();

  late final AppSettings _settings;
  late final SandboxService _sandboxService;

  @override
  void initState() {
    super.initState();
    _settings = AppSettings();
    _settings.addListener(_onSettingsChanged);
    _sandboxService = SandboxService(settings: _settings);
    _hotkeyController.initialize();
    _initializeServices();
  }

  Future<void> _initializeServices() async {
    await _settings.load();
    await _sandboxService.refreshStatus();
  }

  void _onSettingsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _settings.removeListener(_onSettingsChanged);
    _sandboxService.dispose();
    _settings.dispose();
    _hotkeyController.dispose();
    _protectionService.dispose();
    super.dispose();
  }

  void _selectPage(int index) {
    if (index == selectedIndex || index < 0 || index >= pages.length) return;
    setState(() => selectedIndex = index);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: LayoutBuilder(
        builder: (context, constraints) {
          // Collapse automatically on narrow windows so the page content
          // always keeps enough horizontal room.
          final autoCollapsed =
              constraints.maxWidth < _sidebarAutoCollapseBreakpoint;
          final collapsed = _settings.sidebarCollapsed || autoCollapsed;
          final toggleTooltip = autoCollapsed
              ? '窗口较窄，侧边栏已自动收起'
              : (collapsed ? '展开侧边栏' : '收起侧边栏');

          return Row(
            children: [
              _buildSidebar(collapsed: collapsed),
              Expanded(
                child: _buildMainArea(
                  collapsed: collapsed,
                  toggleTooltip: toggleTooltip,
                  onToggle: autoCollapsed
                      ? null
                      : () => _settings
                          .setSidebarCollapsed(!_settings.sidebarCollapsed),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildSidebar({required bool collapsed}) {
    return Container(
      width: collapsed ? _sidebarCollapsedWidth : _sidebarWidth,
      clipBehavior: Clip.hardEdge,
      decoration: const BoxDecoration(
        color: sidebarColor,
        border: Border(
          right: BorderSide(color: Color(0xFFECEEF2)),
        ),
      ),
      child: Column(
        crossAxisAlignment:
            collapsed ? CrossAxisAlignment.center : CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 28),

          // Logo
          Padding(
            padding: EdgeInsets.symmetric(horizontal: collapsed ? 0 : 22),
            child: Row(
              mainAxisSize:
                  collapsed ? MainAxisSize.min : MainAxisSize.max,
              mainAxisAlignment: collapsed
                  ? MainAxisAlignment.center
                  : MainAxisAlignment.start,
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: accentColor,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.computer_rounded,
                    color: Colors.white,
                    size: 23,
                  ),
                ),
                if (!collapsed) ...[
                  const SizedBox(width: 12),
                  const Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'ClassroomX',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          'Computer Lab Toolkit',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 10, color: Colors.grey),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),

          SizedBox(height: collapsed ? 30 : 38),

          if (!collapsed)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 22),
              child: Text(
                '工作空间',
                style: TextStyle(
                  color: Colors.grey,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),

          SizedBox(height: collapsed ? 4 : 12),

          // 导航项目
          ...List.generate(
            pages.length,
            (index) => _buildNavItem(index, collapsed),
          ),

          const Spacer(),

          // 底部版本信息
          if (collapsed)
            const Padding(
              padding: EdgeInsets.only(bottom: 20),
              child: Tooltip(
                message: 'ClassroomX 0.1.0 · Preview',
                child: Icon(
                  Icons.info_outline,
                  size: 18,
                  color: Color(0xFFB0B7C3),
                ),
              ),
            )
          else
            const Padding(
              padding: EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Divider(),
                  SizedBox(height: 10),
                  Text(
                    'ClassroomX',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                  ),
                  SizedBox(height: 4),
                  Text(
                    'Version 0.1.0 · Preview',
                    style: TextStyle(color: Colors.grey, fontSize: 11),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildNavItem(int index, bool collapsed) {
    final selected = selectedIndex == index;

    final item = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      child: Material(
        color: selected ? const Color(0xFFEBF1FF) : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => _selectPage(index),
          child: Container(
            height: 44,
            padding: EdgeInsets.symmetric(horizontal: collapsed ? 0 : 13),
            child: Row(
              mainAxisAlignment: collapsed
                  ? MainAxisAlignment.center
                  : MainAxisAlignment.start,
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Icon(
                      icons[index],
                      size: 19,
                      color: selected
                          ? accentColor
                          : const Color(0xFF778195),
                    ),
                    if (index == 3)
                      Positioned(
                        right: -3,
                        top: -3,
                        child: Container(
                          width: 7,
                          height: 7,
                          decoration: const BoxDecoration(
                            color: Color(0xFFC62828),
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                  ],
                ),
                if (!collapsed) ...[
                  const SizedBox(width: 13),
                  Text(
                    pages[index],
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight:
                          selected ? FontWeight.w600 : FontWeight.normal,
                      color: selected
                          ? accentColor
                          : const Color(0xFF596273),
                    ),
                  ),
                  if (index == 3) ...[
                    const SizedBox(width: 6),
                    const Tooltip(
                      message: '使用前请阅读页内警告',
                      child: Icon(
                        Icons.warning_amber_rounded,
                        size: 15,
                        color: Color(0xFFC62828),
                      ),
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );

    if (!collapsed) return item;
    return Tooltip(
      message: index == 3 ? '${pages[index]}（使用前请阅读页内警告）' : pages[index],
      child: item,
    );
  }

  Widget _buildMainArea({
    required bool collapsed,
    required String toggleTooltip,
    required VoidCallback? onToggle,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 顶部栏
        Container(
          height: 65,
          padding: const EdgeInsets.fromLTRB(18, 0, 30, 0),
          decoration: const BoxDecoration(
            color: Colors.white,
            border: Border(
              bottom: BorderSide(color: Color(0xFFECEEF2)),
            ),
          ),
          child: Row(
            children: [
              IconButton(
                tooltip: toggleTooltip,
                onPressed: onToggle,
                icon: Icon(
                  collapsed ? Icons.menu_rounded : Icons.menu_open_rounded,
                  size: 21,
                  color: const Color(0xFF596273),
                ),
                visualDensity: VisualDensity.compact,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  pages[selectedIndex],
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const Icon(Icons.computer, size: 17, color: Colors.grey),
              const SizedBox(width: 8),
              const Text(
                '本机',
                style: TextStyle(
                  color: Color(0xFF596273),
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),

        // 页面内容
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(30),
            child: _buildPage(),
          ),
        ),
      ],
    );
  }

  Widget _buildPage() {
    switch (selectedIndex) {
      case 0:
        return OverviewPage(
          controller: _hotkeyController,
          protection: _protectionService,
          sandbox: _sandboxService,
          settings: _settings,
          onNavigate: _selectPage,
        );

      case 1:
        return WindowPage(controller: _hotkeyController);

      case 2:
        return ProtectionPage(protection: _protectionService);

      case 3:
        return const BroadcastPage();

      case 4:
        return ProcessPage(
          sandbox: _sandboxService,
          settings: _settings,
          onNavigate: _selectPage,
        );

      case 5:
        return SettingsPage(
          settings: _settings,
          sandbox: _sandboxService,
        );

      default:
        return const SizedBox.shrink();
    }
  }
}
