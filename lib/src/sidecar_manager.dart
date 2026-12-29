import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

enum SidecarSetupPhase {
  unknown,
  checking,
  needsSetup,
  settingUp,
  ready,
  error,
}

class SidecarToolSpec {
  const SidecarToolSpec({
    required this.name,
    required this.url,
    required this.sha256Hex,
    required this.archiveExtension,
    required this.executableRelativeNames,
  });

  final String name;
  final String url;
  final String sha256Hex;
  final String archiveExtension;
  final List<String> executableRelativeNames;
}

class SidecarReadyResult {
  const SidecarReadyResult({
    required this.sidecarDir,
    required this.pythonExe,
    required this.venvDir,
    required this.env,
    this.uvExe,
    this.dcm2niixExe,
  });

  final String sidecarDir;
  final String pythonExe;
  final String venvDir;
  final Map<String, String> env;
  final String? uvExe;
  final String? dcm2niixExe;
}

/// Manages a completely self-contained, isolated Python 3.12 scientific
/// environment (`uv` + managed CPython 3.12 + locked `uv.lock` dependencies +
/// `dcm2niix`) so end users never have to install Python or resolve version
/// mismatches manually.
class SidecarManager extends ChangeNotifier {
  SidecarManager({String? appDataRootOverride})
      : _appDataRootOverride = appDataRootOverride;

  static const String requiredPythonVersion = '3.12';
  static const String uvVersion = '0.10.6';
  static const String dcm2niixVersion = 'v1.0.20261029';

  static const Set<String> _conflictingEnvKeysUpper = {
    'VIRTUAL_ENV',
    'CONDA_PREFIX',
    'CONDA_DEFAULT_ENV',
    'CONDA_SHLVL',
    'CONDA_PYTHON_EXE',
    'PYTHONHOME',
    'PYTHONPATH',
    'PYTHONUSERBASE',
    'PYENV_VERSION',
    'PYENV_ROOT',
    'UV_PYTHON',
    'UV_PROJECT_ENVIRONMENT',
    'UV_NO_MANAGED_PYTHON',
    'UV_SYSTEM_PYTHON',
    'UV_PYTHON_PREFERENCE',
    'UV_PYTHON_DOWNLOADS',
    'UV_CONFIG_FILE',
    'UV_NO_SYNC',
    'UV_OFFLINE',
    'UV_FROZEN',
    'UV_LINK_MODE',
    'UV_NO_CONFIG',
    'PIP_REQUIRE_VIRTUALENV',
  };

  static const String _importProbeScript =
      'import sys, importlib\n'
      'assert sys.version_info[:2] in ((3, 11), (3, 12)), f"Bad Python {sys.version}"\n'
      'for mod in ("ants", "nibabel", "nilearn", "statsmodels", "matplotlib", "psutil", "ccs_fmri_sidecar"):\n'
      '    importlib.import_module(mod)\n'
      'print(f"{sys.version_info[0]}.{sys.version_info[1]}.{sys.version_info[2]}")\n';

  final String? _appDataRootOverride;

  SidecarSetupPhase _phase = SidecarSetupPhase.unknown;
  String _stageMessage = 'Checking embedded Python 3.12 environment…';
  double? _progress;
  String? _lastError;
  String? _detectedPythonVersion;
  bool _uvReady = false;
  bool _pythonReady = false;
  bool _packagesReady = false;
  bool _dcm2niixReady = false;
  final List<String> _setupLogs = [];
  Future<SidecarReadyResult?>? _inFlightSetup;
  Process? _activeProcess;

  SidecarSetupPhase get phase => _phase;
  String get stageMessage => _stageMessage;
  double? get progress => _progress;
  String? get lastError => _lastError;
  String? get detectedPythonVersion => _detectedPythonVersion;
  bool get uvReady => _uvReady;
  bool get pythonReady => _pythonReady;
  bool get packagesReady => _packagesReady;
  bool get dcm2niixReady => _dcm2niixReady;
  bool get hasActiveProcess => _activeProcess != null;
  List<String> get setupLogs => List.unmodifiable(_setupLogs);

  /// Cleanly terminates the currently running sidecar subprocess tree, if any.
  Future<void> cancelActiveProcess() async {
    final proc = _activeProcess;
    if (proc == null) return;
    _activeProcess = null;
    notifyListeners();
    try {
      if (Platform.isWindows) {
        await Process.run('taskkill', ['/F', '/T', '/PID', '${proc.pid}']);
      } else {
        proc.kill(ProcessSignal.sigterm);
      }
    } catch (_) {
      try {
        proc.kill();
      } catch (_) {}
    }
  }

  static String sep() => Platform.pathSeparator;

  static String joinPath(List<String> parts) {
    final s = Platform.pathSeparator;
    final cleaned = <String>[];
    for (var i = 0; i < parts.length; i++) {
      var part = parts[i];
      if (part.isEmpty) continue;
      if (i > 0) {
        part = part.replaceFirst(RegExp(r'^[/\\]+'), '');
      }
      if (i < parts.length - 1) {
        part = part.replaceFirst(RegExp(r'[/\\]+$'), '');
      }
      if (part.isNotEmpty) cleaned.add(part);
    }
    return cleaned.join(s);
  }

  static Directory? defaultAppSupportBaseDir({Map<String, String>? env}) {
    final e = env ?? Platform.environment;
    if (Platform.isMacOS) {
      final home = e['HOME'];
      if (home == null || home.isEmpty) return null;
      return Directory('$home/Library/Application Support');
    }
    if (Platform.isWindows) {
      final appData = e['LOCALAPPDATA'] ?? e['APPDATA'];
      if (appData == null || appData.isEmpty) return null;
      return Directory(appData);
    }
    final xdg = e['XDG_DATA_HOME'];
    if (xdg != null && xdg.isNotEmpty) return Directory(xdg);
    final home = e['HOME'];
    if (home == null || home.isEmpty) return null;
    return Directory('$home/.local/share');
  }

  String? resolveAppDataRoot() {
    if (_appDataRootOverride != null && _appDataRootOverride.isNotEmpty) {
      return _appDataRootOverride;
    }
    final base = defaultAppSupportBaseDir();
    if (base == null) return null;
    return joinPath([base.path, 'CCS_fMRIStudio']);
  }

  static String venvPythonPath(String venvDir, {bool? isWindows}) {
    final win = isWindows ?? Platform.isWindows;
    if (win) {
      return '$venvDir\\Scripts\\python.exe';
    }
    return '$venvDir/bin/python';
  }

  static String venvScriptsOrBinDir(String venvDir, {bool? isWindows}) {
    final win = isWindows ?? Platform.isWindows;
    return win ? '$venvDir\\Scripts' : '$venvDir/bin';
  }

  static bool isCompatiblePythonVersion(String text) {
    final match = RegExp(r'(\d+)\.(\d+)(?:\.(\d+))?').firstMatch(text.trim());
    if (match == null) return false;
    final major = int.tryParse(match.group(1) ?? '');
    final minor = int.tryParse(match.group(2) ?? '');
    return major == 3 && (minor == 11 || minor == 12);
  }

  static bool isCompatibleUvVersion(String text) {
    final match = RegExp(r'(?:uv\s+)?(\d+)\.(\d+)(?:\.(\d+))?')
        .firstMatch(text.trim());
    if (match == null) return false;
    final major = int.tryParse(match.group(1) ?? '') ?? 0;
    final minor = int.tryParse(match.group(2) ?? '') ?? 0;
    return major > 0 || minor >= 9;
  }

  static bool isEnvStampValid(
    String? jsonContent, {
    required String expectedLockSha256,
    required String expectedVenvDir,
  }) {
    if (jsonContent == null || jsonContent.trim().isEmpty) return false;
    try {
      final parsed = jsonDecode(jsonContent);
      if (parsed is! Map<String, dynamic>) return false;
      final lockHash = parsed['lock_sha256'] as String?;
      final venvPath = parsed['venv_path'] as String?;
      final pyVer = parsed['python_version'] as String?;
      return lockHash == expectedLockSha256 &&
          venvPath == expectedVenvDir &&
          pyVer != null &&
          isCompatiblePythonVersion(pyVer);
    } catch (_) {
      return false;
    }
  }

  /// Builds a clean, deterministic subprocess environment that strips any
  /// conflicting user Python / Conda / virtualenv / `uv` variables while
  /// preserving essential OS variables (and Windows `Path` casing).
  static Map<String, String> buildIsolatedEnv({
    required Map<String, String> baseEnv,
    required String appDataRoot,
    required String venvDir,
    required List<String> extraBinDirs,
    required bool isWindows,
    bool isMacOS = false,
    String? templatesDir,
    String? dcm2niixPath,
  }) {
    final env = <String, String>{};
    String? windowsPathKey;
    String existingPathValue = '';

    for (final entry in baseEnv.entries) {
      final upper = entry.key.toUpperCase();
      if (_conflictingEnvKeysUpper.contains(upper)) {
        continue;
      }
      if (upper == 'PATH') {
        windowsPathKey ??= entry.key;
        if (existingPathValue.isEmpty) {
          existingPathValue = entry.value;
        } else if (entry.value.isNotEmpty) {
          existingPathValue =
              '$existingPathValue${isWindows ? ';' : ':'}${entry.value}';
        }
        continue;
      }
      env[entry.key] = entry.value;
    }

    final pathSep = isWindows ? ';' : ':';
    final pathParts = <String>[
      for (final dir in extraBinDirs)
        if (dir.isNotEmpty) dir,
      venvScriptsOrBinDir(venvDir, isWindows: isWindows),
    ];

    if (!isWindows) {
      final home = baseEnv['HOME'] ?? '';
      if (home.isNotEmpty) {
        pathParts.add('$home/.local/bin');
      }
      if (isMacOS) {
        pathParts.add('/opt/homebrew/bin');
      }
      pathParts.add('/usr/local/bin');
    }
    if (existingPathValue.isNotEmpty) {
      pathParts.add(existingPathValue);
    }

    final pathKey = isWindows ? (windowsPathKey ?? 'Path') : 'PATH';
    env[pathKey] = pathParts.where((p) => p.isNotEmpty).join(pathSep);

    final pyInstallDir = isWindows ? '$appDataRoot\\py' : '$appDataRoot/py';
    final uvCacheDir =
        isWindows ? '$appDataRoot\\uv_cache' : '$appDataRoot/uv_cache';

    env['UV_PYTHON_PREFERENCE'] = 'only-managed';
    env['UV_PYTHON_DOWNLOADS'] = 'automatic';
    env['UV_PYTHON_INSTALL_DIR'] = pyInstallDir;
    env['UV_CACHE_DIR'] = uvCacheDir;
    env['UV_PROJECT_ENVIRONMENT'] = venvDir;
    env['UV_NO_CONFIG'] = '1';
    env['UV_LINK_MODE'] = 'copy';
    env['PYTHONUTF8'] = '1';
    env['PYTHONIOENCODING'] = 'utf-8';
    env['PYTHONNOUSERSITE'] = '1';
    env['MPLBACKEND'] = 'Agg';

    if (templatesDir != null && templatesDir.isNotEmpty) {
      env['CCS_FMRI_TEMPLATES_DIR'] = templatesDir;
    }
    if (dcm2niixPath != null && dcm2niixPath.isNotEmpty) {
      env['CCS_FMRI_DCM2NIIX_BIN'] = dcm2niixPath;
    }

    return env;
  }

  static SidecarToolSpec? uvToolSpecForAbi([Abi? abiOverride]) {
    final abi = abiOverride ?? Abi.current();
    switch (abi) {
      case Abi.windowsX64:
        return const SidecarToolSpec(
          name: 'uv',
          url:
              'https://github.com/astral-sh/uv/releases/download/$uvVersion/uv-x86_64-pc-windows-msvc.zip',
          sha256Hex:
              'b27eb789f281e398a82197477de727fc8faf08605152115686da2c3cba0d25f7',
          archiveExtension: '.zip',
          executableRelativeNames: ['uv.exe'],
        );
      case Abi.windowsArm64:
        return const SidecarToolSpec(
          name: 'uv',
          url:
              'https://github.com/astral-sh/uv/releases/download/$uvVersion/uv-aarch64-pc-windows-msvc.zip',
          sha256Hex:
              'e431c9a4f8d66e872f6640500cbbf1af20418720b78ac01404399ac810ef2e46',
          archiveExtension: '.zip',
          executableRelativeNames: ['uv.exe'],
        );
      case Abi.macosArm64:
        return const SidecarToolSpec(
          name: 'uv',
          url:
              'https://github.com/astral-sh/uv/releases/download/$uvVersion/uv-aarch64-apple-darwin.tar.gz',
          sha256Hex:
              '3993249d8f51deaf34cfce037e57e294e82267ff1f9dc45b7983a17afaf065b4',
          archiveExtension: '.tar.gz',
          executableRelativeNames: ['uv'],
        );
      case Abi.macosX64:
        return const SidecarToolSpec(
          name: 'uv',
          url:
              'https://github.com/astral-sh/uv/releases/download/$uvVersion/uv-x86_64-apple-darwin.tar.gz',
          sha256Hex:
              'd7647571fb17a5107d4d23cc190418039c157fd7361ddb59bc6f8127a49e3eac',
          archiveExtension: '.tar.gz',
          executableRelativeNames: ['uv'],
        );
      case Abi.linuxX64:
        return const SidecarToolSpec(
          name: 'uv',
          url:
              'https://github.com/astral-sh/uv/releases/download/$uvVersion/uv-x86_64-unknown-linux-gnu.tar.gz',
          sha256Hex:
              'aaa402e19d14a6b9a4267fcf4ec35380f804c68923525cea67cd6ee05bb4e930',
          archiveExtension: '.tar.gz',
          executableRelativeNames: ['uv'],
        );
      case Abi.linuxArm64:
        return const SidecarToolSpec(
          name: 'uv',
          url:
              'https://github.com/astral-sh/uv/releases/download/$uvVersion/uv-aarch64-unknown-linux-gnu.tar.gz',
          sha256Hex:
              '9380705294a85e3e634570abddd5b2577900c1873c29b790c7abc56a81dce4bc',
          archiveExtension: '.tar.gz',
          executableRelativeNames: ['uv'],
        );
      default:
        return null;
    }
  }

  static SidecarToolSpec? dcm2niixToolSpecForPlatform() {
    if (Platform.isWindows) {
      return const SidecarToolSpec(
        name: 'dcm2niix',
        url:
            'https://github.com/rordenlab/dcm2niix/releases/download/$dcm2niixVersion/dcm2niix_win.zip',
        sha256Hex:
            '71ab03724075c2bf95841588a12efa64c89aff5cc52a36b04d40ac378e9c31fd',
        archiveExtension: '.zip',
        executableRelativeNames: ['dcm2niix.exe'],
      );
    }
    if (Platform.isMacOS) {
      return const SidecarToolSpec(
        name: 'dcm2niix',
        url:
            'https://github.com/rordenlab/dcm2niix/releases/download/$dcm2niixVersion/dcm2niix_mac.zip',
        sha256Hex:
            'ff8765a5380faa917306c4c10041598a734f298d8fd1dc7cfcf52527bae9c165',
        archiveExtension: '.zip',
        executableRelativeNames: ['dcm2niix'],
      );
    }
    if (Platform.isLinux) {
      return const SidecarToolSpec(
        name: 'dcm2niix',
        url:
            'https://github.com/rordenlab/dcm2niix/releases/download/$dcm2niixVersion/dcm2niix_lnx.zip',
        sha256Hex:
            'decc03fe9c08e696700876bd0e28fbc1dda5be11979905dfa5a5e01063cdf758',
        archiveExtension: '.zip',
        executableRelativeNames: ['dcm2niix'],
      );
    }
    return null;
  }

  void _log(String line, [void Function(String)? externalLog]) {
    if (_setupLogs.length > 500) {
      _setupLogs.removeRange(0, _setupLogs.length - 400);
    }
    _setupLogs.add(line);
    externalLog?.call(line);
    notifyListeners();
  }

  void _setProgress({
    required SidecarSetupPhase phase,
    required String message,
    double? progress,
    String? error,
  }) {
    _phase = phase;
    _stageMessage = message;
    _progress = progress;
    _lastError = error;
    notifyListeners();
  }

  String _managedBinDir(String appDataRoot) => joinPath([appDataRoot, 'bin']);

  String _managedVenvDir(String appDataRoot) => joinPath([appDataRoot, 'venv']);

  String _stampFilePath(String appDataRoot) =>
      joinPath([appDataRoot, '.sidecar_env_stamp.json']);

  String? _resolveTemplatesDir(String sidecarDir) {
    final parentAssets = joinPath([
      Directory(sidecarDir).parent.path,
      'assets',
      'templates',
    ]);
    if (Directory(parentAssets).existsSync()) return parentAssets;
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final candidates = <String>[
      joinPath([exeDir, 'assets', 'templates']),
      if (Platform.isMacOS)
        joinPath([exeDir, '..', 'Resources', 'assets', 'templates']),
    ];
    for (final c in candidates) {
      if (Directory(c).existsSync()) return c;
    }
    return null;
  }

  List<String> _extraBinDirs(String appDataRoot) {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    return [
      joinPath([exeDir, 'bin']),
      _managedBinDir(appDataRoot),
    ];
  }

  Future<String?> _findOnSystemPath(String commandName) async {
    try {
      final locator = Platform.isWindows ? 'where.exe' : 'which';
      final res = await Process.run(locator, [commandName]);
      if (res.exitCode != 0) return null;
      final lines = res.stdout
          .toString()
          .split(RegExp(r'\r?\n'))
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty);
      for (final line in lines) {
        if (File(line).existsSync()) return line;
      }
    } catch (_) {
      // Ignore lookup failures and fall back to explicit paths.
    }
    return null;
  }

  Future<String?> _findExistingUv(String appDataRoot) async {
    final exeName = Platform.isWindows ? 'uv.exe' : 'uv';
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final home = Platform.environment['HOME'] ??
        Platform.environment['USERPROFILE'] ??
        '';
    final candidates = <String>[
      joinPath([exeDir, 'bin', exeName]),
      joinPath([exeDir, exeName]),
      joinPath([_managedBinDir(appDataRoot), exeName]),
      if (home.isNotEmpty && !Platform.isWindows) '$home/.local/bin/uv',
      if (home.isNotEmpty && !Platform.isWindows) '$home/.cargo/bin/uv',
      if (home.isNotEmpty && Platform.isWindows)
        '$home\\.local\\bin\\uv.exe',
      if (Platform.isMacOS) '/opt/homebrew/bin/uv',
      if (!Platform.isWindows) '/usr/local/bin/uv',
    ];
    final pathMatch = await _findOnSystemPath(exeName);
    if (pathMatch != null) candidates.add(pathMatch);

    final seen = <String>{};
    for (final candidate in candidates) {
      if (!seen.add(candidate)) continue;
      if (!File(candidate).existsSync()) continue;
      try {
        final ver = await Process.run(candidate, ['--version']);
        if (ver.exitCode == 0 &&
            isCompatibleUvVersion(ver.stdout.toString())) {
          return candidate;
        }
      } catch (_) {
        // Try next candidate.
      }
    }
    return null;
  }

  Future<String?> _findExistingDcm2niix(String appDataRoot) async {
    final exeName = Platform.isWindows ? 'dcm2niix.exe' : 'dcm2niix';
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final candidates = <String>[
      joinPath([exeDir, 'bin', exeName]),
      joinPath([exeDir, exeName]),
      joinPath([_managedBinDir(appDataRoot), exeName]),
      if (Platform.isMacOS) '/opt/homebrew/bin/dcm2niix',
      if (!Platform.isWindows) '/usr/local/bin/dcm2niix',
      if (!Platform.isWindows) '/usr/bin/dcm2niix',
    ];
    final pathMatch = await _findOnSystemPath(exeName);
    if (pathMatch != null) candidates.add(pathMatch);

    for (final candidate in candidates) {
      if (File(candidate).existsSync()) {
        return candidate;
      }
    }
    return null;
  }

  Future<String?> _probePythonVenv({
    required String pythonExe,
    required String sidecarDir,
    required Map<String, String> env,
  }) async {
    if (!File(pythonExe).existsSync()) return null;
    try {
      final res = await Process.run(
        pythonExe,
        ['-c', _importProbeScript],
        workingDirectory: sidecarDir,
        environment: env,
        includeParentEnvironment: false,
      ).timeout(const Duration(seconds: 120));
      if (res.exitCode != 0) return null;
      final out = res.stdout.toString().trim();
      final lastLine = out.isEmpty
          ? ''
          : out.split(RegExp(r'\r?\n')).last.trim();
      return isCompatiblePythonVersion(lastLine) ? lastLine : null;
    } catch (_) {
      return null;
    }
  }

  Future<String> _computeLockSha256(String sidecarDir) async {
    final lockFile = File(joinPath([sidecarDir, 'uv.lock']));
    final pyprojFile = File(joinPath([sidecarDir, 'pyproject.toml']));
    final builder = BytesBuilder(copy: false);
    if (lockFile.existsSync()) {
      builder.add(await lockFile.readAsBytes());
    }
    if (pyprojFile.existsSync()) {
      builder.add(await pyprojFile.readAsBytes());
    }
    return sha256.convert(builder.takeBytes()).toString();
  }

  Future<(String venvDir, String pythonExe, String? version)?>
      _findReadyEnvironment({
    required String sidecarDir,
    required String appDataRoot,
    String? dcm2niixExe,
  }) async {
    final templatesDir = _resolveTemplatesDir(sidecarDir);
    final extraBins = _extraBinDirs(appDataRoot);

    // 1. Check managed app-data venv first.
    final managedVenv = _managedVenvDir(appDataRoot);
    final managedPy = venvPythonPath(managedVenv);
    final stampFile = File(_stampFilePath(appDataRoot));
    final lockHash = await _computeLockSha256(sidecarDir);
    if (File(managedPy).existsSync()) {
      final stampOk = stampFile.existsSync() &&
          isEnvStampValid(
            stampFile.readAsStringSync(),
            expectedLockSha256: lockHash,
            expectedVenvDir: managedVenv,
          );
      if (stampOk) {
        final env = buildIsolatedEnv(
          baseEnv: Platform.environment,
          appDataRoot: appDataRoot,
          venvDir: managedVenv,
          extraBinDirs: extraBins,
          isWindows: Platform.isWindows,
          isMacOS: Platform.isMacOS,
          templatesDir: templatesDir,
          dcm2niixPath: dcm2niixExe,
        );
        final ver = await _probePythonVenv(
          pythonExe: managedPy,
          sidecarDir: sidecarDir,
          env: env,
        );
        if (ver != null) {
          return (managedVenv, managedPy, ver);
        }
      }
    }

    // 2. Check existing local development `.venv` inside python_sidecar/.
    final localVenv = joinPath([sidecarDir, '.venv']);
    final localPy = venvPythonPath(localVenv);
    if (File(localPy).existsSync()) {
      final env = buildIsolatedEnv(
        baseEnv: Platform.environment,
        appDataRoot: appDataRoot,
        venvDir: localVenv,
        extraBinDirs: extraBins,
        isWindows: Platform.isWindows,
        isMacOS: Platform.isMacOS,
        templatesDir: templatesDir,
        dcm2niixPath: dcm2niixExe,
      );
      final ver = await _probePythonVenv(
        pythonExe: localPy,
        sidecarDir: sidecarDir,
        env: env,
      );
      if (ver != null) {
        return (localVenv, localPy, ver);
      }
    }

    return null;
  }

  /// Non-destructive offline check of whether the Python 3.12 sidecar
  /// environment and helper tools are already provisioned and healthy.
  Future<void> checkStatus({
    required Future<String?> Function() ensureProjectDir,
  }) async {
    if (_phase == SidecarSetupPhase.settingUp) return;
    _setProgress(
      phase: SidecarSetupPhase.checking,
      message: 'Checking embedded Python 3.12 sidecar environment…',
    );
    try {
      final sidecarDir = await ensureProjectDir();
      final appDataRoot = resolveAppDataRoot();
      if (sidecarDir == null || appDataRoot == null) {
        _uvReady = false;
        _pythonReady = false;
        _packagesReady = false;
        _dcm2niixReady = false;
        _setProgress(
          phase: SidecarSetupPhase.needsSetup,
          message: 'Sidecar directory is not initialized yet.',
        );
        return;
      }

      final uvBin = await _findExistingUv(appDataRoot);
      final dcmBin = await _findExistingDcm2niix(appDataRoot);
      _uvReady = uvBin != null;
      _dcm2niixReady = dcmBin != null;

      final ready = await _findReadyEnvironment(
        sidecarDir: sidecarDir,
        appDataRoot: appDataRoot,
        dcm2niixExe: dcmBin,
      );
      if (ready != null) {
        _pythonReady = true;
        _packagesReady = true;
        _detectedPythonVersion = ready.$3;
        _setProgress(
          phase: SidecarSetupPhase.ready,
          message:
              'Isolated Python ${_detectedPythonVersion ?? requiredPythonVersion} environment is ready.',
          progress: 1.0,
        );
      } else {
        _pythonReady = false;
        _packagesReady = false;
        _detectedPythonVersion = null;
        _setProgress(
          phase: SidecarSetupPhase.needsSetup,
          message:
              'One-time automatic setup needed to install isolated Python 3.12 and scientific packages.',
        );
      }
    } catch (e) {
      _setProgress(
        phase: SidecarSetupPhase.error,
        message: 'Sidecar environment check failed.',
        error: e.toString(),
      );
    }
  }

  /// Ensures a healthy, isolated Python 3.12 environment is provisioned and
  /// ready to run sidecar modules. Automatically downloads `uv`, isolated
  /// Python 3.12, locked dependencies, and (when needed) `dcm2niix`.
  Future<SidecarReadyResult?> ensureReady({
    required Future<String?> Function() ensureProjectDir,
    bool forceReinstall = false,
    bool requireDcm2niix = false,
    void Function(String line)? onLog,
  }) {
    if (!forceReinstall && _inFlightSetup != null) {
      return _inFlightSetup!;
    }
    final future = _ensureReadyInternal(
      ensureProjectDir: ensureProjectDir,
      forceReinstall: forceReinstall,
      requireDcm2niix: requireDcm2niix,
      onLog: onLog,
    );
    _inFlightSetup = future;
    future.whenComplete(() {
      if (identical(_inFlightSetup, future)) {
        _inFlightSetup = null;
      }
    });
    return future;
  }

  Future<SidecarReadyResult?> _ensureReadyInternal({
    required Future<String?> Function() ensureProjectDir,
    required bool forceReinstall,
    required bool requireDcm2niix,
    void Function(String line)? onLog,
  }) async {
    _setupLogs.clear();
    _setProgress(
      phase: SidecarSetupPhase.settingUp,
      message: forceReinstall
          ? 'Preparing clean Python 3.12 environment…'
          : 'Checking existing Python 3.12 environment…',
      progress: 0.02,
      error: null,
    );
    try {
      final sidecarDir = await ensureProjectDir();
      if (sidecarDir == null) {
        const msg =
            'Could not locate or extract python_sidecar/. Check bundled application assets.';
        _setProgress(
          phase: SidecarSetupPhase.error,
          message: msg,
          error: msg,
        );
        _log('Error: $msg', onLog);
        return null;
      }
      final appDataRoot = resolveAppDataRoot();
      if (appDataRoot == null) {
        const msg =
            'Could not determine a writable Application Support / AppData directory.';
        _setProgress(
          phase: SidecarSetupPhase.error,
          message: msg,
          error: msg,
        );
        _log('Error: $msg', onLog);
        return null;
      }
      Directory(appDataRoot).createSync(recursive: true);

      var uvBin = await _findExistingUv(appDataRoot);
      var dcmBin = await _findExistingDcm2niix(appDataRoot);
      _uvReady = uvBin != null;
      _dcm2niixReady = dcmBin != null;

      // Fast path when already provisioned and not forcing reinstall.
      if (!forceReinstall) {
        final existing = await _findReadyEnvironment(
          sidecarDir: sidecarDir,
          appDataRoot: appDataRoot,
          dcm2niixExe: dcmBin,
        );
        if (existing != null) {
          if (requireDcm2niix && dcmBin == null) {
            _setProgress(
              phase: SidecarSetupPhase.settingUp,
              message: 'Downloading DICOM converter (dcm2niix)…',
              progress: 0.85,
            );
            dcmBin = await _downloadAndInstallTool(
              spec: dcm2niixToolSpecForPlatform(),
              appDataRoot: appDataRoot,
              onLog: onLog,
            );
            _dcm2niixReady = dcmBin != null;
          }
          _pythonReady = true;
          _packagesReady = true;
          _detectedPythonVersion = existing.$3;
          final env = buildIsolatedEnv(
            baseEnv: Platform.environment,
            appDataRoot: appDataRoot,
            venvDir: existing.$1,
            extraBinDirs: _extraBinDirs(appDataRoot),
            isWindows: Platform.isWindows,
            isMacOS: Platform.isMacOS,
            templatesDir: _resolveTemplatesDir(sidecarDir),
            dcm2niixPath: dcmBin,
          );
          _setProgress(
            phase: SidecarSetupPhase.ready,
            message:
                'Isolated Python ${_detectedPythonVersion ?? requiredPythonVersion} environment is ready.',
            progress: 1.0,
          );
          return SidecarReadyResult(
            sidecarDir: sidecarDir,
            pythonExe: existing.$2,
            venvDir: existing.$1,
            env: env,
            uvExe: uvBin,
            dcm2niixExe: dcmBin,
          );
        }
      }

      // Full self-contained setup / repair path.
      _pythonReady = false;
      _packagesReady = false;
      _detectedPythonVersion = null;
      _setProgress(
        phase: SidecarSetupPhase.settingUp,
        message: 'Preparing isolated Python 3.12 sidecar environment…',
        progress: 0.05,
      );
      _log('[setup] Initializing standalone Python $requiredPythonVersion sidecar in $appDataRoot', onLog);

      if (uvBin == null || forceReinstall) {
        _setProgress(
          phase: SidecarSetupPhase.settingUp,
          message: 'Downloading standalone uv package manager ($uvVersion)…',
          progress: 0.12,
        );
        uvBin = await _downloadAndInstallTool(
          spec: uvToolSpecForAbi(),
          appDataRoot: appDataRoot,
          onLog: onLog,
        );
        if (uvBin == null) {
          throw StateError('Unable to provision uv executable for this platform.');
        }
      }
      _uvReady = true;

      final managedVenv = _managedVenvDir(appDataRoot);
      final setupEnv = buildIsolatedEnv(
        baseEnv: Platform.environment,
        appDataRoot: appDataRoot,
        venvDir: managedVenv,
        extraBinDirs: _extraBinDirs(appDataRoot),
        isWindows: Platform.isWindows,
        isMacOS: Platform.isMacOS,
        templatesDir: _resolveTemplatesDir(sidecarDir),
        dcm2niixPath: dcmBin,
      );

      // Step 2: Install isolated Python 3.12 (never touches system Python/registry).
      _setProgress(
        phase: SidecarSetupPhase.settingUp,
        message: 'Installing isolated Python $requiredPythonVersion runtime…',
        progress: 0.30,
      );
      final pyInstallDir =
          Platform.isWindows ? '$appDataRoot\\py' : '$appDataRoot/py';
      final pyInstallCode = await _streamCommand(
        executable: uvBin,
        arguments: [
          'python',
          'install',
          requiredPythonVersion,
          '--install-dir',
          pyInstallDir,
          '--no-bin',
          '--no-registry',
          '--no-config',
        ],
        workingDirectory: sidecarDir,
        environment: setupEnv,
        onLog: (line) => _log(line, onLog),
      );
      if (pyInstallCode != 0) {
        throw ProcessException(
          uvBin,
          ['python', 'install', requiredPythonVersion],
          'Isolated Python $requiredPythonVersion installation failed (exit $pyInstallCode).',
          pyInstallCode,
        );
      }
      _pythonReady = true;

      // Step 3: Remove any stale or mismatched virtualenv before syncing cleanly.
      final venvDirObj = Directory(managedVenv);
      if (venvDirObj.existsSync()) {
        _log('[setup] Cleaning previous/mismatched virtual environment at $managedVenv', onLog);
        try {
          venvDirObj.deleteSync(recursive: true);
        } catch (e) {
          _log('[setup] Warning while cleaning old venv: $e', onLog);
        }
      }

      _setProgress(
        phase: SidecarSetupPhase.settingUp,
        message:
            'Installing scientific neuroimaging libraries (ANTsPy, Nilearn, Nibabel)…',
        progress: 0.55,
      );
      final syncCode = await _streamCommand(
        executable: uvBin,
        arguments: [
          'sync',
          '--directory',
          sidecarDir,
          '--frozen',
          '--python',
          requiredPythonVersion,
          '--no-dev',
          '--no-config',
        ],
        workingDirectory: sidecarDir,
        environment: setupEnv,
        onLog: (line) => _log(line, onLog),
      );
      if (syncCode != 0) {
        throw ProcessException(
          uvBin,
          ['sync', '--frozen'],
          'Failed to install Python sidecar dependencies (exit $syncCode).',
          syncCode,
        );
      }

      // Step 4: Provision dcm2niix automatically if not already present.
      if (dcmBin == null) {
        _setProgress(
          phase: SidecarSetupPhase.settingUp,
          message: 'Downloading DICOM converter (dcm2niix)…',
          progress: 0.85,
        );
        dcmBin = await _downloadAndInstallTool(
          spec: dcm2niixToolSpecForPlatform(),
          appDataRoot: appDataRoot,
          onLog: onLog,
        );
      }
      _dcm2niixReady = dcmBin != null;
      if (requireDcm2niix && dcmBin == null) {
        throw StateError('Failed to provision dcm2niix executable.');
      }

      final finalEnv = buildIsolatedEnv(
        baseEnv: Platform.environment,
        appDataRoot: appDataRoot,
        venvDir: managedVenv,
        extraBinDirs: _extraBinDirs(appDataRoot),
        isWindows: Platform.isWindows,
        isMacOS: Platform.isMacOS,
        templatesDir: _resolveTemplatesDir(sidecarDir),
        dcm2niixPath: dcmBin,
      );

      _setProgress(
        phase: SidecarSetupPhase.settingUp,
        message: 'Verifying Python $requiredPythonVersion & scientific imports…',
        progress: 0.94,
      );
      final pyExe = venvPythonPath(managedVenv);
      final verifiedVersion = await _probePythonVenv(
        pythonExe: pyExe,
        sidecarDir: sidecarDir,
        env: finalEnv,
      );
      if (verifiedVersion == null) {
        throw StateError(
          'Python environment verification failed after sync. Check setup logs for details.',
        );
      }

      _packagesReady = true;
      _detectedPythonVersion = verifiedVersion;

      final lockHash = await _computeLockSha256(sidecarDir);
      final stampFile = File(_stampFilePath(appDataRoot));
      stampFile.writeAsStringSync(
        jsonEncode({
          'lock_sha256': lockHash,
          'python_version': verifiedVersion,
          'venv_path': managedVenv,
          'uv_version': uvVersion,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        }),
        flush: true,
      );

      _log('[setup] Standalone Python $verifiedVersion sidecar is ready.', onLog);
      _setProgress(
        phase: SidecarSetupPhase.ready,
        message: 'Isolated Python $verifiedVersion environment is ready.',
        progress: 1.0,
      );

      return SidecarReadyResult(
        sidecarDir: sidecarDir,
        pythonExe: pyExe,
        venvDir: managedVenv,
        env: finalEnv,
        uvExe: uvBin,
        dcm2niixExe: dcmBin,
      );
    } catch (e) {
      final friendly = _formatFriendlyError(e);
      _log('Setup error: $friendly', onLog);
      _setProgress(
        phase: SidecarSetupPhase.error,
        message: 'Automatic Python setup failed.',
        error: friendly,
      );
      return null;
    }
  }

  /// Ensures the sidecar environment is ready, then launches `python -u -m <module> ...`
  /// with an isolated environment and streams stdout/stderr lines to [onLog].
  Future<int> runModule({
    required Future<String?> Function() ensureProjectDir,
    required String module,
    required List<String> args,
    required void Function(String line) onLog,
  }) async {
    final ready = await ensureReady(
      ensureProjectDir: ensureProjectDir,
      requireDcm2niix: module.contains('dicom_convert'),
      onLog: onLog,
    );
    if (ready == null) {
      if (_lastError != null && _lastError!.isNotEmpty) {
        onLog('Error: $_lastError');
      }
      return -1;
    }

    try {
      return await _streamCommand(
        executable: ready.pythonExe,
        arguments: ['-u', '-m', module, ...args],
        workingDirectory: ready.sidecarDir,
        environment: ready.env,
        onLog: onLog,
      );
    } on ProcessException catch (e) {
      onLog('Error launching Python sidecar: ${e.message}');
      return -1;
    }
  }

  Future<int> _streamCommand({
    required String executable,
    required List<String> arguments,
    required String workingDirectory,
    required Map<String, String> environment,
    required void Function(String line) onLog,
  }) async {
    final proc = await Process.start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
      includeParentEnvironment: false,
    );
    _activeProcess = proc;
    notifyListeners();

    try {
      const utf8Decoder = Utf8Decoder(allowMalformed: true);
      final outDone = proc.stdout
          .transform(utf8Decoder)
          .transform(const LineSplitter())
          .listen(onLog)
          .asFuture<void>();
      final errDone = proc.stderr
          .transform(utf8Decoder)
          .transform(const LineSplitter())
          .listen(onLog)
          .asFuture<void>();

      final code = await proc.exitCode;
      await Future.wait([outDone, errDone]);
      return code;
    } finally {
      if (identical(_activeProcess, proc)) {
        _activeProcess = null;
        notifyListeners();
      }
    }
  }

  Future<String?> _downloadAndInstallTool({
    required SidecarToolSpec? spec,
    required String appDataRoot,
    void Function(String line)? onLog,
  }) async {
    if (spec == null) {
      throw UnsupportedError(
        'No prebuilt ${Platform.operatingSystem} binary specification is available.',
      );
    }
    final binDir = Directory(_managedBinDir(appDataRoot));
    binDir.createSync(recursive: true);

    final staging = await Directory.systemTemp.createTemp('ccs_tool_${spec.name}_');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 25);
    try {
      final archivePath = joinPath([staging.path, '${spec.name}${spec.archiveExtension}']);
      final archiveFile = File(archivePath);

      _log('[setup] Downloading ${spec.name} from ${spec.url}', onLog);
      final req = await client.getUrl(Uri.parse(spec.url));
      req.headers.set(HttpHeaders.userAgentHeader, 'CCS-fMRIStudio-SidecarSetup');
      final resp = await req.close();
      if (resp.statusCode != HttpStatus.ok) {
        await resp.drain<void>();
        throw HttpException(
          'Failed to download ${spec.name} (HTTP ${resp.statusCode}).',
          uri: Uri.parse(spec.url),
        );
      }

      final sink = archiveFile.openWrite();
      try {
        await resp.forEach(sink.add);
      } finally {
        await sink.flush();
        await sink.close();
      }

      final actualHash = (await sha256.bind(archiveFile.openRead()).first)
          .toString()
          .toLowerCase();
      if (actualHash != spec.sha256Hex.toLowerCase()) {
        throw FormatException(
          'Checksum mismatch for ${spec.name}: expected ${spec.sha256Hex}, got $actualHash',
        );
      }
      _log('[setup] Verified SHA-256 for ${spec.name}', onLog);

      final extractDir = Directory(joinPath([staging.path, 'extracted']));
      extractDir.createSync(recursive: true);
      await _extractArchive(
        archivePath: archivePath,
        destDir: extractDir.path,
        extension: spec.archiveExtension,
      );

      File? located;
      for (final entity in extractDir.listSync(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final base = entity.uri.pathSegments.isNotEmpty
            ? entity.uri.pathSegments.last
            : entity.path.split(RegExp(r'[/\\]')).last;
        if (spec.executableRelativeNames.contains(base)) {
          located = entity;
          break;
        }
      }
      if (located == null) {
        throw FileSystemException(
          'Downloaded archive for ${spec.name} did not contain ${spec.executableRelativeNames.join(' or ')}.',
          extractDir.path,
        );
      }

      final targetName = spec.executableRelativeNames.first;
      final destPath = joinPath([binDir.path, targetName]);
      final destFile = File(destPath);
      if (destFile.existsSync()) {
        destFile.deleteSync();
      }
      await located.copy(destPath);

      if (!Platform.isWindows) {
        await Process.run('chmod', ['+x', destPath]);
      }
      _log('[setup] Installed ${spec.name} to $destPath', onLog);
      return destPath;
    } finally {
      client.close(force: true);
      try {
        if (staging.existsSync()) {
          staging.deleteSync(recursive: true);
        }
      } catch (_) {}
    }
  }

  Future<void> _extractArchive({
    required String archivePath,
    required String destDir,
    required String extension,
  }) async {
    if (Platform.isWindows) {
      // Built-in bsdtar on Windows 10/11 handles .zip and .tar.gz natively;
      // fall back to PowerShell Expand-Archive for .zip if needed.
      final tarRes = await Process.run('tar', ['-xf', archivePath, '-C', destDir]);
      if (tarRes.exitCode == 0) return;

      if (extension == '.zip') {
        final psRes = await Process.run(
          'powershell',
          [
            '-NoProfile',
            '-NonInteractive',
            '-Command',
            r'Expand-Archive -LiteralPath $env:CCS_EXTRACT_SRC -DestinationPath $env:CCS_EXTRACT_DST -Force',
          ],
          environment: {
            ...Platform.environment,
            'CCS_EXTRACT_SRC': archivePath,
            'CCS_EXTRACT_DST': destDir,
          },
        );
        if (psRes.exitCode == 0) return;
        throw ProcessException(
          'powershell',
          ['Expand-Archive'],
          '${tarRes.stderr}\n${psRes.stderr}',
          psRes.exitCode,
        );
      }
      throw ProcessException(
        'tar',
        ['-xf', archivePath],
        tarRes.stderr.toString(),
        tarRes.exitCode,
      );
    }

    if (extension == '.tar.gz') {
      final res = await Process.run('tar', ['-xzf', archivePath, '-C', destDir]);
      if (res.exitCode != 0) {
        throw ProcessException(
          'tar',
          ['-xzf', archivePath],
          res.stderr.toString(),
          res.exitCode,
        );
      }
      return;
    }

    if (Platform.isMacOS && extension == '.zip') {
      final res = await Process.run('ditto', ['-x', '-k', archivePath, destDir]);
      if (res.exitCode == 0) return;
    }

    final res = await Process.run('unzip', ['-q', '-o', archivePath, '-d', destDir]);
    if (res.exitCode != 0) {
      throw ProcessException(
        'unzip',
        [archivePath],
        res.stderr.toString(),
        res.exitCode,
      );
    }
  }

  static String _formatFriendlyError(Object error) {
    if (error is SocketException || error is HttpException) {
      return 'Internet connection is required once for automatic first-time setup '
          'of the isolated Python 3.12 environment and neuroimaging packages. '
          'Details: $error';
    }
    return error.toString();
  }
}
