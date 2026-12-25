import 'package:flutter/material.dart';
import 'package:fluxtube/core/app_mode.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/core/kev_theme.dart';
import 'package:fluxtube/core/player/kevtune_player_controller.dart';
import 'package:fluxtube/core/services/app_lifecycle.dart';
import 'package:fluxtube/presentation/kevtune/kevtune_explore_page.dart';
import 'package:fluxtube/presentation/kevtune/kevtune_home_page.dart';
import 'package:fluxtube/presentation/kevtune/kevtune_library_page.dart';
import 'package:fluxtube/presentation/kevtune/kevtune_search_page.dart';
import 'package:fluxtube/presentation/kevtune/kevtune_widgets.dart';
import 'package:fluxtube/presentation/settings/screen_settings.dart';
import 'package:fluxtube/presentation/shared/kev_dock.dart';

/// Top-level music mode shell shown when [appModeNotifier] is [AppMode.music].
/// Shares KEVTUBE's unified dark canvas (`#0A0A0A`), scrims, lightweight
/// header chrome, and labeled [KevDock] while keeping the magenta→violet
/// accent as KEVTUNE's signature.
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
    KevDockItem(
      icon: Icons.home_outlined,
      activeIcon: Icons.home_rounded,
      label: 'Início',
    ),
    KevDockItem(
      icon: Icons.explore_outlined,
      activeIcon: Icons.explore_rounded,
      label: 'Explorar',
    ),
    KevDockItem(
      icon: Icons.library_music_outlined,
      activeIcon: Icons.library_music_rounded,
      label: 'Biblioteca',
    ),
    KevDockItem(
      icon: Icons.search_outlined,
      activeIcon: Icons.search_rounded,
      label: 'Buscar',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final topInset = MediaQuery.paddingOf(context).top;
    final player = KevTunePlayerController();
    final bgColor =
        isDark ? KevTheme.canvas : Theme.of(context).colorScheme.surface;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (_tabIndex != 0) {
          setState(() => _tabIndex = 0);
          return;
        }
        // The startup mode is "cravado": when KevTune is the defined default,
        // back on its home tab minimizes the app the Spotify/Amazon Music way -
        // playback keeps running with sound and the media notification keeps
        // its controls. Ending playback happens only when the user swipes the
        // app away (the task-removed path stops the audio service).
        if (startupAppModeNotifier.value == StartupAppMode.music) {
          await AppLifecycle.minimize();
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
            // Shared subtle header scrim so scrolled covers stay crisp.
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: KevHeaderScrim(height: topInset + 84),
            ),
            // Floating KEVTUNE top bar (tap pill to return to KEVTUBE).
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
                          KevChromeButton(
                            icon: Icons.search_rounded,
                            tooltip: 'Buscar músicas',
                            onTap: () => setState(() => _tabIndex = 3),
                          ),
                          AppSpacing.width8,
                        ],
                        KevChromeButton(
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
            // Bottom fade + floating mini player + unified labeled KevDock.
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: KevBottomScrim(height: bottomInset + 104),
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
                    KevDock(
                      items: _tabs,
                      currentIndex: _tabIndex,
                      accent: KevDockAccent.music,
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
