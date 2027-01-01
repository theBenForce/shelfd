(function () {
  'use strict';

  var CAF_SDK_URL =
    'https://www.gstatic.com/cast/sdk/libs/caf_receiver/v3/cast_receiver_framework.js';
  var DEFAULT_ACTIVE_CLASS = '-epub-media-overlay-active';
  var DEFAULT_PLAYING_CLASS = '-epub-media-overlay-playing';

  var els = {
    app: document.getElementById('receiver-app'),
    idleStatus: document.getElementById('idle-status'),
    fixedStage: document.getElementById('fixed-stage'),
    spreadWrap: document.getElementById('spread-frame-wrap'),
    leftFrame: document.getElementById('spread-left-frame'),
    rightFrame: document.getElementById('spread-right-frame'),
    reflowBookTitle: document.getElementById('reflow-book-title'),
    reflowChapterTitle: document.getElementById('reflow-chapter-title'),
    reflowProse: document.getElementById('reflow-prose'),
    audiobookCover: document.getElementById('audiobook-cover'),
    audiobookTitle: document.getElementById('audiobook-title'),
    audiobookAuthor: document.getElementById('audiobook-author'),
    audiobookChapter: document.getElementById('audiobook-chapter'),
    captionOverlay: document.getElementById('caption-overlay'),
    captionText: document.getElementById('caption-text'),
    errorBanner: document.getElementById('error-banner'),
    errorMessage: document.getElementById('error-message'),
    hudCover: document.getElementById('hud-cover'),
    hudTitle: document.getElementById('hud-title'),
    hudSubtitle: document.getElementById('hud-subtitle'),
    hudStatePill: document.getElementById('hud-state-pill'),
    hudSpeedBadge: document.getElementById('hud-speed-badge'),
    hudTime: document.getElementById('hud-time'),
    hudProgressFill: document.getElementById('hud-progress-fill'),
    previewAudio: document.getElementById('preview-audio'),
  };

  var state = {
    mode: 'idle',
    apiBase: window.location.origin,
    bookId: '',
    token: '',
    bookLoadKey: '',
    book: null,
    readalong: null,
    spreads: [],
    currentSpreadIndex: -1,
    detectedPageSizes: Object.create(null),
    leftPage: null,
    rightPage: null,
    leftSrc: '',
    rightSrc: '',
    chapterCache: new Map(),
    chapterLoading: new Set(),
    renderedChapterIndex: -1,
    renderedWordEls: [],
    renderedParaBySeg: [],
    activeSegIdx: -1,
    activeWordEl: null,
    activeParaEl: null,
    lastHighlightKey: '',
    trackGlobalBegin: 0,
    trackGlobalEnd: 0,
    audioSrc: '',
    anchorTimeSec: 0,
    anchorPerfMs: performance.now(),
    globalTimeSec: 0,
    durationSec: 0,
    speed: 1.0,
    playing: false,
    captionsEnabled: false,
    isPreview: false,
    previewTracks: [],
    previewTrackIndex: 0,
    cafStarted: false,
  };

  var tickTimer = null;

  function trimTrailingSlash(raw) {
    var s = String(raw || '').trim();
    while (s.endsWith('/')) {
      s = s.slice(0, -1);
    }
    return s;
  }

  function normalizeHref(raw) {
    var s = String(raw || '').trim().replace(/\\/g, '/');
    var hashIdx = s.indexOf('#');
    if (hashIdx >= 0) {
      s = s.slice(0, hashIdx);
    }
    while (s.startsWith('./')) {
      s = s.slice(2);
    }
    while (s.startsWith('/')) {
      s = s.slice(1);
    }
    return s.toLowerCase();
  }

  function appendToken(rawUrl, token) {
    if (!token) return rawUrl;
    try {
      var u = new URL(rawUrl, state.apiBase || window.location.origin);
      u.searchParams.set('token', token);
      return u.toString();
    } catch (_) {
      var sep = rawUrl.indexOf('?') >= 0 ? '&' : '?';
      return rawUrl + sep + 'token=' + encodeURIComponent(token);
    }
  }

  function isSameOriginAsApi(candidateEvent) {
    var trusted = state.apiBase || window.location.origin;
    try {
      if ('Origin' in globalThis) {
        var senderOrigin;
        try {
          senderOrigin = Origin.from(candidateEvent);
        } catch (_) {
          senderOrigin = Origin.from(candidateEvent.origin);
        }
        return senderOrigin.isSameOrigin(Origin.from(trusted));
      }
      var candUrl = new URL(candidateEvent.origin);
      var trustedUrl = new URL(trusted);
      return candUrl.origin !== 'null' && candUrl.origin === trustedUrl.origin;
    } catch (_) {
      return false;
    }
  }

  function targetOriginForApi() {
    try {
      var u = new URL(state.apiBase || window.location.origin);
      return u.origin !== 'null' ? u.origin : '*';
    } catch (_) {
      return '*';
    }
  }

  function setError(message) {
    if (!message) {
      els.errorBanner.hidden = true;
      els.errorMessage.textContent = '';
      return;
    }
    els.errorMessage.textContent = String(message);
    els.errorBanner.hidden = false;
  }

  function formatDuration(sec) {
    var total = Math.max(0, Math.floor(Number(sec) || 0));
    var h = Math.floor(total / 3600);
    var m = Math.floor((total % 3600) / 60);
    var s = total % 60;
    var mm = String(m).padStart(2, '0');
    var ss = String(s).padStart(2, '0');
    if (h > 0) {
      return h + ':' + mm + ':' + ss;
    }
    return mm + ':' + ss;
  }

  function formatSpeed(speed) {
    var n = Number(speed) || 1.0;
    var fixed = n.toFixed(2);
    if (fixed.endsWith('0')) {
      return n.toFixed(1) + 'x';
    }
    return fixed + 'x';
  }

  function getBookAuthors(book) {
    if (!book || !Array.isArray(book.authors) || book.authors.length === 0) {
      return '';
    }
    return book.authors
      .map(function (a) {
        return (a && a.name) || '';
      })
      .filter(Boolean)
      .join(', ');
  }

  function resolveCoverUrl(book) {
    if (!book) return '';
    if (book.cover_url || book.cover_path) {
      return appendToken(state.apiBase + '/api/v1/books/' + encodeURIComponent(book.id) + '/cover', state.token);
    }
    return '';
  }

  function resolveMode(book, readalong) {
    if (!book) return 'idle';
    var hasSegs = !!(readalong && Array.isArray(readalong.segments) && readalong.segments.length > 0);
    var hasReadalong = !!(book.has_readalong || (readalong && readalong.has_readalong) || hasSegs);
    if (book.layout === 'pre-paginated' && Array.isArray(book.spine) && book.spine.length > 0) {
      return 'fixed';
    }
    if (hasReadalong && hasSegs) {
      return 'reflow';
    }
    return 'audiobook';
  }

  function setMode(nextMode) {
    state.mode = nextMode;
    els.app.setAttribute('data-mode', nextMode);
    if (nextMode === 'fixed') {
      requestAnimationFrame(layoutFixedSpreadFrames);
    }
  }

  function isGatefoldPage(item) {
    if (!item) return false;
    var w = Number(item.page_width) || 0;
    var h = Number(item.page_height) || 0;
    if (w > 0 && h > 0 && w / h > 1.2) {
      return true;
    }
    return item.page_spread === 'center';
  }

  function computeFixedSpreads(spine) {
    if (!Array.isArray(spine) || spine.length === 0) return [];
    var spreads = [
      {
        spreadIndex: 0,
        leftPage: null,
        rightPage: spine[0],
        isSingle: true,
        isGatefold: isGatefoldPage(spine[0]),
      },
    ];
    var i = 1;
    while (i < spine.length) {
      var cur = spine[i];
      if (isGatefoldPage(cur)) {
        spreads.push({
          spreadIndex: spreads.length,
          leftPage: null,
          rightPage: cur,
          isSingle: true,
          isGatefold: true,
        });
        i++;
        continue;
      }
      if (i + 1 < spine.length) {
        var next = spine[i + 1];
        if (isGatefoldPage(next)) {
          spreads.push({
            spreadIndex: spreads.length,
            leftPage: null,
            rightPage: cur,
            isSingle: true,
            isGatefold: false,
          });
          i++;
        } else {
          spreads.push({
            spreadIndex: spreads.length,
            leftPage: cur,
            rightPage: next,
            isSingle: false,
            isGatefold: false,
          });
          i += 2;
        }
      } else {
        spreads.push({
          spreadIndex: spreads.length,
          leftPage: null,
          rightPage: cur,
          isSingle: true,
          isGatefold: false,
        });
        i++;
      }
    }
    return spreads;
  }

  function spreadLabel(spread) {
    if (!spread) return '';
    if (spread.isSingle || !spread.leftPage) {
      var idx = spread.rightPage.chapter_index > 0 ? spread.rightPage.chapter_index : spread.spreadIndex + 1;
      return 'Page ' + idx;
    }
    var li = spread.leftPage.chapter_index > 0 ? spread.leftPage.chapter_index : spread.spreadIndex * 2;
    var ri = spread.rightPage.chapter_index > 0 ? spread.rightPage.chapter_index : li + 1;
    return 'Pages ' + li + '\u2013' + ri;
  }

  function spreadContainsPage(spread, page, chapterIndex) {
    if (!spread) return false;
    if (page && page.id) {
      if (spread.rightPage && spread.rightPage.id === page.id) return true;
      if (spread.leftPage && spread.leftPage.id === page.id) return true;
    }
    if (chapterIndex > 0) {
      if (spread.rightPage && spread.rightPage.chapter_index === chapterIndex) return true;
      if (spread.leftPage && spread.leftPage.chapter_index === chapterIndex) return true;
    }
    return false;
  }

  function pageDims(page) {
    if (!page) return { w: 1000, h: 1000 };
    var pw = Number(page.page_width) || 0;
    var ph = Number(page.page_height) || 0;
    if (pw > 0 && ph > 0) return { w: pw, h: ph };
    var key = String(page.id || page.chapter_index || '');
    var det = state.detectedPageSizes[key];
    if (det && det.w > 0 && det.h > 0) return det;
    return { w: 1000, h: 1000 };
  }

  function pageHtmlUrl(page) {
    var ident = page.id ? page.id : page.chapter_index;
    var raw =
      state.apiBase +
      '/api/v1/books/' +
      encodeURIComponent(state.bookId) +
      '/chapters/' +
      encodeURIComponent(String(ident)) +
      '/html?fit=scale';
    return appendToken(raw, state.token);
  }

  function findPageForSegment(seg) {
    if (!seg || !state.book || !Array.isArray(state.book.spine)) return null;
    var spine = state.book.spine;
    var segHref = normalizeHref(seg.chapter_href);
    if (segHref) {
      for (var i = 0; i < spine.length; i++) {
        var itemHref = normalizeHref(spine[i].href);
        if (itemHref && itemHref === segHref) return spine[i];
      }
      var segBase = segHref.split('/').pop();
      if (segBase) {
        var matches = spine.filter(function (it) {
          var ih = normalizeHref(it.href);
          return ih && ih.split('/').pop() === segBase;
        });
        if (matches.length === 1) return matches[0];
      }
    }
    if (seg.chapter_index > 0) {
      for (var j = 0; j < spine.length; j++) {
        if (spine[j].chapter_index === seg.chapter_index) return spine[j];
      }
      if (seg.chapter_index - 1 < spine.length) {
        return spine[seg.chapter_index - 1];
      }
    }
    return null;
  }

  function segmentIndexAt(segments, posSec) {
    if (!Array.isArray(segments) || segments.length === 0) return -1;
    for (var i = 0; i < segments.length; i++) {
      var seg = segments[i];
      if (posSec >= seg.global_begin && posSec < seg.global_end) {
        return i;
      }
    }
    var last = segments[segments.length - 1];
    if (posSec >= last.global_end && posSec - last.global_end < 0.5) {
      return segments.length - 1;
    }
    return -1;
  }

  function layoutFixedSpreadFrames() {
    if (state.mode !== 'fixed') return;
    var spread = state.spreads[state.currentSpreadIndex];
    if (!spread) return;

    var stageRect = els.fixedStage.getBoundingClientRect();
    var availW = Math.max(80, stageRect.width - 36);
    var availH = Math.max(80, stageRect.height - 24);

    if (spread.isSingle || !spread.leftPage) {
      els.spreadWrap.setAttribute('data-spread-layout', 'single');
      var dims = pageDims(spread.rightPage);
      var scale = Math.min(availW / dims.w, availH / dims.h);
      var w = Math.max(40, Math.round(dims.w * scale));
      var h = Math.max(40, Math.round(dims.h * scale));
      els.rightFrame.style.width = w + 'px';
      els.rightFrame.style.height = h + 'px';
      callFitInsideFrame(els.rightFrame, w, h);
    } else {
      els.spreadWrap.setAttribute('data-spread-layout', 'two-page');
      var ld = pageDims(spread.leftPage);
      var rd = pageDims(spread.rightPage);
      var combinedW = ld.w + rd.w;
      var combinedH = Math.max(ld.h, rd.h);
      var twoScale = Math.min(availW / combinedW, availH / combinedH);
      var lw = Math.max(40, Math.round(ld.w * twoScale));
      var lh = Math.max(40, Math.round(ld.h * twoScale));
      var rw = Math.max(40, Math.round(rd.w * twoScale));
      var rh = Math.max(40, Math.round(rd.h * twoScale));
      els.leftFrame.style.width = lw + 'px';
      els.leftFrame.style.height = lh + 'px';
      els.rightFrame.style.width = rw + 'px';
      els.rightFrame.style.height = rh + 'px';
      callFitInsideFrame(els.leftFrame, lw, lh);
      callFitInsideFrame(els.rightFrame, rw, rh);
    }
  }

  function callFitInsideFrame(frame, w, h) {
    try {
      if (frame && frame.contentWindow && typeof frame.contentWindow.__shelfdFitPage === 'function') {
        frame.contentWindow.__shelfdFitPage(w, h);
      }
    } catch (_) {
      // Cross-origin frame handles resize listener internally.
    }
  }

  function showSpread(index) {
    if (index < 0 || index >= state.spreads.length) return;
    if (index === state.currentSpreadIndex) return;

    state.currentSpreadIndex = index;
    state.lastHighlightKey = '';
    var spread = state.spreads[index];
    state.leftPage = spread.leftPage || null;
    state.rightPage = spread.rightPage || null;

    if (spread.isSingle || !spread.leftPage) {
      els.spreadWrap.setAttribute('data-spread-layout', 'single');
      if (state.leftSrc !== '') {
        state.leftSrc = '';
        els.leftFrame.removeAttribute('src');
      }
    } else {
      els.spreadWrap.setAttribute('data-spread-layout', 'two-page');
      var nextLeftUrl = pageHtmlUrl(spread.leftPage);
      if (state.leftSrc !== nextLeftUrl) {
        state.leftSrc = nextLeftUrl;
        els.leftFrame.src = nextLeftUrl;
      }
    }

    var nextRightUrl = pageHtmlUrl(spread.rightPage);
    if (state.rightSrc !== nextRightUrl) {
      state.rightSrc = nextRightUrl;
      els.rightFrame.src = nextRightUrl;
    }

    layoutFixedSpreadFrames();
    updateHud();
    emitFixedHighlight(true);
  }

  function emitFixedHighlight(force) {
    if (state.mode !== 'fixed' || !state.readalong) return;
    var seg = state.activeSegIdx >= 0 ? state.readalong.segments[state.activeSegIdx] : null;
    var targetPage = findPageForSegment(seg);
    var chapterHref =
      (targetPage && targetPage.href) || (seg && seg.chapter_href) || '';
    var fragmentId = seg ? seg.fragment_id || '' : '';
    var activeClass = state.readalong.active_class || DEFAULT_ACTIVE_CLASS;
    var playbackActiveClass =
      state.readalong.playback_active_class || DEFAULT_PLAYING_CLASS;
    var key =
      (targetPage ? targetPage.id || targetPage.chapter_index : '') +
      '|' +
      chapterHref +
      '|' +
      fragmentId +
      '|' +
      (state.playing ? '1' : '0');
    if (!force && key === state.lastHighlightKey) return;
    state.lastHighlightKey = key;

    var payload = {
      type: 'shelfd:readalong-highlight',
      bookId: state.bookId,
      chapterHref: chapterHref,
      fragmentId: fragmentId,
      activeClass: activeClass,
      playbackActiveClass: playbackActiveClass,
      playing: state.playing,
    };
    var origin = targetOriginForApi();
    postHighlightToFrame(els.leftFrame, payload, origin);
    postHighlightToFrame(els.rightFrame, payload, origin);
  }

  function postHighlightToFrame(frame, payload, targetOrigin) {
    if (!frame || !frame.getAttribute('src') || !frame.contentWindow) return;
    try {
      frame.contentWindow.postMessage(payload, targetOrigin);
    } catch (_) {}
  }

  // --- Reflowable TV Reader ---

  function normalizeWordToken(raw) {
    return String(raw || '')
      .toLowerCase()
      .replace(/^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$/gu, '');
  }

  function isWordGranular(chapterSegEntries) {
    if (chapterSegEntries.length <= 8) return false;
    var lengths = chapterSegEntries
      .map(function (entry) {
        return String(entry.seg.text || '').trim().length;
      })
      .filter(function (n) {
        return n > 0;
      })
      .sort(function (a, b) {
        return a - b;
      });
    if (lengths.length === 0) return false;
    var median = lengths[Math.floor(lengths.length / 2)];
    return median <= 18;
  }

  function renderReflowChapter(chapterIndex) {
    if (!state.readalong || !Array.isArray(state.readalong.segments)) return;
    var entries = [];
    for (var i = 0; i < state.readalong.segments.length; i++) {
      var seg = state.readalong.segments[i];
      if ((seg.chapter_index || 1) === chapterIndex) {
        entries.push({ segIdx: i, seg: seg });
      }
    }

    var chapter = state.chapterCache.get(chapterIndex) || null;
    if (!chapter && !state.chapterLoading.has(chapterIndex) && state.bookId) {
      fetchChapter(chapterIndex);
    }

    els.reflowBookTitle.textContent = (state.book && state.book.title) || '';
    els.reflowChapterTitle.textContent =
      (chapter && chapter.title) || 'Chapter ' + chapterIndex;

    els.reflowProse.textContent = '';
    state.renderedChapterIndex = chapterIndex;
    state.renderedWordEls = Object.create(null);
    state.renderedParaBySeg = Object.create(null);
    state.activeWordEl = null;
    state.activeParaEl = null;

    if (entries.length === 0) {
      var emptyEl = document.createElement('p');
      emptyEl.className = 'reflow-empty';
      emptyEl.textContent = 'No synchronized text segments available for this chapter.';
      els.reflowProse.appendChild(emptyEl);
      return;
    }

    var frag = document.createDocumentFragment();
    var wordMode = isWordGranular(entries);

    if (!wordMode) {
      for (var p = 0; p < entries.length; p++) {
        var entry = entries[p];
        var txt = String(entry.seg.text || '').trim();
        if (!txt) continue;
        var paraEl = document.createElement('p');
        paraEl.className = 'tv-para is-segment-only';
        paraEl.setAttribute('data-seg-idx', String(entry.segIdx));
        paraEl.textContent = txt;
        state.renderedWordEls[entry.segIdx] = paraEl;
        state.renderedParaBySeg[entry.segIdx] = paraEl;
        frag.appendChild(paraEl);
      }
      els.reflowProse.appendChild(frag);
      return;
    }

    // Align word-level SMIL segments onto chapter paragraphs so prose wraps naturally.
    var rawPlain =
      (chapter && (chapter.content_plain || chapter.content)) || '';
    var paragraphs = rawPlain
      .split(/\n+/)
      .map(function (s) {
        return s.trim();
      })
      .filter(Boolean);

    if (paragraphs.length > 0) {
      var segCursor = 0;
      for (var pi = 0; pi < paragraphs.length; pi++) {
        var rawPara = paragraphs[pi];
        var isHeading = /^#{1,6}\s+/.test(rawPara);
        var cleanPara = rawPara.replace(/^#{1,6}\s+/, '').trim();
        if (!cleanPara) continue;

        var pEl = document.createElement('p');
        pEl.className = isHeading ? 'tv-para tv-heading' : 'tv-para';
        var tokens = cleanPara.split(/(\s+)/);
        var wordsInPara = [];
        for (var wi = 0; wi < tokens.length; wi++) {
          if (tokens[wi] && !/^\s+$/.test(tokens[wi])) {
            wordsInPara.push(normalizeWordToken(tokens[wi]));
          }
        }
        var wordPos = 0;
        for (var ti = 0; ti < tokens.length; ti++) {
          var tok = tokens[ti];
          if (!tok) continue;
          if (/^\s+$/.test(tok)) {
            pEl.appendChild(document.createTextNode(' '));
            continue;
          }
          var normTok = wordsInPara[wordPos];
          var nextNormTok = wordPos + 1 < wordsInPara.length ? wordsInPara[wordPos + 1] : '';
          wordPos++;

          var matchedIdx = -1;
          if (normTok) {
            for (var look = 0; look < 10 && segCursor + look < entries.length; look++) {
              var cand = entries[segCursor + look];
              var candNorm = normalizeWordToken(cand.seg.text);
              if (!candNorm || candNorm !== normTok) continue;
              // Require a 2-word anchor before jumping ahead across un-narrated words (e.g. headings).
              if (look > 1) {
                var nextCand = segCursor + look + 1 < entries.length
                  ? normalizeWordToken(entries[segCursor + look + 1].seg.text)
                  : '';
                if (!nextNormTok || nextCand !== nextNormTok) {
                  continue;
                }
              }
              matchedIdx = segCursor + look;
              break;
            }
          }
          if (matchedIdx >= 0) {
            var span = document.createElement('span');
            span.className = 'tv-word';
            span.setAttribute('data-seg-idx', String(entries[matchedIdx].segIdx));
            span.textContent = tok;
            state.renderedWordEls[entries[matchedIdx].segIdx] = span;
            state.renderedParaBySeg[entries[matchedIdx].segIdx] = pEl;
            pEl.appendChild(span);
            segCursor = matchedIdx + 1;
          } else {
            pEl.appendChild(document.createTextNode(tok));
          }
        }
        frag.appendChild(pEl);
      }
      // Append any trailing unmatched segments so nothing is hidden on TV.
      if (segCursor < entries.length) {
        var extra = document.createElement('p');
        extra.className = 'tv-para';
        for (var ei = segCursor; ei < entries.length; ei++) {
          var eSpan = document.createElement('span');
          eSpan.className = 'tv-word';
          eSpan.setAttribute('data-seg-idx', String(entries[ei].segIdx));
          eSpan.textContent = String(entries[ei].seg.text || '').trim();
          state.renderedWordEls[entries[ei].segIdx] = eSpan;
          state.renderedParaBySeg[entries[ei].segIdx] = extra;
          extra.appendChild(eSpan);
          if (ei < entries.length - 1) extra.appendChild(document.createTextNode(' '));
        }
        frag.appendChild(extra);
      }
    } else {
      // Fallback chunking (~45 words per paragraph) when chapter prose isn't loaded yet.
      var chunkSize = 45;
      for (var c = 0; c < entries.length; c += chunkSize) {
        var chunkPara = document.createElement('p');
        chunkPara.className = 'tv-para';
        var limit = Math.min(entries.length, c + chunkSize);
        for (var k = c; k < limit; k++) {
          var wSpan = document.createElement('span');
          wSpan.className = 'tv-word';
          wSpan.setAttribute('data-seg-idx', String(entries[k].segIdx));
          wSpan.textContent = String(entries[k].seg.text || '').trim();
          state.renderedWordEls[entries[k].segIdx] = wSpan;
          state.renderedParaBySeg[entries[k].segIdx] = chunkPara;
          chunkPara.appendChild(wSpan);
          if (k < limit - 1) chunkPara.appendChild(document.createTextNode(' '));
        }
        frag.appendChild(chunkPara);
      }
    }

    els.reflowProse.appendChild(frag);
  }

  function fetchChapter(chapterIndex) {
    if (!state.bookId || state.chapterLoading.has(chapterIndex)) return;
    state.chapterLoading.add(chapterIndex);
    var url = appendToken(
      state.apiBase +
        '/api/v1/books/' +
        encodeURIComponent(state.bookId) +
        '/chapters/' +
        encodeURIComponent(String(chapterIndex)),
      state.token
    );
    fetch(url)
      .then(function (resp) {
        if (!resp.ok) throw new Error('HTTP ' + resp.status);
        return resp.json();
      })
      .then(function (data) {
        state.chapterCache.set(chapterIndex, data);
        if (state.mode === 'reflow' && state.renderedChapterIndex === chapterIndex) {
          renderReflowChapter(chapterIndex);
          applyReflowActive(state.activeSegIdx, true);
        }
      })
      .catch(function () {
        // Fallback chunked segments remain displayed.
      })
      .finally(function () {
        state.chapterLoading.delete(chapterIndex);
      });
  }

  function applyReflowActive(segIdx, forceScroll) {
    if (state.mode !== 'reflow' || !state.readalong) return;
    var seg = segIdx >= 0 ? state.readalong.segments[segIdx] : null;
    var targetChapter = seg ? seg.chapter_index || 1 : (state.renderedChapterIndex > 0 ? state.renderedChapterIndex : 1);

    if (state.renderedChapterIndex !== targetChapter) {
      renderReflowChapter(targetChapter);
    }

    var nextWord = segIdx >= 0 ? state.renderedWordEls[segIdx] : null;
    if (state.activeWordEl && state.activeWordEl !== nextWord) {
      state.activeWordEl.classList.remove('active');
    }
    state.activeWordEl = nextWord || null;
    if (state.activeWordEl) {
      state.activeWordEl.classList.add('active');
    }

    var nextPara = segIdx >= 0 ? state.renderedParaBySeg[segIdx] : null;
    if (nextPara !== state.activeParaEl || (forceScroll && nextPara)) {
      if (state.activeParaEl) state.activeParaEl.classList.remove('active-para');
      state.activeParaEl = nextPara || null;
      if (state.activeParaEl) {
        state.activeParaEl.classList.add('active-para');
        try {
          state.activeParaEl.scrollIntoView({
            behavior: forceScroll ? 'auto' : 'smooth',
            block: 'center',
          });
        } catch (_) {}
      }
    }
  }

  // --- Shared Render & Clock Loop ---

  function updateHud() {
    var book = state.book;
    els.hudTitle.textContent = (book && book.title) || 'Shelfd';

    var subParts = [];
    if (state.mode === 'fixed' && state.spreads[state.currentSpreadIndex]) {
      subParts.push(spreadLabel(state.spreads[state.currentSpreadIndex]) + ' of ' + ((book && book.spine) ? book.spine.length : 0));
    } else if (state.mode === 'reflow' && state.renderedChapterIndex > 0) {
      var ch = state.chapterCache.get(state.renderedChapterIndex);
      subParts.push((ch && ch.title) || 'Chapter ' + state.renderedChapterIndex);
    } else if (book) {
      var author = getBookAuthors(book);
      if (author) subParts.push(author);
    }
    els.hudSubtitle.textContent = subParts.join(' \u00b7 ') || 'Read-Along';

    var coverUrl = resolveCoverUrl(book);
    if (coverUrl) {
      if (els.hudCover.src !== coverUrl) els.hudCover.src = coverUrl;
      els.hudCover.hidden = false;
      if (els.audiobookCover.src !== coverUrl) els.audiobookCover.src = coverUrl;
      els.audiobookCover.hidden = false;
    } else {
      els.hudCover.hidden = true;
      els.audiobookCover.hidden = true;
    }

    if (book) {
      els.audiobookTitle.textContent = book.title || '';
      els.audiobookAuthor.textContent = getBookAuthors(book);
      var narr = state.readalong && state.readalong.narrator;
      els.audiobookChapter.textContent = narr ? 'Narrated by ' + narr : '';
    }

    els.hudStatePill.textContent = state.playing ? 'PLAYING' : 'PAUSED';
    els.hudStatePill.classList.toggle('is-playing', state.playing);
    els.hudSpeedBadge.textContent = formatSpeed(state.speed);

    var dur = state.durationSec > 0 ? state.durationSec : 0;
    var pos = Math.max(0, state.globalTimeSec);
    if (dur > 0) pos = Math.min(pos, dur);
    els.hudTime.textContent = formatDuration(pos) + ' / ' + formatDuration(dur);
    var pct = dur > 0 ? Math.min(100, Math.max(0, (pos / dur) * 100)) : 0;
    els.hudProgressFill.style.inlineSize = pct.toFixed(2) + '%';
  }

  function updateCaptions(seg) {
    if (!state.captionsEnabled || !seg || !seg.text) {
      els.captionOverlay.hidden = true;
      els.captionText.textContent = '';
      return;
    }
    els.captionText.textContent = String(seg.text).trim();
    els.captionOverlay.hidden = false;
  }

  function applyGlobalTime(globalSec, forceSync) {
    var clamped = Math.max(0, Number(globalSec) || 0);
    if (state.durationSec > 0) {
      clamped = Math.min(clamped, state.durationSec);
    }
    state.globalTimeSec = clamped;

    var segs = (state.readalong && state.readalong.segments) || [];
    var nextIdx = segmentIndexAt(segs, clamped);
    var segChanged = nextIdx !== state.activeSegIdx;
    var prevIdx = state.activeSegIdx;

    if (state.mode === 'fixed') {
      var targetSeg = nextIdx >= 0 ? segs[nextIdx] : null;
      var targetPage = findPageForSegment(targetSeg);
      if (targetPage || (targetSeg && targetSeg.chapter_index > 0)) {
        var foundIdx = -1;
        for (var i = 0; i < state.spreads.length; i++) {
          if (spreadContainsPage(state.spreads[i], targetPage, targetSeg ? targetSeg.chapter_index : 0)) {
            foundIdx = i;
            break;
          }
        }
        if (foundIdx >= 0 && foundIdx !== state.currentSpreadIndex) {
          state.activeSegIdx = nextIdx;
          showSpread(foundIdx);
        }
      } else if (state.currentSpreadIndex < 0 && state.spreads.length > 0) {
        showSpread(0);
      }
      state.activeSegIdx = nextIdx;
      emitFixedHighlight(forceSync || segChanged);
    } else if (state.mode === 'reflow') {
      if (segChanged || forceSync) {
        state.activeSegIdx = nextIdx;
        applyReflowActive(nextIdx, forceSync);
      }
    } else {
      state.activeSegIdx = nextIdx;
    }

    if (prevIdx !== state.activeSegIdx || forceSync) {
      updateCaptions(nextIdx >= 0 ? segs[nextIdx] : null);
    }
    updateHud();
  }

  function syncAnchor(localTimeSec, isPlaying, speed) {
    if (typeof speed === 'number' && speed > 0) {
      state.speed = speed;
    }
    if (typeof isPlaying === 'boolean') {
      state.playing = isPlaying;
    }
    state.anchorTimeSec = state.trackGlobalBegin + Math.max(0, Number(localTimeSec) || 0);
    state.anchorPerfMs = performance.now();
    applyGlobalTime(state.anchorTimeSec, true);
  }

  function ensureTicker() {
    if (tickTimer !== null) return;
    tickTimer = window.setInterval(function () {
      if (state.mode === 'idle') return;
      if (state.isPreview && els.previewAudio) {
        if (!els.previewAudio.paused) {
          state.playing = true;
          state.speed = els.previewAudio.playbackRate || state.speed;
          applyGlobalTime(state.trackGlobalBegin + (els.previewAudio.currentTime || 0), false);
        }
        return;
      }
      if (!state.playing) return;
      var elapsedSec = Math.max(0, (performance.now() - state.anchorPerfMs) / 1000.0);
      var interp = state.anchorTimeSec + elapsedSec * state.speed;
      applyGlobalTime(interp, false);
    }, 50);
  }

  // --- Metadata Parsing & API Loading ---

  function extractShelfdInfo(loadData, mediaInfo) {
    var shelfd =
      (mediaInfo && mediaInfo.customData && mediaInfo.customData.shelfd) ||
      (loadData && loadData.customData && loadData.customData.shelfd) ||
      null;
    var contentId = (mediaInfo && (mediaInfo.contentUrl || mediaInfo.contentId)) || '';

    var apiBase = (shelfd && shelfd.apiBase) || '';
    var bookId = (shelfd && shelfd.bookId) || '';
    var token = (shelfd && shelfd.token) || '';
    var audioSrc = (shelfd && shelfd.audioSrc) || '';
    var trackGlobalBegin =
      shelfd && typeof shelfd.trackGlobalBegin === 'number' ? shelfd.trackGlobalBegin : null;
    var trackGlobalEnd =
      shelfd && typeof shelfd.trackGlobalEnd === 'number' ? shelfd.trackGlobalEnd : null;

    if (contentId) {
      try {
        var u = new URL(contentId, window.location.origin);
        if (!apiBase) apiBase = u.origin;
        if (!token) token = u.searchParams.get('token') || '';
        if (!bookId) {
          var m = u.pathname.match(/\/api\/v1\/(?:audiobooks|books)\/([^/]+)/);
          if (m && m[1]) bookId = decodeURIComponent(m[1]);
        }
        if (!audioSrc) {
          var assetMatch = u.pathname.match(/\/api\/v1\/books\/[^/]+\/assets\/(.+)$/);
          if (assetMatch && assetMatch[1]) audioSrc = decodeURIComponent(assetMatch[1]);
        }
      } catch (_) {}
    }

    var queryApiBase = '';
    try {
      queryApiBase = (new URLSearchParams(window.location.search).get('api_base') || '').trim();
    } catch (_) {}

    if (bookId && bookId === state.bookId) {
      if (!apiBase && state.apiBase) apiBase = state.apiBase;
      if (!token && state.token) token = state.token;
    }

    return {
      apiBase: trimTrailingSlash(apiBase || queryApiBase || window.location.origin),
      bookId: bookId,
      token: token,
      audioSrc: audioSrc,
      trackGlobalBegin: trackGlobalBegin,
      trackGlobalEnd: trackGlobalEnd,
    };
  }

  function updateTrackOffset(info) {
    if (typeof info.trackGlobalBegin === 'number') {
      state.trackGlobalBegin = info.trackGlobalBegin;
      state.trackGlobalEnd = typeof info.trackGlobalEnd === 'number' ? info.trackGlobalEnd : 0;
      state.audioSrc = info.audioSrc || '';
      return;
    }
    if (info.audioSrc && state.readalong && Array.isArray(state.readalong.audio_tracks)) {
      var target = normalizeHref(info.audioSrc);
      for (var i = 0; i < state.readalong.audio_tracks.length; i++) {
        var tr = state.readalong.audio_tracks[i];
        if (normalizeHref(tr.audio_src) === target || normalizeHref(tr.stream_url).indexOf(target) >= 0) {
          state.trackGlobalBegin = Number(tr.global_begin) || 0;
          state.trackGlobalEnd = Number(tr.global_end) || 0;
          state.audioSrc = tr.audio_src || info.audioSrc;
          return;
        }
      }
    }
    state.trackGlobalBegin = 0;
    state.trackGlobalEnd = 0;
    state.audioSrc = info.audioSrc || '';
  }

  function loadBookState(info, initialGlobalTime) {
    if (!info || !info.bookId) {
      setError('Missing book identifier in Cast payload.');
      return Promise.resolve();
    }

    setError('');
    var key = info.apiBase + '|' + info.bookId + '|' + info.token;
    state.apiBase = info.apiBase;
    state.bookId = info.bookId;
    state.token = info.token;

    if (key === state.bookLoadKey && state.book) {
      updateTrackOffset(info);
      if (typeof initialGlobalTime === 'number') {
        state.anchorTimeSec = initialGlobalTime;
        state.anchorPerfMs = performance.now();
        applyGlobalTime(initialGlobalTime, true);
      }
      return Promise.resolve();
    }

    state.bookLoadKey = key;
    state.book = null;
    state.readalong = null;
    state.spreads = [];
    state.currentSpreadIndex = -1;
    state.detectedPageSizes = Object.create(null);
    state.leftPage = null;
    state.rightPage = null;
    state.leftSrc = '';
    state.rightSrc = '';
    state.chapterCache = new Map();
    state.chapterLoading = new Set();
    state.renderedChapterIndex = -1;
    state.renderedWordEls = Object.create(null);
    state.renderedParaBySeg = Object.create(null);
    state.activeSegIdx = -1;
    state.activeWordEl = null;
    state.activeParaEl = null;
    state.lastHighlightKey = '';
    els.leftFrame.removeAttribute('src');
    els.rightFrame.removeAttribute('src');
    els.idleStatus.textContent = 'Loading book pages\u2026';

    var bookUrl = appendToken(
      info.apiBase + '/api/v1/books/' + encodeURIComponent(info.bookId),
      info.token
    );
    var readalongUrl = appendToken(
      info.apiBase + '/api/v1/books/' + encodeURIComponent(info.bookId) + '/readalong',
      info.token
    );

    return Promise.all([
      fetch(bookUrl).then(function (r) {
        if (!r.ok) throw new Error('Book load failed (HTTP ' + r.status + ')');
        return r.json();
      }),
      fetch(readalongUrl)
        .then(function (r) {
          if (!r.ok) return null;
          return r.json();
        })
        .catch(function () {
          return null;
        }),
    ])
      .then(function (results) {
        if (state.bookLoadKey !== key) return;
        var book = results[0];
        var readalong = results[1];
        state.book = book;
        state.readalong = readalong;

        var dur =
          (readalong && Number(readalong.duration_seconds)) ||
          (book && Number(book.duration_seconds)) ||
          0;
        if (readalong && Array.isArray(readalong.segments) && readalong.segments.length > 0) {
          var lastEnd = Number(readalong.segments[readalong.segments.length - 1].global_end) || 0;
          if (lastEnd > dur) dur = lastEnd;
        }
        state.durationSec = dur;
        updateTrackOffset(info);

        var mode = resolveMode(book, readalong);
        if (mode === 'fixed') {
          state.spreads = computeFixedSpreads(book.spine);
          setMode('fixed');
          var startSec = typeof initialGlobalTime === 'number' ? initialGlobalTime : state.globalTimeSec;
          var startSegIdx = segmentIndexAt((readalong && readalong.segments) || [], startSec);
          var startSeg = startSegIdx >= 0 ? readalong.segments[startSegIdx] : null;
          var targetSpread = 0;
          if (startSeg) {
            var spPage = findPageForSegment(startSeg);
            for (var i = 0; i < state.spreads.length; i++) {
              if (spreadContainsPage(state.spreads[i], spPage, startSeg.chapter_index || 0)) {
                targetSpread = i;
                break;
              }
            }
          }
          showSpread(targetSpread);
          applyGlobalTime(startSec, true);
        } else if (mode === 'reflow') {
          setMode('reflow');
          var reflowStart = typeof initialGlobalTime === 'number' ? initialGlobalTime : state.globalTimeSec;
          var firstCh =
            (readalong && readalong.segments && readalong.segments[0] && readalong.segments[0].chapter_index) || 1;
          var initSegIdx = segmentIndexAt((readalong && readalong.segments) || [], reflowStart);
          if (initSegIdx >= 0) {
            firstCh = readalong.segments[initSegIdx].chapter_index || firstCh;
          }
          renderReflowChapter(firstCh);
          applyGlobalTime(reflowStart, true);
        } else {
          setMode('audiobook');
          updateHud();
        }
      })
      .catch(function (err) {
        if (state.bookLoadKey !== key) return;
        setError('Unable to load book from ' + info.apiBase + ': ' + (err && err.message ? err.message : 'request failed'));
        els.idleStatus.textContent = 'Failed to load book pages.';
      });
  }

  // --- Preview / Standalone Driver ---

  function setupPreviewAudio(startTime, autoPlay) {
    var audio = els.previewAudio;
    var tracks =
      state.readalong && Array.isArray(state.readalong.audio_tracks)
        ? state.readalong.audio_tracks
        : [];
    state.previewTracks = tracks;

    if (tracks.length > 1) {
      var idx = 0;
      for (var i = 0; i < tracks.length; i++) {
        if (startTime >= tracks[i].global_begin && startTime < tracks[i].global_end) {
          idx = i;
          break;
        }
      }
      state.previewTrackIndex = idx;
      var tr = tracks[idx];
      state.trackGlobalBegin = Number(tr.global_begin) || 0;
      state.trackGlobalEnd = Number(tr.global_end) || 0;
      audio.src = appendToken(state.apiBase + tr.stream_url, state.token);
      var localStart = Math.max(0, startTime - state.trackGlobalBegin);
      audio.addEventListener(
        'loadedmetadata',
        function () {
          try {
            audio.currentTime = localStart;
          } catch (_) {}
        },
        { once: true }
      );
    } else if (state.bookId) {
      state.previewTrackIndex = 0;
      state.trackGlobalBegin = 0;
      state.trackGlobalEnd = state.durationSec;
      audio.src = appendToken(
        state.apiBase + '/api/v1/audiobooks/' + encodeURIComponent(state.bookId) + '/stream',
        state.token
      );
      if (startTime > 0) {
        audio.addEventListener(
          'loadedmetadata',
          function () {
            try {
              audio.currentTime = startTime;
            } catch (_) {}
          },
          { once: true }
        );
      }
    }

    audio.playbackRate = state.speed;
    if (autoPlay) {
      audio.play().catch(function () {
        // Autoplay may be blocked by headless policies; timer still supports seekGlobal.
      });
    }
  }

  function loadPreview(opts) {
    var options = opts || {};
    state.isPreview = true;
    state.captionsEnabled = !!options.captions;
    if (typeof options.speed === 'number' && options.speed > 0) {
      state.speed = options.speed;
    }
    var startTime = typeof options.startTime === 'number' ? options.startTime : 0;
    var info = {
      apiBase: trimTrailingSlash(options.apiBase || window.location.origin),
      bookId: String(options.bookId || ''),
      token: String(options.token || ''),
      audioSrc: '',
      trackGlobalBegin: 0,
      trackGlobalEnd: 0,
    };
    state.anchorTimeSec = startTime;
    state.globalTimeSec = startTime;
    state.playing = !!options.autoPlay;
    ensureTicker();
    return loadBookState(info, startTime).then(function () {
      if (options.attachAudio !== false) {
        setupPreviewAudio(startTime, !!options.autoPlay);
      }
      applyGlobalTime(startTime, true);
      return getPublicState();
    });
  }

  function seekGlobal(sec) {
    var target = Math.max(0, Number(sec) || 0);
    if (state.durationSec > 0) target = Math.min(target, state.durationSec);
    state.anchorTimeSec = target;
    state.anchorPerfMs = performance.now();
    if (state.isPreview && els.previewAudio && els.previewAudio.src) {
      if (state.previewTracks.length > 1) {
        var nextIdx = state.previewTracks.length - 1;
        for (var i = 0; i < state.previewTracks.length; i++) {
          if (target >= state.previewTracks[i].global_begin && target < state.previewTracks[i].global_end) {
            nextIdx = i;
            break;
          }
        }
        var tr = state.previewTracks[nextIdx];
        if (nextIdx !== state.previewTrackIndex) {
          state.previewTrackIndex = nextIdx;
          state.trackGlobalBegin = Number(tr.global_begin) || 0;
          state.trackGlobalEnd = Number(tr.global_end) || 0;
          els.previewAudio.src = appendToken(state.apiBase + tr.stream_url, state.token);
        }
        try {
          els.previewAudio.currentTime = Math.max(0, target - state.trackGlobalBegin);
        } catch (_) {}
      } else {
        try {
          els.previewAudio.currentTime = Math.max(0, target - state.trackGlobalBegin);
        } catch (_) {}
      }
    }
    applyGlobalTime(target, true);
    return getPublicState();
  }

  function getPublicState() {
    var seg =
      state.readalong && state.activeSegIdx >= 0
        ? state.readalong.segments[state.activeSegIdx]
        : null;
    return {
      mode: state.mode,
      bookId: state.bookId,
      spreadIndex: state.currentSpreadIndex,
      spreadCount: state.spreads.length,
      spreadLayout: els.spreadWrap.getAttribute('data-spread-layout'),
      leftSrc: state.leftSrc,
      rightSrc: state.rightSrc,
      chapterIndex: state.renderedChapterIndex,
      globalTimeSec: state.globalTimeSec,
      durationSec: state.durationSec,
      playing: state.playing,
      speed: state.speed,
      captionsEnabled: state.captionsEnabled,
      activeSegIdx: state.activeSegIdx,
      activeFragmentId: seg ? seg.fragment_id || '' : '',
      activeText: seg ? seg.text || '' : '',
      isPreview: state.isPreview,
    };
  }

  // --- CAF v3 Cast Receiver Driver ---

  function startCafReceiver() {
    if (state.cafStarted) return;
    if (!window.cast || !window.cast.framework) {
      els.idleStatus.textContent = 'Google Cast framework unavailable.';
      return;
    }
    state.cafStarted = true;
    ensureTicker();

    var context = window.cast.framework.CastReceiverContext.getInstance();
    var playerManager = context.getPlayerManager();
    var MessageType = window.cast.framework.messages.MessageType;
    var EventType = window.cast.framework.events.EventType;

    playerManager.setMessageInterceptor(MessageType.LOAD, function (loadRequestData) {
      try {
        if (loadRequestData) {
          var activeTracks = loadRequestData.activeTrackIds;
          state.captionsEnabled = Array.isArray(activeTracks) && activeTracks.length > 0;
          var info = extractShelfdInfo(loadRequestData, loadRequestData.media);
          var initialLocal = Number(loadRequestData.currentTime) || 0;
          var initialGlobal = (info.trackGlobalBegin || 0) + initialLocal;
          loadBookState(info, initialGlobal);
        }
      } catch (_) {}
      // Always return loadRequestData synchronously so CAF never stalls in "Load is in progress".
      return loadRequestData;
    });

    if (MessageType.QUEUE_LOAD) {
      playerManager.setMessageInterceptor(MessageType.QUEUE_LOAD, function (reqData) {
        try {
          if (reqData && Array.isArray(reqData.items) && reqData.items.length > 0) {
            var startIdx = Number(reqData.startIndex) || 0;
            if (startIdx < 0 || startIdx >= reqData.items.length) startIdx = 0;
            var activeItem = reqData.items[startIdx];
            if (activeItem) {
              var activeTracks = activeItem.activeTrackIds;
              state.captionsEnabled = Array.isArray(activeTracks) && activeTracks.length > 0;
              var info = extractShelfdInfo(reqData, activeItem.media);
              var startLocal = Number(activeItem.startTime) || 0;
              var startGlobal = (info.trackGlobalBegin || 0) + startLocal;
              loadBookState(info, startGlobal);
            }
          }
        } catch (_) {}
        return reqData;
      });
    }

    playerManager.addEventListener(EventType.PLAYER_LOAD_COMPLETE, function () {
      try {
        var media = playerManager.getMediaInformation();
        if (media) {
          var info = extractShelfdInfo(null, media);
          if (info.bookId) {
            var cur = Number(playerManager.getCurrentTimeSec()) || 0;
            loadBookState(info, (info.trackGlobalBegin || 0) + cur);
          }
        }
      } catch (_) {}
    });

    playerManager.addEventListener(EventType.TIME_UPDATE, function (ev) {
      var cur = (ev && typeof ev.currentMediaTime === 'number')
        ? ev.currentMediaTime
        : Number(playerManager.getCurrentTimeSec()) || 0;
      var rate = Number(playerManager.getPlaybackRate()) || state.speed;
      syncAnchor(cur, playerManager.getPlayerState() === 'PLAYING', rate);
    });

    playerManager.addEventListener(EventType.PLAYING, function () {
      var cur = Number(playerManager.getCurrentTimeSec()) || 0;
      var rate = Number(playerManager.getPlaybackRate()) || state.speed;
      syncAnchor(cur, true, rate);
    });

    playerManager.addEventListener(EventType.PAUSE, function () {
      var cur = Number(playerManager.getCurrentTimeSec()) || 0;
      syncAnchor(cur, false, state.speed);
    });

    playerManager.addEventListener(EventType.SEEKED, function () {
      var cur = Number(playerManager.getCurrentTimeSec()) || 0;
      syncAnchor(cur, playerManager.getPlayerState() === 'PLAYING', state.speed);
    });

    if (EventType.RATE_CHANGE) {
      playerManager.addEventListener(EventType.RATE_CHANGE, function (ev) {
        var nextRate = (ev && typeof ev.playbackRate === 'number' && ev.playbackRate > 0)
          ? ev.playbackRate
          : Number(playerManager.getPlaybackRate()) || 1.0;
        var cur = Number(playerManager.getCurrentTimeSec()) || 0;
        syncAnchor(cur, state.playing, nextRate);
      });
    }

    if (EventType.REQUEST_EDIT_TRACKS_INFO) {
      playerManager.addEventListener(EventType.REQUEST_EDIT_TRACKS_INFO, function (ev) {
        var ids = ev && ev.requestData && ev.requestData.activeTrackIds;
        state.captionsEnabled = Array.isArray(ids) && ids.length > 0;
        var seg =
          state.readalong && state.activeSegIdx >= 0
            ? state.readalong.segments[state.activeSegIdx]
            : null;
        updateCaptions(seg);
      });
    }

    playerManager.addEventListener(EventType.IDLE, function (ev) {
      state.playing = false;
      updateHud();
      if (ev && ev.idleReason === 'FINISHED' && state.durationSec > 0) {
        applyGlobalTime(state.durationSec, true);
      }
    });

    var options = new window.cast.framework.CastReceiverOptions();
    options.disableIdleTimeout = true;
    options.skipPlayersLoad = true;
    context.start(options);
  }

  function loadCafSdk() {
    var script = document.createElement('script');
    script.src = CAF_SDK_URL;
    script.async = true;
    script.onload = startCafReceiver;
    script.onerror = function () {
      els.idleStatus.textContent = 'Could not load Google Cast Receiver SDK.';
    };
    document.head.appendChild(script);
  }

  // --- Event Listeners ---

  els.leftFrame.addEventListener('load', function () {
    layoutFixedSpreadFrames();
    emitFixedHighlight(true);
  });
  els.rightFrame.addEventListener('load', function () {
    layoutFixedSpreadFrames();
    emitFixedHighlight(true);
  });

  els.previewAudio.addEventListener('ended', function () {
    if (state.previewTracks.length > 1 && state.previewTrackIndex + 1 < state.previewTracks.length) {
      state.previewTrackIndex++;
      var nextTr = state.previewTracks[state.previewTrackIndex];
      state.trackGlobalBegin = Number(nextTr.global_begin) || 0;
      state.trackGlobalEnd = Number(nextTr.global_end) || 0;
      els.previewAudio.src = appendToken(state.apiBase + nextTr.stream_url, state.token);
      els.previewAudio.playbackRate = state.speed;
      els.previewAudio.play().catch(function () {});
      return;
    }
    state.playing = false;
    updateHud();
  });

  els.previewAudio.addEventListener('play', function () {
    state.playing = true;
    updateHud();
  });

  els.previewAudio.addEventListener('pause', function () {
    state.playing = false;
    updateHud();
  });

  window.addEventListener('message', function (ev) {
    if (!ev || !ev.data || typeof ev.data !== 'object') return;
    if (ev.data.type !== 'shelfd:page-dimensions') return;
    if (ev.source !== els.leftFrame.contentWindow && ev.source !== els.rightFrame.contentWindow) {
      return;
    }
    if (!isSameOriginAsApi(ev)) return;

    var w = Number(ev.data.width) || 0;
    var h = Number(ev.data.height) || 0;
    if (w <= 0 || h <= 0) return;
    var page = ev.source === els.leftFrame.contentWindow ? state.leftPage : state.rightPage;
    if (!page) return;
    var pw = Number(page.page_width) || 0;
    var ph = Number(page.page_height) || 0;
    if (pw > 0 && ph > 0) return;

    var key = String(page.id || page.chapter_index || '');
    state.detectedPageSizes[key] = { w: w, h: h };
    layoutFixedSpreadFrames();
  });

  if (typeof ResizeObserver === 'function' && els.fixedStage) {
    var ro = new ResizeObserver(function () {
      layoutFixedSpreadFrames();
    });
    ro.observe(els.fixedStage);
  } else {
    window.addEventListener('resize', layoutFixedSpreadFrames);
  }

  // Expose debug/inspection API for browser verification and standalone previews.
  window.__shelfdReceiver = {
    getState: getPublicState,
    loadPreview: loadPreview,
    seekGlobal: seekGlobal,
    setPlaying: function (playing) {
      state.playing = !!playing;
      state.anchorTimeSec = state.globalTimeSec;
      state.anchorPerfMs = performance.now();
      if (state.isPreview && els.previewAudio && els.previewAudio.src) {
        if (state.playing) {
          els.previewAudio.play().catch(function () {});
        } else {
          els.previewAudio.pause();
        }
      }
      updateHud();
      emitFixedHighlight(true);
      return getPublicState();
    },
    setCaptions: function (enabled) {
      state.captionsEnabled = !!enabled;
      var seg =
        state.readalong && state.activeSegIdx >= 0
          ? state.readalong.segments[state.activeSegIdx]
          : null;
      updateCaptions(seg);
      return getPublicState();
    },
  };

  // Boot: Standalone preview mode when ?book_id=&token= are supplied; otherwise CAF v3 receiver mode.
  var params = new URLSearchParams(window.location.search);
  var queryBookId = (params.get('book_id') || '').trim();
  var queryToken = (params.get('token') || '').trim();
  if (queryBookId && queryToken) {
    loadPreview({
      bookId: queryBookId,
      token: queryToken,
      apiBase: (params.get('api_base') || window.location.origin).trim(),
      startTime: Number(params.get('t')) || 0,
      autoPlay: params.get('autoplay') === '1' || params.get('autoplay') === 'true',
      captions: params.get('captions') === '1' || params.get('captions') === 'true',
      speed: Number(params.get('speed')) || 1.0,
    });
  } else {
    loadCafSdk();
  }
})();
