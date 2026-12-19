// KevTube — Adapter translating GrayJay YouTube plugin objects into FluxTube's NewPipe*Resp JSON contract.
'use strict';

(function (global) {
  const MAX_PAGERS = 64;
  const pagers = new Map();
  let nextPagerId = 1;
  const MAX_DETAILS_CACHE = 8;
  const DETAILS_CACHE_TTL_MS = 2 * 60 * 1000;
  const detailsCache = new Map();

  function storePager(pager) {
    if (!pager || typeof pager.hasMorePagers !== 'function' || !pager.hasMorePagers()) {
      return null;
    }
    const token = 'gj_page_' + (nextPagerId++);
    pagers.set(token, pager);
    if (pagers.size > MAX_PAGERS) {
      const oldestKey = pagers.keys().next().value;
      pagers.delete(oldestKey);
    }
    return token;
  }

  function extractVideoId(url) {
    if (!url || typeof url !== 'string') return null;
    const m = /[?&]v=([^&#]+)/.exec(url) || /\/shorts\/([^/?#]+)/.exec(url) || /youtu\.be\/([^/?#]+)/.exec(url);
    const id = m ? m[1] : null;
    if (!id || id === 'undefined' || id === 'null') return null;
    return id;
  }

  function extractVideoIdFromThumbnails(thumbs) {
    const sources = thumbs && Array.isArray(thumbs.sources) ? thumbs.sources : (Array.isArray(thumbs) ? thumbs : []);
    for (const t of sources) {
      if (!t || typeof t.url !== 'string') continue;
      const m = /\/vi(?:_webp)?\/([A-Za-z0-9_-]{11})(?:\/|$)/.exec(t.url);
      if (m) return m[1];
    }
    return null;
  }

  function extractChannelId(url) {
    if (!url) return null;
    const m = /\/channel\/([^/?#]+)/.exec(url);
    if (m) return m[1];
    const h = /\/(@[^/?#]+)/.exec(url);
    return h ? h[1] : null;
  }

  function bestThumbnailUrl(thumbs, fallbackVideoId) {
    const sources = thumbs && Array.isArray(thumbs.sources) ? thumbs.sources : (Array.isArray(thumbs) ? thumbs : []);
    if (sources.length > 0) {
      let best = sources[0];
      for (const t of sources) {
        if ((t.quality || 0) >= (best.quality || 0) && t.url) best = t;
      }
      if (best && best.url) return best.url;
    }
    if (fallbackVideoId && fallbackVideoId.length === 11) {
      return 'https://i.ytimg.com/vi/' + fallbackVideoId + '/hqdefault.jpg';
    }
    return null;
  }

  function formatRelativeUploadDate(item) {
    if (typeof item.uploadDate === 'number' && item.uploadDate > 0) {
      return new Date(item.uploadDate * 1000).toISOString();
    }
    if (typeof item.datetime === 'number' && item.datetime > 0) {
      return new Date(item.datetime * 1000).toISOString();
    }
    if (typeof item.uploadDate === 'string' && item.uploadDate) return item.uploadDate;
    return null;
  }

  function normalizeVideoFormat(container, codec) {
    const c = String(container || '').toLowerCase();
    const cd = String(codec || '').toLowerCase();
    if (c.includes('mp4') || c.includes('mpeg_4') || cd.startsWith('avc') || cd.startsWith('mp4v')) return 'MP4';
    if (c.includes('webm') || cd.startsWith('vp') || cd.startsWith('av01')) return 'WEBM';
    if (c.includes('3gp')) return '3GPP';
    return container ? String(container).toUpperCase() : null;
  }

  function normalizeAudioFormat(container, codec) {
    const c = String(container || '').toLowerCase();
    const cd = String(codec || '').toLowerCase();
    if (c.includes('m4a') || c.includes('mp4') || cd.includes('mp4a')) return 'M4A';
    if (cd.includes('opus') || c.includes('opus')) return 'OPUS';
    if (c.includes('webm')) return 'WEBM';
    return container ? String(container).toUpperCase() : null;
  }

  function parseFpsFromName(name) {
    const m = /\b\d{3,4}p(\d{2,3})\b/i.exec(String(name || ''));
    return m ? parseInt(m[1], 10) : 30;
  }

  function parseResolutionLabel(s) {
    if (s.height && s.height > 0) return s.height + 'p';
    const m = /(\d{3,4})p/i.exec(String(s.name || ''));
    return m ? m[1] + 'p' : null;
  }

  function mapVideoStream(s, isVideoOnly) {
    const codec = s.codec || null;
    const container = s.container || null;
    return {
      url: s.url || null,
      resolution: parseResolutionLabel(s),
      format: normalizeVideoFormat(container, codec),
      mimeType: container,
      codec: codec,
      quality: parseResolutionLabel(s),
      width: s.width ?? null,
      height: s.height ?? null,
      fps: s.fps ?? parseFpsFromName(s.name),
      isVideoOnly: !!isVideoOnly,
      id: s.itagId != null ? String(s.itagId) : null,
      itag: s.itagId ?? null,
      initStart: Number.isFinite(s.initStart) ? s.initStart : null,
      initEnd: Number.isFinite(s.initEnd) ? s.initEnd : null,
      indexStart: Number.isFinite(s.indexStart) ? s.indexStart : null,
      indexEnd: Number.isFinite(s.indexEnd) ? s.indexEnd : null,
      contentLength: Number.isFinite(s.contentLength) ? s.contentLength : null,
      bitrate: Number.isFinite(s.bitrate) ? s.bitrate : null,
      approxDurationMs: Number.isFinite(s.duration) ? s.duration * 1000 : null,
    };
  }

  function mapAudioStream(s) {
    const codec = s.codec || null;
    const container = s.container || null;
    const bitrateBps = Number.isFinite(s.bitrate) ? s.bitrate : null;
    const avgKbps = bitrateBps != null ? Math.round(bitrateBps / 1000) : null;
    let trackType = null;
    if (s.original === true) trackType = 'ORIGINAL';
    else if (typeof s.name === 'string' && s.name.toLowerCase().includes('dubbed')) trackType = 'DUBBED';
    return {
      url: s.url || null,
      averageBitrate: avgKbps,
      format: normalizeAudioFormat(container, codec),
      mimeType: container,
      codec: codec,
      quality: avgKbps != null ? avgKbps + 'kbps' : (s.name || null),
      id: s.itagId != null ? String(s.itagId) : null,
      itag: s.itagId ?? null,
      initStart: Number.isFinite(s.initStart) ? s.initStart : null,
      initEnd: Number.isFinite(s.initEnd) ? s.initEnd : null,
      indexStart: Number.isFinite(s.indexStart) ? s.indexStart : null,
      indexEnd: Number.isFinite(s.indexEnd) ? s.indexEnd : null,
      contentLength: Number.isFinite(s.contentLength) ? s.contentLength : null,
      bitrate: bitrateBps,
      approxDurationMs: Number.isFinite(s.duration) ? s.duration * 1000 : null,
      audioChannels: Number.isFinite(s.audioChannels) ? s.audioChannels : null,
      sampleRate: Number.isFinite(s.sampleRate) ? s.sampleRate : null,
      audioTrackId: null,
      audioTrackName: s.name || null,
      audioTrackType: trackType,
      audioLocale: s.language && s.language !== 'unknown' ? s.language : null,
    };
  }

  function mapItem(item) {
    if (!item) return null;
    const isChannel = item instanceof PlatformChannel || (item.subscribers !== undefined && item.duration === undefined && item.videoCount === undefined);
    const isPlaylist = item instanceof PlatformPlaylist || item.videoCount !== undefined && item.duration === undefined;

    if (isChannel) {
      return {
        url: item.url || null,
        name: item.name || null,
        thumbnailUrl: item.thumbnail || bestThumbnailUrl(item.thumbnails, null),
        type: 'CHANNEL',
        subscriberCount: Number.isFinite(item.subscribers) ? item.subscribers : null,
        isVerified: null,
        description: item.description || null,
      };
    }

    if (isPlaylist) {
      return {
        url: item.url || null,
        name: item.name || null,
        thumbnailUrl: item.thumbnail || bestThumbnailUrl(item.thumbnails, null),
        type: 'PLAYLIST',
        streamCount: Number.isFinite(item.videoCount) ? item.videoCount : null,
        playlistUploaderName: item.author ? item.author.name : null,
        playlistUploaderUrl: item.author ? item.author.url : null,
      };
    }

    const rawVidId = (item.id && (item.id.id || item.id.value))
      || extractVideoId(item.url)
      || extractVideoIdFromThumbnails(item.thumbnails);
    const vidId = rawVidId ? String(rawVidId).trim() : '';
    if (!vidId || vidId === 'undefined' || vidId === 'null' || vidId.length < 6) {
      return null;
    }
    const isShort = Boolean(item.isShort) || (typeof item.url === 'string' && item.url.includes('/shorts/'));
    const safeUrl = (typeof item.url === 'string' && !item.url.includes('undefined') && !item.url.includes('null'))
      ? item.url
      : ('https://www.youtube.com/watch?v=' + vidId);
    return {
      url: safeUrl,
      name: item.name || null,
      thumbnailUrl: bestThumbnailUrl(item.thumbnails, vidId),
      type: 'STREAM',
      uploaderName: item.author ? item.author.name : null,
      uploaderUrl: item.author ? item.author.url : null,
      uploaderAvatarUrl: item.author ? item.author.thumbnail : null,
      uploaderVerified: null,
      duration: Number.isFinite(item.duration) ? item.duration : -1,
      viewCount: Number.isFinite(item.viewCount) ? item.viewCount : -1,
      uploadDate: formatRelativeUploadDate(item),
      isLive: Boolean(item.isLive),
      isShort: isShort,
      contentAvailability: item.isMember ? 'MEMBERSHIP' : 'AVAILABLE',
    };
  }

  let nextCommentIdx = 1;
  function mapComment(c) {
    const replyCount = Number.isFinite(c.replyCount) && c.replyCount > 0 ? c.replyCount : 0;
    const repliesToken = c && replyCount > 0 ? storePager({
      _comment: c,
      hasMorePagers: () => true,
      nextPage: () => typeof source.getSubComments === 'function' ? source.getSubComments(c) : new CommentPager([], false),
    }) : null;
    return {
      id: (c.id && c.id.id) || ('gj_c_' + (nextCommentIdx++)),
      text: c.message || '',
      authorName: c.author ? c.author.name : null,
      authorUrl: c.author ? c.author.url : null,
      authorAvatarUrl: c.author ? c.author.thumbnail : null,
      authorVerified: null,
      likeCount: c.rating && Number.isFinite(c.rating.likes) && c.rating.likes >= 0 ? c.rating.likes : 0,
      replyCount: replyCount,
      isPinned: Boolean(c.isPinned),
      isHearted: Boolean(c.isHearted),
      isEdited: Boolean(c.isEdited),
      uploadDate: c.date ? new Date(c.date * 1000).toISOString() : null,
      repliesPage: repliesToken,
    };
  }

  function normalizeChannelUrl(channelIdOrUrl) {
    const s = String(channelIdOrUrl || '').trim();
    if (s.startsWith('http://') || s.startsWith('https://')) return s;
    if (s.startsWith('@')) return 'https://www.youtube.com/' + s;
    if (s.startsWith('/')) return 'https://www.youtube.com' + s;
    return 'https://www.youtube.com/channel/' + s;
  }

  global.__kevEnable = function (configJsonStr, settingsJsonStr, saveStateStr) {
    const conf = typeof configJsonStr === 'string' ? JSON.parse(configJsonStr) : (configJsonStr || {});
    const userSettings = settingsJsonStr ? (typeof settingsJsonStr === 'string' ? JSON.parse(settingsJsonStr) : settingsJsonStr) : {};
    if (userSettings.region && typeof userSettings.region === 'string' && userSettings.region.length === 2) {
      // Prioritize device region (e.g. BR) for YouTube search/home/shorts/recommendations
      // while keeping langDisplay = 'en' so GrayJay's internal text parsers stay intact.
      global.langRegion = userSettings.region.toUpperCase();
    }
    const defaults = {};
    if (Array.isArray(conf.settings)) {
      for (const s of conf.settings) {
        if (!s || !s.variable) continue;
        if (s.type === 'Boolean') {
          defaults[s.variable] = s.default === true || s.default === 'true';
        } else if (s.default !== undefined) {
          defaults[s.variable] = s.default;
        }
      }
    }
    const merged = Object.assign(defaults, userSettings);
    // With a saved state the plugin skips the en-US context fetch AND marks the
    // en-US home prefetch as consumed, so getHome() fetches the real
    // authenticated home (personalized feed) instead of a global one.
    source.enable(conf, merged, saveStateStr || undefined);
    return JSON.stringify({ ok: true });
  };

  global.__kevSaveState = function () {
    try {
      if (typeof source.saveState !== 'function') return '';
      const state = source.saveState();
      return (state && typeof state === 'string') ? state : '';
    } catch (_) {
      return '';
    }
  };

  global.__kevSearchSuggestions = function (query) {
    const sugg = source.searchSuggestions(String(query || '')) || [];
    return JSON.stringify(sugg.map((s) => typeof s === 'string' ? s : String(s)));
  };

  global.__kevSearch = function (query, filter, nextPageToken) {
    let pager;
    if (nextPageToken && pagers.has(nextPageToken)) {
      const prev = pagers.get(nextPageToken);
      pagers.delete(nextPageToken);
      pager = prev.nextPage();
    } else {
      const q = String(query || '');
      const f = String(filter || 'all').toLowerCase();
      if (f === 'channels' || f === 'channel') {
        pager = typeof source.searchChannels === 'function'
          ? source.searchChannels(q)
          : source.search(q, 'channels', '', {});
      } else if (f === 'playlists' || f === 'playlist') {
        pager = typeof source.searchPlaylists === 'function'
          ? source.searchPlaylists(q)
          : source.search(q, 'playlists', '', {});
      } else if (f === 'news') {
        // Chronological (upload date) brings the newest news/reports first.
        const chronological = (typeof Type !== 'undefined' && Type.Order && Type.Order.Chronological)
          ? Type.Order.Chronological
          : 'CHRONOLOGICAL';
        pager = source.search(q, '', chronological, {});
      } else if (f === 'videos' || f === 'video') {
        pager = source.search(q, '', '', {});
      } else {
        pager = source.search(q, '', '', {});
      }
    }
    const items = (pager && pager.results ? pager.results : []).map(mapItem).filter(Boolean);
    const nextToken = storePager(pager);
    return JSON.stringify({
      items,
      nextPage: nextToken,
      searchSuggestion: null,
      isCorrectedSearch: false,
    });
  };

  function isPlayableHttpUrl(url) {
    if (!url || typeof url !== 'string') return false;
    // ExoPlayer ProgressiveMediaSource/MergingMediaSource cannot play raw SABR/UMP endpoints
    if (/[?&]sabr=1(&|$)/.test(url)) return false;
    return url.startsWith('http://') || url.startsWith('https://');
  }

  global.__kevGetStreamInfo = async function (videoId, fast) {
    const url = videoId.startsWith('http') ? videoId : ('https://www.youtube.com/watch?v=' + videoId);
    const cacheKey = extractVideoId(url) || videoId;
    const now = Date.now();
    let d;
    const cachedEntry = detailsCache.get(cacheKey);
    if (cachedEntry && (now - cachedEntry.ts) <= DETAILS_CACHE_TTL_MS) {
      d = cachedEntry.d;
    } else {
      d = await source.getContentDetails(url);
      detailsCache.set(cacheKey, { d, ts: now });
      if (detailsCache.size > MAX_DETAILS_CACHE) {
        const oldest = detailsCache.keys().next().value;
        detailsCache.delete(oldest);
      }
    }
    const desc = d.video || {};
    const rawVideos = (Array.isArray(desc.videoSources) ? desc.videoSources : []).filter((v) => v && isPlayableHttpUrl(v.url));
    const rawAudios = (Array.isArray(desc.audioSources) ? desc.audioSources : []).filter((a) => a && isPlayableHttpUrl(a.url));
    const isUnMuxed = Boolean(desc.isUnMuxed) || rawAudios.length > 0;

    const videoStreams = [];
    const videoOnlyStreams = [];
    for (const v of rawVideos) {
      if (!isUnMuxed || (typeof v.name === 'string' && v.name.startsWith('Thumbnail'))) {
        videoStreams.push(mapVideoStream(v, false));
      } else {
        videoOnlyStreams.push(mapVideoStream(v, true));
      }
    }
    const audioStreams = rawAudios.map(mapAudioStream);

    const subtitles = (Array.isArray(d.subtitles) ? d.subtitles : []).map((sub) => ({
      url: sub.url || null,
      mimeType: sub.format || 'text/vtt',
      languageCode: sub.language || null,
      autoGenerated: typeof sub.name === 'string' && sub.name.toLowerCase().includes('auto'),
    }));

    let chapters = [];
    if (!fast && typeof source.getContentChapters === 'function') {
      try {
        const ch = source.getContentChapters(url) || [];
        chapters = ch.map((c) => ({
          title: c.name || null,
          startTimeSeconds: Number.isFinite(c.timeStart) ? Math.floor(c.timeStart) : 0,
          previewUrl: null,
        }));
      } catch (_) {}
    }

    let relatedStreams = [];
    if (!fast && typeof d.getContentRecommendations === 'function') {
      try {
        const recPager = d.getContentRecommendations();
        const recItems = recPager && Array.isArray(recPager.results) ? recPager.results : [];
        relatedStreams = recItems.slice(0, 20).map(mapItem).filter(Boolean);
      } catch (_) {}
    }

    const vidId = (d.id && d.id.id) || extractVideoId(url) || videoId;
    const likes = d.rating && Number.isFinite(d.rating.likes) ? d.rating.likes : null;
    const dislikes = d.rating && Number.isFinite(d.rating.dislikes) ? d.rating.dislikes : null;

    return JSON.stringify({
      id: vidId,
      title: d.name || null,
      description: d.description || null,
      uploaderName: d.author ? d.author.name : null,
      uploaderUrl: d.author ? d.author.url : null,
      uploaderAvatarUrl: d.author ? d.author.thumbnail : null,
      uploaderVerified: null,
      uploaderSubscriberCount: d.author && Number.isFinite(d.author.subscribers) ? d.author.subscribers : null,
      thumbnailUrl: bestThumbnailUrl(d.thumbnails, vidId),
      duration: Number.isFinite(d.duration) ? d.duration : 0,
      viewCount: Number.isFinite(d.viewCount) ? d.viewCount : null,
      likeCount: likes,
      dislikeCount: dislikes,
      uploadDate: formatRelativeUploadDate(d),
      textualUploadDate: null,
      category: null,
      tags: null,
      isLive: Boolean(d.isLive),
      hlsUrl: d.hls && d.hls.url ? d.hls.url : null,
      dashMpdUrl: d.dash && d.dash.url ? d.dash.url : null,
      audioStreams,
      videoStreams,
      videoOnlyStreams,
      relatedStreams,
      chapters,
      subtitles,
    });
  };

  global.__kevGetChannel = function (channelIdOrUrl) {
    const url = normalizeChannelUrl(channelIdOrUrl);
    const ch = source.getChannel(url);
    const contents = source.getChannelContents(url, '', '', {});
    const videos = (contents && contents.results ? contents.results : []).map(mapItem).filter(Boolean);
    const nextToken = storePager(contents);
    const chId = (ch.id && ch.id.id) || extractChannelId(ch.url || url) || channelIdOrUrl;
    const baseUrl = ch.url || url;
    return JSON.stringify({
      id: chId,
      name: ch.name || null,
      description: ch.description || null,
      avatarUrl: ch.thumbnail || null,
      bannerUrl: ch.banner || null,
      subscriberCount: Number.isFinite(ch.subscribers) ? ch.subscribers : null,
      isVerified: null,
      videos,
      nextPage: nextToken,
      tabs: [
        { name: 'Videos', url: baseUrl, id: 'videos', contentFilters: ['videos'] },
        { name: 'Shorts', url: baseUrl, id: 'shorts', contentFilters: ['shorts'] },
        { name: 'Streams', url: baseUrl, id: 'streams', contentFilters: ['streams'] },
        { name: 'Playlists', url: baseUrl, id: 'playlists', contentFilters: ['playlists'] },
      ],
    });
  };

  global.__kevGetChannelTab = function (tabUrl, tabId, nextPageToken) {
    let pager;
    if (nextPageToken && pagers.has(nextPageToken)) {
      const prev = pagers.get(nextPageToken);
      pagers.delete(nextPageToken);
      pager = prev.nextPage();
    } else {
      const url = normalizeChannelUrl(tabUrl);
      const typeMap = {
        videos: 'videos',
        shorts: 'shorts',
        streams: 'streams',
        livestreams: 'streams',
        playlists: 'playlists',
      };
      const t = typeMap[String(tabId || '').toLowerCase()] || '';
      pager = source.getChannelContents(url, t, '', {});
    }
    const videos = (pager && pager.results ? pager.results : []).map(mapItem).filter(Boolean);
    const nextToken = storePager(pager);
    return JSON.stringify({
      videos,
      nextPage: nextToken,
    });
  };

  global.__kevGetComments = function (videoId, nextPageToken) {
    let pager;
    if (nextPageToken && pagers.has(nextPageToken)) {
      const prev = pagers.get(nextPageToken);
      pagers.delete(nextPageToken);
      pager = prev.nextPage();
    } else {
      const url = videoId.startsWith('http') ? videoId : ('https://www.youtube.com/watch?v=' + videoId);
      pager = source.getComments(url);
    }
    const comments = (pager && pager.results ? pager.results : []).map(mapComment);
    const nextToken = storePager(pager);
    return JSON.stringify({
      comments,
      nextPage: nextToken,
      commentCount: null,
      isDisabled: false,
    });
  };

  global.__kevGetCommentReplies = function (repliesPageToken) {
    if (!repliesPageToken || !pagers.has(repliesPageToken)) {
      return JSON.stringify({ comments: [], nextPage: null });
    }
    const prev = pagers.get(repliesPageToken);
    pagers.delete(repliesPageToken);
    const pager = prev.nextPage();
    const comments = (pager && pager.results ? pager.results : []).map(mapComment);
    const nextToken = storePager(pager);
    return JSON.stringify({
      comments,
      nextPage: nextToken,
    });
  };

  global.__kevGetHomeFeed = function () {
    const pager = source.getHome();
    const items = (pager && pager.results ? pager.results : []).map(mapItem).filter(Boolean);
    const nextToken = storePager(pager);
    return JSON.stringify({
      videos: items,
      nextPage: nextToken,
    });
  };

  global.__kevGetShorts = function (nextPageToken) {
    const TARGET_SHORTS = 6;
    const MAX_STEPS = 8;
    let pager;
    if (nextPageToken && pagers.has(nextPageToken)) {
      const prev = pagers.get(nextPageToken);
      pagers.delete(nextPageToken);
      pager = prev.nextPage();
    } else if (typeof source.getShorts === 'function') {
      pager = source.getShorts();
    } else {
      return JSON.stringify({ videos: [], nextPage: null });
    }

    const items = [];
    const seen = new Set();
    const collect = (p) => {
      const list = p && Array.isArray(p.results) ? p.results : [];
      for (const raw of list) {
        const mapped = mapItem(raw);
        if (!mapped || !mapped.url || seen.has(mapped.url)) continue;
        seen.add(mapped.url);
        items.push(mapped);
      }
    };

    collect(pager);
    let steps = 1;
    while (items.length < TARGET_SHORTS && steps < MAX_STEPS && pager && typeof pager.hasMorePagers === 'function' && pager.hasMorePagers()) {
      try {
        pager = pager.nextPage();
        collect(pager);
      } catch (_) {
        break;
      }
      steps++;
    }

    const nextToken = storePager(pager);
    return JSON.stringify({
      videos: items,
      nextPage: nextToken,
    });
  };

  global.__kevGetUserSubscriptions = function () {
    if (typeof source.getUserSubscriptions !== 'function') return JSON.stringify([]);
    const subs = source.getUserSubscriptions() || [];
    return JSON.stringify(subs.map((u) => String(u)));
  };
})(globalThis);
