import 'package:json_annotation/json_annotation.dart';
import 'package:fluxtube/domain/watch/models/newpipe/newpipe_related.dart';

part 'newpipe_channel_resp.g.dart';

@JsonSerializable()
class NewPipeChannelResp {
  final String? id;
  final String? name;
  final String? description;
  final String? avatarUrl;
  final String? bannerUrl;
  final int? subscriberCount;
  final bool? isVerified;
  final List<NewPipeRelatedStream>? videos;
  final String? nextPage;
  final List<NewPipeChannelTab>? tabs;

  NewPipeChannelResp({
    this.id,
    this.name,
    this.description,
    this.avatarUrl,
    this.bannerUrl,
    this.subscriberCount,
    this.isVerified,
    this.videos,
    this.nextPage,
    this.tabs,
  });

  factory NewPipeChannelResp.fromJson(Map<String, dynamic> json) =>
      _$NewPipeChannelRespFromJson(json);

  Map<String, dynamic> toJson() => _$NewPipeChannelRespToJson(this);
}

@JsonSerializable()
class NewPipeChannelTab {
  final String? name;
  final String? url;
  final String? id;
  final List<String>? contentFilters;

  NewPipeChannelTab({
    this.name,
    this.url,
    this.id,
    this.contentFilters,
  });

  factory NewPipeChannelTab.fromJson(Map<String, dynamic> json) =>
      _$NewPipeChannelTabFromJson(json);

  Map<String, dynamic> toJson() => _$NewPipeChannelTabToJson(this);
}

/// MeetTube-style header enrichment (plain class, hand-written fromJson): the
/// @handle, the localized subscriber line and the video-count line that only
/// InnerTube's channel header carries, plus the channel's short bio.
class NewPipeChannelHeaderInfo {
  final String? handle;
  final String? subscriberText;
  final String? videoCountText;
  final String? description;

  const NewPipeChannelHeaderInfo({
    this.handle,
    this.subscriberText,
    this.videoCountText,
    this.description,
  });

  factory NewPipeChannelHeaderInfo.fromJson(Map<String, dynamic> json) =>
      NewPipeChannelHeaderInfo(
        handle: (json['handle'] as String?)?.trim(),
        subscriberText: (json['subscriberText'] as String?)?.trim(),
        videoCountText: (json['videoCountText'] as String?)?.trim(),
        description: (json['description'] as String?)?.trim(),
      );
}
