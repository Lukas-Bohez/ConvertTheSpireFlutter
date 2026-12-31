import 'dart:convert';
import 'dart:math';

/// The name [webVideoScript] reports under (see js_bridge.dart).
const String webVideoHandler = 'webVideo';

/// Tells this app's own messages between frames from the page's.
final String _token = () {
  final random = Random.secure();
  return List.generate(
      16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
}();

/// The JavaScript that sends [command] to the video on the page.
///
///  - `toggle`, `play`, `pause`
///  - `seekTo`: to [value] seconds; `seekBy`: by [value] seconds
///  - `fill`: 1 to have the video fill the page, 0 to put it back
///  - `leaveFullscreen`: leaves the site's own full screen
///  - `keys`: 1 while the app shows the page full screen, so the keys that
///    leave it reach the app also when a frame has the keyboard
String webVideoCommand(String command, [num value = 0]) =>
    'window.__bbVideo && window.__bbVideo(${jsonEncode(command)}, $value);';

/// Finds the video on a page and lets the app control it.
///
/// Video sites put their player in an iframe from another site, which script
/// in the page cannot reach into. So this runs in every frame, before the
/// page's own scripts: each frame reports the best video it or its own
/// iframes have to the frame around it, and the page itself reports to the
/// app. Commands go back down the same way.
///
/// [relayKeys] is for Windows, where the page has the keyboard once it is
/// clicked and the app's own keys (F11, Esc) would never arrive.
String webVideoScript({bool relayKeys = false}) => '''
(function(TOKEN, RELAY_KEYS) {
$_body
})(${jsonEncode(_token)}, $relayKeys);
''';

const String _body = r'''
  if (window.__bbVideo) return;
  var isTop = window === window.top;
  var kids = new Map();        // child window -> { state, at }
  var wantFill = false, filled = null, keysOn = false;
  var lastSent = '', updateTimer = 0, deepScanAt = 0, deepVideos = [];

  function post(target, message) {
    message.bb = TOKEN;
    try { target.postMessage(message, '*'); } catch (e) {}
  }

  // -- Finding the video --

  function videos() {
    var list = document.getElementsByTagName('video');
    if (list.length) return list;
    // Some players keep their video inside a web component.
    var now = Date.now();
    if (now - deepScanAt > 4000) {
      deepScanAt = now;
      deepVideos = [];
      (function scan(root, depth) {
        var all = root.querySelectorAll('*');
        for (var i = 0; i < all.length; i++) {
          var shadow = all[i].shadowRoot;
          if (!shadow || depth > 4) continue;
          deepVideos.push.apply(deepVideos, shadow.querySelectorAll('video'));
          scan(shadow, depth + 1);
        }
      })(document, 0);
    }
    return deepVideos;
  }

  function score(s) {
    return s.r[2] * s.r[3] * (s.p ? 4 : 1) * (s.s ? 2 : 1) * (s.q ? 0.1 : 1);
  }

  function describe(v) {
    if (!v.isConnected || (!v.currentSrc && !v.srcObject)) return null;
    var r = v.getBoundingClientRect();
    if (r.width < 160 || r.height < 90) return null;
    var d = v.duration;
    var live = d === Infinity;
    if (live) d = v.seekable && v.seekable.length ? v.seekable.end(v.seekable.length - 1) : 0;
    var playing = !v.paused && !v.ended;
    return {
      p: playing,
      b: playing && v.readyState < 3,
      t: Math.round(v.currentTime * 10) / 10,
      d: isFinite(d) ? Math.round(d * 10) / 10 : 0,
      l: live,
      s: playing || v.currentTime > 0,
      q: v.muted && v.loop,           // a silent, looping decoration
      x: v.playbackRate,
      w: v.videoWidth, h: v.videoHeight,
      r: [r.left, r.top, r.width, r.height]
    };
  }

  function frameOf(win) {
    var frames = document.getElementsByTagName('iframe');
    for (var i = 0; i < frames.length; i++) {
      if (frames[i].contentWindow === win) return frames[i];
    }
    return null;
  }

  // The best video here or in an iframe: { state, video } or { state, kid }.
  function pick() {
    var best = null, list = videos(), i, s;
    for (i = 0; i < list.length; i++) {
      s = describe(list[i]);
      if (s && (!best || score(s) > score(best.state))) best = { state: s, video: list[i] };
    }
    kids.forEach(function(entry, win) {
      if (!entry.state || Date.now() - entry.at > 4000) return;
      var frame = frameOf(win);
      if (!frame) return;
      var f = frame.getBoundingClientRect();
      if (f.width < 160 || f.height < 90) return;
      var sx = frame.offsetWidth ? f.width / frame.offsetWidth : 1;
      var sy = frame.offsetHeight ? f.height / frame.offsetHeight : 1;
      var r = entry.state.r, copy = {};
      for (var k in entry.state) copy[k] = entry.state[k];
      copy.r = [f.left + r[0] * sx, f.top + r[1] * sy, r[2] * sx, r[3] * sy];
      if (!best || score(copy) > score(best.state)) best = { state: copy, kid: win, frame: frame };
    });
    return best;
  }

  // -- Filling the page --

  // The video with the site's own controls: the highest box around it that
  // is no bigger than the player.
  function playerBox(v) {
    var vr = v.getBoundingClientRect(), best = v;
    for (var el = v.parentElement; el && el !== document.body && el !== document.documentElement; el = el.parentElement) {
      var r = el.getBoundingClientRect();
      if (r.width > vr.width * 1.3 || r.height > vr.height * 1.5) break;
      if (Math.abs(r.width - vr.width) <= vr.width * 0.12 + 4 &&
          r.height >= vr.height * 0.9 && r.height <= vr.height * 1.25 + 4) best = el;
    }
    return best;
  }

  function setStyles(el, styles, undo) {
    for (var name in styles) {
      undo.push([el, name, el.style.getPropertyValue(name), el.style.getPropertyPriority(name)]);
      el.style.setProperty(name, styles[name], 'important');
    }
  }

  var FULL = {
    position: 'fixed', top: '0', left: '0', right: 'auto', bottom: 'auto',
    width: '100vw', height: '100vh', 'max-width': 'none', 'max-height': 'none',
    'min-width': '0', 'min-height': '0', margin: '0', transform: 'none'
  };

  var FREE = {
    transform: 'none', translate: 'none', scale: 'none', rotate: 'none',
    filter: 'none', 'backdrop-filter': 'none', perspective: 'none', contain: 'none',
    'container-type': 'normal', 'will-change': 'auto', 'clip-path': 'none',
    mask: 'none', overflow: 'visible', 'z-index': '2147483647', animation: 'none'
  };

  function freeFrom(el, undo) {
    var box = el;
    while (true) {
      var root = box.getRootNode();
      box = box.parentElement || (root && root.host);
      if (!box || box === document.body || box === document.documentElement) return;
      setStyles(box, FREE, undo);
    }
  }

  function unfill() {
    if (!filled) return;
    var f = filled;
    filled = null;
    if (f.popover) {
      try { f.el.hidePopover(); } catch (e) {}
      if (f.oldPopover === null) f.el.removeAttribute('popover');
      else f.el.setAttribute('popover', f.oldPopover);
    }
    for (var i = f.undo.length - 1; i >= 0; i--) {
      var u = f.undo[i];
      if (u[2]) u[0].style.setProperty(u[1], u[2], u[3]);
      else u[0].style.removeProperty(u[1]);
    }
    window.dispatchEvent(new Event('resize'));
  }

  function applyFill() {
    if (!wantFill || document.fullscreenElement) { unfill(); return; }
    var best = pick();
    if (!best) {
      if (filled && !filled.el.isConnected) unfill();
      return;
    }
    if (best.kid) post(best.kid, { c: 'fill', v: 1 });
    var inside = filled && filled.el.isConnected &&
        filled.el.contains(best.kid ? best.frame : best.video);
    if (inside) return;
    unfill();
    var el = best.kid ? best.frame : playerBox(best.video);
    var undo = [], styles = {};
    for (var k in FULL) styles[k] = FULL[k];
    styles.padding = '0';
    styles.border = '0';
    styles.background = '#000';
    styles['z-index'] = '2147483647';
    setStyles(el, styles, undo);
    setStyles(document.documentElement, { overflow: 'hidden' }, undo);
    if (best.video) {
      var fit = { 'object-fit': 'contain' };
      if (best.video !== el) for (var n in FULL) fit[n] = FULL[n];
      setStyles(best.video, fit, undo);
    }
    // The top layer: above everything on the page, whatever box the player
    // sits in (a transformed or clipped one holds back a fixed element).
    var oldPopover = el.getAttribute('popover'), popover = false;
    if (typeof el.showPopover === 'function') {
      try {
        el.setAttribute('popover', 'manual');
        el.showPopover();
        popover = true;
      } catch (e) {
        if (oldPopover === null) el.removeAttribute('popover');
      }
    }
    // An older web view has no top layer to give: the boxes around the player
    // have to let it out.
    if (!popover) freeFrom(el, undo);
    filled = { el: el, undo: undo, popover: popover, oldPopover: oldPopover };
    window.dispatchEvent(new Event('resize'));
  }

  // -- Reporting --

  function update() {
    updateTimer = 0;
    if (wantFill || filled) applyFill();
    var best = pick(), state = best ? best.state : null;
    if (isTop) {
      state = state || {};
      state.fs = !!document.fullscreenElement;
      state.fl = !!filled;
      var text = JSON.stringify(state);
      if (text === lastSent || !window.__bbCall) return;
      lastSent = text;
      window.__bbCall('webVideo', text);
    } else if (state || lastSent !== 'none') {
      lastSent = state ? 'some' : 'none';
      post(window.parent, { k: 'state', s: state });
    }
  }

  function soon() {
    if (!updateTimer) updateTimer = setTimeout(update, 60);
  }

  ['play', 'playing', 'pause', 'ended', 'waiting', 'seeking', 'seeked', 'loadedmetadata',
   'durationchange', 'ratechange', 'emptied'].forEach(function(type) {
    document.addEventListener(type, soon, true);
  });
  document.addEventListener('fullscreenchange', soon, true);
  window.addEventListener('resize', soon);
  window.addEventListener('scroll', soon, { capture: true, passive: true });

  // -- Commands --

  function duration(v) {
    if (isFinite(v.duration)) return v.duration;
    return v.seekable && v.seekable.length ? v.seekable.end(v.seekable.length - 1) : v.currentTime;
  }

  function seek(v, to) {
    v.currentTime = Math.max(0, Math.min(to, Math.max(0, duration(v) - 0.3)));
  }

  function play(v) {
    var started = v.play();
    if (started && started.catch) {
      started.catch(function(e) {
        // The browser wants a real click first; the app can give one.
        if (e && e.name === 'NotAllowedError') report('blocked');
      });
    }
  }

  function report(what) {
    if (!isTop) post(window.parent, { k: what });
    else if (window.__bbCall) window.__bbCall('webVideo', JSON.stringify({ event: what }));
  }

  function eachKid(message) {
    for (var i = 0; i < window.frames.length; i++) post(window.frames[i], message);
  }

  function command(name, value) {
    if (name === 'keys') {
      keysOn = !!value;
      eachKid({ c: name, v: value });
      return;
    }
    if (name === 'leaveFullscreen') {
      if (document.fullscreenElement && document.exitFullscreen) document.exitFullscreen();
      return;
    }
    if (name === 'fill') {
      wantFill = !!value;
      if (!wantFill) eachKid({ c: name, v: 0 });
      applyFill();
      soon();
      return;
    }
    var best = pick();
    if (!best) return;
    if (best.kid) { post(best.kid, { c: name, v: value }); return; }
    var v = best.video;
    if (name === 'toggle') { if (v.paused || v.ended) play(v); else v.pause(); }
    else if (name === 'play') play(v);
    else if (name === 'pause') v.pause();
    else if (name === 'seekTo') seek(v, value);
    else if (name === 'seekBy') seek(v, v.currentTime + value);
    soon();
  }

  // First on the window, and it keeps these messages from the page.
  window.addEventListener('message', function(e) {
    var m = e.data;
    if (!m || typeof m !== 'object' || m.bb !== TOKEN) return;
    e.stopImmediatePropagation();
    if (m.c) {
      if (e.source === window.parent && !isTop) command(m.c, m.v);
      return;
    }
    if (m.k === 'state') {
      if (!kids.has(e.source) && keysOn) post(e.source, { c: 'keys', v: 1 });
      kids.set(e.source, { state: m.s, at: Date.now() });
      soon();
    } else if (m.k === 'blocked') {
      report('blocked');
    } else if (m.k === 'key') {
      sendKey(m.v);
    }
  }, true);

  // -- Keys that belong to the app --

  function sendKey(name) {
    if (!isTop) post(window.parent, { k: 'key', v: name });
    else if (window.__bbCall) window.__bbCall('remoteKey', name + ':down');
  }

  if (RELAY_KEYS) {
    window.addEventListener('keydown', function(e) {
      if (e.shiftKey || e.ctrlKey || e.altKey || e.metaKey || e.isComposing) return;
      var name = e.key === ' ' ? 'Space' : e.key;
      if (name !== 'F11') {
        if (!keysOn || (name !== 'Escape' && name !== 'Space' && name !== 'Enter')) return;
        var t = document.activeElement;
        while (t && t.shadowRoot && t.shadowRoot.activeElement) t = t.shadowRoot.activeElement;
        if (t && (t.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(t.tagName))) return;
        if (name === 'Space' && !pick() && !kids.size && isTop) return;
      }
      e.preventDefault();
      e.stopImmediatePropagation();
      if (!e.repeat) sendKey(name);
    }, true);
  }

  Object.defineProperty(window, '__bbVideo', { value: command });
  setInterval(update, 1000);
  if (!isTop) post(window.parent, { k: 'state', s: null });
''';
