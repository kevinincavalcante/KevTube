import 'package:flutter/material.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/domain/watch/models/newpipe/newpipe_watch_resp.dart';
import 'package:fluxtube/generated/l10n.dart';
import 'package:fluxtube/presentation/watch/widgets/description_rich_text.dart';

class NewPipeDescriptionSection extends StatelessWidget {
  const NewPipeDescriptionSection({
    super.key,
    required double height,
    required this.watchInfo,
    required this.locals,
  }) : _height = height;

  final double _height;
  final NewPipeWatchResp watchInfo;
  final S locals;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final description = watchInfo.description ?? locals.noVideoDescription;

    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainer,
        borderRadius: AppRadius.borderLg,
      ),
      child: SizedBox(
        height: _height * 0.40,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if ((watchInfo.textualUploadDate ?? '').trim().isNotEmpty) ...[
                Text(
                  watchInfo.textualUploadDate!.trim(),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
              ],
              DescriptionRichText(
                text: description,
                durationSeconds: watchInfo.duration,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
