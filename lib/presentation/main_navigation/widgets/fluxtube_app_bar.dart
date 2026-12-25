import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fluxtube/application/search/search_bloc.dart';
import 'package:fluxtube/core/app_mode.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/core/di/injectable.dart';
import 'package:fluxtube/core/kev_theme.dart';
import 'package:fluxtube/presentation/notifications/screen_notifications.dart';
import 'package:fluxtube/presentation/search/screen_search.dart';
import 'package:fluxtube/presentation/settings/screen_settings.dart';
import 'package:fluxtube/presentation/shared/kev_dock.dart';

/// Shared floating header used on the KEVTUBE Home tab: sleek brand pill
/// (tap to switch smoothly into KEVTUNE music mode), plus lightweight
/// fake-glass search and profile buttons matching KEVTUNE's chrome.
class FluxTubeAppBar extends StatelessWidget implements PreferredSizeWidget {
  const FluxTubeAppBar({super.key});

  @override
  Size get preferredSize => const Size.fromHeight(60);

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fgColor = isDark ? KevTheme.textPrimary : Colors.black;

    return Padding(
      padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
      child: SizedBox(
        height: 60,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: Row(
            children: [
              Tooltip(
                message: 'Mudar para KEVTUNE (música)',
                child: Material(
                  color: Colors.transparent,
                  borderRadius: AppRadius.borderFull,
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () {
                      HapticFeedback.lightImpact();
                      toggleAppMode();
                    },
                    child: Ink(
                      padding: const EdgeInsets.fromLTRB(4, 4, 12, 4),
                      decoration: BoxDecoration(
                        color: isDark
                            ? KevTheme.surface.withValues(alpha: 0.86)
                            : Colors.white.withValues(alpha: 0.90),
                        borderRadius: AppRadius.borderFull,
                        border: Border.all(
                          color: isDark
                              ? KevTheme.hairline
                              : Colors.black.withValues(alpha: 0.09),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ClipOval(
                            child: Image.asset(
                              'assets/icon/icon.png',
                              width: 28,
                              height: 28,
                              fit: BoxFit.cover,
                            ),
                          ),
                          AppSpacing.width8,
                          Text(
                            'KEVTUBE',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context)
                                .textTheme
                                .titleMedium
                                ?.copyWith(
                                  color: fgColor,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 15.5,
                                  letterSpacing: 0.1,
                                ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const Spacer(),
              KevChromeButton(
                icon: Icons.notifications_outlined,
                tooltip: 'Notificações',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const ScreenNotifications(),
                  ),
                ),
              ),
              AppSpacing.width8,
              KevChromeButton(
                icon: Icons.search_rounded,
                tooltip: 'Buscar vídeos',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => BlocProvider(
                      create: (_) => getIt<SearchBloc>(),
                      child: const ScreenSearch(),
                    ),
                  ),
                ),
              ),
              AppSpacing.width8,
              KevChromeButton(
                icon: Icons.person_rounded,
                tooltip: 'Configurações e conta',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const ScreenSettings()),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
