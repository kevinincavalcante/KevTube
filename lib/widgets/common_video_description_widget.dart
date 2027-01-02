import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:fluxtube/core/services/channel_avatar_service.dart';
import 'package:fluxtube/widgets/thumbnail_image.dart';
import 'package:fluxtube/core/animations/animations.dart';
import 'package:fluxtube/core/operations/math_operations.dart';
import 'package:fluxtube/core/operations/time_operations.dart';
import 'package:fluxtube/generated/l10n.dart';
import 'package:intl/intl.dart';

import '../core/constants.dart';

//caption widget
class CaptionRowWidget extends StatelessWidget {
  const CaptionRowWidget({
    super.key,
    this.icon,
    required this.caption,
    this.onTap,
    this.maxLines,
    this.textStyle,
  });

  final String caption;
  final IconData? icon;
  final VoidCallback? onTap;
  final int? maxLines;
  final TextStyle? textStyle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Text(
            caption,
            maxLines: maxLines,
            style: textStyle ?? theme.textTheme.titleMedium?.copyWith(height: 1.3),
            overflow:
                maxLines == null ? TextOverflow.visible : TextOverflow.ellipsis,
          ),
        ),
        if (icon != null)
          IconButton(
            padding: const EdgeInsets.only(left: 4, top: 2),
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            iconSize: 20,
            icon: Icon(icon, color: theme.colorScheme.onSurfaceVariant),
            onPressed: onTap,
          ),
      ],
    );
  }
}

//view row widget
class ViewRowWidget extends StatelessWidget {
  const ViewRowWidget({
    super.key,
    this.views,
    this.uploadedDate,
    this.channelName,
    this.isVerified = false,
    this.onChannelTap,
    this.maxLines = 1,
  });

  final int? views;
  final String? uploadedDate;
  final String? channelName;
  final bool isVerified;
  final VoidCallback? onChannelTap;
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    final locals = S.of(context);
    final scheme = Theme.of(context).colorScheme;
    final cleanChannel = channelName?.trim() ?? '';

    // Extractors report unknown counts as -1 and callers pass the "No date"
    // placeholder for missing dates; neither is worth showing.
    final viewCount = views ?? -1;
    final viewsText = viewCount < 0
        ? ''
        : '${viewCount >= 1000 ? NumberFormat.compact().format(viewCount) : viewCount} ${locals.videoViews(viewCount)}';

    // YouTube-style relative upload date ("2 hours ago", "há 9 dias").
    final rawDate = uploadedDate ?? '';
    final formattedDate = rawDate.isEmpty || rawDate == locals.noUploadDate
        ? ''
        : formatRelativeDate(context, rawDate);

    final parts = <String>[
      if (viewsText.isNotEmpty) viewsText,
      if (formattedDate.isNotEmpty) formattedDate,
    ];
    if (cleanChannel.isEmpty && parts.isEmpty) return const SizedBox.shrink();

    final style = Theme.of(context).textTheme.bodySmall?.copyWith(
          color: scheme.onSurfaceVariant,
          fontWeight: FontWeight.w600,
        );

    // Match MeetTube's compact watch header: the channel name is its own
    // capped, ellipsized block (maxWidth 140dp) and views/date keep the
    // remaining width so a long channel name can't push them off-screen.
    final channelWidget = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 140),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              cleanChannel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style?.copyWith(color: scheme.onSurface),
            ),
          ),
          if (isVerified)
            Padding(
              padding: const EdgeInsets.only(left: 3),
              child: Icon(
                Icons.verified,
                color: scheme.primary,
                size: 13,
              ),
            ),
        ],
      ),
    );

    final metaText = parts.join(' • ');
    final metaWidget = Text(
      metaText,
      maxLines: maxLines,
      style: style,
      overflow:
          maxLines == null ? TextOverflow.visible : TextOverflow.ellipsis,
    );

    final Widget textWidget;
    if (cleanChannel.isEmpty) {
      textWidget = metaWidget;
    } else if (parts.isEmpty) {
      textWidget = channelWidget;
    } else {
      textWidget = Row(
        children: [
          channelWidget,
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              '• $metaText',
              maxLines: maxLines,
              style: style,
              overflow: maxLines == null
                  ? TextOverflow.visible
                  : TextOverflow.ellipsis,
            ),
          ),
        ],
      );
    }

    if (onChannelTap == null || cleanChannel.isEmpty) return textWidget;
    return GestureDetector(
      onTap: onChannelTap,
      behavior: HitTestBehavior.opaque,
      child: textWidget,
    );
  }
}

//subscribe row widget
class SubscribeRowWidget extends StatelessWidget {
  const SubscribeRowWidget({
    super.key,
    this.radius = 24,
    this.subTextStyle,
    this.subCountTextStyle,
    this.spacing,
    this.subscribed = false,
    this.subcount,
    required this.uploader,
    this.uploaderUrl,
    this.secondaryAvatarUrl,
    this.extraChannelCount = 0,
    this.subtitleText,
    this.isVerified = false,
    this.onSubscribeTap,
  });

  //decoration
  final double radius;
  final TextStyle? subTextStyle;
  final TextStyle? subCountTextStyle;
  final Widget? spacing;

// values
  final bool subscribed;
  final String? subcount;
  final String? uploader;
  final String? uploaderUrl;
  final String? secondaryAvatarUrl;
  final int extraChannelCount;
  final String? subtitleText;
  final bool? isVerified;
  final VoidCallback? onSubscribeTap;

  Widget _buildSingleAvatar({
    required BuildContext context,
    required String rawUrl,
    required double diameter,
    required String fallbackLabel,
    bool showOuterRing = false,
    Color? borderColor,
    double borderWidth = 1.5,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final normalized =
        rawUrl.trim().isNotEmpty ? normalizeImageUrl(rawUrl) : '';
    final cachePx = (diameter * 3).clamp(48, 240).toInt();
    final fallbackAvatar = Container(
      width: diameter,
      height: diameter,
      color: colorScheme.surfaceContainerHighest,
      alignment: Alignment.center,
      child: Text(
        fallbackLabel.trim().isNotEmpty
            ? fallbackLabel.trim().characters.first.toUpperCase()
            : '?',
        style: theme.textTheme.titleSmall?.copyWith(
          color: colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w700,
        ),
      ),
    );

    return Container(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: borderColor ??
              (showOuterRing
                  ? colorScheme.outlineVariant.withValues(alpha: 0.4)
                  : Colors.transparent),
          width: borderWidth,
        ),
      ),
      padding: showOuterRing ? const EdgeInsets.all(1.5) : EdgeInsets.zero,
      child: ClipOval(
        child: normalized.isNotEmpty
            ? CachedNetworkImage(
                imageUrl: normalized,
                width: diameter,
                height: diameter,
                fit: BoxFit.cover,
                memCacheWidth: cachePx,
                memCacheHeight: cachePx,
                placeholder: (_, __) => Container(
                  width: diameter,
                  height: diameter,
                  color: colorScheme.surfaceContainerHighest,
                ),
                errorWidget: (_, __, ___) => fallbackAvatar,
              )
            : fallbackAvatar,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final formattedSubCount = formatCount(subcount ?? '0');
    final diameter = radius * 2;
    final hasDualAvatar =
        secondaryAvatarUrl != null && secondaryAvatarUrl!.trim().isNotEmpty;
    final resolvedSubtitle = subtitleText?.trim().isNotEmpty == true
        ? subtitleText!.trim()
        : (subcount != null && subcount != '-1'
            ? '${formattedSubCount == '0' ? '' : formattedSubCount} ${S.of(context).channelSubscribers(int.tryParse(subcount!) ?? 2)}'
            : null);

    Widget avatarWidget;
    if (hasDualAvatar) {
      final miniSize = diameter * 0.78;
      final offset = diameter * 0.42;
      final ringColor = theme.scaffoldBackgroundColor;
      avatarWidget = SizedBox(
        width: miniSize + offset + 4,
        height: diameter,
        child: Stack(
          alignment: Alignment.centerLeft,
          children: [
            Positioned(
              left: offset,
              child: _buildSingleAvatar(
                context: context,
                rawUrl: secondaryAvatarUrl!,
                diameter: miniSize,
                fallbackLabel: '+',
                borderColor: ringColor,
                borderWidth: 2,
              ),
            ),
            Positioned(
              left: 0,
              child: _buildSingleAvatar(
                context: context,
                rawUrl: uploaderUrl ?? '',
                diameter: miniSize,
                fallbackLabel: uploader ?? '',
                borderColor: ringColor,
                borderWidth: 2,
              ),
            ),
          ],
        ),
      );
    } else {
      avatarWidget = _buildSingleAvatar(
        context: context,
        rawUrl: uploaderUrl ?? '',
        diameter: diameter,
        fallbackLabel: uploader ?? '',
        showOuterRing: (uploaderUrl ?? '').trim().isNotEmpty,
      );
    }

    final titleRow = Row(
      children: [
        Flexible(
          child: Text(
            uploader ?? '',
            overflow: TextOverflow.ellipsis,
            style: subTextStyle ??
                theme.textTheme.titleSmall?.copyWith(
                  color: colorScheme.onSurface,
                ),
          ),
        ),
        if (isVerified ?? false) ...[
          AppSpacing.width4,
          Icon(
            Icons.verified,
            color: colorScheme.primary,
            size: 16,
          ),
        ],
        if (extraChannelCount > 0) ...[
          AppSpacing.width4,
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHigh,
              borderRadius: AppRadius.borderFull,
            ),
            child: Text(
              '+$extraChannelCount',
              style: theme.textTheme.labelSmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w700,
                fontSize: 11,
              ),
            ),
          ),
        ],
      ],
    );

    return Row(
      children: [
        avatarWidget,
        spacing ?? AppSpacing.width12,
        Expanded(
          child: resolvedSubtitle == null
              ? titleRow
              : Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    titleRow,
                    Text(
                      resolvedSubtitle,
                      overflow: TextOverflow.ellipsis,
                      style: subCountTextStyle ??
                          theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                    ),
                  ],
                ),
        ),
        AppSpacing.width12,
        SubscribePillButton(
          subscribed: subscribed,
          onTap: onSubscribeTap,
        ),
      ],
    );
  }
}

/// Minimalist YouTube / MeeTube-style metadata footer used under feed,
/// search, and trending video thumbnails:
///   [36px avatar]  Title (max 2 lines, 14.5px w600)
///                  Channel ✓ • views • relative date (12px muted)
class CompactVideoMetaRow extends StatefulWidget {
  const CompactVideoMetaRow({
    super.key,
    required this.title,
    this.channelName,
    this.avatarUrl,
    this.isVerified = false,
    this.views,
    this.uploadedDate,
    this.onChannelTap,
    this.channelId,
    this.videoId,
    this.showChannelName = true,
  });

  final String title;
  final String? channelName;
  final String? avatarUrl;
  final bool isVerified;
  final int? views;
  final String? uploadedDate;
  final VoidCallback? onChannelTap;
  final String? channelId;
  final String? videoId;
  final bool showChannelName;

  @override
  State<CompactVideoMetaRow> createState() => _CompactVideoMetaRowState();
}

class _CompactVideoMetaRowState extends State<CompactVideoMetaRow> {
  String _avatarUrl = '';
  int _attempt = 0;
  int _errorRetries = 0;
  int _lookupRetries = 0;
  int _generation = 0;
  Timer? _lookupTimer;
  Timer? _retryTimer;

  @override
  void initState() {
    super.initState();
    _initAvatar();
  }

  @override
  void didUpdateWidget(covariant CompactVideoMetaRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed = oldWidget.avatarUrl != widget.avatarUrl ||
        oldWidget.channelId != widget.channelId ||
        oldWidget.channelName != widget.channelName ||
        oldWidget.videoId != widget.videoId;
    if (!changed) return;
    _lookupTimer?.cancel();
    _retryTimer?.cancel();
    _retryTimer = null;
    _generation++;
    _errorRetries = 0;
    _lookupRetries = 0;
    final raw = normalizeAvatarUrl(widget.avatarUrl ?? '');
    if (raw.isNotEmpty) {
      _avatarUrl = raw;
      _attempt++;
      ChannelAvatarService.instance.remember(
        channelId: widget.channelId,
        name: widget.channelName,
        url: raw,
      );
    } else {
      _avatarUrl = '';
      _attempt = 0;
      _initAvatar();
    }
  }

  @override
  void dispose() {
    _lookupTimer?.cancel();
    _retryTimer?.cancel();
    _generation++;
    super.dispose();
  }

  void _initAvatar() {
    final raw = normalizeAvatarUrl(widget.avatarUrl ?? '');
    if (raw.isNotEmpty) {
      _avatarUrl = raw;
      ChannelAvatarService.instance.remember(
        channelId: widget.channelId,
        name: widget.channelName,
        url: raw,
      );
      return;
    }
    final cached = ChannelAvatarService.instance.cached(
      channelId: widget.channelId,
      name: widget.channelName,
    );
    if (cached != null && cached.isNotEmpty) {
      _avatarUrl = cached;
      return;
    }
    _scheduleLookup();
  }

  /// Cards only ask for an avatar after staying bound for 150ms (a fling's
  /// cards don't ask) and the native resolver dedupes/persists the lookup.
  void _scheduleLookup() {
    if (_avatarUrl.isNotEmpty) return;
    final generation = ++_generation;
    _lookupTimer?.cancel();
    _lookupTimer = Timer(const Duration(milliseconds: 150), () async {
      if (!mounted || generation != _generation || _avatarUrl.isNotEmpty) {
        return;
      }
      final url = await ChannelAvatarService.instance.resolve(
        channelId: widget.channelId,
        name: widget.channelName,
        videoId: widget.videoId,
      );
      if (!mounted || generation != _generation) return;
      if (url != null && url.isNotEmpty) {
        setState(() {
          _avatarUrl = url;
          _errorRetries = 0;
          _lookupRetries = 0;
          _attempt++;
        });
        return;
      }
      // No answer right now (slow/flaky network): retry later instead of
      // sticking to the initial-letter fallback for the rest of the session.
      if (_avatarUrl.isEmpty && _lookupRetries < 2) {
        _lookupRetries++;
        final retryDelay = _lookupRetries == 1
            ? const Duration(seconds: 4)
            : const Duration(seconds: 10);
        _lookupTimer = Timer(retryDelay, () {
          if (!mounted || _avatarUrl.isNotEmpty) return;
          _scheduleLookup();
        });
      }
    });
  }

  /// A failed CDN fetch gets a couple of delayed retries instead of sticking
  /// on the initial-letter fallback forever (typical on flaky connections).
  void _handleImageError() {
    if (!mounted) return;
    if (_errorRetries >= 2) return;
    if (_retryTimer?.isActive ?? false) return;
    final delay = _errorRetries == 0
        ? const Duration(milliseconds: 1200)
        : const Duration(seconds: 4);
    _errorRetries++;
    _retryTimer = Timer(delay, () {
      _retryTimer = null;
      if (!mounted || _avatarUrl.isEmpty) return;
      setState(() => _attempt++);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final locals = S.of(context);

    final viewCount = widget.views ?? -1;
    final viewsText = viewCount < 0
        ? ''
        : '${viewCount >= 1000 ? NumberFormat.compact().format(viewCount) : viewCount} ${locals.videoViews(viewCount)}';
    final rawDate = widget.uploadedDate ?? '';
    final dateText = rawDate.isEmpty || rawDate == locals.noUploadDate
        ? ''
        : formatRelativeDate(context, rawDate);
    final name = (widget.channelName ?? '').trim();
    final visibleName = widget.showChannelName ? name : '';

    const avatarSize = 36.0;
    final fallbackAvatar = Container(
      width: avatarSize,
      height: avatarSize,
      color: scheme.surfaceContainerHighest,
      alignment: Alignment.center,
      child: Text(
        name.isNotEmpty ? name.characters.first.toUpperCase() : '?',
        style: theme.textTheme.labelMedium?.copyWith(
          color: scheme.onSurfaceVariant,
          fontWeight: FontWeight.w700,
        ),
      ),
    );

    final avatar = ClipOval(
      child: _avatarUrl.isNotEmpty
          ? CachedNetworkImage(
              key: ValueKey('avatar_${_avatarUrl}_$_attempt'),
              imageUrl: _avatarUrl,
              width: avatarSize,
              height: avatarSize,
              fit: BoxFit.cover,
              memCacheWidth: 120,
              memCacheHeight: 120,
              placeholder: (_, __) => fallbackAvatar,
              errorWidget: (_, __, ___) {
                _handleImageError();
                return fallbackAvatar;
              },
            )
          : fallbackAvatar,
    );

    final metaStyle = theme.textTheme.bodySmall?.copyWith(
      fontSize: 12,
      height: 1.25,
      color: scheme.onSurfaceVariant,
    );
    final trailingParts = <String>[
      if (viewsText.isNotEmpty) viewsText,
      if (dateText.isNotEmpty) dateText,
    ];
    final hasMeta = visibleName.isNotEmpty || trailingParts.isNotEmpty;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GestureDetector(
          onTap: widget.onChannelTap,
          child: avatar,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                  height: 1.25,
                  color: scheme.onSurface,
                ),
              ),
              if (hasMeta) ...[
                const SizedBox(height: 3),
                Text.rich(
                  TextSpan(
                    style: metaStyle,
                    children: [
                      if (visibleName.isNotEmpty) TextSpan(text: visibleName),
                      if (widget.isVerified && visibleName.isNotEmpty)
                        WidgetSpan(
                          alignment: PlaceholderAlignment.middle,
                          child: Padding(
                            padding: const EdgeInsets.only(left: 3),
                            child: Icon(
                              Icons.verified,
                              size: 13,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      if (visibleName.isNotEmpty && trailingParts.isNotEmpty)
                        const TextSpan(text: ' • '),
                      if (trailingParts.isNotEmpty)
                        TextSpan(text: trailingParts.join(' • ')),
                    ],
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// Minimalist pill-shaped subscribe/subscribed toggle matching the app's
/// active chip style (`onSurface` / `surface`) and compact action row height.
class SubscribePillButton extends StatelessWidget {
  const SubscribePillButton({super.key, required this.subscribed, this.onTap});

  final bool subscribed;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final locals = S.of(context);

    // No subscribe action available (cards without a channel id): don't
    // render a button that can never do anything.
    if (onTap == null) return const SizedBox.shrink();

    return ScaleTap(
      enableHaptic: false,
      onTap: onTap ?? () {},
      child: AnimatedContainer(
        duration: AppAnimations.medium,
        curve: AppAnimations.defaultCurve,
        height: 34,
        padding: EdgeInsets.symmetric(horizontal: subscribed ? 12 : 16),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: subscribed
              ? colorScheme.surfaceContainerHigh
              : colorScheme.onSurface,
          borderRadius: AppRadius.borderFull,
        ),
        child: AnimatedSwitcher(
          duration: AppAnimations.fast,
          child: subscribed
              ? Icon(
                  CupertinoIcons.check_mark,
                  key: const ValueKey('subscribed'),
                  color: colorScheme.onSurfaceVariant,
                  size: 16,
                )
              : Text(
                  locals.subscribe,
                  key: const ValueKey('subscribe'),
                  overflow: TextOverflow.clip,
                  style: TextStyle(
                    color: colorScheme.surface,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
        ),
      ),
    );
  }
}
