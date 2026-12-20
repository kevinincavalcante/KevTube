import 'dart:io';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

class InterestTopic {
  final String id;
  final String labelPt;
  final String labelEn;
  final String queryPt;
  final String queryEn;
  final IconData icon;

  const InterestTopic({
    required this.id,
    required this.labelPt,
    required this.labelEn,
    required this.queryPt,
    required this.queryEn,
    required this.icon,
  });

  String label(bool isPortuguese) => isPortuguese ? labelPt : labelEn;
  String query(bool isPortuguese) => isPortuguese ? queryPt : queryEn;
}

class OnboardingInterestsService {
  OnboardingInterestsService._();
  static final OnboardingInterestsService instance =
      OnboardingInterestsService._();

  static const _keyDone = 'onboarding_interests_done';
  static const _keySelectedIds = 'onboarding_interest_ids';

  static const List<InterestTopic> topics = [
    InterestTopic(
      id: 'news',
      labelPt: 'Notícias',
      labelEn: 'News',
      queryPt: 'notícias brasil hoje',
      queryEn: 'breaking news today',
      icon: Icons.newspaper_rounded,
    ),
    InterestTopic(
      id: 'sports',
      labelPt: 'Esportes',
      labelEn: 'Sports',
      queryPt: 'futebol melhores momentos',
      queryEn: 'sports highlights today',
      icon: Icons.sports_soccer_rounded,
    ),
    InterestTopic(
      id: 'music',
      labelPt: 'Música',
      labelEn: 'Music',
      queryPt: 'músicas mais tocadas brasil',
      queryEn: 'top music hits',
      icon: Icons.music_note_rounded,
    ),
    InterestTopic(
      id: 'gaming',
      labelPt: 'Games',
      labelEn: 'Gaming',
      queryPt: 'gameplay lançamentos games',
      queryEn: 'gaming highlights reviews',
      icon: Icons.sports_esports_rounded,
    ),
    InterestTopic(
      id: 'tech',
      labelPt: 'Tecnologia',
      labelEn: 'Technology',
      queryPt: 'tecnologia celulares review',
      queryEn: 'tech news reviews',
      icon: Icons.memory_rounded,
    ),
    InterestTopic(
      id: 'cooking',
      labelPt: 'Culinária',
      labelEn: 'Cooking',
      queryPt: 'receitas fáceis culinária',
      queryEn: 'easy cooking recipes',
      icon: Icons.restaurant_rounded,
    ),
    InterestTopic(
      id: 'comedy',
      labelPt: 'Humor',
      labelEn: 'Comedy',
      queryPt: 'stand up humor brasil',
      queryEn: 'comedy stand up funny',
      icon: Icons.sentiment_very_satisfied_rounded,
    ),
    InterestTopic(
      id: 'movies',
      labelPt: 'Filmes e Séries',
      labelEn: 'Movies & TV',
      queryPt: 'trailers filmes séries análise',
      queryEn: 'movie trailers reviews',
      icon: Icons.movie_rounded,
    ),
    InterestTopic(
      id: 'finance',
      labelPt: 'Finanças',
      labelEn: 'Finance',
      queryPt: 'educação financeira investimentos',
      queryEn: 'personal finance investing',
      icon: Icons.trending_up_rounded,
    ),
    InterestTopic(
      id: 'science',
      labelPt: 'Ciência',
      labelEn: 'Science',
      queryPt: 'ciência curiosidades documentário',
      queryEn: 'science documentary explained',
      icon: Icons.science_rounded,
    ),
    InterestTopic(
      id: 'education',
      labelPt: 'Educação',
      labelEn: 'Education',
      queryPt: 'aulas dicas produtividade',
      queryEn: 'learning tutorials explained',
      icon: Icons.school_rounded,
    ),
    InterestTopic(
      id: 'auto',
      labelPt: 'Carros & Motos',
      labelEn: 'Cars & Bikes',
      queryPt: 'carros avaliação motos brasil',
      queryEn: 'car reviews automotive',
      icon: Icons.directions_car_rounded,
    ),
    InterestTopic(
      id: 'podcasts',
      labelPt: 'Podcasts',
      labelEn: 'Podcasts',
      queryPt: 'podcast cortes brasil',
      queryEn: 'popular podcast clips',
      icon: Icons.podcasts_rounded,
    ),
    InterestTopic(
      id: 'fitness',
      labelPt: 'Saúde & Treino',
      labelEn: 'Health & Fitness',
      queryPt: 'treino academia saúde',
      queryEn: 'workout fitness tips',
      icon: Icons.fitness_center_rounded,
    ),
    InterestTopic(
      id: 'travel',
      labelPt: 'Viagens',
      labelEn: 'Travel',
      queryPt: 'vlog viagens turismo',
      queryEn: 'travel vlog destinations',
      icon: Icons.flight_takeoff_rounded,
    ),
  ];

  bool get isPortuguese =>
      Platform.localeName.toLowerCase().startsWith('pt');

  String get detectedRegionLabel {
    final parts = Platform.localeName.split(RegExp(r'[_-]'));
    final lang = parts.isNotEmpty ? parts[0].toUpperCase() : 'EN';
    final country = parts.length > 1 && parts[1].length == 2
        ? parts[1].toUpperCase()
        : (lang == 'PT' ? 'BR' : 'US');
    return '$country • $lang';
  }

  Future<bool> isCompleted() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_keyDone) ?? false;
  }

  Future<List<String>> getSelectedIds() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(_keySelectedIds) ?? const [];
  }

  Future<List<String>> getSelectedQueries() async {
    final ids = await getSelectedIds();
    if (ids.isEmpty) return const [];
    final pt = isPortuguese;
    final byId = {for (final t in topics) t.id: t};
    return ids
        .map((id) => byId[id]?.query(pt))
        .whereType<String>()
        .toList();
  }

  Future<void> saveSelection(List<String> ids) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_keySelectedIds, ids);
    await prefs.setBool(_keyDone, true);
  }

  Future<void> markSkipped() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyDone, true);
  }
}
