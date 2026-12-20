import 'package:flutter/material.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/core/services/onboarding_interests_service.dart';

/// First-install interest picker wizard (shown once when the user is not signed
/// in via FUTO), so the initial Home feed matches their tastes and locale.
class InterestPickerSheet extends StatefulWidget {
  const InterestPickerSheet({super.key});

  /// Returns `true` if the user saved at least one interest topic.
  static Future<bool> show(BuildContext context) async {
    final result = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: Colors.transparent,
      builder: (_) => const InterestPickerSheet(),
    );
    return result == true;
  }

  @override
  State<InterestPickerSheet> createState() => _InterestPickerSheetState();
}

class _InterestPickerSheetState extends State<InterestPickerSheet> {
  final Set<String> _selected = {};
  bool _saving = false;

  @override
  Widget build(BuildContext context) {
    final service = OnboardingInterestsService.instance;
    final pt = service.isPortuguese;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final height = MediaQuery.sizeOf(context).height;

    return Container(
      constraints: BoxConstraints(maxHeight: height * 0.88),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 12),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: colorScheme.onSurfaceVariant.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: colorScheme.primaryContainer,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          service.detectedRegionLabel,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colorScheme.onPrimaryContainer,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    pt
                        ? 'O que você gosta de assistir?'
                        : 'What do you like to watch?',
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    pt
                        ? 'Escolha alguns assuntos para personalizar seu primeiro feed.'
                        : 'Pick a few topics to tailor your first feed.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
                child: Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: OnboardingInterestsService.topics.map((topic) {
                    final selected = _selected.contains(topic.id);
                    return FilterChip(
                      selected: selected,
                      showCheckmark: false,
                      avatar: Icon(
                        topic.icon,
                        size: 18,
                        color: selected
                            ? colorScheme.onPrimary
                            : colorScheme.onSurfaceVariant,
                      ),
                      label: Text(
                        topic.label(pt),
                        style: TextStyle(
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w500,
                          color: selected
                              ? colorScheme.onPrimary
                              : colorScheme.onSurface,
                        ),
                      ),
                      selectedColor: colorScheme.primary,
                      backgroundColor: colorScheme.surfaceContainerHigh,
                      side: BorderSide(
                        color: selected
                            ? colorScheme.primary
                            : colorScheme.outlineVariant.withValues(alpha: 0.4),
                      ),
                      shape: const StadiumBorder(),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 10,
                      ),
                      onSelected: (value) {
                        setState(() {
                          if (value) {
                            _selected.add(topic.id);
                          } else {
                            _selected.remove(topic.id);
                          }
                        });
                      },
                    );
                  }).toList(),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, AppSpacing.lg),
              child: Row(
                children: [
                  TextButton(
                    onPressed: _saving
                        ? null
                        : () async {
                            await service.markSkipped();
                            if (context.mounted) Navigator.of(context).pop(false);
                          },
                    child: Text(pt ? 'Pular' : 'Skip'),
                  ),
                  const Spacer(),
                  FilledButton(
                    onPressed: (_selected.isEmpty || _saving)
                        ? null
                        : () async {
                            setState(() => _saving = true);
                            await service.saveSelection(_selected.toList());
                            if (context.mounted) Navigator.of(context).pop(true);
                          },
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 28,
                        vertical: 14,
                      ),
                    ),
                    child: Text(
                      pt
                          ? 'Continuar (${_selected.length})'
                          : 'Continue (${_selected.length})',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
