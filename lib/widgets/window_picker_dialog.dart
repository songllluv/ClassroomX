import 'dart:io' show pid;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/window_info.dart';
import '../services/protection_service.dart';
import '../services/window_service.dart';

const _accentColor = Color(0xFF4778F5);

/// Dialog that lists capturable top-level windows so the user can pick one
/// as a protection target. It supports searching, refreshing, showing the
/// owning executable and revealing that executable in Explorer.
class WindowPickerDialog extends StatefulWidget {
  const WindowPickerDialog({
    super.key,
    required this.protection,
    required this.windowService,
    required this.channel,
  });

  final ProtectionService protection;
  final WindowService windowService;
  final MethodChannel channel;

  @override
  State<WindowPickerDialog> createState() => _WindowPickerDialogState();
}

class _WindowPickerDialogState extends State<WindowPickerDialog> {
  final TextEditingController _searchController = TextEditingController();

  List<_WindowCandidate> _entries = const [];
  bool _loading = true;
  String? _error;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
      _notice = null;
    });

    try {
      final windows = widget.windowService
          .enumerateWindows()
          .where((window) => window.processId != pid)
          .where(
            (window) =>
                widget.protection.findTarget(
                  'hwnd:${window.processId}:${window.handle}',
                ) ==
                null,
          )
          .toList();

      final uniqueProcessIds = <int>{
        for (final window in windows) window.processId,
      }.toList();

      final processPaths = <int, String>{};

      if (uniqueProcessIds.isNotEmpty) {
        try {
          final result = await widget.channel.invokeMethod<List<dynamic>>(
            'getProcessImagePaths',
            uniqueProcessIds,
          );

          if (result != null && result.length == uniqueProcessIds.length) {
            for (var index = 0; index < uniqueProcessIds.length; index++) {
              final value = result[index];
              if (value is String && value.isNotEmpty) {
                processPaths[uniqueProcessIds[index]] = value;
              }
            }
          }
        } catch (_) {
          // Executable paths are optional metadata for the picker.
        }
      }

      if (!mounted) return;

      setState(() {
        _entries = [
          for (final window in windows)
            _WindowCandidate(
              window: window,
              processPath: processPaths[window.processId] ?? '',
            ),
        ];
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '获取窗口列表失败：$e';
        _loading = false;
      });
    }
  }

  List<_WindowCandidate> get _filteredEntries {
    final keyword = _searchController.text.trim().toLowerCase();

    if (keyword.isEmpty) return _entries;

    return _entries.where((candidate) {
      final window = candidate.window;

      return window.title.toLowerCase().contains(keyword) ||
          window.handleText.toLowerCase().contains(keyword) ||
          window.processId.toString().contains(keyword) ||
          candidate.processName.toLowerCase().contains(keyword) ||
          candidate.processPath.toLowerCase().contains(keyword);
    }).toList();
  }

  Future<void> _revealDirectory(_WindowCandidate candidate) async {
    String? message;

    try {
      final revealed =
          await widget.channel.invokeMethod<bool>(
            'revealProcessExecutable',
            candidate.window.processId,
          ) ??
          false;

      if (!revealed) {
        message = '无法打开所在目录：未找到该进程的可执行文件，进程可能已退出或权限不足。';
      }
    } catch (e) {
      message = '打开所在目录失败：$e';
    }

    if (mounted) {
      setState(() => _notice = message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final candidates = _filteredEntries;

    return Dialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: SizedBox(
        width: 680,
        height: 560,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 14, 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: const Color(0xFFEBF1FF),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: const Icon(
                      Icons.desktop_windows_outlined,
                      color: _accentColor,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '选择目标窗口',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        SizedBox(height: 3),
                        Text(
                          '点击窗口即可加入保护，自动显示黄色边框并开启防录屏。',
                          style: TextStyle(
                            color: Color(0xFF778195),
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchController,
                      onChanged: (_) => setState(() => _notice = null),
                      decoration: InputDecoration(
                        hintText: '搜索窗口标题、程序名、PID 或 HWND',
                        hintStyle: const TextStyle(
                          color: Color(0xFF9AA3B2),
                          fontSize: 13,
                        ),
                        prefixIcon: const Icon(Icons.search, size: 20),
                        isDense: true,
                        filled: true,
                        fillColor: const Color(0xFFF5F7FB),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide.none,
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          vertical: 13,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filledTonal(
                    tooltip: '刷新窗口列表',
                    onPressed: _loading ? null : _refresh,
                    icon: const Icon(Icons.refresh),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 10, 24, 10),
              child: Text(
                _loading
                    ? '正在读取窗口…'
                    : '可添加 ${_entries.length} 个窗口 · 当前显示 ${candidates.length} 个',
                style: const TextStyle(
                  color: Color(0xFF778195),
                  fontSize: 12,
                ),
              ),
            ),
            if (_notice != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.error_outline,
                      size: 15,
                      color: Colors.red,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _notice!,
                        style: const TextStyle(color: Colors.red, fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
            const Divider(height: 1, color: Color(0xFFECEEF2)),
            Expanded(child: _buildBody(candidates)),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(List<_WindowCandidate> candidates) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_error != null) {
      return _message(
        icon: Icons.error_outline,
        title: '无法读取窗口列表',
        detail: _error!,
        action: OutlinedButton.icon(
          onPressed: _refresh,
          icon: const Icon(Icons.refresh, size: 17),
          label: const Text('重试'),
        ),
      );
    }

    if (_entries.isEmpty) {
      return _message(
        icon: Icons.desktop_access_disabled_outlined,
        title: '没有可添加的窗口',
        detail: '没有找到其他可添加的窗口，它们可能已经全部在保护列表中。',
        action: TextButton.icon(
          onPressed: _refresh,
          icon: const Icon(Icons.refresh, size: 17),
          label: const Text('重新扫描'),
        ),
      );
    }

    if (candidates.isEmpty) {
      return _message(
        icon: Icons.search_off,
        title: '没有匹配的窗口',
        detail: '没有窗口符合“${_searchController.text.trim()}”，请尝试其他关键字。',
        action: TextButton(
          onPressed: () {
            _searchController.clear();
            setState(() {});
          },
          child: const Text('清空搜索'),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      itemCount: candidates.length,
      separatorBuilder: (_, _) => const SizedBox(height: 4),
      itemBuilder: (context, index) => _buildTile(candidates[index]),
    );
  }

  Widget _buildTile(_WindowCandidate candidate) {
    final window = candidate.window;
    final state = window.isMinimized
        ? '已最小化'
        : (window.isMaximized ? '已最大化' : '正常');
    final stateColor = window.isMinimized
        ? const Color(0xFFE0A000)
        : (window.isMaximized
              ? _accentColor
              : const Color(0xFF23865A));
    final hasPath = candidate.processPath.isNotEmpty;

    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => Navigator.pop(context, window),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: const Color(0xFFEBF1FF),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: const Icon(
                  Icons.window_rounded,
                  color: _accentColor,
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
                        Expanded(
                          child: Text(
                            window.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF1F2937),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: stateColor.withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            state,
                            style: TextStyle(
                              fontSize: 10,
                              color: stateColor,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${candidate.processName} · PID ${window.processId} · '
                      '${window.handleText} · ${window.width}×${window.height} · '
                      '(${window.x}, ${window.y})',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        color: Color(0xFF778195),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: hasPath
                    ? '查看所在目录\n${candidate.processPath}'
                    : '查看所在目录（无法读取程序路径）',
                onPressed: hasPath ? () => _revealDirectory(candidate) : null,
                icon: const Icon(Icons.folder_open_outlined, size: 20),
                color: const Color(0xFF596273),
              ),
              const SizedBox(width: 2),
              FilledButton.tonalIcon(
                onPressed: () => Navigator.pop(context, window),
                icon: const Icon(Icons.add, size: 16),
                label: const Text('添加'),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  minimumSize: const Size(0, 34),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  textStyle: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 6),
            ],
          ),
        ),
      ),
    );
  }

  Widget _message({
    required IconData icon,
    required String title,
    required String detail,
    Widget? action,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 34, color: Colors.grey),
            const SizedBox(height: 10),
            Text(
              title,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 5),
            Text(
              detail,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Color(0xFF778195), fontSize: 12),
            ),
            if (action != null) ...[const SizedBox(height: 10), action],
          ],
        ),
      ),
    );
  }
}

class _WindowCandidate {
  const _WindowCandidate({required this.window, required this.processPath});

  final WindowInfo window;
  final String processPath;

  String get processName {
    if (processPath.isEmpty) return '未知程序';

    final parts = processPath.split(r'\');

    return parts.isEmpty ? processPath : parts.last;
  }
}
