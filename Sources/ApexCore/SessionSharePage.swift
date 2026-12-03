import Foundation

/// The single page a viewer loads. Self-contained on purpose: the Mac may be the only reachable host,
/// and the content policy forbids every external resource anyway. All data reaches the DOM through
/// `textContent`, never as markup, because names and descriptions originate from the vehicle.
public enum SessionSharePage {
  public static func html(nonce: String, language: String) -> String {
    template
      .replacingOccurrences(of: "{{NONCE}}", with: nonce.filter { $0.isLetter || $0.isNumber })
      .replacingOccurrences(of: "{{LANG}}", with: language == "en" ? "en" : "de")
  }

  private static let template = #"""
<!doctype html>
<html lang="{{LANG}}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex, nofollow">
<meta name="color-scheme" content="dark light">
<title>OBDVektor</title>
<style nonce="{{NONCE}}">
:root{--bg:#0e1011;--panel:#191c1c;--line:#2f3333;--text:#f1f4ef;--muted:#a2a9a6;--accent:#c4f663;--amber:#fbbe5c;--red:#ff8272}
@media (prefers-color-scheme: light){:root{--bg:#f4f5f2;--panel:#ffffff;--line:#d9ddd8;--text:#151817;--muted:#5d6562;--accent:#4a7a00;--amber:#9a5b00;--red:#b3261e}}
*{box-sizing:border-box}
html{-webkit-text-size-adjust:100%}
body{margin:0;background:var(--bg);color:var(--text);font:14px/1.45 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,Helvetica,Arial,sans-serif}
main{max-width:980px;margin:0 auto;padding:20px 16px 40px}
header{display:flex;flex-wrap:wrap;align-items:flex-start;justify-content:space-between;gap:12px;margin-bottom:16px}
h1{font-size:26px;font-weight:500;letter-spacing:-.6px;margin:4px 0 2px;overflow-wrap:anywhere}
.cap{font:600 10px/1.2 ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;letter-spacing:1.4px;text-transform:uppercase;color:var(--muted)}
.cap.on{color:var(--accent)}
.mono{font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace}
.muted{color:var(--muted)}
.pill{display:inline-flex;align-items:center;gap:7px;border:1px solid var(--line);border-radius:999px;padding:6px 11px;font-size:12px;white-space:nowrap}
.dot{width:8px;height:8px;border-radius:50%;background:var(--muted)}
.dot.live{background:var(--accent)}
.dot.lost{background:var(--red)}
section{background:var(--panel);border:1px solid var(--line);border-radius:12px;padding:16px;margin-top:12px}
.facts{display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:14px}
.facts div>span{display:block;margin-top:4px;overflow-wrap:anywhere}
.grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(150px,1fr));gap:10px;margin-top:12px}
.tile{border:1px solid var(--line);border-radius:9px;padding:10px 11px;min-width:0}
.tile .name{font-size:11px;color:var(--muted);overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.tile .val{font:500 21px/1.25 ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;font-variant-numeric:tabular-nums;overflow-wrap:anywhere}
.tile .unit{font-size:11px;color:var(--muted);margin-left:4px}
.rows{margin-top:10px}
.row{display:flex;flex-wrap:wrap;gap:4px 12px;align-items:baseline;padding:9px 0;border-top:1px solid var(--line)}
.row:first-child{border-top:0}
.row .code{font:600 13px ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;color:var(--amber);min-width:74px}
.row .grow{flex:1 1 200px;min-width:0;overflow-wrap:anywhere}
.row .tag{font-size:11px;color:var(--muted)}
.warn{color:var(--amber)}
.empty{color:var(--muted);margin:10px 0 0}
.note{white-space:pre-wrap;overflow-wrap:anywhere;margin:8px 0 0}
#banner{display:none;border-color:var(--red);color:var(--red)}
#banner.show{display:block}
footer{margin-top:18px;font-size:11px;color:var(--muted)}
[hidden]{display:none!important}
</style>
</head>
<body>
<main>
<header>
<div>
<div class="cap on" data-t="caption"></div>
<h1 id="vehicle">OBDVektor</h1>
<div class="muted" id="status"></div>
</div>
<div class="pill" role="status"><span class="dot" id="dot"></span><span id="link"></span></div>
</header>
<noscript><section>Diese Seite benötigt JavaScript. / This page needs JavaScript.</section></noscript>
<section id="banner" role="alert"></section>
<section>
<div class="facts">
<div><div class="cap" data-t="vin"></div><span class="mono" id="vin">–</span></div>
<div><div class="cap" data-t="protocol"></div><span id="protocol">–</span></div>
<div><div class="cap" data-t="connection"></div><span id="connection">–</span></div>
<div><div class="cap" data-t="updated"></div><span class="mono" id="updated">–</span></div>
</div>
</section>
<section id="noteBox" hidden><div class="cap" data-t="note"></div><p class="note" id="note"></p></section>
<section><div class="cap" data-t="live"></div><div class="grid" id="live"></div><p class="empty" id="liveEmpty" data-t="liveEmpty"></p></section>
<section><div class="cap" data-t="faults"></div><div class="rows" id="faults"></div><p class="empty" id="faultsEmpty" data-t="faultsEmpty"></p></section>
<section><div class="cap" data-t="modules"></div><div class="rows" id="modules"></div><p class="empty" id="modulesEmpty" data-t="modulesEmpty"></p></section>
<footer data-t="footer"></footer>
</main>
<script nonce="{{NONCE}}">
(function () {
  'use strict';
  var T = {
    de: {
      caption: 'Live-Diagnose · nur ansehen', vin: 'FIN', protocol: 'Protokoll', connection: 'Verbindung', updated: 'Stand',
      note: 'Hinweis', live: 'Live-Werte', faults: 'Fehlercodes', modules: 'Steuergeräte',
      liveEmpty: 'Im Moment werden keine Live-Werte übertragen.', faultsEmpty: 'Keine Fehlercodes übermittelt.',
      modulesEmpty: 'Noch kein Steuergeräte-Scan vorhanden.', connected: 'Verbunden', disconnected: 'Nicht verbunden',
      waiting: 'Warte auf Daten …', linkLive: 'Live', linkConnecting: 'Verbinde …', linkLost: 'Getrennt',
      lost: 'Die Verbindung zur Freigabe ist unterbrochen. Die Seite versucht es erneut.',
      ended: 'Die Freigabe wurde beendet oder ist nicht mehr erreichbar. Die zuletzt empfangenen Daten bleiben sichtbar.',
      full: 'Die Freigabe ist nicht erreichbar oder es sehen bereits zu viele Personen zu. Bitte später neu laden.',
      noFaults: 'keine Fehler', oneFault: '1 Fehler', manyFaults: ' Fehler',
      footer: 'Nur-Lese-Ansicht. Die Daten kommen direkt und unverschlüsselt (HTTP) vom Mac im lokalen Netzwerk. Von hier aus kann nichts am Fahrzeug verändert werden.'
    },
    en: {
      caption: 'Live diagnostics · view only', vin: 'VIN', protocol: 'Protocol', connection: 'Connection', updated: 'Updated',
      note: 'Note', live: 'Live values', faults: 'Fault codes', modules: 'Control modules',
      liveEmpty: 'No live values are being shared right now.', faultsEmpty: 'No fault codes shared.',
      modulesEmpty: 'No module scan available yet.', connected: 'Connected', disconnected: 'Not connected',
      waiting: 'Waiting for data …', linkLive: 'Live', linkConnecting: 'Connecting …', linkLost: 'Disconnected',
      lost: 'The connection to the shared session was interrupted. The page keeps trying.',
      ended: 'Sharing has ended or can no longer be reached. The last received data stays visible.',
      full: 'Sharing cannot be reached or too many people are already watching. Please reload later.',
      noFaults: 'no faults', oneFault: '1 fault', manyFaults: ' faults',
      footer: 'Read-only view. The data comes directly and unencrypted (HTTP) from the Mac on the local network. Nothing on the vehicle can be changed from here.'
    }
  };
  var lang = document.documentElement.lang === 'en' ? 'en' : 'de';
  var linkState = 'linkConnecting';
  var bannerKey = null;
  var seen = false;

  function $(id) { return document.getElementById(id); }
  function t(key) { return T[lang][key]; }
  function el(tag, cls, text) {
    var node = document.createElement(tag);
    if (cls) node.className = cls;
    if (text !== undefined && text !== null) node.textContent = String(text);
    return node;
  }
  function fill(node, children) {
    while (node.firstChild) node.removeChild(node.firstChild);
    children.forEach(function (child) { node.appendChild(child); });
  }
  function list(value) { return Array.isArray(value) ? value : []; }
  function chrome() {
    document.documentElement.lang = lang;
    Array.prototype.forEach.call(document.querySelectorAll('[data-t]'), function (node) {
      node.textContent = t(node.getAttribute('data-t'));
    });
    $('link').textContent = t(linkState);
    $('dot').className = 'dot' + (linkState === 'linkLive' ? ' live' : linkState === 'linkLost' ? ' lost' : '');
    $('banner').className = bannerKey ? 'show' : '';
    $('banner').textContent = bannerKey ? t(bannerKey) : '';
    if (!seen) $('status').textContent = t('waiting');
  }
  function setLink(state, banner) { linkState = state; bannerKey = banner || null; chrome(); }

  function render(s) {
    if (!s || typeof s !== 'object') return;
    seen = true;
    lang = s.language === 'en' ? 'en' : 'de';
    chrome();
    $('vehicle').textContent = s.vehicle || 'OBDVektor';
    $('status').textContent = s.status || '';
    $('vin').textContent = s.vin || '–';
    $('protocol').textContent = s.protocol || '–';
    $('connection').textContent = t(s.connected ? 'connected' : 'disconnected');
    $('connection').className = s.connected ? '' : 'warn';
    var when = new Date(s.timestamp);
    $('updated').textContent = isNaN(when.getTime()) ? '–' : when.toLocaleTimeString(lang === 'en' ? 'en-GB' : 'de-DE');
    $('noteBox').hidden = !s.note;
    $('note').textContent = s.note || '';

    var live = list(s.liveValues);
    fill($('live'), live.map(function (v) {
      var tile = el('div', 'tile');
      var name = el('div', 'name', v.name);
      name.title = String(v.name || '');
      var line = el('div');
      line.appendChild(el('span', 'val', v.value));
      if (v.unit) line.appendChild(el('span', 'unit', v.unit));
      tile.appendChild(name); tile.appendChild(line);
      return tile;
    }));
    $('liveEmpty').hidden = live.length > 0;

    var faults = list(s.faultCodes);
    fill($('faults'), faults.map(function (f) {
      var row = el('div', 'row');
      row.appendChild(el('span', 'code', f.code));
      row.appendChild(el('span', 'grow', f.description));
      if (f.state) row.appendChild(el('span', 'tag', f.state));
      return row;
    }));
    $('faultsEmpty').hidden = faults.length > 0;

    var modules = list(s.modules);
    fill($('modules'), modules.map(function (m) {
      var row = el('div', 'row');
      var count = Number(m.faultCount) || 0;
      row.appendChild(el('span', 'code muted', m.address));
      var body = el('span', 'grow', m.name);
      var codes = list(m.codes);
      if (codes.length) {
        body.appendChild(el('br'));
        body.appendChild(el('span', 'mono warn', codes.join(' · ')));
      }
      row.appendChild(body);
      row.appendChild(el('span', count > 0 ? 'tag warn' : 'tag',
        count === 0 ? t('noFaults') : count === 1 ? t('oneFault') : count + t('manyFaults')));
      return row;
    }));
    $('modulesEmpty').hidden = modules.length > 0;
  }

  chrome();
  if (!window.EventSource) { setLink('linkLost', 'ended'); return; }
  var source = new EventSource('events');
  source.onopen = function () { setLink('linkLive'); };
  source.addEventListener('snapshot', function (event) {
    try { render(JSON.parse(event.data)); } catch (error) { return; }
    if (linkState !== 'linkLive') setLink('linkLive');
  });
  source.onerror = function () {
    // CLOSED means the server answered with something other than a stream: stopped, full or a new link.
    if (source.readyState === 2) setLink('linkLost', seen ? 'ended' : 'full');
    else setLink('linkConnecting', 'lost');
  };
})();
</script>
</body>
</html>
"""#
}
