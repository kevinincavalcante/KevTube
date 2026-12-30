import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:fluxtube/core/kev_theme.dart';
import 'package:fluxtube/domain/watch/models/newpipe/newpipe_live_chat_resp.dart';
import 'package:fluxtube/core/services/log_collector.dart';
import 'package:fluxtube/infrastructure/grayjay/grayjay_channel.dart';
import 'package:fluxtube/infrastructure/smarttube/smarttube_channel.dart';
import 'package:fluxtube/widgets/thumbnail_image.dart';

/// UI strings for the live-chat panel, keyed by language code (feature-local
/// strings pattern, see comment_translation_service.dart).
class LiveChatStrings {
  final String liveChat;
  final String connecting;
  final String loadFailed;
  final String retry;
  final String noMessagesYet;

  const LiveChatStrings({
    required this.liveChat,
    required this.connecting,
    required this.loadFailed,
    required this.retry,
    this.noMessagesYet = 'No messages yet. Be the first to comment!',
  });
}

const _enLiveChatStrings = LiveChatStrings(
  liveChat: 'Live chat',
  connecting: 'Connecting to chat…',
  loadFailed: 'Could not load the live chat.',
  retry: 'Retry',
);

const _liveChatStringsByLanguage = <String, LiveChatStrings>{
  'pt': LiveChatStrings(
    liveChat: 'Chat ao vivo',
    connecting: 'Conectando ao chat…',
    loadFailed: 'Não foi possível carregar o chat ao vivo.',
    retry: 'Tentar de novo',
    noMessagesYet: 'Nenhuma mensagem ainda. Seja o primeiro a comentar!',
  ),
  'es': LiveChatStrings(
    liveChat: 'Chat en vivo',
    connecting: 'Conectando al chat…',
    loadFailed: 'No se pudo cargar el chat en vivo.',
    retry: 'Reintentar',
  ),
  'fr': LiveChatStrings(
    liveChat: 'Chat en direct',
    connecting: 'Connexion au chat…',
    loadFailed: 'Impossible de charger le chat en direct.',
    retry: 'Réessayer',
  ),
  'de': LiveChatStrings(
    liveChat: 'Live-Chat',
    connecting: 'Verbinde mit Chat…',
    loadFailed: 'Live-Chat konnte nicht geladen werden.',
    retry: 'Erneut versuchen',
  ),
  'it': LiveChatStrings(
    liveChat: 'Chat dal vivo',
    connecting: 'Connessione alla chat…',
    loadFailed: 'Impossibile caricare la chat dal vivo.',
    retry: 'Riprova',
  ),
  'ru': LiveChatStrings(
    liveChat: 'Чат прямой трансляции',
    connecting: 'Подключение к чату…',
    loadFailed: 'Не удалось загрузить чат прямой трансляции.',
    retry: 'Повторить',
  ),
  'uk': LiveChatStrings(
    liveChat: 'Чат прямої трансляції',
    connecting: 'Підключення до чату…',
    loadFailed: 'Не вдалося завантажити чат прямої трансляції.',
    retry: 'Спробувати ще раз',
  ),
  'pl': LiveChatStrings(
    liveChat: 'Czat na żywo',
    connecting: 'Łączenie z czatem…',
    loadFailed: 'Nie udało się wczytać czatu na żywo.',
    retry: 'Spróbuj ponownie',
  ),
  'ar': LiveChatStrings(
    liveChat: 'الدردشة المباشرة',
    connecting: 'جارٍ الاتصال بالدردشة…',
    loadFailed: 'تعذّر تحميل الدردشة المباشرة.',
    retry: 'إعادة المحاولة',
  ),
  'ja': LiveChatStrings(
    liveChat: 'ライブチャット',
    connecting: 'チャットに接続中…',
    loadFailed: 'ライブチャットを読み込めませんでした。',
    retry: '再試行',
  ),
  'ko': LiveChatStrings(
    liveChat: '실시간 채팅',
    connecting: '채팅 연결 중…',
    loadFailed: '실시간 채팅을 불러올 수 없습니다.',
    retry: '다시 시도',
  ),
  'zh': LiveChatStrings(
    liveChat: '直播聊天',
    connecting: '正在连接聊天…',
    loadFailed: '无法加载直播聊天。',
    retry: '重试',
  ),
};

LiveChatStrings liveChatStringsFor(String languageCode) =>
    _liveChatStringsByLanguage[languageCode.toLowerCase()] ??
    _enLiveChatStrings;

/// Read-only live-chat panel for live streams (SmartTube V2 polling).
///
/// Polls with the server-provided wait hint, sticks to the bottom while
/// the reader is near it, and un-sticks when they scroll up. Sending
/// messages is out of scope for this iteration (requires a signed-in
/// SmartTube session).
class LiveChatPanel extends StatefulWidget {
  const LiveChatPanel({super.key, required this.videoId, this.onClose});

  final String videoId;
  final VoidCallback? onClose;

  @override
  State<LiveChatPanel> createState() => _LiveChatPanelState();
}

class _LiveChatPanelState extends State<LiveChatPanel> {
  static const _maxMessages = 250;

  final _scrollController = ScrollController();
  final _inputController = TextEditingController();
  final _messages = <LiveChatMessage>[];
  String? _nextKey;
  Timer? _timer;
  bool _loading = true;
  bool _error = false;
  bool _stickBottom = true;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _start();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _inputController.dispose();
    super.dispose();
  }

  Future<void> _sendMessage() async {
    final text = _inputController.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    final res = await GrayJayChannel.sendLiveChatMessage(
      videoId: widget.videoId,
      message: text,
    );
    if (!mounted) return;
    setState(() => _sending = false);

    if (res['ok'] == true) {
      LogCollector().log(
        '[LIVE_CHAT] sent ok for ${widget.videoId}',
        tag: 'LIVE_CHAT',
      );
      _inputController.clear();
      _stickBottom = true;
      // Echo locally right away — YouTube Top Chat often omits your own message.
      final nowUs = DateTime.now().microsecondsSinceEpoch;
      setState(() {
        _messages.add(
          LiveChatMessage(
            id: 'local_$nowUs',
            author: 'Você',
            text: text,
            timestampUs: nowUs,
          ),
        );
        if (_messages.length > _maxMessages) {
          _messages.removeRange(0, _messages.length - _maxMessages);
        }
        _error = false;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scrollController.hasClients) {
          _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
        }
      });
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          const SnackBar(
            content: Text('Mensagem enviada!'),
            duration: Duration(seconds: 2),
          ),
        );
      unawaited(_poll());
      return;
    }

    final error = (res['error'] as String?) ?? 'Falha ao enviar mensagem.';
    final needsWebLogin = res['needsWebLogin'] == true;
    LogCollector().log(
      '[LIVE_CHAT] send failed (${widget.videoId}): needsWebLogin=$needsWebLogin error=$error',
      tag: 'LIVE_CHAT',
    );

    if (needsWebLogin) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(
            content:
                const Text('Entre na conta Google (Web) para enviar no chat.'),
            action: SnackBarAction(
              label: 'Entrar',
              onPressed: () {
                GrayJayChannel.startLogin();
              },
            ),
          ),
        );
      return;
    }

    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(error),
          duration: const Duration(seconds: 4),
        ),
      );
  }

  Widget _buildComposer() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 4, 0, 8),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _inputController,
              maxLength: 200,
              maxLines: 1,
              enabled: !_sending,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _sendMessage(),
              style: const TextStyle(fontSize: 14),
              decoration: InputDecoration(
                hintText: 'Enviar mensagem no chat…',
                counterText: '',
                isDense: true,
                filled: true,
                fillColor: KevTheme.surfaceElevated,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(22),
                  borderSide: const BorderSide(color: KevTheme.borderSubtle),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(22),
                  borderSide: const BorderSide(color: KevTheme.borderSubtle),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(22),
                  borderSide: const BorderSide(color: KevTheme.accent),
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          IconButton(
            onPressed: _sending ? null : _sendMessage,
            icon: _sending
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.send_rounded),
            color: KevTheme.accent,
            tooltip: 'Enviar',
          ),
        ],
      ),
    );
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    _stickBottom = position.pixels >= position.maxScrollExtent - 96;
  }

  Future<void> _start() async {
    LogCollector().log(
        '[KevTube] LiveChat start requested for ${widget.videoId}',
        tag: 'SMARTTUBE');
    setState(() {
      _loading = _messages.isEmpty;
      _error = false;
    });
    try {
      final page = await SmartTubeChannel.getLiveChatStart(widget.videoId)
          .timeout(const Duration(seconds: 40));
      _apply(page);
    } catch (e) {
      LogCollector()
          .log('[KevTube] LiveChat start(${widget.videoId}) failed: $e',
              tag: 'SMARTTUBE');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = true;
      });
      _schedule(3000);
    }
  }

  Future<void> _poll() async {
    final key = _nextKey;
    if (key == null || key.isEmpty) {
      _schedule(3000);
      return;
    }
    try {
      final page = await SmartTubeChannel.getLiveChat(key)
          .timeout(const Duration(seconds: 40));
      _apply(page);
    } catch (e) {
      LogCollector()
          .log('[KevTube] LiveChat poll failed: $e', tag: 'SMARTTUBE');
      if (!mounted) return;
      setState(() => _error = true);
      _schedule(3000);
    }
  }

  void _apply(LiveChatPage page) {
    if (!mounted) return;
    LogCollector().log(
        '[KevTube] LiveChat page: ${page.messages.length} messages, '
        'removals=${page.removals.length}, '
        'nextKey=${page.nextKey != null}, waitMs=${page.waitMs}',
        tag: 'SMARTTUBE');
    setState(() {
      _loading = false;
      _nextKey = page.nextKey;
      if (page.removals.isNotEmpty) {
        final removedIds = page.removals.toSet();
        _messages.removeWhere(
            (m) => m.id != null && removedIds.contains(m.id));
      }
      _messages.addAll(page.messages);
      if (_messages.length > _maxMessages) {
        _messages.removeRange(0, _messages.length - _maxMessages);
      }
      // A successful page with no messages and no continuation means the
      // chat is unavailable (ended stream / chat disabled) - surface the
      // error state instead of a blank panel.
      _error = _messages.isEmpty &&
          (_nextKey == null || _nextKey!.isEmpty);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_stickBottom &&
          mounted &&
          _scrollController.hasClients &&
          _messages.isNotEmpty) {
        _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
      }
    });
    _schedule(page.waitMs);
  }

  void _schedule(int waitMs) {
    _timer?.cancel();
    if (!mounted) return;
    _timer = Timer(Duration(milliseconds: waitMs.clamp(700, 5000)), _poll);
  }

  @override
  Widget build(BuildContext context) {
    final strings = liveChatStringsFor(
        Localizations.localeOf(context).languageCode);
    final theme = Theme.of(context);

    Widget body;
    if (_loading && _messages.isEmpty) {
      body = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 12),
            Text(
              strings.connecting,
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      );
    } else if (_error && _messages.isEmpty) {
      body = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.wifi_off,
                size: 36, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text(
              strings.loadFailed,
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            TextButton(onPressed: _start, child: Text(strings.retry)),
          ],
        ),
      );
    } else if (!_loading && !_error && _messages.isEmpty) {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            strings.noMessagesYet,
            textAlign: TextAlign.center,
            style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
      );
    } else {
      body = ListView.builder(
        controller: _scrollController,
        padding: const EdgeInsets.only(top: 4, bottom: 12),
        itemCount: _messages.length,
        itemBuilder: (context, index) {
          return _LiveChatTile(message: _messages[index]);
        },
      );
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 4, 4),
          child: Row(
            children: [
              Icon(
                Icons.chat_bubble_outline_rounded,
                size: 16,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 8),
              Text(
                strings.liveChat,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              if (widget.onClose != null)
                IconButton(
                  onPressed: widget.onClose,
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    CupertinoIcons.xmark,
                    size: 18,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
        _buildComposer(),
        const Divider(height: 1, color: KevTheme.borderSubtle),
        Expanded(child: body),
      ],
    );
  }
}

class _LiveChatTile extends StatelessWidget {
  const _LiveChatTile({required this.message});

  final LiveChatMessage message;

  String? get _timeLabel {
    final timestampUs = message.timestampUs;
    if (timestampUs == null) return null;
    final date = DateTime.fromMicrosecondsSinceEpoch(timestampUs);
    final hh = date.hour.toString().padLeft(2, '0');
    final mm = date.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  IconData? get _badgeIcon {
    final kind = message.kind ?? '';
    if (kind.contains('PaidMessage')) return Icons.attach_money;
    if (kind.contains('Membership')) return Icons.emoji_events_outlined;
    if (kind.contains('PaidSticker')) return Icons.emoji_emotions_outlined;
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mutedColor = theme.colorScheme.onSurfaceVariant;
    final badgeIcon = _badgeIcon;
    final timeLabel = _timeLabel;
    final photo = message.photo;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (photo != null && photo.isNotEmpty)
            ClipOval(
              child: ThumbnailImage.small(
                url: photo,
                width: 32,
                height: 32,
              ),
            )
          else
            CircleAvatar(
              radius: 16,
              child: Icon(Icons.person, size: 16,
                  color: theme.colorScheme.onSurfaceVariant),
            ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        message.author ?? '',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: theme.colorScheme.onSurface,
                        ),
                      ),
                    ),
                    if (badgeIcon != null) ...[
                      const SizedBox(width: 4),
                      Icon(badgeIcon, size: 13, color: Colors.amber),
                    ],
                    if (timeLabel != null) ...[
                      const SizedBox(width: 6),
                      Text(
                        timeLabel,
                        style: TextStyle(fontSize: 11, color: mutedColor),
                      ),
                    ],
                  ],
                ),
                if ((message.text ?? '').isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      message.text!,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
