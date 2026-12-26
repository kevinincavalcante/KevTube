import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A locally favorited artist (InterTune's bookmarkedAt heart): stored on the
/// phone with the metadata needed to render the library row without a network
/// round trip; the artist page itself is opened by browse id on tap.
class KevTuneFavoriteArtist {
  const KevTuneFavoriteArtist({
    required this.id,
    required this.name,
    this.art,
  });

  final String id;
  final String name;
  final String? art;

  factory KevTuneFavoriteArtist.fromJson(Map<String, dynamic> json) =>
      KevTuneFavoriteArtist(
        id: (json['id'] as String?) ?? '',
        name: (json['name'] as String?) ?? '',
        art: json['art'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        if (art != null) 'art': art,
      };
}

/// Local-only favorite-artists store. There is no "save artist" endpoint on
/// the YouTube Music browse path we use, so - like InterTune - the heart is a
/// phone bookmark: filled on the artist page, and the library lists every
/// favorited artist in its own row.
class KevTuneArtistFavorites extends ChangeNotifier {
  KevTuneArtistFavorites._();
  static final KevTuneArtistFavorites instance = KevTuneArtistFavorites._();

  static const String _storageKey = 'kevtune.favoriteArtists.v1';

  final Map<String, KevTuneFavoriteArtist> _favorites = {};
  bool _loaded = false;

  /// Name lookup fallbacks render instantly even before [ensureLoaded] lands.
  bool get isLoaded => _loaded;

  List<KevTuneFavoriteArtist> get favorites {
    final list = _favorites.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  bool isFavorite(String? browseId) =>
      browseId != null && _favorites.containsKey(browseId);

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          for (final entry in decoded.entries) {
            final artist =
                KevTuneFavoriteArtist.fromJson(entry.value as Map<String, dynamic>);
            if (artist.id.isNotEmpty) _favorites[artist.id] = artist;
          }
        }
      }
    } catch (_) {
      // A corrupt store is treated as empty; the next toggle rewrites it.
      _favorites.clear();
    }
    _loaded = true;
    notifyListeners();
  }

  Future<void> toggle(
    String browseId,
    String name,
    String? art,
  ) async {
    if (_favorites.remove(browseId) != null) {
      await _persist();
      return;
    }
    _favorites[browseId] = KevTuneFavoriteArtist(
      id: browseId,
      name: name,
      art: art,
    );
    await _persist();
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _storageKey,
      jsonEncode(_favorites.map((key, value) => MapEntry(key, value.toJson()))),
    );
    notifyListeners();
  }
}
