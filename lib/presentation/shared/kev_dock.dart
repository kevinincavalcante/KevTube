import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/core/kev_theme.dart';

enum KevDockAccent { video, music }

class KevDockItem {
  const KevDockItem({
    required this.icon,
    required this.activeIcon,
    required this.label,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
}

/// Unified labeled bottom navigation dock shared by **KEVTUBE** and **KEVTUNE**.
///
/// Uses a single light `BackdropFilter` (`sigma = 12`) plus a crisp hairline
/// rim and top sheen so it feels refined and glassy without the GPU cost of
/// heavy blurs (`sigma = 28–32`). Wrapped in a [RepaintBoundary] so scrolling
/// content beneath it stays smooth on mid-range Android devices.
class KevDock extends StatelessWidget {
  const KevDock({
    super.key,
    required this.items,
    required this.currentIndex,
    required this.onTap,
    this.accent = KevDockAccent.video,
  });

  final List<KevDockItem> items;
  final int currentIndex;
  final ValueChanged<int> onTap;
  final KevDockAccent accent;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fillColor = isDark
        ? KevTheme.surface.withValues(alpha: 0.80)
        : Colors.white.withValues(alpha: 0.86);
    final borderColor = isDark
        ? KevTheme.hairline
        : Colors.black.withValues(alpha: 0.08);

    return RepaintBoundary(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
        child: ClipRRect(
          borderRadius: KevTheme.borderDock,
          child: BackdropFilter(
            filter: ImageFilter.blur(
              sigmaX: KevTheme.dockBlurSigma,
              sigmaY: KevTheme.dockBlurSigma,
            ),
            child: Stack(
              children: [
                Container(
                  height: 64,
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: fillColor,
                    borderRadius: KevTheme.borderDock,
                    border: Border.all(color: borderColor, width: 1),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: isDark ? 0.42 : 0.14,
                        ),
                        blurRadius: 20,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      for (var i = 0; i < items.length; i++)
                        Expanded(
                          child: _KevDockButton(
                            item: items[i],
                            selected: i == currentIndex,
                            isDark: isDark,
                            accent: accent,
                            onTap: () => onTap(i),
                          ),
                        ),
                    ],
                  ),
                ),
                // Very subtle top sheen (fake-glass highlight, zero GPU cost).
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  height: 18,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(KevTheme.radiusDock),
                        ),
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.white.withValues(alpha: isDark ? 0.05 : 0.35),
                            Colors.transparent,
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _KevDockButton extends StatelessWidget {
  const _KevDockButton({
    required this.item,
    required this.selected,
    required this.isDark,
    required this.accent,
    required this.onTap,
  });

  final KevDockItem item;
  final bool selected;
  final bool isDark;
  final KevDockAccent accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isMusic = accent == KevDockAccent.music;
    final fgColor = selected
        ? (isMusic
            ? (isDark ? Colors.white : Colors.black)
            : (isDark ? Colors.white : KevTheme.accent))
        : (isDark
            ? KevTheme.textSecondary
            : Colors.black.withValues(alpha: 0.56));

    final iconColor = selected
        ? (isMusic
            ? (isDark ? Colors.white : KevTheme.musicAccent)
            : KevTheme.accent)
        : fgColor;

    final Decoration? activeDecoration = selected
        ? BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            gradient: isMusic
                ? RadialGradient(
                    center: Alignment.center,
                    radius: 1.05,
                    colors: isDark
                        ? [
                            KevTheme.musicAccent.withValues(alpha: 0.22),
                            KevTheme.musicAccentSecondary
                                .withValues(alpha: 0.16),
                            Colors.white.withValues(alpha: 0.04),
                          ]
                        : [
                            KevTheme.musicAccent.withValues(alpha: 0.14),
                            KevTheme.musicAccentSecondary
                                .withValues(alpha: 0.08),
                          ],
                  )
                : null,
            color: isMusic
                ? null
                : KevTheme.accent.withValues(alpha: isDark ? 0.16 : 0.12),
            border: Border.all(
              color: isMusic
                  ? KevTheme.musicAccentSecondary
                      .withValues(alpha: isDark ? 0.28 : 0.22)
                  : KevTheme.accent.withValues(alpha: isDark ? 0.26 : 0.20),
              width: 0.8,
            ),
          )
        : null;

    return Semantics(
      button: true,
      selected: selected,
      label: item.label,
      child: Tooltip(
        message: item.label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 190),
            curve: Curves.easeOutCubic,
            decoration: activeDecoration,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 150),
                  child: Icon(
                    selected ? item.activeIcon : item.icon,
                    key: ValueKey(selected),
                    size: 21,
                    color: iconColor,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  item.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    letterSpacing: -0.1,
                    color: fgColor,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Soft vertical gradient scrim placed behind floating headers so scrolled
/// thumbnails/covers never clash with chrome buttons or logos.
class KevHeaderScrim extends StatelessWidget {
  const KevHeaderScrim({super.key, required this.height});

  final double height;

  @override
  Widget build(BuildContext context) {
    final bg = Theme.of(context).colorScheme.surface;
    return IgnorePointer(
      child: SizedBox(
        height: height,
        width: double.infinity,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                bg.withValues(alpha: 0.94),
                bg.withValues(alpha: 0.55),
                Colors.transparent,
              ],
              stops: const [0.0, 0.55, 1.0],
            ),
          ),
        ),
      ),
    );
  }
}

/// Soft fade placed behind the bottom dock for crisp contrast during scroll.
class KevBottomScrim extends StatelessWidget {
  const KevBottomScrim({super.key, required this.height});

  final double height;

  @override
  Widget build(BuildContext context) {
    final bg = Theme.of(context).colorScheme.surface;
    return IgnorePointer(
      child: SizedBox(
        height: height,
        width: double.infinity,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.transparent,
                bg.withValues(alpha: 0.78),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Lightweight fake-glass circular action button (zero `BackdropFilter`,
/// crisp hairline rim + subtle sheen) shared by both KEVTUBE and KEVTUNE bars.
class KevChromeButton extends StatelessWidget {
  const KevChromeButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.size = 38,
    this.iconSize = 19,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final double size;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Ink(
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: isDark
                  ? KevTheme.surface.withValues(alpha: 0.88)
                  : Colors.white.withValues(alpha: 0.90),
              border: Border.all(
                color: isDark
                    ? KevTheme.hairline
                    : Colors.black.withValues(alpha: 0.09),
              ),
            ),
            child: Icon(
              icon,
              size: iconSize,
              color: isDark ? KevTheme.textPrimary : Colors.black87,
            ),
          ),
        ),
      ),
    );
  }
}
