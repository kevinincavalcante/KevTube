import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:fluxtube/core/app_mode.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/core/player/kevtune_player_controller.dart';
import 'package:fluxtube/core/services/audio_handler_service.dart';
import 'package:fluxtube/presentation/kevtune/kevtune_explore_page.dart';
import 'package:fluxtube/presentation/kevtune/kevtune_home_page.dart';
import 'package:fluxtube/presentation/kevtune/kevtune_library_page.dart';
import 'package:fluxtube/presentation/kevtune/kevtune_search_page.dart';
import 'package:fluxtube/presentation/kevtune/kevtune_widgets.dart';
import 'package:fluxtube/presentation/settings/screen_settings.dart';

/// Top-level music mode shell shown when [appModeNotifier] is [AppMode.music].
/// Styled after MeeTune: pure AMOLED dark canvas, frosted top chrome with the
/// clickable KEVTUNE brand pill, floating mini player, and labeled glass dock.
class KevTuneShell extends StatefulWidget {
  const KevTuneShell({super.key});

  @override
  State<KevTuneShell> createState() => _KevTuneShellState();
}

class _KevTuneShellState extends State<KevTuneShell> {
  int _tabIndex = 0;

  late final List<Widget> _pages = const [
    KevTuneHomePage(),
    KevTuneExplorePage(),
    KevTuneLibraryPage(),
    KevTuneSearchPage(),
  ];

  static const _tabs = [
    (icon: Icons.home_outlined, activeIcon: Icons.home_rounded, label: 'Início'),
    (
      icon: Icons.explore_outlined,
      activeIcon: Icons.explore_rounded,
      label: 'Explorar'
    ),
    (
      icon: Icons.library_music_outlined,
      activeIcon: Icons.library_music_rounded,
      label: 'Biblioteca'
    ),
    (
      icon: Icons.search_outlined,
      activeIcon: Icons.search_rounded,
      label: 'Buscar'
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final topInset = MediaQuery.paddingOf(context).top;
    final player = KevTunePlayerController();
    final bgColor = isDark ? Colors.black : Theme.of(context).colorScheme.surface;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (_tabIndex != 0) {
          setState(() => _tabIndex = 0);
          return;
        }
        // The startup mode is "cravado": when KevTune is the defined default,
        // back on its home tab closes the app - with the same stop-the-player
        // safety the KevTube shell has - instead of dropping into KevTube.
        if (startupAppModeNotifier.value == StartupAppMode.music) {
          // Tear down through the audio_service handler, the same path the
          // notification stop button uses: stopping only the raw channel cut
          // the audio but left the foreground media session "playing"
          // (progress ticking, notification alive), so the app kept seeming
          // to play muted. The handler's stop runs the controller's stop
          // (queue + state reset) and clears the media notification.
          try {
            await getAudioHandler()?.stop().timeout(const Duration(seconds: 2));
          } catch (_) {}
          SystemNavigator.pop();
          return;
        }
        setAppMode(AppMode.video);
      },
      child: Scaffold(
        extendBody: true,
        backgroundColor: bgColor,
        body: Stack(
          children: [
            IndexedStack(
              index: _tabIndex,
              children: _pages,
            ),
            // Top subtle fade behind floating chrome so scrolled covers stay crisp.
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: topInset + 72,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        bgColor.withValues(alpha: 0.92),
                        bgColor.withValues(alpha: 0.55),
                        Colors.transparent,
                      ],
                    ),
                  ),
                ),
              ),
            ),
            // Floating KEVTUNE top bar (tap logo to return to KEVTUBE).
            Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: EdgeInsets.only(top: topInset),
                child: SizedBox(
                  height: 60,
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
                    child: Row(
                      children: [
                        const KevTuneBrandPill(),
                        const Spacer(),
                        if (_tabIndex != 3) ...[
                          _GlassCircleButton(
                            icon: Icons.search_rounded,
                            tooltip: 'Buscar músicas',
                            onTap: () => setState(() => _tabIndex = 3),
                          ),
                          AppSpacing.width8,
                        ],
                        _GlassCircleButton(
                          icon: Icons.person_rounded,
                          tooltip: 'Configurações e conta',
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const ScreenSettings(),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            // Bottom fade + floating mini player + MeeTune-style labeled glass dock.
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: bottomInset + 104,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        bgColor.withValues(alpha: 0.72),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: EdgeInsets.only(bottom: bottomInset + 14),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ListenableBuilder(
                      listenable: player,
                      builder: (context, _) {
                        if (!player.hasTrack) return const SizedBox.shrink();
                        return const Padding(
                          padding: EdgeInsets.only(bottom: 10),
                          child: KevTuneMiniPlayer(),
                        );
                      },
                    ),
                    _KevTuneGlassNavBar(
                      tabs: _tabs,
                      currentIndex: _tabIndex,
                      onTap: (i) => setState(() => _tabIndex = i),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// MeeTune-style frosted liquid-glass bottom dock with icon + short label
/// and a luminous radial highlight under the selected tab.
class _KevTuneGlassNavBar extends StatelessWidget {
  const _KevTuneGlassNavBar({
    required this.tabs,
    required this.currentIndex,
    required this.onTap,
  });

  final List<({IconData icon, IconData activeIcon, String label})> tabs;
  final int currentIndex;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
      child: ClipRRect(
        borderRadius: AppRadius.borderFull,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
          child: Container(
            height: 64,
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: isDark
                  ? const Color(0xFF141418).withValues(alpha: 0.72)
                  : Colors.white.withValues(alpha: 0.78),
              borderRadius: AppRadius.borderFull,
              border: Border.all(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.16)
                    : Colors.black.withValues(alpha: 0.1),
                width: 1,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.42),
                  blurRadius: 28,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            child: Row(
              children: [
                for (var i = 0; i < tabs.length; i++)
                  Expanded(
                    child: _NavTabButton(
                      icon: tabs[i].icon,
                      activeIcon: tabs[i].activeIcon,
                      label: tabs[i].label,
                      selected: i == currentIndex,
                      isDark: isDark,
                      onTap: () => onTap(i),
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

class _NavTabButton extends StatelessWidget {
  const _NavTabButton({
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.selected,
    required this.isDark,
    required this.onTap,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
  final bool selected;
  final bool isDark;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fgColor = selected
        ? (isDark ? Colors.white : Colors.black)
        : (isDark
            ? Colors.white.withValues(alpha: 0.62)
            : Colors.black.withValues(alpha: 0.56));

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(
          borderRadius: AppRadius.borderFull,
          gradient: selected
              ? RadialGradient(
                  center: Alignment.center,
                  radius: 1.05,
                  colors: isDark
                      ? [
                          Colors.white.withValues(alpha: 0.2),
                          KevTuneColors.accentSecondary.withValues(alpha: 0.14),
                          Colors.white.withValues(alpha: 0.06),
                        ]
                      : [
                          Colors.black.withValues(alpha: 0.09),
                          Colors.black.withValues(alpha: 0.03),
                        ],
                )
              : null,
          border: selected
              ? Border.all(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.22)
                      : Colors.black.withValues(alpha: 0.08),
                  width: 0.8,
                )
              : null,
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              selected ? activeIcon : icon,
              size: 22,
              color: fgColor,
            ),
            const SizedBox(height: 2),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: fgColor,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GlassCircleButton extends StatelessWidget {
  const _GlassCircleButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Tooltip(
      message: tooltip,
      child: ClipOval(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: InkWell(
            onTap: onTap,
            child: Container(
              width: 38,
              height: 38,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: isDark
                    ? Colors.white.withValues(alpha: 0.1)
                    : Colors.black.withValues(alpha: 0.06),
                border: Border.all(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.24)
                      : Colors.black.withValues(alpha: 0.12),
                ),
              ),
              child: Icon(
                icon,
                size: 19,
                color: isDark ? Colors.white : Colors.black,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
