import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../utils/format.dart';
import 'app_settings.dart';
import 'sandbox_exception.dart';
import 'sandbox_provisioner.dart';

export 'sandbox_exception.dart';

/// Installation state of Sandboxie-Plus as reported by the native layer.
class SandboxieStatus {
  const SandboxieStatus({
    required this.installed,
    required this.directory,
    required this.startExe,
    required this.version,
    required this.serviceRunning,
    required this.driverRunning,
  });

  const SandboxieStatus.empty()
      : installed = false,
        directory = '',
        startExe = '',
        version = '',
        serviceRunning = false,
        driverRunning = false;

  final bool installed;
  final String directory;
  final String startExe;
  final String version;
  final bool serviceRunning;
  final bool driverRunning;

  factory SandboxieStatus.fromMap(Map<Object?, Object?> map) {
    return SandboxieStatus(
      installed: map['installed'] == true,
      directory: (map['directory'] as String?) ?? '',
      startExe: (map['startExe'] as String?) ?? '',
      version: (map['version'] as String?) ?? '',
      serviceRunning: map['serviceRunning'] == true,
      driverRunning: map['driverRunning'] == true,
    );
  }

  bool sameAs(SandboxieStatus other) {
    return installed == other.installed &&
        directory == other.directory &&
        startExe == other.startExe &&
        version == other.version &&
        serviceRunning == other.serviceRunning &&
        driverRunning == other.driverRunning;
  }
}

/// One published Sandboxie-Plus release from the GitHub API.
class SandboxRelease {
  const SandboxRelease({
    required this.tag,
    required this.name,
    required this.assetName,
    required this.assetUrl,
    required this.assetSize,
    required this.publishedAt,
    required this.sha256,
  });

  final String tag;
  final String name;
  final String assetName;
  final String assetUrl;
  final int assetSize;
  final String publishedAt;
  final String? sha256;

  String get version => SandboxService.normalizeVersion(tag);
}

enum SandboxInstallStage {
  idle,
  checkingRelease,
  downloading,
  verifying,
  launchingInstaller,
  waitingInstall,
  done,
  failed,
}

/// Detects, downloads, installs and runs Sandboxie-Plus sandboxes.
///
/// Downloading uses the GitHub releases API of the third-party project
/// `sandboxie-plus/Sandboxie`, routed through the `gh-proxy.com` accelerator
/// first so it works on networks (such as school labs) that cannot reach
/// GitHub directly, and falls back to direct GitHub access. Installing launches
/// the official Inno Setup installer elevated through UAC. Because the silent
/// installer never runs SandMan's first-run wizard and creates no box besides
/// `DefaultBox`, ClassroomX automatically completes the personal-use setup and
/// creates/enables the configured box through [SandboxProvisioner] before
/// starting programs with `Start.exe /box:<name> /silent <program>`.
class SandboxService extends ChangeNotifier {
  SandboxService({
    required this.settings,
    SandboxProvisioner? provisioner,
    ProcessRunner? runProcess,
  })  : _provisioner = provisioner ?? SandboxProvisioner(),
        _runProcess = runProcess ?? _defaultRunProcess;

  final AppSettings settings;
  final SandboxProvisioner _provisioner;
  final ProcessRunner _runProcess;

  static Future<ProcessResult> _defaultRunProcess(
    String executable,
    List<String> arguments,
  ) {
    return Process.run(executable, arguments);
  }

  static const MethodChannel _channel = MethodChannel('classroomx/process');
  static const String _latestReleaseApi =
      'https://api.github.com/repos/sandboxie-plus/Sandboxie/releases/latest';

  // School lab networks usually cannot reach GitHub directly, so every GitHub
  // request goes through gh-proxy.com first and falls back to direct access.
  static const String _proxyPrefix = 'https://gh-proxy.com/';

  static const String _installerArguments =
      '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART /SP-';
  static final RegExp _assetPattern =
      RegExp(r'^Sandboxie-Plus-x64-.*\.exe$', caseSensitive: false);

  static List<String> _mirrorUrls(String url) {
    if (url.isEmpty) return const [];
    if (url.startsWith(_proxyPrefix)) return [url];
    return ['$_proxyPrefix$url', url];
  }

  bool _disposed = false;

  SandboxieStatus _status = const SandboxieStatus.empty();
  bool _detecting = false;

  SandboxRelease? _latestRelease;
  bool _checkingRelease = false;
  String? _releaseError;

  SandboxInstallStage _stage = SandboxInstallStage.idle;
  double? _progress;
  int _downloadedBytes = 0;
  int _totalBytes = 0;
  String? _statusMessage;
  String? _errorMessage;

  Future<void>? _provisioning;
  bool _suspendAutoProvision = false;
  String? _provisionedFor;
  String? _lastAttemptedKey;
  DateTime? _lastProvisioningAttemptAt;
  String? _provisioningError;
  String? _provisioningWarning;
  SandboxProvisioningResult? _lastProvisioning;
  static const Duration _autoProvisionRetryDelay = Duration(seconds: 15);

  String get _boxName => settings.sandboxBoxName.trim();
  String get _provisioningKey => '${_status.directory.trim()}|$_boxName';

  SandboxieStatus get status => _status;
  bool get installed => _status.installed;
  SandboxRelease? get latestRelease => _latestRelease;
  bool get checkingRelease => _checkingRelease;
  String? get releaseError => _releaseError;
  SandboxInstallStage get stage => _stage;
  double? get progress => _progress;
  int get downloadedBytes => _downloadedBytes;
  int get totalBytes => _totalBytes;
  String? get statusMessage => _statusMessage;
  String? get errorMessage => _errorMessage;
  bool get installing =>
      _stage == SandboxInstallStage.checkingRelease ||
      _stage == SandboxInstallStage.downloading ||
      _stage == SandboxInstallStage.verifying ||
      _stage == SandboxInstallStage.launchingInstaller ||
      _stage == SandboxInstallStage.waitingInstall;

  /// Whether Sandboxie-Plus's first-run setup has been completed by ClassroomX
  /// and the configured box has been verified as enabled.
  bool get provisioned =>
      _status.installed && _provisionedFor == _provisioningKey;

  /// Whether the automatic first-run setup / box creation is currently running.
  bool get provisioning => _provisioning != null;

  /// Last error from the automatic setup / box creation, if any.
  String? get provisioningError => _provisioningError;

  /// Non-fatal warning from the last provisioning run (for example when the
  /// personal-use wizard setting could not be written while the box itself is
  /// enabled).
  String? get provisioningWarning => _provisioningWarning;

  /// Result of the last successful provisioning run.
  SandboxProvisioningResult? get lastProvisioning => _lastProvisioning;

  static String normalizeVersion(String value) {
    var text = value.trim();
    if (text.startsWith('v') || text.startsWith('V')) {
      text = text.substring(1);
    }
    final parts = text.split('.').map(int.tryParse).toList();
    if (parts.isNotEmpty && parts.every((part) => part != null)) {
      final numbers = parts.cast<int>();
      while (numbers.length > 1 && numbers.last == 0) {
        numbers.removeLast();
      }
      return numbers.join('.');
    }
    return text;
  }

  bool get hasNewerRelease {
    final release = _latestRelease;
    if (!installed || release == null) return false;
    final installedVersion = normalizeVersion(_status.version);
    if (installedVersion.isEmpty) return false;
    return normalizeVersion(release.version) != installedVersion;
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> refreshStatus() async {
    if (_detecting) return;
    _detecting = true;
    try {
      final raw =
          await _channel.invokeMethod<Map<dynamic, dynamic>>('detectSandboxie');
      if (raw == null) return;
      final next = SandboxieStatus.fromMap(raw);
      final previous = _status;
      if (!next.sameAs(previous)) {
        if (!next.installed) {
          _resetProvisioningState();
        } else if (!previous.installed ||
            next.directory != previous.directory ||
            next.version != previous.version) {
          // A (re)install may have replaced Sandboxie-Plus's configuration.
          _provisionedFor = null;
          _lastAttemptedKey = null;
          _lastProvisioningAttemptAt = null;
          _provisioningError = null;
          _provisioningWarning = null;
          _lastProvisioning = null;
        }
        _status = next;
        _notify();
      }
      _maybeAutoProvision();
    } catch (_) {
      // Keep the last known status when the native channel is unavailable.
    } finally {
      _detecting = false;
    }
  }

  void _resetProvisioningState() {
    _provisionedFor = null;
    _lastAttemptedKey = null;
    _lastProvisioningAttemptAt = null;
    _provisioningError = null;
    _provisioningWarning = null;
    _lastProvisioning = null;
  }

  /// Automatically finishes harmless first-run setup as soon as Sandboxie-Plus
  /// is installed and its service is running. Failed attempts are retried at
  /// most once per [_autoProvisionRetryDelay] during polling; explicit calls
  /// to [ensureSandboxReady] retry immediately.
  void _maybeAutoProvision() {
    if (_disposed || _suspendAutoProvision) return;
    if (!_status.installed || !_status.serviceRunning) return;
    final key = _provisioningKey;
    if (_provisionedFor == key) return;
    if (_provisioning != null) return;
    final last = _lastProvisioningAttemptAt;
    if (last != null &&
        _lastAttemptedKey == key &&
        DateTime.now().difference(last) < _autoProvisionRetryDelay) {
      return;
    }
    unawaited(ensureSandboxReady().catchError((Object _) {}));
  }

  /// Completes Sandboxie-Plus's first-run setup (personal, non-commercial use)
  /// and makes sure the configured sandbox exists and is enabled.
  ///
  /// The result is cached per installation directory and box name; pass
  /// [force] to verify and re-create the box anyway. When the cached box has
  /// been removed or disabled outside ClassroomX, the next launch notices
  /// `Start.exe` exit code 1608 and calls this again with [force] set.
  Future<void> ensureSandboxReady({bool force = false}) async {
    _ensureSandboxInstalledAndRunning('无法初始化沙盒');
    final directory = _status.directory.trim();
    final boxName = _boxName;
    final key = '$directory|$boxName';
    if (!force && _provisionedFor == key) return;

    final inFlight = _provisioning;
    if (inFlight != null) {
      if (!force) return inFlight;
      try {
        await inFlight;
      } catch (_) {}
    }

    final future = _runProvisioning(directory, boxName, key);
    _provisioning = future;
    _notify();
    try {
      await future;
    } finally {
      if (identical(_provisioning, future)) {
        _provisioning = null;
        _notify();
      }
    }
  }

  Future<void> _runProvisioning(
    String directory,
    String boxName,
    String key,
  ) async {
    _lastAttemptedKey = key;
    _lastProvisioningAttemptAt = DateTime.now();
    _provisioningError = null;
    _notify();
    try {
      final result = await _provisioner.prepare(
        installDirectory: directory,
        boxName: boxName,
      );
      _lastProvisioning = result;
      _provisioningWarning = result.wizardError;
      _provisioningError = null;
      _provisionedFor = key;
      _notify();
    } catch (error) {
      if (_provisionedFor == key) _provisionedFor = null;
      _provisioningError = _describeError(error);
      _notify();
      if (error is SandboxException) rethrow;
      throw SandboxException(_provisioningError!);
    }
  }

  void _ensureSandboxInstalledAndRunning(String action) {
    if (!_status.installed) {
      throw const SandboxException('尚未安装 Sandboxie-Plus，请先前往“设置”下载并安装。');
    }
    if (!_status.serviceRunning) {
      throw SandboxException(
        '$action：Sandboxie 服务（SbieSvc）未运行，请重新安装 Sandboxie-Plus 或重启系统后再试。',
      );
    }
  }

  /// Queries the GitHub releases API for the newest Sandboxie-Plus build.
  /// Returns null and fills [releaseError] when the lookup fails.
  Future<SandboxRelease?> fetchLatestRelease() async {
    if (_checkingRelease) return _latestRelease;
    _checkingRelease = true;
    _releaseError = null;
    _notify();

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      final json = await _getJsonViaMirrors(
        client,
        _latestReleaseApi,
        accept: 'application/vnd.github+json',
      );
      final tag = (json['tag_name'] as String?)?.trim() ?? '';
      final name = (json['name'] as String?)?.trim() ?? tag;
      final publishedAt = (json['published_at'] as String?) ?? '';
      final assets = (json['assets'] as List?)
              ?.whereType<Map>()
              .toList(growable: false) ??
          const <Map>[];

      Map? installer;
      for (final asset in assets) {
        final assetName = asset['name'];
        if (assetName is String && _assetPattern.hasMatch(assetName)) {
          installer = asset;
          break;
        }
      }
      if (installer == null) {
        throw const FormatException('最新版本中未找到 Windows x64 安装包。');
      }

      final assetName = installer['name'] as String;
      final assetUrl = (installer['browser_download_url'] as String?) ?? '';
      final assetSize = (installer['size'] as num?)?.toInt() ?? 0;
      if (assetUrl.isEmpty) {
        throw const FormatException('安装包下载地址为空。');
      }

      String? checksum;
      for (final asset in assets) {
        if (asset['name'] != 'sha256-checksums.txt') continue;
        final checksumUrl = asset['browser_download_url'] as String?;
        if (checksumUrl == null || checksumUrl.isEmpty) break;
        // The installer can still be downloaded when the checksum file is
        // unavailable; a mismatch would be reported later.
        checksum = await _fetchChecksumViaMirrors(
          client,
          checksumUrl,
          assetName,
        );
        break;
      }

      final release = SandboxRelease(
        tag: tag.isEmpty ? name : tag,
        name: name,
        assetName: assetName,
        assetUrl: assetUrl,
        assetSize: assetSize,
        publishedAt: publishedAt,
        sha256: checksum,
      );
      _latestRelease = release;
      _releaseError = null;
      return release;
    } catch (e) {
      _releaseError = _describeError(e);
      return null;
    } finally {
      _checkingRelease = false;
      client.close(force: true);
      _notify();
    }
  }

  /// Downloads the latest official installer from GitHub, verifies its
  /// SHA-256 when published, and launches it elevated. Resolves to true when
  /// Sandboxie-Plus was detected after the installer exited.
  Future<bool> downloadAndInstall() async {
    if (installing) return false;

    _errorMessage = null;
    _statusMessage = null;
    _releaseError = null;
    _progress = null;
    _downloadedBytes = 0;
    _totalBytes = 0;
    _stage = SandboxInstallStage.checkingRelease;
    _notify();

    final release = _latestRelease ?? await fetchLatestRelease();
    if (release == null) {
      _stage = SandboxInstallStage.failed;
      _errorMessage = _releaseError ?? '无法获取 Sandboxie-Plus 最新版本信息。';
      _notify();
      return false;
    }

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    IOSink? sink;
    File? partFile;
    var succeeded = false;
    final wasInstalled = _status.installed;
    final previousVersion = normalizeVersion(_status.version);

    try {
      final downloads = settings.downloadsDirectory;
      await downloads.create(recursive: true);
      final installerFile =
          File('${downloads.path}${Platform.pathSeparator}${release.assetName}');
      partFile = File('${installerFile.path}.part');

      var needsDownload = true;
      if (await installerFile.exists()) {
        if (release.sha256 != null) {
          _stage = SandboxInstallStage.verifying;
          _statusMessage = '正在校验已下载的安装包…';
          _notify();
          if (await _sha256OfFile(installerFile) == release.sha256) {
            needsDownload = false;
          }
        } else if (release.assetSize > 0 &&
            await installerFile.length() == release.assetSize) {
          needsDownload = false;
        }
        if (!needsDownload) {
          _statusMessage = '已找到校验通过的安装包，跳过下载。';
          _notify();
        } else {
          try {
            await installerFile.delete();
          } catch (_) {}
        }
      }

      if (needsDownload) {
        await _downloadInstaller(
          client,
          release,
          installerFile,
          partFile,
          (currentSink) => sink = currentSink,
        );
        partFile = null;
      }

      if (release.sha256 != null) {
        _stage = SandboxInstallStage.verifying;
        _statusMessage = '正在校验安装包（SHA-256）…';
        _notify();
        final actual = await _sha256OfFile(installerFile);
        if (actual != release.sha256) {
          try {
            await installerFile.delete();
          } catch (_) {}
          throw const SandboxException('安装包 SHA-256 校验失败，文件已删除，请重新下载。');
        }
      }

      _stage = SandboxInstallStage.launchingInstaller;
      _statusMessage = '正在启动安装程序，请在弹出的“用户账户控制 (UAC)”窗口点击“是”…';
      _notify();

      int installerPid = 0;
      try {
        final pid = await _channel.invokeMethod<int>('runAsAdmin', {
          'path': installerFile.path,
          'arguments': _installerArguments,
        });
        installerPid = pid ?? 0;
      } on PlatformException catch (e) {
        final code = e.details is int ? e.details as int : null;
        if (code == 1223) {
          throw const SandboxException('已取消管理员授权（UAC），未安装 Sandboxie-Plus。');
        }
        throw SandboxException(
          '启动安装程序失败${code == null ? '' : '（错误 $code）'}。',
        );
      } on MissingPluginException {
        throw const SandboxException('无法启动安装程序：原生模块不可用。');
      }

      _stage = SandboxInstallStage.waitingInstall;
      _progress = null;
      _statusMessage = '安装程序已启动，正在等待 Sandboxie-Plus 安装完成…';
      _notify();

      succeeded = await _waitForInstallation(
        release,
        installerPid,
        wasInstalled: wasInstalled,
        previousVersion: previousVersion,
      );
      if (succeeded) {
        final installedVersion = _status.version.isEmpty
            ? release.tag
            : 'v${normalizeVersion(_status.version)}';
        // Keep `installing` true while the automatic first-run setup runs.
        _stage = SandboxInstallStage.waitingInstall;
        _progress = null;
        _statusMessage =
            'Sandboxie-Plus $installedVersion 已安装，正在自动完成个人使用初始化并创建、启用沙盒“$_boxName”…';
        _errorMessage = null;
        _notify();
        // The silent installer never runs SandMan's first-run wizard and does
        // not create any custom box, so finish the personal-use setup and
        // create/enable the configured box right away.
        await _autoProvisionAfterInstall();
        _stage = SandboxInstallStage.done;
        _statusMessage = 'Sandboxie-Plus $installedVersion 已安装，可以开始使用沙盒运行进程。';
        _notify();
      }
      return succeeded;
    } catch (e) {
      _stage = SandboxInstallStage.failed;
      _errorMessage = _describeError(e);
      _statusMessage = null;
      _notify();
      return false;
    } finally {
      try {
        await sink?.close();
      } catch (_) {}
      client.close(force: true);
      if (partFile != null) {
        try {
          if (await partFile.exists()) await partFile.delete();
        } catch (_) {}
      }
    }
  }

  /// Runs after the installer finishes: waits briefly for SbieSvc to start,
  /// then completes the personal-use first-run setup and creates/enables the
  /// configured sandbox. Failures are stored in [provisioningError] so the
  /// installation itself is still reported as successful.
  Future<void> _autoProvisionAfterInstall() async {
    _suspendAutoProvision = true;
    try {
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      while (!_disposed &&
          !(_status.installed && _status.serviceRunning) &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(seconds: 1));
        if (_disposed) return;
        await refreshStatus();
      }
      if (_disposed) return;
      if (!_status.serviceRunning) {
        _provisioningError =
            'Sandboxie 服务（SbieSvc）尚未运行，服务启动后 ClassroomX 会自动重试初始化沙盒。';
        _notify();
        return;
      }
      try {
        await ensureSandboxReady(force: true);
      } catch (e) {
        _provisioningError = _describeError(e);
        _notify();
      }
    } finally {
      _suspendAutoProvision = false;
    }
  }

  Future<void> _downloadInstaller(
    HttpClient client,
    SandboxRelease release,
    File installerFile,
    File partFile,
    void Function(IOSink? sink) setSink,
  ) async {
    _stage = SandboxInstallStage.downloading;
    _totalBytes = release.assetSize;
    _downloadedBytes = 0;
    _progress = release.assetSize > 0 ? 0 : null;
    _notify();

    final candidates = _mirrorUrls(release.assetUrl);
    final failures = <String>[];
    for (final candidate in candidates) {
      final viaMirror = candidate.startsWith(_proxyPrefix);
      final label = viaMirror ? '通过 gh-proxy.com 加速下载' : '从 GitHub 直连下载';
      _downloadedBytes = 0;
      _totalBytes = release.assetSize;
      _progress = _totalBytes > 0 ? 0 : null;
      _statusMessage = '正在$label ${release.assetName}…';
      _notify();

      IOSink? sink;
      try {
        final request =
            await client.getUrl(Uri.parse(candidate)).timeout(
                  const Duration(seconds: 30),
                );
        request.headers.set(HttpHeaders.userAgentHeader, 'ClassroomX');
        request.headers.set(HttpHeaders.acceptHeader, 'application/octet-stream');
        request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        final response =
            await request.close().timeout(const Duration(seconds: 30));
        if (response.statusCode != 200 && response.statusCode != 206) {
          try {
            await response.drain<void>().timeout(const Duration(seconds: 5));
          } catch (_) {}
          throw HttpException('下载失败（HTTP ${response.statusCode}）');
        }
        // Some mirrors answer failures with an HTML/JSON page and HTTP 200.
        final mimeType = response.headers.contentType?.mimeType.toLowerCase();
        if (mimeType == 'text/html' || mimeType == 'application/json') {
          try {
            await response.drain<void>().timeout(const Duration(seconds: 5));
          } catch (_) {}
          throw HttpException('下载源返回了网页而不是安装包');
        }

        if (response.contentLength > 0) {
          _totalBytes = response.contentLength;
        }
        if (await partFile.exists()) {
          await partFile.delete();
        }

        final localSink = partFile.openWrite();
        sink = localSink;
        setSink(localSink);
        var lastNotify = DateTime.now();

        await for (final chunk in response.timeout(const Duration(seconds: 60))) {
          localSink.add(chunk);
          _downloadedBytes += chunk.length;
          final now = DateTime.now();
          if (now.difference(lastNotify).inMilliseconds >= 120) {
            lastNotify = now;
            _statusMessage = '正在$label ${release.assetName}：'
                '${_downloadPercent()}%（${_downloadSizeText()}）';
            _notify();
          }
        }

        await localSink.flush();
        await localSink.close();
        sink = null;
        setSink(null);

        if (_totalBytes > 0 && _downloadedBytes < _totalBytes) {
          throw const SandboxException('下载未完成，请检查网络连接后重试。');
        }
        if (_downloadedBytes < 1024 * 1024) {
          throw const SandboxException('下载的安装包大小异常，请稍后重试。');
        }

        if (await installerFile.exists()) {
          await installerFile.delete();
        }
        await partFile.rename(installerFile.path);

        _progress = 1;
        _statusMessage = '下载完成（${formatBytes(_downloadedBytes)}'
            '${viaMirror ? '，经由 gh-proxy.com 加速' : ''}）。';
        _notify();
        return;
      } catch (e) {
        failures.add('${viaMirror ? 'gh-proxy.com 镜像' : '直连 GitHub'}：'
            '${_describeError(e)}');
        try {
          await sink?.close();
        } catch (_) {}
        sink = null;
        setSink(null);
        try {
          if (await partFile.exists()) {
            await partFile.delete();
          }
        } catch (_) {}
        // Fall through and try the next source (direct GitHub access).
      }
    }

    throw SandboxException('下载安装包失败（${failures.join('；')}）。');
  }

  int _downloadPercent() {
    if (_totalBytes > 0) {
      _progress = (_downloadedBytes / _totalBytes).clamp(0.0, 1.0);
    }
    return ((_progress ?? 0) * 100).clamp(0, 100).round();
  }

  String _downloadSizeText() {
    final totalText = _totalBytes > 0 ? ' / ${formatBytes(_totalBytes)}' : '';
    return '${formatBytes(_downloadedBytes)}$totalText';
  }

  Future<bool> _waitForInstallation(
    SandboxRelease release,
    int installerPid, {
    required bool wasInstalled,
    required String previousVersion,
  }) async {
    final expectedVersion = normalizeVersion(release.version);
    final deadline = DateTime.now().add(const Duration(minutes: 5));
    var installerExitedAt = installerPid <= 0 ? DateTime.now() : null;

    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(seconds: 1));

      if (installerExitedAt == null) {
        final alive = await _isProcessAlive(installerPid);
        if (alive) continue;
        installerExitedAt = DateTime.now();
      }

      await refreshStatus();
      if (_status.installed) {
        final installedVersion = normalizeVersion(_status.version);
        if (!wasInstalled) {
          // A fresh install: any detected Sandboxie installation means the
          // installer finished. The reported file version can differ from
          // the GitHub tag (e.g. Sandboxie-Plus vX / Sandboxie vY), so do
          // not require an exact version match here.
          return true;
        }
        if (installedVersion.isEmpty ||
            expectedVersion.isEmpty ||
            installedVersion == expectedVersion) {
          return true;
        }
        if (previousVersion.isNotEmpty &&
            installedVersion != previousVersion) {
          // The version changed after updating, even if the executable's
          // file version uses a different numbering scheme than the tag.
          return true;
        }
      }

      // Give delayed service / registry registration some time before
      // declaring the installation failed.
      if (DateTime.now().difference(installerExitedAt) >
          const Duration(seconds: 30)) {
        break;
      }
    }

    _stage = SandboxInstallStage.failed;
    if (_status.installed) {
      _errorMessage =
          '安装程序已结束，但检测到的版本（${_status.version.isEmpty ? '未知' : _status.version}）与目标版本 ${release.version} 不一致，请点击“刷新状态”确认。';
    } else {
      _errorMessage =
          '未检测到安装完成。请确认已在 UAC 窗口点击“是”并完成安装，然后点击“刷新状态”。';
    }
    _statusMessage = null;
    _notify();
    return false;
  }

  Future<bool> _isProcessAlive(int pid) async {
    try {
      return await _channel.invokeMethod<bool>('isProcessAlive', pid) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Starts [executablePath] inside the configured Sandboxie sandbox.
  ///
  /// Completes Sandboxie-Plus's first-run setup (personal use) and creates or
  /// enables the configured box when needed, so a fresh silent installation is
  /// ready to launch programs without any manual wizard steps.
  Future<void> runInSandbox(String executablePath) async {
    final path = executablePath.trim();
    if (path.isEmpty) {
      throw const SandboxException('该进程没有可用的可执行文件路径。');
    }

    await refreshStatus();
    _ensureSandboxInstalledAndRunning('无法运行沙盒');
    if (!await File(path).exists()) {
      throw SandboxException('找不到可执行文件：$path');
    }
    var startExe = await _resolveStartExe();

    // Finish Sandboxie-Plus's first-run setup (personal use) and make sure the
    // configured box exists and is enabled; Start.exe exits with 1608
    // (ERROR_UNKNOWN_PROPERTY) when the box is missing or disabled.
    await ensureSandboxReady();

    final boxName = _boxName;
    var exitCode = await _launchInSandbox(startExe, boxName, path);
    if (exitCode == 1608) {
      // The box may have been removed or disabled after it was provisioned;
      // refresh, re-create/enable it once and try again.
      await refreshStatus();
      _ensureSandboxInstalledAndRunning('无法运行沙盒');
      startExe = await _resolveStartExe();
      try {
        await ensureSandboxReady(force: true);
      } on SandboxException catch (e) {
        throw SandboxException(
          '沙盒“$boxName”未创建或未启用（Start.exe 退出码 1608），'
          'ClassroomX 尝试自动创建并启用该沙盒失败：${e.message}',
        );
      }
      exitCode = await _launchInSandbox(startExe, boxName, path);
      if (exitCode == 1608) {
        throw SandboxException(
          '沙盒“$boxName”仍未启用（Start.exe 退出码 1608）。'
          '请打开 Sandboxie 控制台确认该沙盒存在且已启用，或稍后重试。',
        );
      }
    }
    if (exitCode != null && exitCode != 0) {
      throw SandboxException(_describeStartFailure(exitCode, boxName));
    }
  }

  Future<String> _resolveStartExe() async {
    final startExe = _status.startExe.trim();
    if (startExe.isEmpty || !await File(startExe).exists()) {
      throw const SandboxException(
          '未找到 Sandboxie 启动程序 Start.exe，请重新安装 Sandboxie-Plus。');
    }
    return startExe;
  }

  Future<int?> _launchInSandbox(
    String startExe,
    String boxName,
    String path,
  ) async {
    try {
      final result = await _runProcess(
        startExe,
        ['/box:$boxName', '/silent', path],
      ).timeout(const Duration(seconds: 20));
      return result.exitCode;
    } on TimeoutException {
      // Start.exe normally returns quickly after handing the launch to
      // SbieSvc; if it stays around as a supervisor the program was started.
      return null;
    } on ProcessException catch (e) {
      throw SandboxException('无法启动 Sandboxie Start.exe：${e.message}');
    }
  }

  String _describeStartFailure(int exitCode, String boxName) {
    if (exitCode == 1608) {
      return '沙盒“$boxName”未创建或未启用（Start.exe 退出码 1608），'
          '请在“设置”中点击“自动初始化沙盒”后重试。';
    }
    if (exitCode == 5) {
      return '沙盒启动失败（Start.exe 退出码 5：访问被拒绝），请确认当前用户有权访问 Sandboxie 服务。';
    }
    return '沙盒启动失败（Start.exe 退出码 $exitCode）。'
        '请确认可执行文件有效，并查看 Sandboxie 控制台中的提示。';
  }

  /// Opens the Sandboxie-Plus control window (SandMan.exe) when installed.
  Future<bool> openManager() async {
    await refreshStatus();
    if (!_status.installed) return false;
    final manager =
        File('${_status.directory}${Platform.pathSeparator}SandMan.exe');
    if (!await manager.exists()) return false;
    try {
      await Process.start(manager.path, const [], mode: ProcessStartMode.detached);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>> _getJsonViaMirrors(
    HttpClient client,
    String url, {
    required String accept,
  }) async {
    final errors = <Object>[];
    for (final candidate in _mirrorUrls(url)) {
      try {
        return await _getJson(client, Uri.parse(candidate), accept: accept);
      } catch (e) {
        errors.add(e);
      }
    }
    if (errors.length == 1) {
      throw errors.first;
    }
    throw SandboxException(
      '查询 GitHub 最新版本失败：${_describeError(errors.first)}（gh-proxy.com 镜像）；'
      '直连 GitHub：${_describeError(errors.last)}',
    );
  }

  Future<String?> _fetchChecksumViaMirrors(
    HttpClient client,
    String url,
    String assetName,
  ) async {
    for (final candidate in _mirrorUrls(url)) {
      try {
        final text = await _getText(
          client,
          Uri.parse(candidate),
          accept: 'text/plain',
        );
        final parsed = _parseChecksum(text, assetName);
        if (parsed != null) return parsed;
      } catch (_) {
        // Try the next source.
      }
    }
    return null;
  }

  Future<Map<String, dynamic>> _getJson(
    HttpClient client,
    Uri uri, {
    required String accept,
  }) async {
    final body = await _getText(client, uri, accept: accept);
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('GitHub 返回了无法识别的数据。');
    }
    return decoded;
  }

  Future<String> _getText(
    HttpClient client,
    Uri uri, {
    required String accept,
  }) async {
    final request =
        await client.getUrl(uri).timeout(const Duration(seconds: 30));
    request.headers.set(HttpHeaders.userAgentHeader, 'ClassroomX');
    request.headers.set(HttpHeaders.acceptHeader, accept);
    final response = await request.close().timeout(const Duration(seconds: 30));
    if (response.statusCode != 200) {
      try {
        await response.drain<void>().timeout(const Duration(seconds: 5));
      } catch (_) {}
      if (response.statusCode == 403) {
        throw HttpException(
          'GitHub API 拒绝访问（HTTP 403，可能触发了请求频率限制），请稍后重试。',
          uri: uri,
        );
      }
      throw HttpException('HTTP ${response.statusCode}', uri: uri);
    }
    return response
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 30));
  }

  String? _parseChecksum(String text, String assetName) {
    final wanted = assetName.toLowerCase();
    final pattern = RegExp(r'^([0-9a-fA-F]{64})\s+\*?(.+?)\s*$');
    for (final line in const LineSplitter().convert(text)) {
      final match = pattern.firstMatch(line.trim());
      if (match == null) continue;
      final name = match.group(2) ?? '';
      final normalized = name
          .replaceAll('\\', '/')
          .split('/')
          .last
          .toLowerCase();
      if (normalized == wanted) {
        return match.group(1)!.toLowerCase();
      }
    }
    return null;
  }

  Future<String> _sha256OfFile(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  }

  String _describeError(Object error) {
    if (error is SandboxException) return error.message;
    if (error is TimeoutException) return '连接超时，请检查网络后重试。';
    if (error is HandshakeException) return '安全连接失败：${error.message}';
    if (error is SocketException) return '无法连接网络：${error.message}';
    if (error is HttpException) return error.message;
    if (error is FormatException) return error.message;
    return '操作失败：$error';
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
