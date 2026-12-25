import 'package:flutter/material.dart';

import 'package:ccs_fmri_studio/src/session_state.dart';
import 'package:ccs_fmri_studio/src/sidecar_manager.dart';

class SidecarSetupDialog extends StatelessWidget {
  const SidecarSetupDialog({super.key, required this.session});

  final FmriSessionState session;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: session.sidecarManager,
      builder: (context, _) {
        final mgr = session.sidecarManager;
        final isBusy = mgr.phase == SidecarSetupPhase.settingUp ||
            mgr.phase == SidecarSetupPhase.checking;

        return AlertDialog(
          backgroundColor: const Color(0xFF1E293B),
          title: Row(
            children: [
              Icon(
                _headerIcon(mgr.phase),
                color: _headerColor(mgr.phase),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  'Embedded Python 3.12 Environment',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          content: SizedBox(
            width: 620,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'CCS fMRI Studio automatically manages its own isolated Python 3.12 runtime, '
                    'ANTsPy/Nilearn libraries, and DICOM converter inside your AppData / Application Support folder. '
                    'It never modifies or depends on your system Python or Conda installation.',
                    style: TextStyle(fontSize: 12.5, color: Color(0xFFCBD5E1), height: 1.4),
                  ),
                  const SizedBox(height: 14),
                  _buildChecklistRow(
                    label: 'Isolated uv package manager (${SidecarManager.uvVersion})',
                    ready: mgr.uvReady,
                    active: mgr.phase == SidecarSetupPhase.settingUp && !mgr.uvReady,
                  ),
                  _buildChecklistRow(
                    label: mgr.detectedPythonVersion != null
                        ? 'Isolated Python ${mgr.detectedPythonVersion} runtime'
                        : 'Isolated Python ${SidecarManager.requiredPythonVersion} runtime',
                    ready: mgr.pythonReady,
                    active: mgr.phase == SidecarSetupPhase.settingUp &&
                        mgr.uvReady &&
                        !mgr.pythonReady,
                  ),
                  _buildChecklistRow(
                    label: 'Scientific packages (ANTsPy, Nilearn, Nibabel, Statsmodels)',
                    ready: mgr.packagesReady,
                    active: mgr.phase == SidecarSetupPhase.settingUp &&
                        mgr.pythonReady &&
                        !mgr.packagesReady,
                  ),
                  _buildChecklistRow(
                    label: 'DICOM converter (dcm2niix)',
                    ready: mgr.dcm2niixReady,
                    active: mgr.phase == SidecarSetupPhase.settingUp &&
                        mgr.packagesReady &&
                        !mgr.dcm2niixReady,
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0F172A),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          mgr.stageMessage,
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                            color: Color(0xFFE2E8F0),
                          ),
                        ),
                        if (mgr.phase == SidecarSetupPhase.settingUp ||
                            mgr.phase == SidecarSetupPhase.checking) ...[
                          const SizedBox(height: 8),
                          LinearProgressIndicator(value: mgr.progress),
                        ],
                      ],
                    ),
                  ),
                  if (mgr.phase == SidecarSetupPhase.error &&
                      mgr.lastError != null &&
                      mgr.lastError!.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF450A0A),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: const Color(0xFFEF4444)),
                      ),
                      child: SelectableText(
                        mgr.lastError!,
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFFFECACA),
                        ),
                      ),
                    ),
                  ],
                  if (mgr.setupLogs.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: Text(
                        'Setup Log (${mgr.setupLogs.length} lines)',
                        style: const TextStyle(fontSize: 13),
                      ),
                      children: [
                        Container(
                          height: 170,
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: const Color(0xFF0B1120),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.white12),
                          ),
                          child: SingleChildScrollView(
                            child: SelectableText(
                              mgr.setupLogs.join('\n'),
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 11.5,
                                color: Color(0xFFCBD5E1),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Close'),
            ),
            if (mgr.phase == SidecarSetupPhase.ready)
              OutlinedButton.icon(
                onPressed: isBusy
                    ? null
                    : () => mgr.ensureReady(
                          ensureProjectDir: session.ensureSidecarProjectDir,
                          forceReinstall: true,
                          requireDcm2niix: true,
                        ),
                icon: const Icon(Icons.refresh),
                label: const Text('Repair / Reinstall Environment'),
              )
            else
              FilledButton.icon(
                onPressed: isBusy
                    ? null
                    : () => mgr.ensureReady(
                          ensureProjectDir: session.ensureSidecarProjectDir,
                          forceReinstall: mgr.phase == SidecarSetupPhase.error,
                          requireDcm2niix: true,
                        ),
                icon: const Icon(Icons.download_for_offline_outlined),
                label: const Text('Set Up Automatically'),
              ),
          ],
        );
      },
    );
  }

  static IconData _headerIcon(SidecarSetupPhase phase) {
    switch (phase) {
      case SidecarSetupPhase.ready:
        return Icons.check_circle;
      case SidecarSetupPhase.settingUp:
      case SidecarSetupPhase.checking:
        return Icons.downloading;
      case SidecarSetupPhase.error:
        return Icons.error_outline;
      case SidecarSetupPhase.needsSetup:
      case SidecarSetupPhase.unknown:
        return Icons.build_circle_outlined;
    }
  }

  static Color _headerColor(SidecarSetupPhase phase) {
    switch (phase) {
      case SidecarSetupPhase.ready:
        return const Color(0xFF10B981);
      case SidecarSetupPhase.settingUp:
      case SidecarSetupPhase.checking:
        return const Color(0xFF2DD4BF);
      case SidecarSetupPhase.error:
        return const Color(0xFFEF4444);
      case SidecarSetupPhase.needsSetup:
      case SidecarSetupPhase.unknown:
        return const Color(0xFFF59E0B);
    }
  }

  Widget _buildChecklistRow({
    required String label,
    required bool ready,
    required bool active,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          if (ready)
            const Icon(Icons.check_circle, size: 18, color: Color(0xFF10B981))
          else if (active)
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            const Icon(
              Icons.radio_button_unchecked,
              size: 18,
              color: Color(0xFF64748B),
            ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                color: ready ? Colors.white : const Color(0xFFCBD5E1),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
