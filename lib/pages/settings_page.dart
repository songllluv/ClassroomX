import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/app_settings.dart';
import '../services/sandbox_service.dart';
import '../utils/format.dart';

const _accentColor = Color(0xFF4778F5);
const _cardBorder = Color(0xFFECEEF2);
const _green = Color(0xFF23865A);
const _amber = Color(0xFFE0A000);
const _red = Color(0xFFD93025);

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.settings,
    required this.sandbox,
  });

  final AppSettings settings;
  final SandboxService sandbox;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  static const MethodChannel _protectionChannel =
      MethodChannel('classroomx/protection');

  final TextEditingController _boxNameController = TextEditingController();

  bool _boxNameDirty = false;
  String? _boxNameError;
  bool? _elevated;
  bool _elevationBusy = false;

  AppSettings get _settings => widget.settings;
  SandboxService get _sandbox => widget.sandbox;

  @override
  void initState() {
    super.initState();
    _boxNameController.text = _settings.sandboxBoxName;
    _settings.addListener(_onSettingsChanged);
    _sandbox.addListener(_onServiceChanged);
    _sandbox.refreshStatus();
    _loadElevation();
  }

  @override
  void dispose() {
    _settings.removeListener(_onSettingsChanged);
    _sandbox.removeListener(_onServiceChanged);
    _boxNameController.dispose();
    super.dispose();
  }

  void _onSettingsChanged() {
    if (!_boxNameDirty &&
        _boxNameController.text != _settings.sandboxBoxName) {
      _boxNameController.text = _settings.sandboxBoxName;
    }
    if (mounted) setState(() {});
  }

  void _onServiceChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _loadElevation() async {
    bool elevated = false;
    try {
      elevated =
          await _protectionChannel.invokeMethod<bool>('isElevated') ?? false;
    } catch (_) {
      elevated = false;
    }
    if (!mounted) return;
    setState(() => _elevated = elevated);
  }

  void _showMessage(String message, {bool error = false}) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: error ? _red : null,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 4),
      ),
    );
  }

  Future<void> _saveBoxName() async {
    final value = _boxNameController.text.trim();
    if (!AppSettings.isValidBoxName(value)) {
      setState(() => _boxNameError = '仅支持字母、数字和下划线，长度 1–32 个字符。');
      return;
    }
    final saved = await _settings.setSandboxBoxName(value);
    if (!mounted) return;
    if (!saved) {
      setState(() => _boxNameError = '保存失败，请检查沙盒名称。');
      return;
    }
    setState(() {
      _boxNameDirty = false;
      _boxNameError = null;
      _boxNameController.text = value;
      _boxNameController.selection =
          TextSelection.collapsed(offset: value.length);
    });
    _showMessage('沙盒名称已保存为 $value');
    // Let the service notice the new box name and create/enable it if needed.
    _sandbox.refreshStatus();
  }

  Future<void> _checkLatest() async {
    final release = await _sandbox.fetchLatestRelease();
    if (!mounted) return;
    if (release == null) {
      _showMessage(
        '检查更新失败：${_sandbox.releaseError ?? '未知错误'}',
        error: true,
      );
    } else {
      _showMessage(
        'GitHub 最新版本：${release.tag}（${formatReleaseDate(release.publishedAt)}）',
      );
    }
  }

  Future<void> _downloadAndInstall() async {
    if (_sandbox.installing) return;

    final status = _sandbox.status;
    if (status.installed) {
      final latest = _sandbox.latestRelease;
      final target = latest == null ? 'GitHub 最新版本' : 'v${latest.version}';
      final current = status.version.isEmpty ? '未知版本' : 'v${status.version}';
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) {
          return AlertDialog(
            title: const Text('下载并安装 Sandboxie-Plus'),
            content: Text(
              '将先从 GitHub 查询最新版本，再下载并安装 Sandboxie-Plus $target'
              '（当前版本 $current）。\n\n'
              '安装需要管理员权限（UAC），安装期间沙盒内正在运行的程序可能会被中断。是否继续？',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('继续'),
              ),
            ],
          );
        },
      );
      if (confirmed != true || !mounted) return;
    }

    final ok = await _sandbox.downloadAndInstall();
    if (!mounted) return;
    if (!ok) {
      _showMessage(
        _sandbox.errorMessage ?? '安装 Sandboxie-Plus 失败。',
        error: true,
      );
    } else {
      _showMessage(_sandbox.statusMessage ?? 'Sandboxie-Plus 安装完成。');
    }
  }

  Future<void> _openManager() async {
    final opened = await _sandbox.openManager();
    if (!mounted) return;
    if (!opened) {
      _showMessage('无法打开 Sandboxie 控制台（未找到 SandMan.exe）。', error: true);
    }
  }

  Future<void> _initSandbox() async {
    await _sandbox.refreshStatus();
    if (!mounted) return;
    try {
      await _sandbox.ensureSandboxReady(force: true);
      if (!mounted) return;
      final warning = _sandbox.provisioningWarning;
      if (warning == null) {
        _showMessage('已自动完成个人使用初始化并启用沙盒“${_settings.sandboxBoxName}”');
      } else {
        _showMessage(
          '沙盒“${_settings.sandboxBoxName}”已启用，但写入个人使用设置向导配置失败：$warning',
          error: true,
        );
      }
    } on SandboxException catch (e) {
      if (!mounted) return;
      _showMessage(e.message, error: true);
    }
  }

  Future<void> _reveal(String path) async {
    if (path.isEmpty) return;
    bool ok = false;
    try {
      ok = await _protectionChannel.invokeMethod<bool>(
            'revealExecutable',
            path,
          ) ??
          false;
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    if (!ok) {
      _showMessage('目录尚未创建或无法打开：$path', error: true);
    }
  }

  Future<void> _restartAsAdmin() async {
    if (_elevationBusy) return;
    setState(() => _elevationBusy = true);
    try {
      final ok = await _protectionChannel.invokeMethod<bool>(
            'restartAsAdmin',
          ) ??
          false;
      if (!mounted) return;
      if (!ok) {
        _showMessage('无法以管理员身份重启。', error: true);
      }
    } on PlatformException catch (e) {
      if (!mounted) return;
      final code = e.details is int ? e.details as int : null;
      if (code == 1223) {
        _showMessage('已取消管理员授权（UAC）。');
      } else {
        _showMessage(
          '无法以管理员身份重启${code == null ? '' : '（错误 $code）'}。',
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _elevationBusy = false);
    }
  }

  Future<void> _resetDefaults() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('恢复默认设置'),
          content: const Text(
            '将把沙盒名称恢复为 ClassroomX、重新开启进程自动刷新并展开侧边栏。\n\n'
            '不会删除防窥保护的 EXE 规则或已下载的 Sandboxie 安装包。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('恢复默认'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;
    await _settings.resetToDefaults();
    if (!mounted) return;
    _boxNameDirty = false;
    _boxNameError = null;
    _boxNameController.text = _settings.sandboxBoxName;
    _showMessage('已恢复默认设置');
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([_settings, _sandbox]),
      builder: (context, _) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '设置',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            const Text(
              '管理沙盒环境、进程页刷新、管理员权限与本地数据。',
              style: TextStyle(color: Colors.grey, fontSize: 14),
            ),
            const SizedBox(height: 20),
            _section(
              '沙盒环境',
              Icons.inventory_2_outlined,
              _buildSandboxSection(),
            ),
            const SizedBox(height: 16),
            _section(
              '进程管理',
              Icons.memory_rounded,
              _buildProcessSection(),
            ),
            const SizedBox(height: 16),
            _section(
              '管理员权限',
              Icons.admin_panel_settings_outlined,
              _buildElevationSection(),
            ),
            const SizedBox(height: 16),
            _section(
              '数据与规则',
              Icons.folder_outlined,
              _buildDataSection(),
            ),
            const SizedBox(height: 16),
            _section(
              '关于',
              Icons.info_outline,
              _buildAboutSection(),
            ),
          ],
        );
      },
    );
  }

  Widget _section(String title, IconData icon, Widget child) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 19, color: _accentColor),
              const SizedBox(width: 8),
              Text(
                title,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }

  Widget _pill(String text, Color color, {bool filled = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: filled ? color : color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: filled ? Colors.white : color,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _buildSandboxSection() {
    final status = _sandbox.status;
    final installed = status.installed;
    final busy = _sandbox.installing;
    final checking = _sandbox.checkingRelease;
    final stage = _sandbox.stage;
    final latest = _sandbox.latestRelease;
    final boxName = _settings.sandboxBoxName;
    final provisioning = _sandbox.provisioning;
    final provisioned = _sandbox.provisioned;
    final provisioningError = _sandbox.provisioningError;
    final provisioningWarning = _sandbox.provisioningWarning;

    final String boxPillText;
    final Color boxPillColor;
    if (!status.serviceRunning) {
      boxPillText = '沙盒 $boxName 等待服务启动';
      boxPillColor = _amber;
    } else if (provisioned) {
      boxPillText = '沙盒 $boxName 已自动启用';
      boxPillColor = _green;
    } else if (provisioning) {
      boxPillText = '正在自动初始化沙盒…';
      boxPillColor = _amber;
    } else if (provisioningError != null) {
      boxPillText = '沙盒 $boxName 初始化失败';
      boxPillColor = _red;
    } else {
      boxPillText = '沙盒 $boxName 待自动初始化';
      boxPillColor = _amber;
    }

    final String installLabel;
    if (busy) {
      installLabel = '正在处理…';
    } else if (!installed) {
      installLabel = '从 GitHub 下载并安装';
    } else if (_sandbox.hasNewerRelease && latest != null) {
      installLabel = '更新到 v${latest.version}';
    } else {
      installLabel = '重新安装 / 更新';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: (installed ? _green : _amber).withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                installed
                    ? Icons.verified_outlined
                    : Icons.download_for_offline_outlined,
                color: installed ? _green : _amber,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      Text(
                        installed
                            ? 'Sandboxie-Plus 已安装'
                            : 'Sandboxie-Plus 未安装',
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                        ),
                      ),
                      if (installed && status.version.isNotEmpty)
                        _pill('v${status.version}', _accentColor),
                    ],
                  ),
                  const SizedBox(height: 5),
                  if (installed) ...[
                    SelectableText(
                      status.directory,
                      style: const TextStyle(
                        color: Color(0xFF778195),
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        _pill(
                          status.serviceRunning
                              ? '服务 SbieSvc 运行中'
                              : '服务 SbieSvc 未运行',
                          status.serviceRunning ? _green : _red,
                        ),
                        _pill(
                          status.driverRunning
                              ? '驱动 SbieDrv 已加载'
                              : '驱动 SbieDrv 未加载',
                          status.driverRunning ? _green : _amber,
                        ),
                        _pill(boxPillText, boxPillColor),
                      ],
                    ),
                  ] else
                    const Text(
                      'ClassroomX 会通过 gh-proxy.com 镜像加速，从 GitHub 自动下载 Sandboxie-Plus 官方安装包并静默安装；镜像不可用时会尝试直连 GitHub。安装需要管理员权限（UAC），会注册系统服务 SbieSvc 与内核驱动 SbieDrv。安装完成后会自动按个人使用方式完成首次设置（无需手动操作设置向导），并创建、启用沙盒。',
                      style: TextStyle(
                        color: Color(0xFF596273),
                        fontSize: 12,
                        height: 1.5,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              onPressed: busy ? null : _downloadAndInstall,
              icon: busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.download_rounded, size: 18),
              label: Text(installLabel),
            ),
            OutlinedButton.icon(
              onPressed: busy || checking ? null : _checkLatest,
              icon: checking
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.travel_explore_outlined, size: 18),
              label: const Text('检查最新版本'),
            ),
            if (installed)
              OutlinedButton.icon(
                onPressed: busy || provisioning ? null : _initSandbox,
                icon: const Icon(Icons.auto_fix_high_outlined, size: 17),
                label: const Text('自动初始化沙盒'),
              ),
            if (installed)
              OutlinedButton.icon(
                onPressed: busy ? null : _openManager,
                icon: const Icon(Icons.open_in_new, size: 17),
                label: const Text('打开 Sandboxie 控制台'),
              ),
            if (installed)
              OutlinedButton.icon(
                onPressed: busy ? null : () => _reveal(status.startExe),
                icon: const Icon(Icons.folder_open_outlined, size: 17),
                label: const Text('打开安装目录'),
              ),
          ],
        ),
        if (checking) ...[
          const SizedBox(height: 12),
          const Text(
            '正在查询 GitHub 最新版本…',
            style: TextStyle(color: Color(0xFF596273), fontSize: 12),
          ),
        ] else if (_sandbox.releaseError != null) ...[
          const SizedBox(height: 12),
          Text(
            '检查更新失败：${_sandbox.releaseError}',
            style: const TextStyle(color: _red, fontSize: 12),
          ),
        ] else if (latest != null) ...[
          const SizedBox(height: 12),
          Text(
            'GitHub 最新版本：${latest.name}（${latest.tag}，发布于 ${formatReleaseDate(latest.publishedAt)}）\n'
            '安装包：${latest.assetName}（${formatBytes(latest.assetSize)}）'
            '${latest.sha256 != null ? ' · 已获取 SHA-256 校验值' : ' · 未提供校验值'}',
            style: const TextStyle(
              color: Color(0xFF596273),
              fontSize: 12,
              height: 1.5,
            ),
          ),
        ],
        if (busy) ...[
          const SizedBox(height: 12),
          LinearProgressIndicator(
            value: (stage == SandboxInstallStage.downloading ||
                    stage == SandboxInstallStage.verifying) &&
                _sandbox.totalBytes > 0
                ? _sandbox.progress
                : null,
          ),
          const SizedBox(height: 7),
          Text(
            _sandbox.statusMessage ?? '正在准备…',
            style: const TextStyle(color: Color(0xFF596273), fontSize: 12),
          ),
        ] else ...[
          if (stage == SandboxInstallStage.failed &&
              _sandbox.errorMessage != null) ...[
            const SizedBox(height: 12),
            _messageBox(
              _sandbox.errorMessage!,
              background: const Color(0xFFFFF1F0),
              border: const Color(0xFFF5C2C0),
              foreground: const Color(0xFFB3261E),
              icon: Icons.error_outline,
            ),
          ] else if (stage == SandboxInstallStage.done &&
              _sandbox.statusMessage != null) ...[
            const SizedBox(height: 12),
            _messageBox(
              _sandbox.statusMessage!,
              background: const Color(0xFFEAF7F0),
              border: const Color(0xFFBFE5D0),
              foreground: const Color(0xFF1E6B47),
              icon: Icons.check_circle_outline,
            ),
          ],
          if (installed && provisioning) ...[
            const SizedBox(height: 12),
            _messageBox(
              '正在自动完成 Sandboxie-Plus 个人使用初始化（无需手动操作首次设置向导）并创建、启用沙盒“$boxName”…',
              background: const Color(0xFFEEF4FF),
              border: const Color(0xFFC9DBFF),
              foreground: const Color(0xFF2F5BD0),
              icon: Icons.settings_suggest_outlined,
            ),
          ] else if (installed && provisioningError != null) ...[
            const SizedBox(height: 12),
            _messageBox(
              '自动初始化沙盒失败：$provisioningError',
              background: const Color(0xFFFFF1F0),
              border: const Color(0xFFF5C2C0),
              foreground: const Color(0xFFB3261E),
              icon: Icons.error_outline,
            ),
          ],
          if (installed && provisioningWarning != null) ...[
            const SizedBox(height: 12),
            _messageBox(
              '沙盒“$boxName”已启用，但自动写入个人使用设置向导配置失败：$provisioningWarning',
              background: const Color(0xFFFFF8E1),
              border: const Color(0xFFF3DCA0),
              foreground: const Color(0xFF8A5A00),
              icon: Icons.warning_amber_rounded,
            ),
          ],
        ],
        const SizedBox(height: 18),
        const Divider(height: 1, color: _cardBorder),
        const SizedBox(height: 14),
        const Text(
          '沙盒名称',
          style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
        ),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                controller: _boxNameController,
                onChanged: (value) {
                  _boxNameDirty = true;
                  if (_boxNameError != null) {
                    setState(() => _boxNameError = null);
                  }
                },
                decoration: InputDecoration(
                  hintText: AppSettings.defaultBoxName,
                  errorText: _boxNameError,
                  helperText: '仅支持字母、数字和下划线，最长 32 个字符；保存后会自动创建并启用该沙盒。',
                  helperMaxLines: 2,
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: 10),
            FilledButton.tonal(
              onPressed: busy ? null : _saveBoxName,
              child: const Text('保存名称'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _messageBox(
    String message, {
    required Color background,
    required Color border,
    required Color foreground,
    required IconData icon,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 17, color: foreground),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: foreground, fontSize: 12, height: 1.4),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProcessSection() {
    return Material(
      type: MaterialType.transparency,
      child: SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text(
          '自动刷新进程列表',
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
        subtitle: const Text(
          '开启后“进程管理”页每 2 秒刷新一次；关闭后可手动点击“刷新”，减少资源占用。',
          style: TextStyle(fontSize: 12),
        ),
        value: _settings.processAutoRefresh,
        onChanged: (value) => _settings.setProcessAutoRefresh(value),
      ),
    );
  }

  Widget _buildElevationSection() {
    final elevated = _elevated;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              elevated == true
                  ? Icons.verified_user_outlined
                  : Icons.gpp_maybe_outlined,
              color: elevated == true ? _green : _amber,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                elevated == true
                    ? 'ClassroomX 当前以管理员身份运行。'
                    : (elevated == false
                        ? 'ClassroomX 当前以标准用户权限运行。'
                        : '正在检查权限…'),
                style: const TextStyle(fontSize: 13),
              ),
            ),
            if (elevated == false)
              FilledButton.icon(
                onPressed: _elevationBusy ? null : _restartAsAdmin,
                icon: _elevationBusy
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.restart_alt, size: 18),
                label: const Text('以管理员身份重启'),
              ),
          ],
        ),
        const SizedBox(height: 10),
        const Text(
          '管理员权限用于：向目标进程注入防录屏能力（防窥保护）、结束高权限进程，以及安装或更新 Sandboxie-Plus。重启时 Windows 会弹出用户账户控制（UAC），需要点击“是”；当前窗口会先自动关闭。',
          style: TextStyle(color: Colors.grey, fontSize: 12, height: 1.5),
        ),
      ],
    );
  }

  Widget _dataRow(String label, String path) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: const TextStyle(
                    color: Color(0xFF778195),
                    fontSize: 11,
                  ),
                ),
                const SizedBox(height: 2),
                SelectableText(
                  path,
                  style: const TextStyle(fontSize: 12),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          TextButton.icon(
            onPressed: () => _reveal(path),
            icon: const Icon(Icons.folder_open_outlined, size: 16),
            label: const Text('打开所在目录'),
          ),
        ],
      ),
    );
  }

  Widget _buildDataSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _dataRow('防窥保护 EXE 规则文件', _settings.rulesFile.path),
        _dataRow('ClassroomX 设置文件', _settings.settingsFile.path),
        _dataRow('Sandboxie 安装包下载目录', _settings.downloadsDirectory.path),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _resetDefaults,
            icon: const Icon(Icons.settings_backup_restore, size: 17),
            label: const Text('恢复默认设置'),
          ),
        ),
      ],
    );
  }

  Widget _buildAboutSection() {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'ClassroomX 0.1.0 · Preview',
          style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
        ),
        SizedBox(height: 8),
        Text(
          '本工具用于机房/教室场景下的窗口管理、防窥保护、广播窗口处理、进程管理与沙盒运行。\n\n'
          '沙盒功能使用第三方开源项目 Sandboxie-Plus（GitHub：sandboxie-plus/Sandboxie）。ClassroomX 仅从其 GitHub Releases 下载官方安装包（优先经由第三方加速镜像 gh-proxy.com，镜像不可用时尝试直连 GitHub）、调用其官方安装程序，并在安装后自动按个人使用方式完成设置向导（写入 Sandboxie-Plus.ini 的 WizardLevel）、通过 SbieIni.exe 创建并启用沙盒，再通过 Start.exe /box:<名称> 启动沙盒程序；Sandboxie-Plus 的许可与行为由其项目及 Xanasoft 负责。',
          style: TextStyle(
            color: Color(0xFF596273),
            fontSize: 12,
            height: 1.6,
          ),
        ),
      ],
    );
  }
}
