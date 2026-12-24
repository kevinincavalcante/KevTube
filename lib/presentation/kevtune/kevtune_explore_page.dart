import 'package:flutter/material.dart';
import 'package:fluxtube/core/constants.dart';
import 'package:fluxtube/domain/kevtune/kevtune_models.dart';
import 'package:fluxtube/infrastructure/kevtune/kevtune_channel.dart';
import 'package:fluxtube/presentation/kevtune/kevtune_widgets.dart';

class KevTuneExplorePage extends StatefulWidget {
  const KevTuneExplorePage({super.key});

  @override
  State<KevTuneExplorePage> createState() => _KevTuneExplorePageState();
}

class _KevTuneExplorePageState extends State<KevTuneExplorePage> {
  List<KevTuneShelf> _shelves = const [];
  bool _loading = true;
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
      final shelves = await KevTuneChannel.getExplore();
      if (!mounted) return;
      setState(() {
        _shelves = shelves;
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

  @override
  Widget build(BuildContext context) {
    final topPad = MediaQuery.paddingOf(context).top + 68;
    final bottomPad = MediaQuery.paddingOf(context).bottom + 170;

    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: KevTuneColors.accent),
      );
    }

    if (_error != null && _shelves.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Falha ao carregar Explorar.'),
            AppSpacing.height12,
            FilledButton.icon(
              onPressed: _load,
              style: FilledButton.styleFrom(
                backgroundColor: KevTuneColors.accent,
                foregroundColor: Colors.white,
              ),
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Tentar novamente'),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      color: KevTuneColors.accent,
      onRefresh: _load,
      child: ListView(
        padding: EdgeInsets.only(top: topPad, bottom: bottomPad),
        children: [
          for (final shelf in _shelves)
            if (!shelf.header) KevTuneShelfView(shelf: shelf),
        ],
      ),
    );
  }
}
