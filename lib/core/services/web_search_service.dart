import 'package:dio/dio.dart';

class WebSearchException implements Exception {
  const WebSearchException(this.message);

  final String message;

  @override
  String toString() => message;
}

class WebSearchResult {
  const WebSearchResult({
    required this.title,
    required this.url,
    required this.snippet,
  });

  final String title;
  final String url;
  final String snippet;

  String get domain {
    final host = Uri.tryParse(url)?.host ?? '';
    return host.replaceFirst(RegExp(r'^www\.'), '');
  }
}

/// Optional Brave Search API client used by the video AI assistant on demand
/// (fact-checking, external sources, or topics from videos without captions).
class WebSearchService {
  WebSearchService._();

  static final WebSearchService instance = WebSearchService._();

  static const _endpoint = 'https://api.search.brave.com/res/v1/web/search';
  static const int _maxCacheEntries = 40;

  final _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 15),
    ),
  );

  final Map<String, List<WebSearchResult>> _cache = {};

  /// Queries Brave Web Search and caches results in memory for the session.
  Future<List<WebSearchResult>> search({
    required String query,
    required String apiKey,
    String languageCode = 'pt',
    int count = 5,
    bool bypassCache = false,
  }) async {
    final cleanQuery = query.trim();
    final cleanKey = apiKey.trim();
    if (cleanQuery.isEmpty) return const [];
    if (cleanKey.isEmpty) {
      throw const WebSearchException('Chave da Brave Search API não configurada.');
    }

    final searchLang = _braveLang(languageCode);
    final cacheKey = '${cleanQuery.toLowerCase()}|$searchLang|$count';
    if (!bypassCache && _cache.containsKey(cacheKey)) {
      return _cache[cacheKey]!;
    }

    try {
      final response = await _dio.get<Map<String, dynamic>>(
        _endpoint,
        queryParameters: {
          'q': cleanQuery,
          'count': count.clamp(1, 10),
          if (searchLang.isNotEmpty) 'search_lang': searchLang,
        },
        options: Options(
          headers: {
            'Accept': 'application/json',
            'X-Subscription-Token': cleanKey,
          },
        ),
      );

      final data = response.data;
      final web = data?['web'];
      final rawResults = web is Map<String, dynamic> ? web['results'] : null;
      final results = <WebSearchResult>[];
      if (rawResults is List) {
        for (final item in rawResults) {
          if (item is! Map<String, dynamic>) continue;
          final title = _cleanHtml((item['title'] as String?) ?? '');
          final url = ((item['url'] as String?) ?? '').trim();
          final snippet = _cleanHtml((item['description'] as String?) ?? '');
          if (url.isEmpty || (title.isEmpty && snippet.isEmpty)) continue;
          results.add(
            WebSearchResult(
              title: title.isEmpty ? url : title,
              url: url,
              snippet: snippet,
            ),
          );
        }
      }

      _cache.remove(cacheKey);
      _cache[cacheKey] = List<WebSearchResult>.unmodifiable(results);
      while (_cache.length > _maxCacheEntries) {
        _cache.remove(_cache.keys.first);
      }
      return results;
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      if (code == 401 || code == 403) {
        throw const WebSearchException(
          'Chave da Brave Search API inválida ou sem permissão.',
        );
      }
      if (code == 429) {
        throw const WebSearchException(
          'Limite de requisições da Brave Search API atingido. Tente mais tarde.',
        );
      }
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.sendTimeout ||
          e.type == DioExceptionType.transformTimeout) {
        throw const WebSearchException(
          'Tempo esgotado ao pesquisar na web. Tente novamente.',
        );
      }
      throw WebSearchException(
        code != null
            ? 'Falha na busca web (HTTP $code).'
            : 'Não foi possível conectar à busca web.',
      );
    } catch (_) {
      throw const WebSearchException('Falha ao pesquisar na web.');
    }
  }

  Future<int> testKey(String apiKey) async {
    final results = await search(
      query: 'KevTube GitHub',
      apiKey: apiKey,
      count: 2,
      bypassCache: true,
    );
    return results.length;
  }

  String formatForPrompt(List<WebSearchResult> results) {
    if (results.isEmpty) return '';
    final buffer = StringBuffer();
    for (var i = 0; i < results.length; i++) {
      final r = results[i];
      buffer.writeln('[${i + 1}] ${r.title} (${r.domain})');
      buffer.writeln('URL: ${r.url}');
      if (r.snippet.isNotEmpty) {
        buffer.writeln('Snippet: ${r.snippet}');
      }
      buffer.writeln();
    }
    return buffer.toString().trim();
  }

  String _braveLang(String code) {
    final lower = code.trim().toLowerCase();
    if (lower.startsWith('pt')) return 'pt-br';
    if (lower.startsWith('en')) return 'en';
    if (lower.startsWith('es')) return 'es';
    if (lower.startsWith('fr')) return 'fr';
    if (lower.startsWith('de')) return 'de';
    if (lower.startsWith('it')) return 'it';
    if (lower.startsWith('ja')) return 'jp';
    if (lower.startsWith('ko')) return 'ko';
    if (lower.startsWith('zh')) return 'zh-hans';
    if (lower.startsWith('ru')) return 'ru';
    return '';
  }

  String _cleanHtml(String input) {
    if (input.isEmpty) return '';
    var text = input.replaceAll(RegExp(r'<[^>]*>'), '');
    text = text
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll('&nbsp;', ' ');
    text = text.replaceAllMapped(
      RegExp(r'&#(\d+);'),
      (m) {
        final code = int.tryParse(m.group(1) ?? '');
        return code != null ? String.fromCharCode(code) : '';
      },
    );
    text = text.replaceAllMapped(
      RegExp(r'&#x([0-9a-fA-F]+);'),
      (m) {
        final code = int.tryParse(m.group(1) ?? '', radix: 16);
        return code != null ? String.fromCharCode(code) : '';
      },
    );
    return text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }
}
