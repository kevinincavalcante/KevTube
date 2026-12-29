import 'package:flutter/material.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/domain/watch/models/piped/video/watch_resp.dart';
import 'package:fluxtube/generated/l10n.dart';
import 'package:fluxtube/presentation/watch/widgets/description_rich_text.dart';

class DescriptionSection extends StatelessWidget {
  const DescriptionSection({
    super.key,
    required double height,
    required this.watchInfo,
    required this.locals,
  }) : _height = height;

  final double _height;
  final WatchResp watchInfo;
  final S locals;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final description = watchInfo.description ?? locals.noVideoDescription;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainer,
        borderRadius: AppRadius.borderLg,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: _height * 0.45),
        child: SingleChildScrollView(
          child: DescriptionRichText(
            text: description,
            durationSeconds: watchInfo.duration,
          ),
        ),
      ),
    );
  }
}
