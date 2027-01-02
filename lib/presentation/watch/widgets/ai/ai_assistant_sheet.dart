import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:fluxtube/core/colors.dart';
import 'package:fluxtube/core/player/global_player_controller.dart';
import 'package:fluxtube/core/services/ai_provider_service.dart';
import 'package:fluxtube/core/services/ai_settings_service.dart';
import 'package:fluxtube/core/services/transcript_service.dart';
import 'package:fluxtube/core/services/video_ai_service.dart';
import 'package:fluxtube/domain/watch/models/newpipe/newpipe_subtitle.dart';
import 'package:fluxtube/presentation/settings/sub_screens/screen_settings_category.dart';
import 'package:fluxtube/presentation/settings/widgets/ai_settings_section.dart';

/// Bottom sheet opened by the AI chip in the watch action row. It exposes
/// three swipeable pages: Summary, Ask and Transcript.
class AiAssistantSheet extends StatefulWidget {
  const AiAssistantSheet({
    super.key,
    required this.videoId,
    required this.title,
    required this.description,
    required this.channelName,
    required this.subtitles,
    this.durationSeconds,
  });

  final String videoId;
  final String title;
  final String description;
  final String channelName;
  final List<NewPipeSubtitle>? subtitles;
  final int? durationSeconds;

  static Future<void> show(
    BuildContext context, {
    required String videoId,
    required String title,
    String? description,
    String? channelName,
    List<NewPipeSubtitle>? subtitles,
    int? durationSeconds,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: AppColors.scrim,
      builder: (_) => AiAssistantSheet(
        videoId: videoId,
        title: title,
        description: description ?? '',
        channelName: channelName ?? '',
        subtitles: subtitles,
        durationSeconds: durationSeconds,
      ),
    );
  }

  @override
  State<AiAssistantSheet> createState() => _AiAssistantSheetState();
}

class _AiAssistantSheetState extends State<AiAssistantSheet> {
  AiSettings? _settings;
  String _apiKey = '';
  bool _loadingConfig = true;

  String _appLocaleCode = 'en';
  bool _didBootstrap = false;

  List<TranscriptOption> _options = const [];
  TranscriptOption? _selectedTrack;
  VideoTranscript? _transcript;
  bool _loadingTranscript = true;
  String? _transcriptError;

  final PageController _pageController = PageController();
  int _page = 0;

  String? _summary;
  bool _summaryLoading = false;
  String? _summaryError;

  final TextEditingController _questionController = TextEditingController();
  final ScrollController _chatScrollController = ScrollController();
  final List<AiChatMessage> _chat = [];
  bool _asking = false;
  String? _askError;
  String? _lastQuestion;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _appLocaleCode = Localizations.localeOf(context).languageCode;
    if (!_didBootstrap) {
      _didBootstrap = true;
      unawaited(_bootstrap());
    }
  }

  @override
  void dispose() {
    _pageController.dispose();
    _questionController.dispose();
    _chatScrollController.dispose();
    super.dispose();
  }

  String get _effectiveLanguageCode {
    final settings = _settings;
    if (settings == null) return _appLocaleCode;
    return resolveAiLanguageCode(settings.languageCode, _appLocaleCode);
  }

  int get _currentPositionMs {
    final player = GlobalPlayerController();
    if (player.currentVideoId != widget.videoId) return 0;
    return player.livePosition.inMilliseconds;
  }

  int get _durationMs => (widget.durationSeconds ?? 0) * 1000;

  Future<void> _bootstrap() async {
    final settings = await AiSettingsService.instance.load();
    final apiKey = await AiSettingsService.instance.readApiKey();
    if (!mounted) return;
    setState(() {
      _settings = settings;
      _apiKey = apiKey;
      _loadingConfig = false;
    });

    _options = TranscriptService.instance.options(widget.subtitles);
    if (_options.isEmpty) {
      if (mounted) {
        setState(() {
          _loadingTranscript = false;
          _transcriptError = null;
        });
      }
      return;
    }
    final picked = TranscriptService.instance.pickDefault(
      widget.subtitles,
      _appLocaleCode,
    );
    if (picked != null) {
      await _loadTranscript(picked);
    }
  }

  Future<void> _loadTranscript(
    TranscriptOption option, {
    bool resetChat = false,
  }) async {
    if (!mounted) return;
    setState(() {
      _selectedTrack = option;
      _loadingTranscript = true;
      _transcriptError = null;
      _transcript = null;
      _summary = null;
      _summaryError = null;
      _summaryLoading = false;
      _askError = null;
      if (resetChat) _chat.clear();
    });
    try {
      final transcript = await TranscriptService.instance.load(
        option,
        videoId: widget.videoId,
      );
      if (!mounted) return;
      setState(() {
        _transcript = transcript;
        _loadingTranscript = false;
      });
      if (_settings?.isConfigured ?? false) {
        unawaited(_generateSummary());
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingTranscript = false;
        _transcriptError = e is TranscriptException
            ? e.message
            : 'Não foi possível carregar a transcrição do vídeo.';
      });
    }
  }

  Future<void> _generateSummary() async {
    if (_summaryLoading) return;
    final settings = _settings;
    final transcript = _transcript;
    if (settings == null || !settings.isConfigured || transcript == null) {
      return;
    }
    setState(() {
      _summaryLoading = true;
      _summaryError = null;
    });
    try {
      final result = await VideoAiService.instance.summarize(
        settings: settings,
        apiKey: _apiKey,
        title: widget.title,
        channelName: widget.channelName,
        description: widget.description,
        transcript: transcript,
        positionMs: _currentPositionMs,
        durationMs: _durationMs,
        languageCode: _effectiveLanguageCode,
      );
      if (!mounted) return;
      setState(() {
        _summary = result;
        _summaryLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _summaryError =
            e is AiException ? e.message : 'Falha ao gerar o resumo do vídeo.';
        _summaryLoading = false;
      });
    }
  }

  Future<void> _askQuestion([String? presetQuestion]) async {
    if (_asking) return;
    final question = (presetQuestion ?? _questionController.text).trim();
    if (question.isEmpty) return;
    final settings = _settings;
    final transcript = _transcript;
    if (settings == null || !settings.isConfigured) {
      await _openSettings();
      return;
    }
    if (transcript == null) return;

    final history = List<AiChatMessage>.from(_chat);
    _questionController.clear();
    setState(() {
      _chat.add(AiChatMessage(role: 'user', content: question));
      _asking = true;
      _askError = null;
      _lastQuestion = question;
    });
    _scrollChatToBottom();
    try {
      final answer = await VideoAiService.instance.ask(
        settings: settings,
        apiKey: _apiKey,
        title: widget.title,
        channelName: widget.channelName,
        description: widget.description,
        transcript: transcript,
        positionMs: _currentPositionMs,
        durationMs: _durationMs,
        languageCode: _effectiveLanguageCode,
        question: question,
        history: history,
      );
      if (!mounted) return;
      setState(() {
        _chat.add(AiChatMessage(role: 'assistant', content: answer));
        _asking = false;
      });
      _scrollChatToBottom();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _askError =
            e is AiException ? e.message : 'Falha ao perguntar à IA.';
        _asking = false;
      });
      _scrollChatToBottom();
    }
  }

  Future<void> _retryLastQuestion() async {
    final last = _lastQuestion;
    if (last == null || _asking) return;
    if (_chat.isNotEmpty &&
        _chat.last.role == 'user' &&
        _chat.last.content == last) {
      setState(() {
        _chat.removeLast();
        _askError = null;
      });
    }
    await _askQuestion(last);
  }

  void _scrollChatToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_chatScrollController.hasClients) return;
      _chatScrollController.animateTo(
        _chatScrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  void _seek(int milliseconds) {
    unawaited(GlobalPlayerController().seekTo(
      Duration(milliseconds: milliseconds.clamp(0, 1 << 31).toInt()),
    ));
  }

  Future<void> _copyText(String text, String confirmation) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
        content: Text(confirmation),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
      ));
  }

  Future<void> _openSettings() async {
    final navigator = Navigator.of(context, rootNavigator: true);
    navigator.pop();
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => const ScreenSettingsCategory(
          title: 'Inteligência Artificial',
          children: [AiSettingsSection()],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final media = MediaQuery.of(context);
    final keyboard = media.viewInsets.bottom;
    final availableHeight = media.size.height - keyboard;
    final height =
        (availableHeight * 0.84).clamp(320.0, media.size.height * 0.88).toDouble();

    return Padding(
      padding: EdgeInsets.only(bottom: keyboard),
      child: Container(
        height: height,
        decoration: BoxDecoration(
          color: scheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        ),
        child: SafeArea(
          top: false,
          child: _loadingConfig
              ? const Center(child: CircularProgressIndicator())
              : (_settings == null || !_settings!.isConfigured)
                  ? _buildSetup(theme)
                  : _buildAssistant(theme),
        ),
      ),
    );
  }

  Widget _buildSetup(ThemeData theme) {
    final scheme = theme.colorScheme;
    return Column(
      children: [
        _dragHandle(scheme),
        Expanded(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      color: scheme.primary.withValues(alpha: 0.14),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.auto_awesome_rounded,
                      color: scheme.primary,
                      size: 30,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'IA no KevTube',
                    style: theme.textTheme.titleLarge
                        ?.copyWith(fontWeight: FontWeight.w700),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Conecte um provedor compatível com OpenAI — OpenRouter, '
                    'OpenAI, Groq ou seu próprio endpoint e chave — para '
                    'resumir o vídeo, perguntar sobre ele e ver a transcrição.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    onPressed: _openSettings,
                    icon: const Icon(Icons.tune_rounded, size: 18),
                    label: const Text('Configurar IA'),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'A chave fica somente neste aparelho.',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _dragHandle(ColorScheme scheme) {
    return Container(
      margin: const EdgeInsets.only(top: 10, bottom: 6),
      width: 40,
      height: 4,
      decoration: BoxDecoration(
        color: scheme.outlineVariant,
        borderRadius: BorderRadius.circular(4),
      ),
    );
  }

  Widget _buildAssistant(ThemeData theme) {
    final scheme = theme.colorScheme;
    return Column(
      children: [
        _dragHandle(scheme),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.auto_awesome_rounded,
                  color: scheme.primary,
                  size: 18,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Assistente IA',
                      style: theme.textTheme.titleSmall
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    Text(
                      _settings!.model,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Configurar IA',
                onPressed: _openSettings,
                icon: Icon(
                  Icons.tune_rounded,
                  size: 20,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Container(
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(24),
            ),
            child: Row(
              children: [
                Expanded(
                  child: _AiTab(
                    label: 'Resumir',
                    icon: Icons.auto_awesome_rounded,
                    selected: _page == 0,
                    onTap: () => _goToPage(0),
                  ),
                ),
                Expanded(
                  child: _AiTab(
                    label: 'Perguntar',
                    icon: Icons.chat_bubble_outline_rounded,
                    selected: _page == 1,
                    onTap: () => _goToPage(1),
                  ),
                ),
                Expanded(
                  child: _AiTab(
                    label: 'Transcrição',
                    icon: Icons.subtitles_outlined,
                    selected: _page == 2,
                    onTap: () => _goToPage(2),
                  ),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: PageView(
            controller: _pageController,
            onPageChanged: (index) => setState(() => _page = index),
            children: [
              _buildSummaryPage(theme),
              _buildAskPage(theme),
              _buildTranscriptPage(theme),
            ],
          ),
        ),
      ],
    );
  }

  void _goToPage(int index) {
    if (!_pageController.hasClients) return;
    _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  Widget _centeredMessage({
    required IconData icon,
    required String title,
    required String message,
    Widget? action,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 42, color: scheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(
              title,
              style: theme.textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w700),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 6),
            Text(
              message,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
                height: 1.4,
              ),
              textAlign: TextAlign.center,
            ),
            if (action != null) ...[
              const SizedBox(height: 16),
              action,
            ],
          ],
        ),
      ),
    );
  }

  Widget _loadingView(String label) {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(strokeWidth: 2.5),
          const SizedBox(height: 12),
          Text(
            label,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryPage(ThemeData theme) {
    final scheme = theme.colorScheme;
    if (_loadingTranscript) return _loadingView('Preparando a transcrição...');
    if (_transcript == null) return _buildNoTranscript();
    if (_summaryLoading) return _loadingView('Resumindo o vídeo...');
    if (_summaryError != null) {
      return _centeredMessage(
        icon: Icons.error_outline_rounded,
        title: 'Não foi possível gerar o resumo',
        message: _summaryError!,
        action: FilledButton.icon(
          onPressed: _generateSummary,
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Tentar novamente'),
        ),
      );
    }
    final summary = _summary;
    if (summary == null || summary.trim().isEmpty) {
      return _centeredMessage(
        icon: Icons.auto_awesome_rounded,
        title: 'Resumo do vídeo',
        message: 'Gere um resumo com os pontos principais e os tempos citados.',
        action: FilledButton.icon(
          onPressed: _generateSummary,
          icon: const Icon(Icons.auto_awesome_rounded, size: 18),
          label: const Text('Resumir vídeo'),
        ),
      );
    }
    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
            child: _AiRichText(text: summary, onSeek: _seek),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: Row(
            children: [
              TextButton.icon(
                onPressed: () => _copyText(summary, 'Resumo copiado.'),
                icon: const Icon(Icons.copy_rounded, size: 16),
                label: const Text('Copiar'),
              ),
              const Spacer(),
              OutlinedButton.icon(
                onPressed: _generateSummary,
                icon: const Icon(Icons.refresh_rounded, size: 17),
                label: const Text('Gerar novamente'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: scheme.onSurfaceVariant,
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildNoTranscript() {
    final canRetry = _selectedTrack != null;
    return _centeredMessage(
      icon: Icons.closed_caption_off_rounded,
      title: 'Sem transcrição disponível',
      message: _transcriptError ??
          'Este vídeo não tem legenda/transcrição. A IA precisa de uma transcrição para resumir ou responder sobre o conteúdo.',
      action: canRetry
          ? OutlinedButton.icon(
              onPressed: _loadingTranscript
                  ? null
                  : () => _loadTranscript(_selectedTrack!),
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Tentar novamente'),
            )
          : null,
    );
  }

  Widget _buildAskPage(ThemeData theme) {
    final scheme = theme.colorScheme;
    if (_loadingTranscript) return _loadingView('Preparando a transcrição...');
    if (_transcript == null) return _buildNoTranscript();

    final itemCount = _chat.length + (_asking ? 1 : 0);
    return Column(
      children: [
        Expanded(
          child: _chat.isEmpty && !_asking
              ? _buildAskIntro(theme)
              : ListView.builder(
                  controller: _chatScrollController,
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                  itemCount: itemCount,
                  itemBuilder: (context, index) {
                    if (index >= _chat.length) {
                      return _AssistantBubble(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              'Pensando...',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      );
                    }
                    final message = _chat[index];
                    if (message.role == 'user') {
                      return _UserBubble(text: message.content);
                    }
                    return _AssistantBubble(
                      child: _AiRichText(
                        text: message.content,
                        onSeek: _seek,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontSize: 14,
                          height: 1.4,
                          color: scheme.onSurface,
                        ),
                      ),
                    );
                  },
                ),
        ),
        if (_askError != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: scheme.error.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _askError!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.error,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: _asking ? null : _retryLastQuestion,
                    child: const Text('Tentar'),
                  ),
                ],
              ),
            ),
          ),
        _buildAskInput(theme),
      ],
    );
  }

  Widget _buildAskIntro(ThemeData theme) {
    final scheme = theme.colorScheme;
    const prompts = [
      'Do que se trata o vídeo?',
      'Quais são os pontos principais?',
      'Me explique de forma simples',
    ];
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
      children: [
        const SizedBox(height: 8),
        Icon(
          Icons.chat_bubble_outline_rounded,
          size: 36,
          color: scheme.onSurfaceVariant,
        ),
        const SizedBox(height: 10),
        Text(
          'Pergunte sobre este vídeo',
          textAlign: TextAlign.center,
          style: theme.textTheme.titleMedium
              ?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 4),
        Text(
          'A IA lê a transcrição e responde no idioma escolhido nas configurações.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
            height: 1.35,
          ),
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.center,
          children: prompts
              .map((prompt) => ActionChip(
                    label: Text(prompt),
                    onPressed: _asking ? null : () => _askQuestion(prompt),
                    backgroundColor: scheme.surfaceContainerHigh,
                    side: BorderSide.none,
                    labelStyle: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ))
              .toList(),
        ),
      ],
    );
  }

  Widget _buildAskInput(ThemeData theme) {
    final scheme = theme.colorScheme;
    final canSend =
        !_asking && _questionController.text.trim().isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: TextField(
              controller: _questionController,
              minLines: 1,
              maxLines: 4,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _askQuestion(),
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: 'Pergunte sobre o vídeo...',
                isDense: true,
                filled: true,
                fillColor: scheme.surfaceContainerHigh,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(22),
                  borderSide: BorderSide.none,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(22),
                  borderSide: BorderSide.none,
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(22),
                  borderSide:
                      BorderSide(color: scheme.primary, width: 1.2),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          IconButton.filled(
            onPressed: canSend ? () => _askQuestion() : null,
            style: IconButton.styleFrom(
              backgroundColor: scheme.primary,
              foregroundColor: scheme.onPrimary,
              disabledBackgroundColor: scheme.surfaceContainerHigh,
              disabledForegroundColor: scheme.onSurfaceVariant,
            ),
            icon: const Icon(Icons.arrow_upward_rounded, size: 20),
          ),
        ],
      ),
    );
  }

  Widget _buildTranscriptPage(ThemeData theme) {
    final scheme = theme.colorScheme;
    if (_loadingTranscript) return _loadingView('Carregando transcrição...');
    if (_transcript == null) return _buildNoTranscript();
    final transcript = _transcript!;
    return Column(
      children: [
        if (_options.length > 1)
          SizedBox(
            height: 42,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: _options.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final option = _options[index];
                final selected = option.index == _selectedTrack?.index;
                return ChoiceChip(
                  label: Text(option.chipLabel),
                  selected: selected,
                  showCheckmark: false,
                  selectedColor: scheme.primary.withValues(alpha: 0.18),
                  backgroundColor: scheme.surfaceContainerHigh,
                  side: BorderSide(
                    color: selected ? scheme.primary : Colors.transparent,
                  ),
                  labelStyle: TextStyle(
                    fontSize: 12,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                    color: selected ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                  onSelected: (_) {
                    if (selected || _loadingTranscript) return;
                    _loadTranscript(option, resetChat: true);
                  },
                );
              },
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 2, 20, 2),
            child: Row(
              children: [
                Icon(
                  Icons.subtitles_outlined,
                  size: 16,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Text(
                  _selectedTrack?.label ?? 'Transcrição',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 2, 10, 2),
          child: Row(
            children: [
              Text(
                '${transcript.cues.length} trechos · toque para ir ao vídeo',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  fontSize: 11.5,
                ),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: () =>
                    _copyText(transcript.timedText, 'Transcrição copiada.'),
                icon: const Icon(Icons.copy_rounded, size: 15),
                label: const Text('Copiar'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
            itemCount: transcript.cues.length,
            itemBuilder: (context, index) {
              final cue = transcript.cues[index];
              return InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => _seek(cue.startMs),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 48,
                        child: Text(
                          formatTranscriptTime(cue.startMs),
                          style: TextStyle(
                            color: scheme.primary,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          cue.text,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontSize: 14,
                            height: 1.35,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _AiTab extends StatelessWidget {
  const _AiTab({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        height: 34,
        decoration: BoxDecoration(
          color: selected ? scheme.primary : Colors.transparent,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 15,
              color: selected ? scheme.onPrimary : scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: selected ? scheme.onPrimary : scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _UserBubble extends StatelessWidget {
  const _UserBubble({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        margin: const EdgeInsets.only(bottom: 10, left: 44),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
        decoration: BoxDecoration(
          color: scheme.primary.withValues(alpha: 0.16),
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(16),
            topRight: Radius.circular(16),
            bottomLeft: Radius.circular(16),
            bottomRight: Radius.circular(4),
          ),
        ),
        child: Text(
          text,
          style: theme.textTheme.bodyMedium?.copyWith(
            fontSize: 14,
            height: 1.35,
            color: scheme.onSurface,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _AssistantBubble extends StatelessWidget {
  const _AssistantBubble({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 10, right: 28),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHigh,
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(16),
            topRight: Radius.circular(16),
            bottomLeft: Radius.circular(4),
            bottomRight: Radius.circular(16),
          ),
        ),
        child: child,
      ),
    );
  }
}

/// Renders AI text with basic `**bold**` support and clickable timestamps
/// (e.g. `(1:23)`) that seek the player.
class _AiRichText extends StatelessWidget {
  const _AiRichText({
    required this.text,
    required this.onSeek,
    this.style,
  });

  final String text;
  final void Function(int ms) onSeek;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final baseStyle = style ??
        theme.textTheme.bodyMedium?.copyWith(
          fontSize: 14.5,
          height: 1.45,
          color: scheme.onSurface,
        );
    final linkStyle = baseStyle?.copyWith(
      color: scheme.primary,
      fontWeight: FontWeight.w700,
      decoration: TextDecoration.underline,
      decorationColor: scheme.primary,
    );

    final spans = <InlineSpan>[];
    final boldRegex = RegExp(r'\*\*(.+?)\*\*', dotAll: true);

    void addPlain(String segment, {required bool bold}) {
      if (segment.isEmpty) return;
      final timeRegex = RegExp(r'\b(\d{1,2}:\d{2}(?::\d{2})?)\b');
      var cursor = 0;
      for (final match in timeRegex.allMatches(segment)) {
        if (match.start > cursor) {
          spans.add(TextSpan(
            text: segment.substring(cursor, match.start),
            style: bold ? const TextStyle(fontWeight: FontWeight.w700) : null,
          ));
        }
        final raw = match.group(1)!;
        final ms = _parseTimeMs(raw);
        if (ms == null) {
          spans.add(TextSpan(text: raw));
        } else {
          spans.add(WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: GestureDetector(
              onTap: () => onSeek(ms),
              child: Text(raw, style: linkStyle),
            ),
          ));
        }
        cursor = match.end;
      }
      if (cursor < segment.length) {
        spans.add(TextSpan(
          text: segment.substring(cursor),
          style: bold ? const TextStyle(fontWeight: FontWeight.w700) : null,
        ));
      }
    }

    var cursor = 0;
    for (final match in boldRegex.allMatches(text)) {
      if (match.start > cursor) {
        addPlain(text.substring(cursor, match.start), bold: false);
      }
      addPlain(match.group(1) ?? '', bold: true);
      cursor = match.end;
    }
    if (cursor < text.length) {
      addPlain(text.substring(cursor), bold: false);
    }

    return Text.rich(
      TextSpan(style: baseStyle, children: spans),
    );
  }

  int? _parseTimeMs(String raw) {
    final parts = raw.split(':');
    if (parts.length == 2) {
      final minutes = int.tryParse(parts[0]);
      final seconds = int.tryParse(parts[1]);
      if (minutes == null || seconds == null) return null;
      return ((minutes * 60) + seconds) * 1000;
    }
    if (parts.length == 3) {
      final hours = int.tryParse(parts[0]);
      final minutes = int.tryParse(parts[1]);
      final seconds = int.tryParse(parts[2]);
      if (hours == null || minutes == null || seconds == null) return null;
      return ((hours * 3600) + (minutes * 60) + seconds) * 1000;
    }
    return null;
  }
}
