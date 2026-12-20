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

  // --- KevTube PoToken persistence (experiment) ----------------------------
  // The plugin's saveState only persists its Innertube clientContext; the
  // BotGuard PoTokens minted during a session live in the generator's
  // generatedTokens map and are lost on process death, so every cold start
  // pays the full BotGuard VM initialization before the first stream
  // resolves. The plugin checks the global `existingBotguard` before
  // creating a real generator, so when unexpired tokens were persisted in
  // the saveState we install a stand-in generator that hands them out and
  // the VM is never initialized. Ids without a restored token delegate to
  // the real generator. Snapshot validity is capped at 2h; the engine
  // invalidates the restored tokens if a stream resolution fails.
  let __kevRestoredPoTokens = null;
  let __kevLastSaveStateJson = '';

  function __kevPoLog(msg) {
    try {
      if (typeof console !== 'undefined' && console.log) console.log(msg);
    } catch (_) {}
  }

  function __kevPoLookup(id) {
    const map = __kevRestoredPoTokens;
    if (map) {
      const now = Date.now();
      if (id) {
        const key = String(id);
        const direct = map[key];
        if (direct && direct.t && direct.exp > now) return direct.t;
        // Newer plugin builds key entries by a binding key that embeds the
        // id (e.g. "session:<visitorData>"), so fall back to a suffix match.
        for (const k in map) {
          if (k.length > key.length && k.endsWith(key)) {
            const e = map[k];
            if (e && e.t && e.exp > now) return e.t;
          }
        }
      }
      // Fall back to the session (visitor-bound) token: those entries are
      // keyed by the long visitorData string, unlike 11-char video ids.
      let best = null;
      for (const k in map) {
        const e = map[k];
        if (!e || !e.t || e.exp <= now) continue;
        if (k.length > 20 && (!best || e.exp > best.exp)) best = e;
      }
      if (best) return best.t;
      for (const k in map) {
        const e = map[k];
        if (e && e.t && e.exp > now && (!best || e.exp > best.exp)) best = e;
      }
      if (best) return best.t;
    }
    return null;
  }

  function __kevPoDelegate(method, args) {
    const cb = args.find(a => typeof a === 'function');
    try {
      if (global.existingBotguard && global.existingBotguard.__kevFake) {
        global.existingBotguard = undefined;
      }
      if (typeof tryGetBotguard === 'function') {
        __kevPoLog('[KevPoToken] no restored token for ' + method + ', delegating to real BotGuard');
        tryGetBotguard(real => {
          try { real[method].apply(real, args); }
          catch (_) { if (cb) cb(undefined); }
        });
        return;
      }
    } catch (_) {}
    if (cb) cb(undefined);
  }

  const __kevFakeBotguard = {
    __kevFake: true,
    provenance: 'engine',
    generatedTokens: {},
    getTokenOrCreate: function () {
      const token = __kevPoLookup(arguments[0] || arguments[1]);
      if (token) {
        const cb = arguments[2];
        if (typeof cb === 'function') cb(token);
        return;
      }
      __kevPoDelegate('getTokenOrCreate', Array.prototype.slice.call(arguments));
    },
    getTokenOrCreateCustom: function () {
      const token = __kevPoLookup(arguments[0]);
      if (token) {
        const cb = arguments[1];
        if (typeof cb === 'function') cb(token);
        return;
      }
      __kevPoDelegate('getTokenOrCreateCustom', Array.prototype.slice.call(arguments));
    },
    refreshMinter: function (cb) { if (typeof cb === 'function') cb(true); },
    generateBase64: function () {
      const token = __kevPoLookup(arguments[0] || arguments[1]);
      if (token) {
        const cb = arguments[2];
        if (typeof cb === 'function') cb(token);
        return;
      }
      __kevPoDelegate('generateBase64', Array.prototype.slice.call(arguments));
    },
  };

  function __kevApplyRestoredPoTokens(toks) {
    const now = Date.now();
    const fresh = {};
    let count = 0;
    if (toks && typeof toks === 'object') {
      for (const k in toks) {
        const e = toks[k];
        if (e && typeof e.t === 'string' && e.t.length > 0 && typeof e.exp === 'number' && e.exp > now) {
          fresh[k] = { t: e.t, exp: e.exp };
          count++;
        }
      }
    }
    if (count > 0) {
      __kevRestoredPoTokens = fresh;
      __kevFakeBotguard.generatedTokens = {};
      for (const k in fresh) {
        __kevFakeBotguard.generatedTokens[k] = {
          tokenBase64: fresh[k].t,
          expires: Math.max(0, Math.round((fresh[k].exp - now) / 1000)),
        };
      }
      global.existingBotguard = __kevFakeBotguard;
      __kevPoLog('[KevPoToken] restored ' + count + ' PoToken(s); BotGuard VM init will be skipped');
    } else {
      __kevRestoredPoTokens = null;
      try {
        if (global.existingBotguard && global.existingBotguard.__kevFake) {
          global.existingBotguard = undefined;
        }
      } catch (_) {}
    }
  }

  function __kevMergePoTokens(stateStr) {
    try {
      const now = Date.now();
      const maxExp = now + 2 * 60 * 60 * 1000;
      const out = {};
      const inst = global.existingBotguard;
      if (inst && inst.__kevFake && __kevRestoredPoTokens) {
        for (const k in __kevRestoredPoTokens) {
          const e = __kevRestoredPoTokens[k];
          if (e && e.t && e.exp > now) out[k] = { t: e.t, exp: e.exp };
        }
      } else if (inst && !inst.__kevFake && inst.generatedTokens) {
        for (const k in inst.generatedTokens) {
          const v = inst.generatedTokens[k];
          if (!v || !v.tokenBase64) continue;
          let exp = 0;
          if (typeof v.refreshAtMs === 'number' && v.refreshAtMs > 0) {
            exp = v.refreshAtMs;
          } else if (typeof v.expires === 'number') {
            if (v.expires > 1e11) {
              exp = v.expires;
            } else {
              const base = (typeof v.createdAtMs === 'number' && v.createdAtMs > 0) ? v.createdAtMs : now;
              exp = base + v.expires * 1000;
            }
          }
          if (!exp) exp = maxExp;
          if (exp > maxExp) exp = maxExp;
          if (exp <= now) continue;
          out[k] = { t: v.tokenBase64, exp: exp };
        }
      }
      if (!Object.keys(out).length) return stateStr;
      const parsed = JSON.parse(stateStr);
      parsed.__kevPoTokens = out;
      return JSON.stringify(parsed);
    } catch (_) {
      return stateStr;
    }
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
    // KevTube experiment: pull any persisted PoTokens out of the saveState
    // (see __kevMergePoTokens) and install the stand-in BotGuard generator
    // before the plugin enables, then hand the plugin its state without our
    // extra field.
    let cleanSaveStateStr = saveStateStr || undefined;
    try {
      if (typeof cleanSaveStateStr === 'string' &&
          cleanSaveStateStr.indexOf('__kevPoTokens') !== -1) {
        const parsedState = JSON.parse(cleanSaveStateStr);
        const toks = parsedState.__kevPoTokens;
        delete parsedState.__kevPoTokens;
        cleanSaveStateStr = JSON.stringify(parsedState);
        __kevApplyRestoredPoTokens(toks);
      } else {
        __kevApplyRestoredPoTokens(null);
      }
    } catch (_) {
      __kevApplyRestoredPoTokens(null);
    }
    // With a saved state the plugin skips the en-US context fetch AND marks the
    // en-US home prefetch as consumed, so getHome() fetches the real
    // authenticated home (personalized feed) instead of a global one.
    source.enable(conf, merged, cleanSaveStateStr);
    return JSON.stringify({ ok: true });
  };

  global.__kevSaveState = function () {
    try {
      if (typeof source.saveState !== 'function') return '';
      const state = source.saveState();
      if (!state || typeof state !== 'string') return '';
      const merged = __kevMergePoTokens(state);
      __kevLastSaveStateJson = merged;
      return merged;
    } catch (_) {
      return '';
    }
  };

  // Returns the full saveState (now including any minted PoTokens) only when
  // it changed since the last __kevSaveState call, so the engine can persist
  // fresh tokens without rewriting SharedPreferences on every request.
  global.__kevSnapshotPoTokens = function () {
    try {
      const before = __kevLastSaveStateJson;
      const s = global.__kevSaveState();
      if (!s || s === before) return '';
      __kevPoLog('[KevPoToken] snapshot updated (' + s.length + ' bytes)');
      return s;
    } catch (_) {
      return '';
    }
  };

  // Drops the stand-in generator and any restored tokens (used by the engine
  // when a stream resolution fails, e.g. a restored token was rejected), so
  // the next request initializes the real BotGuard again.
  global.__kevInvalidatePoTokens = function () {
    try {
      __kevRestoredPoTokens = null;
      if (global.existingBotguard && global.existingBotguard.__kevFake) {
        global.existingBotguard = undefined;
      }
      __kevPoLog('[KevPoToken] invalidated; real BotGuard will be used from now on');
      return global.__kevSaveState() || '';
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
    try {
      if (nextPageToken && pagers.has(nextPageToken)) {
        const prev = pagers.get(nextPageToken);
        pagers.delete(nextPageToken);
        pager = prev.nextPage();
      } else {
        const url = normalizeChannelUrl(tabUrl);
        // source.getChannelContents switches on the numeric Type.Feed values
        // (host-bridge), not the string ids we used to pass here - 'shorts'
        // fell through to the plugin's "Unsupported type" throw and left the
        // Shorts/Streams tabs empty.
        const FEED = (typeof Type !== 'undefined' && Type && Type.Feed)
          ? Type.Feed
          : { Videos: 1, Live: 4, Shorts: 8, Streams: 16, Playlists: 32 };
        const kind = String(tabId || '').toLowerCase();
        if (kind === 'playlists') {
          pager = source.getChannelPlaylists(url);
        } else {
          const typeMap = {
            videos: FEED.Videos,
            shorts: FEED.Shorts,
            streams: FEED.Streams,
            livestreams: FEED.Live,
          };
          pager = source.getChannelContents(
            url, typeMap[kind] ?? FEED.Videos, '', {});
        }
      }
    } catch (e) {
      log('getChannelTab(' + tabId + ') failed: ' +
        (e && e.message ? e.message : e));
      return JSON.stringify({ videos: [], nextPage: null });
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
    // Initial load targets just 2 Shorts so the first video starts quickly
    // (each ShortsVideoPager.nextPage() does a synchronous HTTP call).
    // Pagination fetches a slightly larger batch while the user watches.
    const isInitial = !nextPageToken;
    const TARGET_SHORTS = isInitial ? 2 : 4;
    const MAX_STEPS = isInitial ? 4 : 6;
    let pager;
    if (nextPageToken) {
      if (pagers.has(nextPageToken)) {
        const prev = pagers.get(nextPageToken);
        pagers.delete(nextPageToken);
        pager = prev.nextPage();
      } else {
        log('getShorts: token ' + nextPageToken + ' expired/missing, restarting feed');
        pager = typeof source.getShorts === 'function' ? source.getShorts() : null;
      }
    } else if (typeof source.getShorts === 'function') {
      pager = source.getShorts();
    } else {
      log('getShorts: source.getShorts is unavailable');
      return JSON.stringify({ videos: [], nextPage: null });
    }
    if (!pager) {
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
      } catch (e) {
        log('getShorts step ' + steps + ' failed: ' + (e && e.message ? e.message : e));
        break;
      }
      steps++;
    }

    const nextToken = storePager(pager);
    if (!nextToken) {
      log('getShorts: no more pages (items=' + items.length + ', steps=' + steps + ')');
    }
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

  global.__kevGetUserPlaylists = function () {
    if (typeof source.getUserPlaylists !== 'function') return JSON.stringify([]);
    try {
      const playlists = source.getUserPlaylists() || [];
      return JSON.stringify(Array.isArray(playlists) ? playlists.map((u) => String(u)) : []);
    } catch (e) {
      log('getUserPlaylists failed: ' + (e && e.message ? e.message : e));
      return JSON.stringify([]);
    }
  };

  global.__kevGetUserHistory = function () {
    if (typeof source.getUserHistory !== 'function') {
      return JSON.stringify({ videos: [], nextPage: null });
    }
    try {
      const pager = source.getUserHistory();
      const list = pager && Array.isArray(pager.results) ? pager.results : [];
      const videos = list.map(mapItem).filter(Boolean);
      const nextToken = storePager(pager);
      return JSON.stringify({
        videos,
        nextPage: nextToken,
      });
    } catch (e) {
      log('getUserHistory failed: ' + (e && e.message ? e.message : e));
      return JSON.stringify({ videos: [], nextPage: null });
    }
  };
})(globalThis);
