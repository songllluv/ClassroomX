import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'sandbox_exception.dart';

/// Runs an external process and captures its output.
typedef ProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

/// Outcome of the automatic Sandboxie-Plus first-run setup.
class SandboxSetupResult {
  const SandboxSetupResult({required this.configPath, required this.updated});

  /// Path of the active `Sandboxie-Plus.ini`.
  final String configPath;

  /// Whether the file was changed during this run.
  final bool updated;
}

/// Result of preparing Sandboxie-Plus for ClassroomX.
class SandboxProvisioningResult {
  const SandboxProvisioningResult({
    required this.configPath,
    required this.wizardUpdated,
    required this.boxCreated,
    this.wizardError,
  });

  /// Path of the active `Sandboxie-Plus.ini` (empty when it could not be
  /// located or written).
  final String configPath;

  /// Whether ClassroomX had to write `Options/WizardLevel` this time.
  final bool wizardUpdated;

  /// Whether the sandbox had to be created/enabled this time.
  final bool boxCreated;

  /// Non-null when the first-run configuration could not be written, even
  /// though the sandbox itself could still be created and enabled.
  final String? wizardError;
}

/// Completes Sandboxie-Plus's first-run setup and creates ClassroomX's box.
///
/// A silent Sandboxie-Plus installation neither runs the SandMan setup wizard
/// nor creates any box besides `DefaultBox`. Without the wizard, SandMan keeps
/// showing its first-run wizard asking for the personal/business choice;
/// without the box, `Start.exe /box:<name> /silent` exits with code 1608
/// (`ERROR_UNKNOWN_PROPERTY`). To make the sandbox work without any manual
/// steps, ClassroomX:
///
/// * writes `WizardLevel=3` into the active `Sandboxie-Plus.ini` (the same
///   value `CSetupWizard::ShowWizard` stores when the wizard finishes), which
///   marks the wizard as completed. Leaving Sandboxie's secure `UsageFlags`
///   untouched keeps the personal (non-commercial, non-business) default of a
///   fresh installation, which is what choosing "Personally, for private
///   non-commercial use" in the wizard establishes;
/// * creates and enables the configured box with Sandboxie's own
///   `SbieIni.exe set <box> Enabled y` (the same call SandMan's "New Box"
///   performs), then verifies it with `SbieIni.exe query` before reporting
///   success.
class SandboxProvisioner {
  SandboxProvisioner({
    Map<String, String>? environment,
    ProcessRunner? runProcess,
    Future<void> Function(Duration)? delay,
  })  : _environment = environment ?? Platform.environment,
        _runProcess = runProcess ?? _defaultRunProcess,
        _delay = delay ?? Future<void>.delayed;

  final Map<String, String> _environment;
  final ProcessRunner _runProcess;
  final Future<void> Function(Duration) _delay;

  static const String optionsSection = 'Options';
  static const String wizardLevelKey = 'WizardLevel';

  /// `SETUP_LVL_CURRENT` in Sandboxie-Plus's `SetupWizard.h`.
  static const int setupWizardLevel = 3;

  static const String _configFolder = 'Xanasoft';
  static const String _configFileName = 'Sandboxie-Plus.ini';
  static const String _appFolderName = 'Sandboxie-Plus';
  static const String _sbieIniFileName = 'SbieIni.exe';

  static final RegExp _sectionPattern = RegExp(r'^\s*\[([^\]]*)\]\s*$');
  static final RegExp _boxNamePattern = RegExp(r'^[A-Za-z0-9_]{1,32}$');
  static const Utf8Codec _processEncoding = Utf8Codec(allowMalformed: true);

  static String get _separator => Platform.pathSeparator;

  static Future<ProcessResult> _defaultRunProcess(
    String executable,
    List<String> arguments,
  ) {
    // SbieIni.exe is a console program; Process.run captures its output
    // without showing a console window.
    return Process.run(
      executable,
      arguments,
      stdoutEncoding: _processEncoding,
      stderrEncoding: _processEncoding,
    );
  }

  static String _join(String base, List<String> parts) {
    var path = _trimTrailingSeparators(base);
    for (final part in parts) {
      path = path.isEmpty ? part : '$path$_separator$part';
    }
    return path;
  }

  static String _trimTrailingSeparators(String path) {
    var result = path;
    while (result.length > 3 &&
        (result.endsWith('\\') || result.endsWith('/'))) {
      result = result.substring(0, result.length - 1);
    }
    return result;
  }

  static RegExp _keyPattern(String key) =>
      RegExp('^\\s*${RegExp.escape(key)}\\s*=\\s*(.*?)\\s*\$',
          caseSensitive: false);

  static String _unquote(String value) {
    var text = value.trim();
    if (text.length >= 2) {
      final first = text[0];
      final last = text[text.length - 1];
      if ((first == '"' && last == '"') || (first == "'" && last == "'")) {
        text = text.substring(1, text.length - 1);
      }
    }
    return text;
  }

  /// Reads [key] from [section] the way QSettings' INI reader does: the last
  /// occurrence wins and section/key names are matched case-insensitively.
  static String? readIniValue(String content, String section, String key) {
    final normalized = content.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final keyPattern = _keyPattern(key);
    final wantedSection = section.trim().toLowerCase();
    String? currentSection;
    String? value;
    for (final line in normalized.split('\n')) {
      final header = _sectionPattern.firstMatch(line);
      if (header != null) {
        currentSection = header.group(1)!.trim().toLowerCase();
        continue;
      }
      if (currentSection != wantedSection) continue;
      final match = keyPattern.firstMatch(line);
      if (match != null) {
        value = _unquote(match.group(1) ?? '');
      }
    }
    return value;
  }

  /// Whether the active configuration marks Sandboxie-Plus's setup wizard as
  /// completed. SandMan compares `abs(WizardLevel)` against `SETUP_LVL_CURRENT`
  /// (3); a negative value means the user chose to omit the wizard and also
  /// counts as completed.
  static bool isWizardLevelComplete(String content) {
    final raw = readIniValue(content, optionsSection, wizardLevelKey);
    final level = int.tryParse(raw ?? '');
    return level != null && level.abs() >= setupWizardLevel;
  }

  /// Returns [content] with `[Options] WizardLevel=<level>`, or null when the
  /// file already marks the wizard as completed. Everything else in the file
  /// is preserved, including the original line-ending style.
  static String? mergeWizardLevel(
    String content, {
    int level = setupWizardLevel,
  }) {
    final newline = content.contains('\r\n') ? '\r\n' : '\n';
    final normalized = content.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    if (normalized.trim().isEmpty) {
      return '[$optionsSection]$newline$wizardLevelKey=$level$newline';
    }

    final lines = normalized.split('\n');
    final keyPattern = _keyPattern(wizardLevelKey);
    final optionsHeaders = <int>[];
    final keyIndexes = <int>[];
    String? lastValue;
    var inOptions = false;
    for (var i = 0; i < lines.length; i++) {
      final header = _sectionPattern.firstMatch(lines[i]);
      if (header != null) {
        inOptions = header.group(1)!.trim().toLowerCase() ==
            optionsSection.toLowerCase();
        if (inOptions) optionsHeaders.add(i);
        continue;
      }
      if (!inOptions) continue;
      final match = keyPattern.firstMatch(lines[i]);
      if (match != null) {
        keyIndexes.add(i);
        lastValue = _unquote(match.group(1) ?? '');
      }
    }

    if (keyIndexes.length == 1) {
      final existing = int.tryParse(lastValue ?? '');
      if (existing != null && existing.abs() >= level) {
        return null;
      }
    }

    final wantedLine = '$wizardLevelKey=$level';
    if (keyIndexes.isNotEmpty) {
      // Keep a single key at the last (winning) position and drop duplicates
      // that QSettings would otherwise merge or override.
      lines[keyIndexes.last] = wantedLine;
      for (var i = keyIndexes.length - 2; i >= 0; i--) {
        lines.removeAt(keyIndexes[i]);
      }
      return lines.join('\n').replaceAll('\n', newline);
    }

    if (optionsHeaders.isNotEmpty) {
      final headerIndex = optionsHeaders.last;
      var endIndex = lines.length;
      for (var i = headerIndex + 1; i < lines.length; i++) {
        if (_sectionPattern.hasMatch(lines[i])) {
          endIndex = i;
          break;
        }
      }
      var insertAt = endIndex;
      while (insertAt > headerIndex + 1 &&
          lines[insertAt - 1].trim().isEmpty) {
        insertAt--;
      }
      lines.insert(insertAt, wantedLine);
      return lines.join('\n').replaceAll('\n', newline);
    }

    final buffer = StringBuffer(normalized);
    if (!normalized.endsWith('\n')) buffer.write('\n');
    buffer.write('[$optionsSection]\n$wantedLine\n');
    return buffer.toString().replaceAll('\n', newline);
  }

  /// Mirrors `CSettings` in Sandboxie-Plus: a portable `Sandboxie-Plus.ini`
  /// beside the installation (in `PlusData` when that folder exists) wins,
  /// then a shared file in `%ProgramData%\Xanasoft\Sandboxie-Plus`, then the
  /// per-user file in `%LOCALAPPDATA%\Xanasoft\Sandboxie-Plus`.
  File _activeConfigFile(String installDirectory) {
    final directory = _trimTrailingSeparators(installDirectory.trim());
    if (directory.isEmpty) {
      throw const SandboxException('未找到 Sandboxie-Plus 安装目录。');
    }

    final plusDataDirectory = _join(directory, const ['PlusData']);
    final confDirectory = Directory(plusDataDirectory).existsSync()
        ? plusDataDirectory
        : directory;
    final portable = File(
      _join(confDirectory, const [_configFileName]),
    );
    if (portable.existsSync()) return portable;

    final programData =
        (_environment['PROGRAMDATA'] ?? _environment['ProgramData'])?.trim();
    if (programData != null && programData.isNotEmpty) {
      final shared = File(
        _join(
          programData,
          const [_configFolder, _appFolderName, _configFileName],
        ),
      );
      if (shared.existsSync()) return shared;
    }

    final localAppData =
        (_environment['LOCALAPPDATA'] ?? _environment['LocalAppData'])?.trim();
    if (localAppData == null || localAppData.isEmpty) {
      throw const SandboxException(
          '无法定位 Sandboxie-Plus 配置文件（缺少 LOCALAPPDATA 环境变量）。');
    }
    return File(
      _join(
        localAppData,
        const [_configFolder, _appFolderName, _configFileName],
      ),
    );
  }

  static _IniText _decodeIni(List<int> bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      try {
        return _IniText(utf8.decode(bytes.sublist(3)), _IniEncoding.utf8Bom);
      } on FormatException {
        // Damaged UTF-8: keep the remaining bytes one-to-one through Latin-1.
        return _IniText(latin1.decode(bytes.sublist(3)), _IniEncoding.latin1);
      }
    }
    if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      final text = _decodeUtf16(bytes, littleEndian: true);
      if (text != null) return _IniText(text, _IniEncoding.utf16le);
    }
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      final text = _decodeUtf16(bytes, littleEndian: false);
      if (text != null) return _IniText(text, _IniEncoding.utf16be);
    }
    try {
      return _IniText(utf8.decode(bytes), _IniEncoding.utf8);
    } on FormatException {
      // Not UTF-8 (for example an ANSI code page): map every byte 1:1 so the
      // existing content survives untouched; ClassroomX only inserts ASCII.
      return _IniText(latin1.decode(bytes), _IniEncoding.latin1);
    }
  }

  static String? _decodeUtf16(List<int> bytes, {required bool littleEndian}) {
    if ((bytes.length - 2).isOdd) return null;
    final units = Uint16List((bytes.length - 2) ~/ 2);
    for (var i = 0; i < units.length; i++) {
      final first = bytes[2 + i * 2];
      final second = bytes[3 + i * 2];
      units[i] = littleEndian ? (first | (second << 8)) : ((first << 8) | second);
    }
    return String.fromCharCodes(units);
  }

  static List<int> _encodeIni(String text, _IniEncoding encoding) {
    switch (encoding) {
      case _IniEncoding.utf8:
        return utf8.encode(text);
      case _IniEncoding.utf8Bom:
        return <int>[0xEF, 0xBB, 0xBF, ...utf8.encode(text)];
      case _IniEncoding.utf16le:
        final out = <int>[0xFF, 0xFE];
        for (final unit in text.codeUnits) {
          out.add(unit & 0xFF);
          out.add((unit >> 8) & 0xFF);
        }
        return out;
      case _IniEncoding.utf16be:
        final out = <int>[0xFE, 0xFF];
        for (final unit in text.codeUnits) {
          out.add((unit >> 8) & 0xFF);
          out.add(unit & 0xFF);
        }
        return out;
      case _IniEncoding.latin1:
        return latin1.encode(text);
    }
  }

  static Future<List<int>> _readBytesOrEmpty(File file) async {
    try {
      return await file.exists() ? await file.readAsBytes() : const <int>[];
    } on FileSystemException {
      return const <int>[];
    }
  }

  /// Whether the active Sandboxie-Plus configuration already marks its setup
  /// wizard as completed.
  Future<bool> isWizardCompleted(String installDirectory) async {
    try {
      final config = _activeConfigFile(installDirectory);
      if (!await config.exists()) return false;
      return isWizardLevelComplete(_decodeIni(await config.readAsBytes()).text);
    } catch (_) {
      return false;
    }
  }

  /// Makes sure the active `Sandboxie-Plus.ini` marks the setup wizard as
  /// completed, so the next SandMan launch goes straight to the main window
  /// with the personal (non-commercial) usage mode instead of showing the
  /// first-run wizard.
  Future<SandboxSetupResult> completeSetup(String installDirectory) async {
    final config = _activeConfigFile(installDirectory);
    final decoded = _decodeIni(await _readBytesOrEmpty(config));
    final merged = mergeWizardLevel(decoded.text);
    if (merged == null) {
      return SandboxSetupResult(configPath: config.path, updated: false);
    }

    final output = _encodeIni(merged, decoded.encoding);
    try {
      await config.parent.create(recursive: true);
      // Write through a unique temporary file and replace the original so a
      // running SandMan never observes a half-written configuration.
      final temp = File(
        '${config.path}.classroomx-$pid-${DateTime.now().microsecondsSinceEpoch}.tmp',
      );
      try {
        await temp.writeAsBytes(output, flush: true);
        await temp.rename(config.path);
      } catch (_) {
        try {
          if (await temp.exists()) await temp.delete();
        } catch (_) {}
        await config.writeAsBytes(output, flush: true);
      }
    } on FileSystemException catch (e) {
      final reason = e.osError?.message ?? e.message;
      throw SandboxException(
        '无法写入 Sandboxie-Plus 配置文件（${config.path}）：$reason。'
        '若该文件位于共享位置（ProgramData），请以管理员身份运行 ClassroomX 后重试。',
      );
    }
    return SandboxSetupResult(configPath: config.path, updated: true);
  }

  /// Ensures [boxName] exists and has `Enabled=y`, creating it through
  /// `SbieIni.exe` when necessary. Returns true when the box had to be
  /// created/enabled, false when it was already enabled.
  Future<bool> ensureBoxEnabled(String installDirectory, String boxName) async {
    final name = boxName.trim();
    if (!_boxNamePattern.hasMatch(name)) {
      throw SandboxException('沙盒名称不合法：$boxName（仅支持字母、数字和下划线，长度 1–32）。');
    }
    final sbieIniPath = _join(
      _trimTrailingSeparators(installDirectory.trim()),
      const [_sbieIniFileName],
    );
    if (!await File(sbieIniPath).exists()) {
      throw SandboxException(
          '未找到 Sandboxie 配置工具：$sbieIniPath，请重新安装 Sandboxie-Plus。');
    }

    if (await _queryBoxEnabled(sbieIniPath, name)) return false;

    final setResult = await _runSbieIni(sbieIniPath, [
      'set',
      name,
      'Enabled',
      'y',
    ]);
    // SbieIni.exe returns 0 even when the service rejects the change, so
    // always confirm the result through a fresh query.
    for (var attempt = 0; attempt < 4; attempt++) {
      if (attempt > 0) {
        await _delay(const Duration(milliseconds: 250));
      }
      if (await _queryBoxEnabled(sbieIniPath, name)) return true;
    }

    final detail = _firstOutputLine(setResult);
    final detailText = detail.isEmpty ? '' : '：$detail';
    throw SandboxException(
      '无法自动创建或启用沙盒“$name”（SbieIni.exe 退出码 ${setResult.exitCode}$detailText）。'
      '请确认 Sandboxie 服务（SbieSvc）正在运行、配置未限制为仅管理员修改，'
      '或以管理员身份运行 ClassroomX 后重试；也可以打开 Sandboxie 控制台手动创建并启用该沙盒。',
    );
  }

  /// Completes the setup wizard (personal/non-commercial mode) and makes sure
  /// the sandbox exists and is enabled. A failure to write the wizard setting
  /// is reported through [SandboxProvisioningResult.wizardError] instead of
  /// blocking the sandbox itself.
  Future<SandboxProvisioningResult> prepare({
    required String installDirectory,
    required String boxName,
  }) async {
    SandboxSetupResult? setup;
    String? wizardError;
    try {
      setup = await completeSetup(installDirectory);
    } catch (e) {
      wizardError = e is SandboxException
          ? e.message
          : (e is FileSystemException
              ? '无法写入 Sandboxie-Plus 配置文件：${e.osError?.message ?? e.message}'
              : '无法写入 Sandboxie-Plus 配置文件：$e');
    }
    final created = await ensureBoxEnabled(installDirectory, boxName);
    return SandboxProvisioningResult(
      configPath: setup?.configPath ?? '',
      wizardUpdated: setup?.updated ?? false,
      boxCreated: created,
      wizardError: wizardError,
    );
  }

  Future<ProcessResult> _runSbieIni(
    String sbieIniPath,
    List<String> arguments,
  ) async {
    try {
      return await _runProcess(sbieIniPath, arguments)
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      throw const SandboxException(
          '调用 SbieIni.exe 超时，请确认 Sandboxie 服务（SbieSvc）正在运行。');
    } on ProcessException catch (e) {
      throw SandboxException('无法运行 SbieIni.exe：${e.message}');
    }
  }

  Future<bool> _queryBoxEnabled(String sbieIniPath, String boxName) async {
    final result = await _runSbieIni(sbieIniPath, [
      'query',
      boxName,
      'Enabled',
    ]);
    if (result.exitCode != 0) return false;
    return queryOutputIsEnabled(
      result.stdout is String ? result.stdout as String : '',
    );
  }

  /// `SbieIni.exe query <box> Enabled` prints the raw value (`y`) on its own
  /// line when the setting exists, and nothing when it does not.
  static bool queryOutputIsEnabled(String output) {
    for (final line in const LineSplitter().convert(output)) {
      if (line.trim().toLowerCase() == 'y') return true;
    }
    return false;
  }

  static String _firstOutputLine(ProcessResult result) {
    for (final stream in [result.stdout, result.stderr]) {
      if (stream is! String) continue;
      for (final line in const LineSplitter().convert(stream)) {
        final trimmed = line.trim();
        if (trimmed.isNotEmpty) return trimmed;
      }
    }
    return '';
  }
}

enum _IniEncoding { utf8, utf8Bom, utf16le, utf16be, latin1 }

class _IniText {
  const _IniText(this.text, this.encoding);

  final String text;
  final _IniEncoding encoding;
}
