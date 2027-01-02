import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fluxtube/application/settings/settings_bloc.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/core/kev_theme.dart';
import 'package:fluxtube/generated/l10n.dart';
import 'package:fluxtube/presentation/settings/sub_screens/screen_settings_category.dart';
import 'package:fluxtube/presentation/settings/widgets/ai_settings_section.dart';
import 'package:fluxtube/presentation/settings/widgets/profile_header.dart';
import 'package:fluxtube/presentation/settings/widgets/settings_components.dart';

import 'widgets/widgets.dart';

/// Modern, compact Settings hub aligned with [KevTheme].
///
/// Surfaces Account & Profiles right at the top and groups every other option
/// into focused category sub-screens instead of one giant scroll wall.
class ScreenSettings extends StatelessWidget {
  const ScreenSettings({super.key});

  void _openCategory(
    BuildContext context, {
    required String title,
    required List<Widget> children,
  }) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ScreenSettingsCategory(
          title: title,
          children: children,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final locals = S.of(context);
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = isDark ? KevTheme.canvas : scheme.surface;

    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        title: Text(
          locals.settings,
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        backgroundColor: bg,
        surfaceTintColor: Colors.transparent,
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: BlocBuilder<SettingsBloc, SettingsState>(
            buildWhen: (prev, curr) =>
                prev.currentProfile != curr.currentProfile ||
                prev.ytService != curr.ytService ||
                prev.version != curr.version,
            builder: (context, state) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SettingsProfileHeader(),
                  AppSpacing.height20,
                  SettingsSectionCard(
                    title: 'Conta e Perfis',
                    children: [
                      if (Platform.isAndroid)
                        SmartTubeTvAccountTile(
                          profileName: state.currentProfile,
                          serviceType: state.ytService,
                        ),
                      if (Platform.isAndroid)
                        GrayJayAccountTile(
                          profileName: state.currentProfile,
                          serviceType: state.ytService,
                        ),
                      if (Platform.isAndroid) const YouTubeHistorySyncTile(),
                      SettingsActionTile(
                        icon: Icons.group_outlined,
                        title: locals.profiles,
                        subtitle: 'Adicionar, alternar ou remover perfis locais',
                        onTap: () => _openCategory(
                          context,
                          title: locals.profiles,
                          children: const [ProfilesSettingsSection()],
                        ),
                      ),
                    ],
                  ),
                  AppSpacing.height20,
                  SettingsSectionCard(
                    title: locals.settings,
                    children: [
                      SettingsActionTile(
                        icon: Icons.tune_rounded,
                        title: 'Aparência e Geral',
                        subtitle: 'Tema, modo inicial, idioma, região e links',
                        onTap: () => _openCategory(
                          context,
                          title: 'Aparência e Geral',
                          children: const [CommonSettingsSection()],
                        ),
                      ),
                      SettingsActionTile(
                        icon: Icons.play_circle_outline_rounded,
                        title: 'Reprodução',
                        subtitle: 'Qualidade, player, legendas, PiP, áudio e SponsorBlock',
                        onTap: () => _openCategory(
                          context,
                          title: 'Reprodução',
                          children: const [
                            VideoSettingsSection(),
                            SponsorBlockSettingsSection(),
                          ],
                        ),
                      ),
                      SettingsActionTile(
                        icon: Icons.shield_outlined,
                        title: 'Privacidade e Interface',
                        subtitle: 'Histórico, foco, dislikes, tradução e notificações',
                        onTap: () => _openCategory(
                          context,
                          title: 'Privacidade e Interface',
                          children: const [
                            PrivacyAndInterfaceSettingsSection(),
                            DistractionFreeSettingsSection(),
                          ],
                        ),
                      ),
                      SettingsActionTile(
                        icon: Icons.auto_awesome_outlined,
                        title: 'Inteligência Artificial',
                        subtitle: 'Provedor, chave, modelo e idioma das respostas',
                        onTap: () => _openCategory(
                          context,
                          title: 'Inteligência Artificial',
                          children: const [AiSettingsSection()],
                        ),
                      ),
                      SettingsActionTile(
                        icon: Icons.storage_rounded,
                        title: 'Avançado e Backup',
                        subtitle: 'Motor do YouTube, instâncias e exportar/importar',
                        onTap: () => _openCategory(
                          context,
                          title: 'Avançado e Backup',
                          children: const [
                            YouTubeProviderSettingsSection(),
                            BackupSettingsSection(),
                          ],
                        ),
                      ),
                      SettingsActionTile(
                        icon: Icons.info_outline_rounded,
                        title: locals.about,
                        subtitle: state.version != null && state.version!.isNotEmpty
                            ? 'Versão ${state.version}'
                            : 'Atualizações, desenvolvedor e tradutores',
                        onTap: () => _openCategory(
                          context,
                          title: locals.about,
                          children: const [AboutSection()],
                        ),
                      ),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
