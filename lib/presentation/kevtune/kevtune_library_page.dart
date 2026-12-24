import 'package:flutter/material.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/domain/kevtune/kevtune_models.dart';
import 'package:fluxtube/infrastructure/grayjay/grayjay_channel.dart';
import 'package:fluxtube/infrastructure/kevtune/kevtune_channel.dart';
import 'package:fluxtube/presentation/kevtune/kevtune_widgets.dart';

/// Hybrid Option B Library:
/// - `web`: full YouTube Music library (`cookies` + `SAPISIDHASH`).
/// - `tv`: falls back to TV OAuth2 playlists, Liked Music (`LL`), and history,
///   with an optional button to connect YT Music Web login for full sync.
/// - `anonymous`: prompts the user to sign in via Web login or TV OAuth2.
class KevTuneLibraryPage extends StatefulWidget {
  const KevTuneLibraryPage({super.key});

  @override
  State<KevTuneLibraryPage> createState() => _KevTuneLibraryPageState();
}

class _KevTuneLibraryPageState extends State<KevTuneLibraryPage> {
  String _mode = 'anonymous';
  List<KevTuneShelf> _shelves = const [];
  bool _loading = true;
  bool _signingIn = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await KevTuneChannel.getLibrary();
      if (!mounted) return;
      final cleanedShelves = result.shelves
          .map((shelf) {
            final filteredItems = shelf.items.where((item) {
              final cleanId = (item.browseId ?? '')
                  .replaceFirst(RegExp(r'^VL'), '')
                  .trim()
                  .toUpperCase();
              if (cleanId == 'WL' || cleanId == 'LL') return false;
              final title = item.title.trim().toLowerCase();
              return title != 'watch later' &&
                  title != 'assistir mais tarde' &&
                  title != 'liked videos' &&
                  title != 'vídeos com gostei' &&
                  title != 'videos com gostei' &&
                  title != 'vídeos marcados com gostei' &&
                  title != 'liked music';
            }).toList();
            return KevTuneShelf(
              title: shelf.title,
              strapline: shelf.strapline,
              items: filteredItems,
              moreBrowseId: shelf.moreBrowseId,
              moreParams: shelf.moreParams,
              header: shelf.header,
              top: shelf.top,
            );
          })
          .where((s) => s.items.isNotEmpty)
          .toList();
      setState(() {
        _mode = result.mode;
        _shelves = cleanedShelves;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _connectWebLogin() async {
    setState(() => _signingIn = true);
    try {
      final ok = await GrayJayChannel.startLogin();
      if (!mounted) return;
      if (ok) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('YouTube Music conectado! Atualizando biblioteca...'),
          ),
        );
        await _load();
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Erro ao abrir login: $e')),
      );
    } finally {
      if (mounted) setState(() => _signingIn = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final topPad = MediaQuery.paddingOf(context).top + 68;
    final bottomPad = MediaQuery.paddingOf(context).bottom + 170;

    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: KevTuneColors.accent),
      );
    }

    return RefreshIndicator(
      color: KevTuneColors.accent,
      onRefresh: _load,
      child: ListView(
        padding: EdgeInsets.only(top: topPad, bottom: bottomPad),
        children: [
          _buildAuthBanner(context),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: Text(
                _error!,
                style: const TextStyle(color: Colors.redAccent),
              ),
            ),
          if (_mode == 'anonymous' && _shelves.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.xxl,
                vertical: AppSpacing.xxxl,
              ),
              child: Column(
                children: [
                  Icon(
                    Icons.library_music_rounded,
                    size: 56,
                    color: KevTuneColors.accent.withValues(alpha: 0.7),
                  ),
                  AppSpacing.height16,
                  Text(
                    'Sua biblioteca de música',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                  ),
                  AppSpacing.height8,
                  Text(
                    'Entre com sua conta YouTube (Web) para sincronizar sua Home personalizada, playlists, álbuns e curtidas do YouTube Music — ou faça login via TV OAuth2 nas Configurações.',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                  ),
                  AppSpacing.height20,
                  FilledButton.icon(
                    onPressed: _signingIn ? null : _connectWebLogin,
                    style: FilledButton.styleFrom(
                      backgroundColor: KevTuneColors.accent,
                      foregroundColor: Colors.white,
                    ),
                    icon: _signingIn
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.login_rounded),
                    label: const Text('Conectar YouTube Music (Web)'),
                  ),
                ],
              ),
            )
          else
            for (final shelf in _shelves)
              KevTuneShelfView(
                shelf: shelf,
                allowPlaylistDelete: true,
                onLibraryChanged: _load,
              ),
        ],
      ),
    );
  }

  Widget _buildAuthBanner(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (IconData icon, Color color, String title, String subtitle, bool showWebBtn) =
        switch (_mode) {
      'web' => (
          Icons.verified_rounded,
          Colors.greenAccent,
          'Sincronização completa ativa',
          'Conectado via cookies do YouTube Music (WEB_REMIX).',
          false,
        ),
      'tv' => (
          Icons.tv_rounded,
          Colors.amberAccent,
          'Modo híbrido (OAuth2 TV)',
          'Playlists, curtidas e histórico da sua conta TV. Conecte o login Web para Home e mixes personalizados do YT Music.',
          true,
        ),
      _ => (
          Icons.public_rounded,
          scheme.onSurfaceVariant,
          'Navegando sem conta',
          'Catálogo, busca, álbuns e rádio liberados.',
          false,
        ),
    };

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        AppSpacing.sm,
      ),
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHigh.withValues(alpha: 0.72),
          borderRadius: AppRadius.borderLg,
          border: Border.all(
            color: color.withValues(alpha: 0.35),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: color, size: 20),
                AppSpacing.width8,
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13.5,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              subtitle,
              style: TextStyle(
                color: scheme.onSurfaceVariant,
                fontSize: 12,
              ),
            ),
            if (showWebBtn) ...[
              AppSpacing.height8,
              OutlinedButton.icon(
                onPressed: _signingIn ? null : _connectWebLogin,
                icon: const Icon(Icons.music_note_rounded, size: 16),
                label: const Text('Ativar sincronização Web YT Music'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: KevTuneColors.accent,
                  side: const BorderSide(color: KevTuneColors.accent),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
