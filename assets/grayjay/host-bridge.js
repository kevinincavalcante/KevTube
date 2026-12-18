// KevTube — GrayJay plugin host bridge (globals expected by YoutubeScript.js).
'use strict';

// ---------- Exceptions ----------
class ScriptException extends Error {
  constructor(typeOrMsg, msg) {
    super(msg !== undefined ? msg : String(typeOrMsg));
    this.name = 'ScriptException';
    if (msg !== undefined) this.type = typeOrMsg;
  }
}
class TimeoutException extends ScriptException {
  constructor(msg) { super(msg); this.name = 'TimeoutException'; }
}
class CriticalException extends ScriptException {
  constructor(...a) { super(...a); this.name = 'CriticalException'; }
}
class UnavailableException extends ScriptException {
  constructor(...a) { super(...a); this.name = 'UnavailableException'; }
}
class AgeException extends ScriptException {
  constructor(...a) { super(...a); this.name = 'AgeException'; }
}
class CaptchaRequiredException extends ScriptException {
  constructor(...a) { super(...a); this.name = 'CaptchaRequiredException'; }
}
class ScriptLoginRequiredException extends ScriptException {
  constructor(...a) { super(...a); this.name = 'ScriptLoginRequiredException'; }
}
class ReloadRequiredException extends ScriptException {
  constructor(...a) { super(...a); this.name = 'ReloadRequiredException'; }
}

// ---------- Content types ----------
class Thumbnail { constructor(url, quality) { this.url = url ?? ''; this.quality = quality ?? 0; } }
class Thumbnails { constructor(thumbnails) { this.sources = thumbnails ?? []; } }
class PlatformID { constructor(platform, id, pluginId) { this.platform = platform; this.id = id; this.pluginId = pluginId; } }
class FilterGroup { constructor(name, filters, isMultiSelect, id) { Object.assign(this, { name, filters, isMultiSelect, id }); } }
class FilterCapability { constructor(name, value, id) { Object.assign(this, { name, value, id }); } }
class ResultCapabilities { constructor(types, sorts, filters) { Object.assign(this, { types: types ?? [], sorts: sorts ?? [], filters: filters ?? [] }); } }
class PlatformAuthorLink { constructor(id, name, url, thumbnail, subscribers) { Object.assign(this, { id, name, url, thumbnail, subscribers }); } }

class PlatformVideo { constructor(obj) { Object.assign(this, obj); } }
class PlatformVideoDetails extends PlatformVideo {}
class PlatformChannel { constructor(obj) { Object.assign(this, obj); } }
class PlatformPlaylist { constructor(obj) { Object.assign(this, obj); } }
class PlatformPlaylistDetails { constructor(obj) { Object.assign(this, obj); } }

// ---------- Media sources ----------
class VideoUrlSource { constructor(obj) { Object.assign(this, obj); } }
class VideoUrlRangeSource extends VideoUrlSource {}
class AudioUrlSource { constructor(obj) { Object.assign(this, obj); } }
class AudioUrlRangeSource extends AudioUrlSource {}
class HLSSource { constructor(obj) { Object.assign(this, obj); } }
class DashSource { constructor(obj) { Object.assign(this, obj); } }
class DashManifestRawSource { constructor(obj) { Object.assign(this, obj); } }
class DashManifestRawAudioSource { constructor(obj) { Object.assign(this, obj); } }
class DashManifestRawAudioVideoSource { constructor(obj) { Object.assign(this, obj); } }

class VideoSourceDescriptor {
  constructor(videoSourcesOrObj, audioSources) {
    if (Array.isArray(videoSourcesOrObj)) {
      this.videoSources = videoSourcesOrObj;
      this.audioSources = audioSources ?? [];
      this.isUnMuxed = false;
    } else {
      Object.assign(this, videoSourcesOrObj ?? {});
    }
  }
}
class MuxVideoSourceDescriptor extends VideoSourceDescriptor {
  constructor(videoSourcesOrObj, audioSources) {
    super(videoSourcesOrObj, audioSources);
    this.isUnMuxed = false;
  }
}
class UnMuxVideoSourceDescriptor extends VideoSourceDescriptor {
  constructor(videoSourcesOrObj, audioSources) {
    super(videoSourcesOrObj, audioSources);
    this.isUnMuxed = true;
  }
}

// ---------- Ratings ----------
class RatingLikes { constructor(likes) { this.type = 1; this.likes = likes; } }
class RatingLikesDislikes { constructor(likes, dislikes) { this.type = 2; this.likes = likes; this.dislikes = dislikes; } }
class RatingScaler { constructor(value) { this.type = 3; this.value = value; } }

// ---------- Comments / live events ----------
class Comment { constructor(obj) { Object.assign(this, obj); } }
class LiveEvent { constructor() { this.type = ''; } }
class LiveEventComment extends LiveEvent {
  constructor(name, message, thumbnail) { super(); this.type = 'comment'; Object.assign(this, { name, message, thumbnail }); }
}
class LiveEventDonation extends LiveEvent {
  constructor(amount, name, message, thumbnail) { super(); this.type = 'donation'; Object.assign(this, { amount, name, message, thumbnail }); }
}
class LiveEventViewCount extends LiveEvent {
  constructor(viewCount) { super(); this.type = 'viewcount'; this.viewCount = viewCount; }
}
class LiveEventRaid extends LiveEvent {
  constructor(targetUrl, targetName, targetThumbnail) { super(); this.type = 'raid'; Object.assign(this, { targetUrl, targetName, targetThumbnail }); }
}

// ---------- Pagers ----------
class PagerBase {
  constructor(results, hasMore, context) {
    this.results = results ?? [];
    this.hasMore = hasMore ?? false;
    this.context = context !== undefined ? context : {};
    if (typeof this.context === 'object' && this.context !== null && this.context.page === undefined) {
      this.context.page = 1;
    }
  }
  hasMorePagers() { return this.hasMore; }
  nextPage() { throw new ScriptException('nextPage not implemented in base pager'); }
}
class VideoPager extends PagerBase {}
class ChannelPager extends PagerBase {}
class CommentPager extends PagerBase {}
class LiveEventPager extends PagerBase {
  constructor(results, hasMore, context) { super(results, hasMore, context); this.nextRequest = 4000; }
}
class PlaylistPager extends PagerBase {}

class PlaybackTracker {
  constructor(obj) { Object.assign(this, obj ?? {}); }
}

const Type = {
  Feed: { Videos: 1, Mixed: 2, Live: 4, Shorts: 8, Streams: 16, Playlists: 32, Posts: 64 },
  Order: { Chronological: 1, Views: 2, Rating: 4 },
  Date: { LastHour: 1, Today: 2, LastWeek: 4, LastMonth: 8, LastYear: 16 },
  Duration: { Short: 1, Medium: 2, Long: 4 },
  Chapter: { SKIPPABLE: 1, NORMAL: 2, SKIP: 4, SKIPONCE: 8 },
};
const Language = {
  UNKNOWN: 'unknown', ARABIC: 'ar', ENGLISH: 'en', FRENCH: 'fr', HINDI: 'hi',
  INDONESIAN: 'id', KOREAN: 'ko', PORTBRAZIL: 'pt-BR', RUSSIAN: 'ru', SPANISH: 'es',
  THAI: 'th', TURKISH: 'tr', VIETNAMESE: 'vi',
};

class RequestModifier {
  constructor() {}
  modifyRequest(url, options) { return { url, options }; }
  modifyResponse(response) { return response; }
}
