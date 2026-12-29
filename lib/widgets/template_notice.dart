import 'package:flutter/material.dart';

/// Template id of the bundled, permissively licensed MNI152NLin2009cAsym space.
const String kBundledTemplateId = 'mni152_2009c_adult';

const String kFslTemplateNotice =
    'Non-commercial use only: this option downloads the MNI152NLin6Asym template from '
    'TemplateFlow under the FSL licence, which does not allow commercial use (including paid '
    'services to outside organisations). For commercial work, contact Oxford University '
    'Innovation (fsl@innovation.ox.ac.uk) or choose the bundled MNI152NLin2009cAsym template.';

const String kUnvalidatedTemplateNotice =
    'Not yet validated: the bundled MNI152NLin2009cAsym template is free of the FSL '
    'non-commercial restriction, but the published validation does not cover it. Check the QC '
    'report carefully, and do not mix subjects processed with different templates.';

/// Licence or validation notice for the selected preprocessing template.
/// Every template except the bundled one relies on MNI152NLin6Asym for brain
/// extraction and for the output grid, so all of them show the FSL notice.
class TemplateNotice extends StatelessWidget {
  const TemplateNotice({super.key, required this.templateId});

  final String templateId;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.amber.withValues(alpha: 0.10),
        border: Border.all(color: Colors.amber.withValues(alpha: 0.6)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.warning_amber_rounded, size: 18, color: Colors.amber),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              templateId == kBundledTemplateId
                  ? kUnvalidatedTemplateNotice
                  : kFslTemplateNotice,
              style: const TextStyle(fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}
