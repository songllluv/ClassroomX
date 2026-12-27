import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Persistent application settings stored in
/// `%LOCALAPPDATA%\ClassroomX\settings.json`.
class AppSettings extends ChangeNotifier {
  AppSettings([this._baseDirectory]);

  static const String defaultBoxName = 'ClassroomX';
  static final RegExp _boxNamePattern = RegExp(r'^[A-Za-z0-9_]{1,32}$');

  Directory? _baseDirectory;
  bool _loaded = false;
  bool _disposed = false;

  String _sandboxBoxName = defaultBoxName;
  bool _processAutoRefresh = true;
  bool _sidebarCollapsed = false;

  String get sandboxBoxName => _sandboxBoxName;
  bool get processAutoRefresh => _processAutoRefresh;
  bool get sidebarCollapsed => _sidebarCollapsed;
  bool get loaded => _loaded;

  static bool isValidBoxName(String value) =>
      _boxNamePattern.hasMatch(value.trim());

  static String get _separator => Platform.pathSeparator;

  Directory get dataDirectory {
    final existing = _baseDirectory;
    if (existing != null) return existing;
    final local =
        Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path;
    final directory = Directory('$local${_separator}ClassroomX');
    _baseDirectory = directory;
    return directory;
  }

  File get settingsFile => File('${dataDirectory.path}${_separator}settings.json');

  File get rulesFile =>
      File('${dataDirectory.path}${_separator}executable_rules.txt');

  Directory get downloadsDirectory =>
      Directory('${dataDirectory.path}${_separator}downloads');

  Future<void> load() async {
    try {
      final file = settingsFile;
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          final box = decoded['sandboxBoxName'];
          if (box is String && isValidBoxName(box)) {
            _sandboxBoxName = box.trim();
          }
          final autoRefresh = decoded['processAutoRefresh'];
          if (autoRefresh is bool) {
            _processAutoRefresh = autoRefresh;
          }
          final collapsed = decoded['sidebarCollapsed'];
          if (collapsed is bool) {
            _sidebarCollapsed = collapsed;
          }
        }
      }
    } catch (_) {
      // Unreadable or corrupt files fall back to the defaults.
    }
    _loaded = true;
    _notify();
  }

  Future<void> _save() async {
    try {
      await dataDirectory.create(recursive: true);
      final payload = const JsonEncoder.withIndent('  ').convert({
        'sandboxBoxName': _sandboxBoxName,
        'processAutoRefresh': _processAutoRefresh,
        'sidebarCollapsed': _sidebarCollapsed,
      });
      await settingsFile.writeAsString(payload, flush: true);
    } catch (_) {
      // Settings stay active for this session even when saving fails.
    }
  }

  Future<bool> setSandboxBoxName(String value) async {
    final trimmed = value.trim();
    if (!isValidBoxName(trimmed)) return false;
    if (trimmed != _sandboxBoxName) {
      _sandboxBoxName = trimmed;
      _notify();
      await _save();
    }
    return true;
  }

  Future<void> setProcessAutoRefresh(bool value) async {
    if (_processAutoRefresh == value) return;
    _processAutoRefresh = value;
    _notify();
    await _save();
  }

  Future<void> setSidebarCollapsed(bool value) async {
    if (_sidebarCollapsed == value) return;
    _sidebarCollapsed = value;
    _notify();
    await _save();
  }

  Future<void> resetToDefaults() async {
    _sandboxBoxName = defaultBoxName;
    _processAutoRefresh = true;
    _sidebarCollapsed = false;
    _notify();
    await _save();
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
