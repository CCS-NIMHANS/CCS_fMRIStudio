import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ccs_fmri_studio/src/session_state.dart';
import 'package:ccs_fmri_studio/src/sidecar_manager.dart';
import 'package:ccs_fmri_studio/widgets/sidecar_setup_dialog.dart';

void main() {
  test('buildIsolatedEnv strips conflicting Python/Conda/uv vars and preserves Windows Path casing', () {
    final baseEnv = <String, String>{
      'SystemRoot': r'C:\Windows',
      'Path': r'C:\Windows\System32;C:\Users\clinician\AppData\Local\Programs\Python\Python314',
      'VIRTUAL_ENV': r'C:\other_venv',
      'CONDA_PREFIX': r'C:\miniconda3',
      'CONDA_DEFAULT_ENV': 'base',
      'PYTHONPATH': r'C:\stale_libs',
      'PYTHONHOME': r'C:\Python310',
      'PYTHONUSERBASE': r'C:\Users\clinician\AppData\Roaming\Python',
      'UV_PYTHON': '3.14',
      'UV_PYTHON_PREFERENCE': 'only-system',
      'UV_NO_MANAGED_PYTHON': '1',
      'UV_PROJECT_ENVIRONMENT': r'C:\wrong_venv',
      'PIP_REQUIRE_VIRTUALENV': 'true',
    };

    final isolated = SidecarManager.buildIsolatedEnv(
      baseEnv: baseEnv,
      appDataRoot: r'C:\Users\clinician\AppData\Local\CCS_fMRIStudio',
      venvDir: r'C:\Users\clinician\AppData\Local\CCS_fMRIStudio\venv',
      extraBinDirs: [r'C:\Users\clinician\AppData\Local\CCS_fMRIStudio\bin'],
      isWindows: true,
      templatesDir: r'C:\Users\clinician\AppData\Local\CCS_fMRIStudio\assets\templates',
      dcm2niixPath: r'C:\Users\clinician\AppData\Local\CCS_fMRIStudio\bin\dcm2niix.exe',
    );

    expect(isolated['SystemRoot'], r'C:\Windows');
    expect(isolated.containsKey('VIRTUAL_ENV'), isFalse);
    expect(isolated.containsKey('CONDA_PREFIX'), isFalse);
    expect(isolated.containsKey('CONDA_DEFAULT_ENV'), isFalse);
    expect(isolated.containsKey('PYTHONPATH'), isFalse);
    expect(isolated.containsKey('PYTHONHOME'), isFalse);
    expect(isolated.containsKey('PYTHONUSERBASE'), isFalse);
    expect(isolated.containsKey('UV_PYTHON'), isFalse);
    expect(isolated.containsKey('UV_NO_MANAGED_PYTHON'), isFalse);
    expect(isolated.containsKey('PIP_REQUIRE_VIRTUALENV'), isFalse);

    // Must preserve single 'Path' key on Windows without duplicating 'PATH'.
    expect(isolated.containsKey('Path'), isTrue);
    expect(isolated.containsKey('PATH'), isFalse);
    expect(
      isolated['Path'],
      startsWith(
        r'C:\Users\clinician\AppData\Local\CCS_fMRIStudio\bin;'
        r'C:\Users\clinician\AppData\Local\CCS_fMRIStudio\venv\Scripts;'
        r'C:\Windows\System32',
      ),
    );

    expect(isolated['UV_PYTHON_PREFERENCE'], 'only-managed');
    expect(isolated['UV_PYTHON_DOWNLOADS'], 'automatic');
    expect(
      isolated['UV_PYTHON_INSTALL_DIR'],
      r'C:\Users\clinician\AppData\Local\CCS_fMRIStudio\py',
    );
    expect(
      isolated['UV_CACHE_DIR'],
      r'C:\Users\clinician\AppData\Local\CCS_fMRIStudio\uv_cache',
    );
    expect(
      isolated['UV_PROJECT_ENVIRONMENT'],
      r'C:\Users\clinician\AppData\Local\CCS_fMRIStudio\venv',
    );
    expect(isolated['UV_NO_CONFIG'], '1');
    expect(isolated['UV_LINK_MODE'], 'copy');
    expect(isolated['PYTHONUTF8'], '1');
    expect(isolated['PYTHONIOENCODING'], 'utf-8');
    expect(isolated['PYTHONNOUSERSITE'], '1');
    expect(isolated['MPLBACKEND'], 'Agg');
    expect(
      isolated['CCS_FMRI_TEMPLATES_DIR'],
      r'C:\Users\clinician\AppData\Local\CCS_fMRIStudio\assets\templates',
    );
    expect(
      isolated['CCS_FMRI_DCM2NIIX_BIN'],
      r'C:\Users\clinician\AppData\Local\CCS_fMRIStudio\bin\dcm2niix.exe',
    );
  });

  test('buildIsolatedEnv handles POSIX PATH and strips conflicting vars', () {
    final isolated = SidecarManager.buildIsolatedEnv(
      baseEnv: {
        'HOME': '/Users/researcher',
        'PATH': '/usr/bin:/bin',
        'VIRTUAL_ENV': '/tmp/old_venv',
        'PYTHONPATH': '/tmp/bad',
      },
      appDataRoot: '/Users/researcher/Library/Application Support/CCS_fMRIStudio',
      venvDir: '/Users/researcher/Library/Application Support/CCS_fMRIStudio/venv',
      extraBinDirs: ['/Users/researcher/Library/Application Support/CCS_fMRIStudio/bin'],
      isWindows: false,
      isMacOS: true,
    );

    expect(isolated.containsKey('VIRTUAL_ENV'), isFalse);
    expect(isolated.containsKey('PYTHONPATH'), isFalse);
    expect(
      isolated['PATH'],
      '/Users/researcher/Library/Application Support/CCS_fMRIStudio/bin:'
      '/Users/researcher/Library/Application Support/CCS_fMRIStudio/venv/bin:'
      '/Users/researcher/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin',
    );
  });

  test('isCompatiblePythonVersion, isCompatibleUvVersion, venvPythonPath, and isEnvStampValid', () {
    expect(SidecarManager.isCompatiblePythonVersion('3.12.9'), isTrue);
    expect(SidecarManager.isCompatiblePythonVersion('3.11.10'), isTrue);
    expect(SidecarManager.isCompatiblePythonVersion('3.12'), isTrue);
    expect(SidecarManager.isCompatiblePythonVersion('3.10.14'), isFalse);
    expect(SidecarManager.isCompatiblePythonVersion('3.13.1'), isFalse);
    expect(SidecarManager.isCompatiblePythonVersion('3.14.0'), isFalse);

    expect(SidecarManager.isCompatibleUvVersion('uv 0.10.6 (a91bcf268 2026-02-24)'), isTrue);
    expect(SidecarManager.isCompatibleUvVersion('uv 0.9.0'), isTrue);
    expect(SidecarManager.isCompatibleUvVersion('uv 0.5.1'), isFalse);

    expect(
      SidecarManager.venvPythonPath(r'C:\App\venv', isWindows: true),
      r'C:\App\venv\Scripts\python.exe',
    );
    expect(
      SidecarManager.venvPythonPath('/tmp/venv', isWindows: false),
      '/tmp/venv/bin/python',
    );

    final validStamp = jsonEncode({
      'lock_sha256': 'abc123',
      'venv_path': r'C:\App\venv',
      'python_version': '3.12.9',
    });
    expect(
      SidecarManager.isEnvStampValid(
        validStamp,
        expectedLockSha256: 'abc123',
        expectedVenvDir: r'C:\App\venv',
      ),
      isTrue,
    );
    expect(
      SidecarManager.isEnvStampValid(
        validStamp,
        expectedLockSha256: 'different_hash',
        expectedVenvDir: r'C:\App\venv',
      ),
      isFalse,
    );
    expect(
      SidecarManager.isEnvStampValid(
        jsonEncode({
          'lock_sha256': 'abc123',
          'venv_path': r'C:\App\venv',
          'python_version': '3.13.0',
        }),
        expectedLockSha256: 'abc123',
        expectedVenvDir: r'C:\App\venv',
      ),
      isFalse,
    );
  });

  testWidgets('SidecarSetupDialog renders checklist and automatic setup button', (
    WidgetTester tester,
  ) async {
    final session = FmriSessionState();
    addTearDown(session.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: SidecarSetupDialog(session: session),
        ),
      ),
    );

    expect(find.text('Embedded Python 3.12 Environment'), findsOneWidget);
    expect(find.textContaining('Isolated uv package manager'), findsOneWidget);
    expect(find.textContaining('Isolated Python 3.12 runtime'), findsOneWidget);
    expect(find.textContaining('Scientific packages (ANTsPy, Nilearn, Nibabel, Statsmodels)'), findsOneWidget);
    expect(find.text('DICOM converter (dcm2niix)'), findsOneWidget);
    expect(find.text('Set Up Automatically'), findsOneWidget);
  });

  test('hasActiveProcess is false when idle and cancelActiveProcess is a safe no-op', () async {
    final mgr = SidecarManager();
    addTearDown(mgr.dispose);
    expect(mgr.hasActiveProcess, isFalse);
    await mgr.cancelActiveProcess();
    expect(mgr.hasActiveProcess, isFalse);
  });
}
