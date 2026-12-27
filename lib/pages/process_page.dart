import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/process_info.dart';
import '../services/app_settings.dart';
import '../services/process_service.dart';
import '../services/sandbox_service.dart';
import '../utils/format.dart';

const _accentColor = Color(0xFF4778F5);
const _cardBorder = Color(0xFFECEEF2);
const _green = Color(0xFF23865A);
const _amber = Color(0xFFE0A000);
const _red = Color(0xFFD93025);

class ProcessPage extends StatefulWidget {
  const ProcessPage({
    super.key,
    required this.sandbox,
    required this.settings,
    required this.onNavigate,
  });

  final SandboxService sandbox;
  final AppSettings settings;
  final ValueChanged<int> onNavigate;

  @override
  State<ProcessPage> createState() => _ProcessPageState();
}

class _ProcessPageState extends State<ProcessPage> {
  final ProcessService _service = ProcessService();
  final TextEditingController _searchController = TextEditingController();

  Timer? _refreshTimer;
  List<ProcessInfo> _processes = const [];
  bool _loading = true;
  bool _refreshing = false;
  String? _error;
  int? _launchingPid;
  int? _terminatingPid;

  @override
  void initState() {
    super.initState();
    widget.settings.addListener(_onSettingsChanged);
    widget.sandbox.addListener(_onServiceChanged);
    widget.sandbox.refreshStatus();
    _refresh();
    _restartTimer();
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    widget.settings.removeListener(_onSettingsChanged);
    widget.sandbox.removeListener(_onServiceChanged);
    _searchController.dispose();
    super.dispose();
  }

  void _onSettingsChanged() {
    _restartTimer();
    if (mounted) setState(() {});
  }

  void _onServiceChanged() {
    if (mounted) setState(() {});
  }

  void _restartTimer() {
    _refreshTimer?.cancel();
    _refreshTimer = null;
    if (widget.settings.processAutoRefresh) {
      _refreshTimer = Timer.periodic(
        const Duration(seconds: 2),
        (_) => _refresh(),
      );
    }
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final processes = await _service.listProcesses();
      if (!mounted) return;
      setState(() {
        _processes = processes;
        _error = null;
        _loading = false;
      });
    } on ProcessActionException catch (e) {
      // Keep showing the last snapshot when available; the banner explains
      // the failure.
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '读取进程列表失败：$e';
        _loading = false;
      });
    } finally {
      _refreshing = false;
    }
  }

  List<ProcessInfo> get _filteredProcesses {
    final keyword = _searchController.text.trim().toLowerCase();
    if (keyword.isEmpty) return _processes;
    return _processes.where((process) {
      return process.name.toLowerCase().contains(keyword) ||
          process.pid.toString().contains(keyword) ||
          process.path.toLowerCase().contains(keyword);
    }).toList();
  }

  void _showMessage(String message, {bool error = false}) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: error ? _red : null,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 3),
      ),
    );
  }

  Future<void> _terminate(ProcessInfo process) async {
    final pathText = process.path.isEmpty ? '' : '\n\n${process.path}';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('结束进程'),
          content: Text(
            '确定要结束 ${process.name}（PID ${process.pid}）吗？\n'
            '未保存的数据将会丢失。$pathText',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: _red),
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('结束进程'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;

    setState(() => _terminatingPid = process.pid);
    try {
      await _service.terminateProcess(process.pid);
      if (!mounted) return;
      _showMessage('已结束进程 ${process.name}（PID ${process.pid}）');
      await _refresh();
    } on ProcessActionException catch (e) {
      if (!mounted) return;
      _showMessage(e.message, error: true);
    } catch (e) {
      if (!mounted) return;
      _showMessage('结束进程失败：$e', error: true);
    } finally {
      if (mounted) {
        setState(() => _terminatingPid = null);
      }
    }
  }

  Future<void> _runInSandbox(ProcessInfo process) async {
    if (!process.canRunInSandbox) {
      _showMessage('无法获取该进程的可执行文件路径，不能放入沙盒运行。', error: true);
      return;
    }

    await widget.sandbox.refreshStatus();
    if (!mounted || !process.canRunInSandbox) return;

    if (!widget.sandbox.installed) {
      final goToSettings = await showDialog<bool>(
        context: context,
        builder: (context) {
          return AlertDialog(
            title: const Text('尚未安装 Sandboxie-Plus'),
            content: const Text(
              '“沙盒运行”需要先安装开源的沙盒工具 Sandboxie-Plus。\n\n'
              '是否前往“设置”页面从 GitHub 自动下载并安装？',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('暂不'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('前往设置'),
              ),
            ],
          );
        },
      );
      if (goToSettings == true && mounted) {
        widget.onNavigate(5);
      }
      return;
    }

    setState(() => _launchingPid = process.pid);
    try {
      await widget.sandbox.runInSandbox(process.path);
      if (!mounted) return;
      _showMessage(
        '已在沙盒 ${widget.settings.sandboxBoxName} 中启动 ${process.name}',
      );
    } on SandboxException catch (e) {
      if (!mounted) return;
      _showMessage(e.message, error: true);
    } catch (e) {
      if (!mounted) return;
      _showMessage('沙盒启动失败：$e', error: true);
    } finally {
      if (mounted) {
        setState(() => _launchingPid = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredProcesses;
    final totalMemory = _processes.fold<int>(
      0,
      (sum, process) => sum + process.memoryBytes,
    );
    final sandboxStatus = widget.sandbox.status;
    final sandboxProvisioned = widget.sandbox.provisioned;
    final sandboxReady = sandboxStatus.installed &&
        sandboxStatus.serviceRunning &&
        sandboxProvisioned;
    final sandboxLabel = !sandboxStatus.installed
        ? '未安装'
        : !sandboxStatus.serviceRunning
            ? '服务未运行'
            : widget.sandbox.provisioning
                ? '正在初始化…'
                : (sandboxProvisioned ? '已就绪' : '待自动初始化');
    final keyword = _searchController.text.trim();
    final boxName = widget.settings.sandboxBoxName;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          '进程管理',
          style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        Text(
          '查看本机运行中的进程并结束指定进程；也可以把进程的可执行文件一键放入 Sandboxie 沙盒（$boxName）中隔离运行。',
          style: const TextStyle(color: Colors.grey, fontSize: 14),
        ),
        const SizedBox(height: 18),
        LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final cardWidth = width >= 780 ? (width - 24) / 3 : width;
            return Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                SizedBox(
                  width: cardWidth,
                  child: _metric(
                    '进程数量',
                    '${_processes.length}',
                    Icons.memory_rounded,
                    _accentColor,
                    '物理内存合计 ${formatBytes(totalMemory)}',
                  ),
                ),
                SizedBox(
                  width: cardWidth,
                  child: _metric(
                    '当前显示',
                    '${filtered.length}',
                    Icons.filter_alt_outlined,
                    _green,
                    keyword.isEmpty ? '显示全部进程' : '匹配“$keyword”',
                  ),
                ),
                SizedBox(
                  width: cardWidth,
                  child: _metric(
                    '沙盒环境',
                    sandboxLabel,
                    Icons.inventory_2_outlined,
                    sandboxReady ? _green : _amber,
                    'Sandboxie-Plus · 沙盒 $boxName',
                  ),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 18),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _searchController,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: '搜索进程名称、PID 或路径…',
                  prefixIcon: const Icon(Icons.search, size: 20),
                  suffixIcon: keyword.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清空搜索',
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () {
                            _searchController.clear();
                            setState(() {});
                          },
                        ),
                  isDense: true,
                  filled: true,
                  fillColor: Colors.white,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: const BorderSide(color: _cardBorder),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: const BorderSide(color: _cardBorder),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            OutlinedButton.icon(
              onPressed: _refresh,
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('刷新'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          widget.settings.processAutoRefresh
              ? '每 2 秒自动刷新一次，可在“设置”中关闭。'
              : '自动刷新已关闭，点击“刷新”获取最新进程列表。',
          style: const TextStyle(color: Colors.grey, fontSize: 11),
        ),
        if (_error != null) ...[
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFFFFF1F0),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFF5C2C0)),
            ),
            child: Text(
              _error!,
              style: const TextStyle(color: Color(0xFFB3261E), fontSize: 12),
            ),
          ),
        ],
        const SizedBox(height: 12),
        if (_loading && _processes.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 48),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (filtered.isEmpty)
          _empty(
            keyword.isEmpty ? '没有可显示的进程' : '没有匹配的进程',
            keyword.isEmpty
                ? '未能读取到本机进程列表。'
                : '没有名称、PID 或路径包含“$keyword”的进程。',
          )
        else
          ...filtered.map(_processTile),
      ],
    );
  }

  Widget _metric(
    String label,
    String value,
    IconData icon,
    Color color,
    String detail,
  ) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _cardBorder),
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: color, size: 21),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: const TextStyle(color: Colors.grey, fontSize: 12),
                ),
                const SizedBox(height: 3),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.grey, fontSize: 11),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _tag(String text, Color color) {
    return Container(
      margin: const EdgeInsets.only(left: 6),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _processTile(ProcessInfo process) {
    final launching = _launchingPid == process.pid;
    final terminating = _terminatingPid == process.pid;
    final busy = launching || terminating;

    final meta = <String>[
      'PID ${process.pid}',
      formatBytes(process.memoryBytes),
    ];
    if (process.isCurrent) meta.add('当前程序');
    if (process.isProtected && !process.isCurrent) meta.add('系统保护');

    return Card(
      color: Colors.white,
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(11),
        side: const BorderSide(color: _cardBorder),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: process.canRunInSandbox
                    ? const Color(0xFFEBF1FF)
                    : const Color(0xFFF1F3F6),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Icon(
                process.canRunInSandbox
                    ? Icons.memory_rounded
                    : Icons.settings_suggest_outlined,
                color: process.canRunInSandbox ? _accentColor : Colors.grey,
                size: 20,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          process.name.isEmpty ? '未知进程' : process.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                      ),
                      if (process.isCurrent) _tag('当前程序', _accentColor),
                      if (process.isProtected && !process.isCurrent)
                        _tag('受保护', _amber),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    meta.join(' · '),
                    style: const TextStyle(
                      color: Color(0xFF778195),
                      fontSize: 11,
                    ),
                  ),
                  if (process.path.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Tooltip(
                      message: process.path,
                      child: Text(
                        process.path,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFF9AA3B2),
                          fontSize: 11,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            Tooltip(
              message: process.canRunInSandbox
                  ? '在沙盒 ${widget.settings.sandboxBoxName} 中启动此程序'
                  : '无法获取该进程的可执行文件路径',
              child: OutlinedButton.icon(
                onPressed: busy || !process.canRunInSandbox
                    ? null
                    : () => _runInSandbox(process),
                icon: launching
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.inventory_2_outlined, size: 16),
                label: const Text('沙盒运行'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: _accentColor,
                  side: const BorderSide(color: Color(0xFFC9D7FB)),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  visualDensity: VisualDensity.compact,
                  textStyle: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: process.canTerminate
                  ? '结束进程'
                  : '系统关键进程或 ClassroomX 自身受保护，不能结束',
              onPressed: busy || !process.canTerminate
                  ? null
                  : () => _terminate(process),
              icon: terminating
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.delete_outline),
              color: _red,
            ),
          ],
        ),
      ),
    );
  }

  Widget _empty(String title, String detail) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: _cardBorder),
      ),
      child: Column(
        children: [
          const Icon(Icons.memory_rounded, size: 30, color: Colors.grey),
          const SizedBox(height: 9),
          Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 5),
          Text(
            detail,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.grey, fontSize: 12),
          ),
        ],
      ),
    );
  }
}
