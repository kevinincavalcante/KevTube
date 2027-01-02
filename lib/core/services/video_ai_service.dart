import 'package:fluxtube/core/services/ai_provider_service.dart';
import 'package:fluxtube/core/services/transcript_service.dart';
import 'package:fluxtube/core/services/ai_settings_service.dart';
import 'package:fluxtube/core/services/web_search_service.dart';

/// Builds the video-aware prompts (title, channel, description, optional
/// timestamped transcript and optional Brave Search results) and asks the
/// configured OpenAI-compatible provider.
class VideoAiService {
  VideoAiService._();

  static final VideoAiService instance = VideoAiService._();

  static const int maxTranscriptChars = 100000;

  static final RegExp _suggestWebRegex = RegExp(
    r'\[SUGGEST_WEB:\s*([^\]]+)\]',
    caseSensitive: false,
  );

  /// Detects when the user explicitly asks to search/verify on the web.
  bool shouldSearchWebDirectly(String question) {
    final lower = question.trim().toLowerCase();
    const hints = [
      'pesquis',
      'busca na web',
      'buscar na web',
      'procura na web',
      'na internet',
      'no google',
      'fontes',
      'mais fonte',
      'outra fonte',
      'outras fontes',
      'veridic',
      'verídic',
      'é verdade',
      'eh verdade',
      'checar',
      'verificar',
      'confirma',
      'fact check',
      'search the web',
      'search online',
      'look up',
      'check online',
      'sources',
    ];
    return hints.any(lower.contains);
  }

  /// Extracts an optional `[SUGGEST_WEB: query]` marker emitted by the model
  /// when the answer isn't found in the video and web search is available.
  ({String cleanText, String? suggestedQuery}) parseWebSuggestion(
    String rawText,
  ) {
    final match = _suggestWebRegex.firstMatch(rawText);
    if (match == null) {
      return (cleanText: rawText.trim(), suggestedQuery: null);
    }
    final query = match.group(1)?.trim().replaceAll('"', '');
    final clean = rawText.replaceAll(_suggestWebRegex, '').trim();
    return (
      cleanText: clean,
      suggestedQuery: (query != null && query.isNotEmpty) ? query : null,
    );
  }

  String _systemPrompt(
    String responseLanguageName, {
    required bool hasTranscript,
    required bool webSearchAvailable,
    required bool hasWebResults,
  }) {
    final buffer = StringBuffer()
      ..write(
        'You are KevTube AI, an assistant inside a YouTube client. '
        'You answer questions about one specific video using its title, '
        'channel, description',
      )
      ..write(hasTranscript ? ' and timestamped transcript. ' : '. ')
      ..write(
        'IMPORTANT LANGUAGE RULE: Always write EVERY answer in '
        '$responseLanguageName, regardless of the language of the video, '
        'the transcript, the title, or the user question. Never switch to '
        'another language unless the user explicitly asks you to. '
        'The viewer may not understand the original language of the video, '
        'so translate/explain anything needed in $responseLanguageName. '
        'Be concise: short paragraphs and "- " bullets for lists. '
        'Avoid Markdown formatting other than "- " bullets. ',
      );

    if (hasTranscript) {
      buffer.write(
        'Cite the transcript timestamps that support each point in parentheses, '
        'like (1:23) or (1:23 - 2:05). ',
      );
    } else {
      buffer.write(
        'This video has NO transcript available. Never invent timestamps or '
        'claim the creator said something not shown in the metadata/web results. ',
      );
    }

    if (hasWebResults) {
      buffer.write(
        'Web search results are provided below. Clearly separate what comes '
        'from the video versus what comes from external web sources. Cite web '
        'sources using bracketed numbers like [1] or [2]. ',
      );
    } else if (webSearchAvailable) {
      buffer.write(
        'If the video context does NOT answer the user question (or if they '
        'ask to verify facts / find external sources) and you have no web '
        'results yet, state that briefly and append this exact marker on the '
        'last line so the app can offer a one-tap web search button: '
        '[SUGGEST_WEB: short search query]. Only emit this marker when a web '
        'search would actually help. ',
      );
    }

    if (!hasTranscript && !hasWebResults) {
      buffer.write(
        'If the available metadata does not contain the answer, say that '
        'briefly instead of inventing details.',
      );
    } else if (!hasWebResults) {
      buffer.write(
        'If the transcript does not contain the answer, say that briefly '
        'instead of inventing details.',
      );
    }
    return buffer.toString();
  }

  String _contextBlock({
    required String title,
    required String channelName,
    required String description,
    VideoTranscript? transcript,
    required int positionMs,
    required int durationMs,
    required String responseLanguageName,
    List<WebSearchResult> webResults = const [],
  }) {
    final buffer = StringBuffer();
    buffer.writeln(
        'Title: ${title.trim().isEmpty ? '(unknown)' : title.trim()}');
    buffer.writeln(
        'Channel: ${channelName.trim().isEmpty ? '(unknown)' : channelName.trim()}');
    final cleanDescription = description.trim();
    if (cleanDescription.isNotEmpty) {
      final shortDescription = cleanDescription.length > 4000
          ? '${cleanDescription.substring(0, 4000)}...'
          : cleanDescription;
      buffer.writeln('\nDescription:\n$shortDescription');
    }
    buffer.writeln(
      '\nResponse language required: $responseLanguageName '
      '(translate/explain in this language).',
    );
    if (transcript != null) {
      final excerpt = transcript.excerpt(
        maxChars: maxTranscriptChars,
        positionMs: positionMs,
        durationMs: durationMs,
      );
      buffer.writeln(
          'Transcript language: ${transcript.languageCode}'
          '${transcript.autoGenerated ? ' (auto-generated captions)' : ''}');
      if (excerpt.truncated) {
        final from = formatTranscriptTime(excerpt.fromMs ?? 0);
        final to = formatTranscriptTime(excerpt.toMs ?? durationMs);
        final at = formatTranscriptTime(positionMs);
        buffer.writeln(
            '\nNote: this is a long video. The transcript below is only the part '
            'around where the viewer is now ($at), from $from to $to. '
            'If a question needs another part, say so briefly.');
      }
      buffer.writeln(
          '\nTranscript (each line starts with its time):\n${excerpt.text}');
    } else {
      buffer.writeln('\nTranscript: (not available for this video)');
    }

    if (webResults.isNotEmpty) {
      buffer.writeln('\nWeb search results:');
      buffer.writeln(WebSearchService.instance.formatForPrompt(webResults));
    }
    return buffer.toString();
  }

  Future<String> summarize({
    required AiSettings settings,
    required String apiKey,
    required String title,
    required String channelName,
    required String description,
    VideoTranscript? transcript,
    required int positionMs,
    required int durationMs,
    required String languageCode,
    List<WebSearchResult> webResults = const [],
    bool webSearchAvailable = false,
  }) {
    final languageName = aiLanguagePromptName(languageCode);
    final context = _contextBlock(
      title: title,
      channelName: channelName,
      description: description,
      transcript: transcript,
      positionMs: positionMs,
      durationMs: durationMs,
      responseLanguageName: languageName,
      webResults: webResults,
    );
    final task = transcript != null
        ? 'Task: summarize this video in $languageName. '
            'Start with a short overview in 2-4 sentences, then list the main '
            'points as "- " bullets with timestamps like (1:23).'
        : 'Task: this video has no transcript. Using the title, description'
            '${webResults.isNotEmpty ? ' and web search results' : ''}, '
            'explain the topic clearly in $languageName. Start by stating '
            'briefly that the video has no captions'
            '${webResults.isNotEmpty ? ' and that this overview uses web sources [1], [2].' : '.'} '
            'Use a short paragraph followed by "- " bullets.';
    final messages = <AiChatMessage>[
      AiChatMessage(
        role: 'system',
        content: _systemPrompt(
          languageName,
          hasTranscript: transcript != null,
          webSearchAvailable: webSearchAvailable,
          hasWebResults: webResults.isNotEmpty,
        ),
      ),
      AiChatMessage(
        role: 'user',
        content: '$context\n\n$task',
      ),
    ];
    return AiProviderService.instance.chat(
      settings: settings,
      apiKey: apiKey,
      messages: messages,
    );
  }

  Future<String> ask({
    required AiSettings settings,
    required String apiKey,
    required String title,
    required String channelName,
    required String description,
    VideoTranscript? transcript,
    required int positionMs,
    required int durationMs,
    required String languageCode,
    required String question,
    List<AiChatMessage> history = const [],
    List<WebSearchResult> webResults = const [],
    bool webSearchAvailable = false,
  }) {
    final languageName = aiLanguagePromptName(languageCode);
    final context = _contextBlock(
      title: title,
      channelName: channelName,
      description: description,
      transcript: transcript,
      positionMs: positionMs,
      durationMs: durationMs,
      responseLanguageName: languageName,
      webResults: webResults,
    );
    final trimmedHistory =
        history.length > 12 ? history.sublist(history.length - 12) : history;
    final messages = <AiChatMessage>[
      AiChatMessage(
        role: 'system',
        content: _systemPrompt(
          languageName,
          hasTranscript: transcript != null,
          webSearchAvailable: webSearchAvailable,
          hasWebResults: webResults.isNotEmpty,
        ),
      ),
      AiChatMessage(role: 'user', content: context),
      AiChatMessage(
        role: 'assistant',
        content:
            'I have the video context and will answer only in $languageName.',
      ),
      ...trimmedHistory,
      AiChatMessage(role: 'user', content: question.trim()),
    ];
    return AiProviderService.instance.chat(
      settings: settings,
      apiKey: apiKey,
      messages: messages,
    );
  }
}
