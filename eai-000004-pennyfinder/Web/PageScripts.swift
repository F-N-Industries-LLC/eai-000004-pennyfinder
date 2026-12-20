import Foundation

/// JavaScript that reads what a retailer page is showing. Every script returns one JSON string.
/// The scripts only look at the rendered page (text, links, the page's own product metadata and
/// its store cookie). The only button any of them presses is a retailer's own "set as my
/// store" button, and the only movement is scrolling a listing so it draws its rows.
enum PageScripts {
    static func state(_ retailer: Retailer) -> String {
        wrap("return JSON.stringify(PF.state('\(retailer.scriptKey)'));")
    }

    /// The products a listing page shows. With `resultsOnly`, only the page's own results are
    /// read, leaving out the "sponsored" and "recommended" rows the sites add around them.
    static func listing(_ retailer: Retailer, resultsOnly: Bool = false) -> String {
        wrap("return JSON.stringify(PF.listing('\(retailer.scriptKey)', \(resultsOnly)));")
    }

    static func storePage(_ retailer: Retailer) -> String {
        wrap("return JSON.stringify(PF.storePage('\(retailer.scriptKey)'));")
    }

    static func storeDirectory(_ retailer: Retailer) -> String {
        wrap("return JSON.stringify(PF.directory('\(retailer.scriptKey)'));")
    }

    /// Presses the first visible button or link whose label matches.
    static func press(labelPattern: String) -> String {
        wrap("return JSON.stringify({pressed: PF.press(new RegExp(\(quoted(labelPattern)), 'i'))});")
    }

    /// Moves a listing page along the way a reader would: to the next row the page has yet to
    /// fill in when it shows a placeholder for one, otherwise a screen and a half further down,
    /// and back to the top once the bottom is reached (rows above can still be filling in).
    static let listingScroll = wrap("""
        var height = document.documentElement.scrollHeight;
        var waiting = document.querySelector('#plp-grid [data-testid="product-pod-placeholder"]');
        var atEnd = window.scrollY + window.innerHeight >= height - 40;
        if (waiting) { try { waiting.scrollIntoView({block: 'center'}); } catch (e) {} }
        else if (atEnd) window.scrollTo(0, 0);
        else window.scrollBy(0, Math.round(window.innerHeight * 1.5));
        return JSON.stringify({height: height, atEnd: atEnd});
        """)

    /// Scrolls a Home Depot product page down to its shelf section, as a shopper reading the
    /// page does. The site fills the section in ("Aisle 05, Bay 007") only when it comes into view.
    static let showShelfSection = wrap("""
    var shelf = PF.shelfSection();
    if (shelf) shelf.scrollIntoView({ block: 'center' });
    return JSON.stringify({ found: !!shelf });
    """)

    /// The store's own map, once a product page's "Store Map" button has opened it.
    static let storeMap = wrap("return JSON.stringify(PF.storeMap());")

    static let pennyList = wrap("return JSON.stringify(PF.pennyList());")

    // MARK: PennyCentral's Clearance Finder

    /// The Clearance Finder's result list as it stands: the count line, the store bar and the
    /// cards the page arrived with.
    static let clearanceFinder = wrap("return JSON.stringify(PF.finder());")

    /// The detail sheet that is open, read for one store's block. The app presses nothing on
    /// the Finder: a sheet is only ever open because the page was loaded at that item's own
    /// address (`ClearanceFinderService.detail`).
    static func clearanceFinderSheet(store: String) -> String {
        wrap("return JSON.stringify(PF.finderSheet(\(quoted(store))));")
    }

    private static func quoted(_ text: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [text])
        let array = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return String(array.dropFirst().dropLast())
    }

    private static func wrap(_ body: String) -> String {
        "(function(){\n\(prelude)\n\(body)\n})()"
    }

    private static let prelude = #"""
    var PF = {};
    PF.body = function () { return document.body ? (document.body.innerText || '') : ''; };
    PF.clean = function (u) { return (u || '').split('?')[0].split('#')[0]; };
    PF.first = function (re, t) { var m = (t || '').match(re); return m ? m[1] : null; };
    // A page that asks for a person, or tells the visitor to slow down. The wording is looked
    // for in the title and the top of the page; the checkpoint titles ("Just a moment...",
    // "Security Checkpoint") are looked for in the title alone, since a page can use those
    // words in passing. The HTTP status is checked separately (WebSession).
    PF.blocked = function () {
      var title = document.title || '';
      var t = title + ' ' + PF.body().slice(0, 900);
      return /Access Denied|Pardon Our Interruption|unusual activity|verif(y|ying) (that )?you are (a )?human|press (and|&) hold|captcha|are you a robot/i.test(t)
        || /just a moment|too many requests|rate limit|security checkpoint|verifying your browser|attention required/i.test(title);
    };
    PF.ld = function () {
      var out = [];
      document.querySelectorAll('script[type="application/ld+json"]').forEach(function (s) {
        try {
          var j = JSON.parse(s.textContent);
          (Array.isArray(j) ? j : [j]).forEach(function (o) {
            if (!o) return;
            if (o['@graph']) o['@graph'].forEach(function (g) { out.push(g); }); else out.push(o);
          });
        } catch (e) {}
      });
      return out;
    };
    PF.isType = function (o, t) {
      if (!o) return false;
      var ty = o['@type'];
      return ty === t || (Array.isArray(ty) && ty.indexOf(t) >= 0);
    };
    // Prices are often split across elements ("$", "25", ".", "97"); join them back up.
    // Joins prices the sites split across elements ("$ 25 . 97") and fills in the zero Lowe's
    // leaves off prices under a dollar ("$.16").
    PF.prices = function (t) {
      return (t || '')
        .replace(/\$\s*(\d[\d,]*)\s*\.\s*(\d{2})(?!\d)/g, '$$$1.$2')
        .replace(/\$\s*\.\s*(\d{2})(?!\d)/g, '$$0.$1');
    };
    PF.press = function (re) {
      var els = [].slice.call(document.querySelectorAll('button, a, [role="button"], [role="checkbox"], label'));
      var hits = els.filter(function (e) { return re.test((e.innerText || '').trim()); });
      var el = hits.find(function (e) { return e.offsetParent !== null; }) || hits[0];
      if (!el) return false;
      try { el.scrollIntoView({block: 'center'}); } catch (e) {}
      el.click();
      return true;
    };
    PF.hasButton = function (re) {
      return [].slice.call(document.querySelectorAll('button, a, [role="button"]'))
        .some(function (e) { return re.test((e.innerText || '').trim()); });
    };
    PF.cookie = function (name) {
      var m = document.cookie.match(new RegExp('(?:^|;\\s*)' + name + '=([^;]*)'));
      return m ? m[1] : null;
    };
    // The store the site itself has selected, read from the site's own localisation cookie.
    PF.hdStore = function () {
      try {
        var v = PF.cookie('THD_LOCALIZER');
        if (!v) return null;
        for (var i = 0; i < 2; i++) { try { v = decodeURIComponent(v); } catch (e) {} }
        var m = v.match(/THD_LOCSTORE[^0-9]{0,8}(\d{3,4})\+?([^+"]*)/);
        return m ? {num: m[1], name: (m[2] || '').trim()} : null;
      } catch (e) { return null; }
    };
    PF.lowesStore = function () {
      var num = PF.cookie('sn');
      if (num && !/^\d{3,4}$/.test(num)) num = null;
      var name = PF.first(/Pickup at\s*\n+\s*([^\n]+)/i, PF.body().slice(0, 2000));
      return {num: num, name: name};
    };

    PF.product = function (retailer) {
      var b = PF.body();
      var lds = PF.ld();
      var prod = null;
      for (var i = 0; i < lds.length; i++) {
        if (PF.isType(lds[i], 'Product') || PF.isType(lds[i], 'ProductGroup')) { prod = lds[i]; break; }
      }
      if (!prod) return null;
      var off = prod.offers;
      if (Array.isArray(off)) off = off[0];
      off = off || {};
      var h1 = document.querySelector('h1');
      var h1t = h1 ? (h1.innerText || '').trim() : '';
      var at = h1t ? b.indexOf(h1t.slice(0, 40)) : -1;
      var main = at >= 0 ? b.slice(Math.max(0, at - 500), at + 3200) : b.slice(0, 4200);
      var mainP = PF.prices(main);
      var p = {};
      p.name = prod.name || h1t || null;
      p.brand = prod.brand ? (typeof prod.brand === 'string' ? prod.brand : (prod.brand.name || null)) : null;
      p.image = Array.isArray(prod.image) ? (typeof prod.image[0] === 'string' ? prod.image[0] : null)
        : (typeof prod.image === 'string' ? prod.image : ((prod.image && prod.image.url) || null));
      var price = parseFloat(off.price != null ? off.price : off.lowPrice);
      p.ldPrice = isFinite(price) ? price : null;
      if (retailer === 'hd') {
        p.itemID = prod.productID ? String(prod.productID) : PF.first(/Internet #\s*(\d+)/i, b);
        p.sku = PF.first(/Store SKU #\s*(\d+)/i, b) || (prod.sku ? String(prod.sku) : null);
        p.gtin = prod.gtin13 || prod.gtin12 || prod.gtin || prod.gtin14 || null;
        p.model = (typeof prod.model === 'string' && prod.model) ? prod.model : PF.first(/Model #\s*([^\s|]+)/i, b);
        var st = PF.hdStore();
        if (st) { p.storeNum = st.num; p.storeName = st.name; }
      } else {
        p.itemID = prod.sku ? String(prod.sku) : PF.first(/\/(\d+)$/, location.pathname);
        p.sku = PF.first(/Item #\s*(\d+)/i, b);
        p.model = PF.first(/Model #\s*([^\s|]+)/i, b);
        p.gtin = PF.first(/"barcode"\s*:\s*"(\d{8,14})"/, document.documentElement.innerHTML);
        var place = off.availableAtOrFrom;
        p.branch = (place && place.branchCode) ? String(place.branchCode) : null;
        var ls = PF.lowesStore();
        p.storeNum = p.branch || ls.num;
        p.storeName = ls.name;
      }
      if (p.gtin) p.gtin = String(p.gtin);
      // Home Depot lists delivery stock as "N available"; only "N in stock" is the store's shelf.
      p.stock = PF.first(/(\d[\d,]*)\s+in stock/i, main)
        || (retailer === 'lowes' ? PF.first(/Pickup[^\n]*?(\d[\d,]*)\s+available/i, main) : null);
      p.outOfStock = /out of stock/i.test(main);
      p.limited = /limited (stock|quantity|quantities)/i.test(main);
      p.unavailable = /(not available|unavailable|not sold)\s*(in|at)\s*/i.test(main) || /Pickup\s*\n+\s*Unavailable/i.test(main);
      // Home Depot's shelf section ("Cumberland Store / 17 in stock / Aisle 05, Bay 007 / Store
      // Map") is a block of its own, further down the page, and the site fills it in only once
      // it is scrolled to. `shelfSection` says whether the page has one and whether it is filled.
      var shelf = retailer === 'hd' ? PF.shelfSection() : null;
      var shelfText = shelf ? (shelf.innerText || '').trim() : '';
      p.shelfSection = shelf ? (shelfText ? 'filled' : 'empty') : null;
      if (!p.stock && shelfText) p.stock = PF.first(/(\d[\d,]*)\s+in stock/i, shelfText);
      var abRe = /Aisle\s+([A-Za-z0-9-]+)\s*[,|]?\s*Bay\s+([A-Za-z0-9-]+)/i;
      var ab = shelfText.match(abRe) || main.match(abRe) || b.match(abRe);
      if (ab) { p.aisle = ab[1]; p.bay = ab[2]; }
      var map = shelf ? [].slice.call(shelf.querySelectorAll('a[href]')).filter(function (a) { return /map/i.test(a.innerText || ''); })[0] : null;
      p.storeMap = map ? map.href : null;
      var sv = mainP.match(/Save\s+\$([\d,]+(?:\.\d{2})?)(?:\s*\((\d+)%\))?/i);
      if (sv) { p.saveAmount = sv[1]; p.savePercent = sv[2] || null; }
      p.was = [];
      var wasRe = /Was\s+\$([\d,]+\.\d{2})/gi, wm;
      while ((wm = wasRe.exec(mainP)) && p.was.length < 4) p.was.push(wm[1]);
      // Prices in reading order from the product title on: the first is the price shown for the
      // selected store, which can differ from the price in the page's metadata.
      var afterTitle = at >= 0 ? PF.prices(b.slice(at, at + 3200)) : mainP;
      p.prices = (afterTitle.match(/\$[\d,]+\.\d{2}/g) || []).slice(0, 6);
      p.clearance = main.split('\n').filter(function (l) { return /clearance/i.test(l); })
        .map(function (l) { return l.trim().slice(0, 90); }).slice(0, 3);
      p.pickup = PF.first(/(Pickup at[^\n]*(?:\n+[^\n]+)?)/i, main);
      // The availability box fills in after the page first renders; it is "settled" once it says
      // something definite about this store.
      p.settled = !!(p.stock || p.outOfStock || p.limited || p.unavailable);
      p.main = main.slice(0, 1500);
      return p;
    };

    // The block of a Home Depot product page that says where the item is shelved.
    PF.shelfSection = function () {
      return document.querySelector('[data-fusion-component*="aisle-bay"]');
    };

    // Home Depot's map of the store, which a product page opens from "Store Map": an SVG with a
    // group for each run of shelving (`g.aisle`), holding the aisle numbers and what the store
    // keeps in each ("3", "CEILING FANS"). Names and numbers come in the same order.
    PF.storeMap = function () {
      var wrap = document.getElementById('storemap-wrapper');
      var svg = wrap ? wrap.querySelector('svg') : null;
      if (!svg) return { open: false, aisles: [] };
      var found = {}, order = [];
      [].slice.call(svg.querySelectorAll('g.aisle')).forEach(function (g) {
        var names = [].slice.call(g.querySelectorAll('text.aisle-name')).map(function (t) { return (t.textContent || '').trim(); });
        var numbers = [].slice.call(g.querySelectorAll('text.aisle-number')).map(function (t) { return (t.textContent || '').trim(); });
        numbers.forEach(function (n, i) {
          if (!n) return;
          var name = names.length === numbers.length ? names[i] : (names[i] || names[0]);
          if (!found[n]) { found[n] = []; order.push(n); }
          if (name && found[n].indexOf(name) < 0) found[n].push(name);
        });
      });
      var out = { open: true, store: PF.first(/(\d{3,5})\s*$/, svg.getAttribute('title') || ''),
        aisles: order.map(function (n) { return { number: n, names: found[n] }; }) };
      // The drawing itself, so the app can show it: the map's own shapes, the box they fill,
      // and how the page styles each kind of shape (the styles live in the page's stylesheet).
      var g = svg.querySelector('g.storemap-wrapper');
      try {
        if (g && g.innerHTML.length < 600000) {
          var box = g.getBBox();
          var turn = (g.getAttribute('transform') || '').match(/rotate\(\s*(-?[\d.]+)[ ,]+(-?[\d.]+)[ ,]+(-?[\d.]+)\s*\)/);
          var view = [box.x, box.y, box.width, box.height], spin = '';
          if (turn && Math.abs(parseFloat(turn[1]) - 90) < 0.01) {
            var cx = parseFloat(turn[2]), cy = parseFloat(turn[3]);
            view = [cx + cy - box.y - box.height, cy - cx + box.x, box.height, box.width];
            spin = 'rotate(90,' + cx + ',' + cy + ')';
          }
          var rules = {}, props = ['fill', 'fill-opacity', 'stroke', 'stroke-width', 'font-size', 'font-family', 'font-weight', 'text-anchor', 'opacity', 'visibility', 'display'];
          [].slice.call(g.querySelectorAll('rect, path, polygon, text, line, circle, polyline')).forEach(function (e) {
            var names = (e.getAttribute('class') || '').trim().split(/\s+/).filter(function (c) { return c && /^[A-Za-z_][\w-]*$/.test(c); });
            var key = e.tagName.toLowerCase() + names.map(function (c) { return '.' + c; }).join('');
            if (rules[key] || Object.keys(rules).length > 80) return;
            var cs = getComputedStyle(e);
            rules[key] = props.map(function (p) { return p + ':' + cs.getPropertyValue(p); }).join(';');
          });
          out.drawing = { view: view.map(function (v) { return Math.round(v * 100) / 100; }), spin: spin,
            base: g.getAttribute('style') || '',
            css: Object.keys(rules).map(function (k) { return k + '{' + rules[k] + '}'; }).join('\n'), shapes: g.innerHTML };
        }
      } catch (e) {}
      return out;
    };

    PF.productLinks = function (retailer) {
      var sel = retailer === 'hd' ? 'a[href*="/p/"]' : 'a[href*="/pd/"]';
      var seen = {}, links = [];
      var scope = document;
      if (retailer === 'hd') {
        var pods = document.querySelectorAll('[data-testid="product-pod"][data-product-id]');
        if (pods.length) {
          pods.forEach(function (pod) {
            var a = pod.querySelector(sel);
            var h = a ? PF.clean(a.pathname) : null;
            if (h && /\/\d+$/.test(h) && !seen[h]) { seen[h] = 1; links.push(h); }
          });
          return links;
        }
      }
      scope.querySelectorAll(sel).forEach(function (a) {
        var h = PF.clean(a.pathname || '');
        if (/\/\d+$/.test(h) && !seen[h]) { seen[h] = 1; links.push(h); }
      });
      return links;
    };

    PF.state = function (retailer) {
      var out = {kind: 'loading', path: location.pathname, href: PF.clean(location.href), title: document.title || ''};
      if (!document.body) return out;
      if (PF.blocked()) { out.kind = 'blocked'; return out; }
      var path = location.pathname;
      var b = PF.body();
      var productPath = retailer === 'hd' ? /^\/p\//.test(path) : /^\/pd\//.test(path);
      if (productPath) {
        if (/404|not found/i.test(document.title)) { out.kind = 'noresults'; return out; }
        var p = PF.product(retailer);
        if (p) { out.kind = 'product'; out.product = p; }
        return out;
      }
      var none = retailer === 'hd' ? /(^|\s)0 results\b|no products available/i.test(b) : /No Results Found/i.test(b);
      if (none || /404|not found/i.test(document.title)) { out.kind = 'noresults'; return out; }
      var listPath = retailer === 'hd' ? /^\/(s|b)\//.test(path) : /^\/(search|pl)\b/.test(path);
      if (!listPath) { out.kind = 'other'; return out; }
      var links = PF.productLinks(retailer);
      if (links.length && document.readyState !== 'loading') { out.kind = 'results'; out.links = links.slice(0, 6); }
      return out;
    };

    // Groups product links into cards: a card is the largest block that mentions only one product.
    PF.cards = function (sel, idRe, root) {
      var groups = {}, order = [];
      (root || document).querySelectorAll(sel).forEach(function (a) {
        var m = PF.clean(a.pathname || '').match(idRe);
        if (!m) return;
        var id = m[1];
        if (!groups[id]) { groups[id] = {id: id, path: PF.clean(a.pathname || a.getAttribute('href')), anchors: []}; order.push(id); }
        groups[id].anchors.push(a);
      });
      var cards = [];
      order.forEach(function (id) {
        var g = groups[id], node = g.anchors[0], best = null;
        for (var i = 0; i < 14 && node.parentElement; i++) {
          node = node.parentElement;
          var ids = {};
          node.querySelectorAll(sel).forEach(function (x) {
            var mm = PF.clean(x.pathname || '').match(idRe);
            if (mm) ids[mm[1]] = 1;
          });
          if (Object.keys(ids).length > 1) break;
          best = node;
        }
        if (best) cards.push({id: id, path: g.path, anchors: g.anchors, el: best});
      });
      return cards;
    };

    // A price the page shows struck through inside el (the earlier price).
    PF.struck = function (el) {
      var nodes = el.querySelectorAll('s, del, strike, span, div, p');
      for (var i = 0; i < nodes.length && i < 500; i++) {
        var n = nodes[i], t = PF.prices(n.textContent || '').trim();
        if (t.length > 24) continue;
        var m = t.match(/\$[\d,]+\.\d{2}/);
        if (!m) continue;
        var line = '';
        try { line = getComputedStyle(n).textDecorationLine || ''; } catch (e) {}
        if (/line-through/.test(line) || /^(S|DEL|STRIKE)$/.test(n.tagName)) return m[0];
      }
      return null;
    };

    // An element's text with a space between its pieces. innerText runs a brand and a title
    // together ("Husky310-Piece") when they sit in neighbouring inline elements.
    PF.text = function (el) {
      if (!el) return '';
      var parts = [], walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT, null), n;
      while ((n = walker.nextNode())) {
        var t = n.nodeValue.replace(/[\u200b\u200c\u200d\ufeff]/g, '').trim();
        if (t) parts.push(t);
      }
      return parts.join(' ').replace(/\s+/g, ' ').replace(/\s+([,.;:])(?=\s|$)/g, '$1').trim();
    };

    // One listing entry from the elements that make up a product's card.
    PF.listingItem = function (retailer, id, path, title, els, brand) {
      var text = PF.prices(els.map(function (e) { return e.innerText || ''; }).join('\n'));
      var prices = text.match(/\$[\d,]+\.\d{2}/g) || [];
      // Home Depot shows the brand, then a title that can start with the brand again.
      title = (title || '').replace(/\s+/g, ' ').trim().replace(/^(\S.{1,28}?) \1(?= )/, '$1');
      if (!prices.length || !title) return null;
      // The product photo, not a badge: Lowe's puts a "clearance" badge image first.
      var imgs = [], badge = false;
      els.forEach(function (e) { imgs = imgs.concat([].slice.call(e.querySelectorAll('img'))); });
      var src = function (i) { return i.currentSrc || i.getAttribute('src') || ''; };
      imgs.forEach(function (i) { if (/clearance/i.test(src(i) + ' ' + (i.getAttribute('alt') || ''))) badge = true; });
      var img = imgs.filter(function (i) { return src(i) && !/badge|\.svg(\?|$)|^data:/i.test(src(i)); })[0] || null;
      // A markdown is only what the card states as one: "Save $90.00 (33%)", "Save 33%", a "Was"
      // price or a struck-through one. Offers such as "Buy 50+ Get 10% Off" or "Buy One, Get One
      // 5% Off" are conditions on a purchase, not an earlier price, so their lines are left out
      // (a "Special Buy" badge is not such an offer and stays).
      var plain = text.split('\n').filter(function (l) { return !/\bbuy\s+(?:\d+\+?|one|two|three|more)\b|\bor more\b|\bbogo\b/i.test(l); }).join('\n');
      var sv = plain.match(/\bSave\s+\$([\d,]*\.?\d+)(?:\s*\((\d+)%\))?/i);
      var pct = plain.match(/\bSave\s+(\d{1,2})%/i);
      var was = PF.first(/\bWas\s+(\$[\d,]+\.\d{2})/i, plain);
      if (!was) els.some(function (e) { was = PF.struck(e); return !!was; });
      var line = text.split('\n').filter(function (l) { return /in stock|unavailable|pickup|nearby|in store only/i.test(l) && l.length < 140; })[0];
      // Home Depot marks a store's clearance stock "In-Store Clearance: 27 at N Fort Worth." and
      // shows only the online price beside it ("See In-Store Clearance Price").
      var flat = text.replace(/\s+/g, ' ');
      var inStore = flat.match(/In-Store Clearance:\s*([\d,]+)\s+at\b/i);
      // "Pickup Nearby: 1 in stock at Precinct Line" is another store's shelf, not this one's.
      var stockLine = text.split('\n').filter(function (l) { return /\d\s+in stock/i.test(l); })[0] || '';
      var stock = inStore ? inStore[1] : (/nearby/i.test(stockLine) ? null : PF.first(/(\d[\d,]*)\s+in stock/i, stockLine));
      // Lowe's writes "Pickup within 3 hrs, 6 available"; on Home Depot "available" can mean delivery.
      if (!stock && retailer === 'lowes') stock = PF.first(/Pickup[^\n]{0,40}?(\d[\d,]*)\s+available/i, text);
      // Stock that is only at another store: "Pickup Nearby: 5 in stock at Keller (3.8 mi)" on Home
      // Depot, "Pickup 11 nearby at Southlake Lowe's (7.9 mi. away)" on Lowe's.
      var near = retailer === 'hd'
        ? text.match(/Nearby:?\s*([\d,]+)\s+in stock at\s*([^\n(|]+)\s*(?:\(\s*([\d.]+)\s*mi[^)]*\))?/i)
        : text.match(/([\d,]+)\s+nearby at\s*([^\n(|]+)\s*(?:\(\s*([\d.]+)\s*mi[^)]*\))?/i);
      var nearby = near && !stock ? (near[1] + ' at ' + near[2].trim() + (near[3] ? ' (' + near[3] + ' mi)' : '')) : null;
      return {
        id: id,
        path: path,
        title: title.slice(0, 220),
        prices: prices.slice(0, 5),
        was: was,
        saveAmount: sv ? sv[1] : null,
        savePercent: sv && sv[2] ? sv[2] : (pct ? pct[1] : null),
        stock: stock,
        nearby: nearby,
        availability: line ? line.replace(/\s+/g, ' ').replace(/\bat(?=[A-Z])/g, 'at ').trim().slice(0, 110) : null,
        clearance: badge || /clearance/i.test(text),
        clearanceHere: !!inStore,
        // An advertiser's card among the results, not a result.
        sponsored: /(^|\n)\s*Sponsored\s*(\n|$)/i.test(text),
        onlinePriceOnly: /See In-Store Clearance Price/i.test(flat) || (!!inStore && /Online Price/i.test(flat)),
        // Flooring is priced by the square foot with the case price in brackets: "($41.98 /case)".
        casePrice: PF.first(/\(\s*(\$[\d,]+\.\d{2})\s*\/\s*(?:case|carton)\s*\)/i, flat),
        brand: brand ? brand.replace(/\s+/g, ' ').trim().slice(0, 60) || null : null,
        // The whole model number to the end of its line; some have spaces ("BE459WB V RMN 622").
        model: (PF.first(/Model\s*#[ \t]*([^\n|]+)/i, text) || '').replace(/\s+/g, ' ').trim().slice(0, 40) || null,
        image: img ? src(img) : null
      };
    };

    // Lowe's lays a product tile out as separate grid cells that share a data-tile number.
    PF.lowesTiles = function () {
      var sec = document.querySelector('section.items');
      if (!sec) return null;
      var groups = {}, order = [];
      sec.querySelectorAll('[data-tile]').forEach(function (e) {
        var k = e.getAttribute('data-tile');
        if (!groups[k]) { groups[k] = []; order.push(k); }
        groups[k].push(e);
      });
      return order.map(function (k) {
        // Keep the outermost cells only, so nested cells don't repeat their text.
        return groups[k].filter(function (e) {
          return !groups[k].some(function (o) { return o !== e && o.contains(e); });
        });
      });
    };

    PF.listing = function (retailer, resultsOnly) {
      var out = {kind: 'loading', path: location.pathname, title: document.title || '', items: []};
      if (!document.body) return out;
      if (PF.blocked()) { out.kind = 'blocked'; return out; }
      var store = retailer === 'hd' ? PF.hdStore() : PF.lowesStore();
      if (store) { out.storeNum = store.num; out.storeName = store.name; }
      var tiles = retailer === 'lowes' ? PF.lowesTiles() : null;
      if (tiles && tiles.length) {
        tiles.forEach(function (els) {
          var holder = els.filter(function (e) { return /description/.test(e.getAttribute('data-selector') || ''); })[0];
          var a = null;
          (holder ? [holder] : []).concat(els).some(function (e) {
            a = e.matches('a[href*="/pd/"]') ? e : e.querySelector('a[href*="/pd/"]');
            return !!a;
          });
          var m = a ? PF.clean(a.pathname || '').match(/\/(\d{5,})$/) : null;
          if (!m) return;
          var title = holder ? PF.text(holder) : (PF.text(a) || a.getAttribute('aria-label') || '');
          // The tile prints the brand as its own piece at the start of the description.
          var brandEl = holder ? holder.querySelector('[data-selector*="brd"], [data-selector*="brand"]') : null;
          var item = PF.listingItem(retailer, m[1], PF.clean(a.pathname), title, els, brandEl ? PF.text(brandEl) : null);
          if (item) out.items.push(item);
        });
      } else {
        var sel = retailer === 'hd' ? 'a[href*="/p/"]' : 'a[href*="/pd/"]';
        // Home Depot keeps its results in #plp-grid; sponsored and recommended products sit in
        // carousels outside it.
        var grid = resultsOnly && retailer === 'hd' ? document.querySelector('#plp-grid') : null;
        PF.cards(sel, /\/(\d{5,})$/, grid).forEach(function (c) {
          var title = '';
          c.anchors.forEach(function (a) {
            var t = PF.text(a);
            if (t.length > title.length && t.indexOf('$') < 0) title = t;
          });
          var img = c.el.querySelector('img');
          if (!title && img) title = img.getAttribute('alt') || '';
          var brandEl = c.el.querySelector('[data-testid^="attribute-brandname"]');
          var item = PF.listingItem(retailer, c.id, c.path, title, [c.el], brandEl ? PF.text(brandEl) : null);
          if (item) out.items.push(item);
        });
      }
      // "305 results": how many the whole listing holds, across its pages.
      var total = PF.first(/(?:^|\n)\s*([\d,]+)\s+results?\b/i, PF.body());
      out.total = total ? total.replace(/,/g, '') : null;
      // How far the page has got with its own results, so a reader can tell a finished page from
      // one still filling in. Both sites put cards up in stages: the first few, then the rest,
      // with prices, stock lines and badges arriving after the card itself.
      var slots = [];
      if (tiles && tiles.length) {
        slots = tiles.map(function (els) { return els.map(function (e) { return e.innerText || ''; }).join('\n'); });
      } else if (retailer === 'hd' && document.querySelector('#plp-grid')) {
        slots = [].slice.call(document.querySelectorAll('#plp-grid [data-testid="product-pod"]'))
          .map(function (pod) { return pod.innerText || ''; });
        out.placeholders = document.querySelectorAll('#plp-grid [data-testid="product-pod-placeholder"]').length;
      }
      var stockRe = retailer === 'hd'
        ? /Pickup|In-Store Clearance:|Delivery|Ship to|in stock|Unavailable|Not available|Sold in stores/i
        : /available|nearby|in store only|unavailable|out of stock|delivery|pickup|check your local/i;
      out.cards = slots.length;
      out.unpriced = 0;
      out.unstocked = 0;
      // One letter per card for each part that has arrived; the reader waits for this to hold still.
      out.progress = slots.map(function (t) {
        var priced = /\$\s*[\d,]*\s*\.?\s*\d/.test(t), stocked = stockRe.test(t);
        if (!priced) out.unpriced++;
        if (!stocked) out.unstocked++;
        return (priced ? 'p' : '-') + (stocked ? 's' : '-') + (/clearance/i.test(t) ? 'c' : '-') + t.length;
      }).join(' ') + ' i' + document.querySelectorAll(retailer === 'hd' ? '#plp-grid img' : 'section.items img').length;
      out.ready = document.readyState;
      if (out.items.length) out.kind = 'listing';
      else if (/No Results Found|(^|\s)0 results\b/i.test(PF.body())) out.kind = 'empty';
      return out;
    };

    PF.storePage = function (retailer) {
      var out = {kind: 'loading', path: location.pathname, title: document.title || ''};
      if (!document.body) return out;
      if (PF.blocked()) { out.kind = 'blocked'; return out; }
      var b = PF.body();
      var store = retailer === 'hd' ? PF.hdStore() : PF.lowesStore();
      if (store) { out.storeNum = store.num; out.storeName = store.name; }
      var setRe = retailer === 'hd' ? /^Shop This Store$/i : /^Set as My Store$/i;
      out.canSet = PF.hasButton(setRe);
      out.isMine = /\b(My|Your) Store\b/i.test(b.slice(0, 6000)) && !out.canSet;
      var lds = PF.ld();
      for (var i = 0; i < lds.length; i++) {
        var o = lds[i];
        if (PF.isType(o, 'LocalBusiness') || PF.isType(o, 'Store') || PF.isType(o, 'HardwareStore')) {
          out.ldName = o.name || null;
          var a = o.address || {};
          out.ldStreet = a.streetAddress || null;
          out.ldZip = a.postalCode || PF.first(/(\d{5})(?:-\d{4})?\s*$/, a.name || '');
          break;
        }
      }
      out.zips = (b.slice(0, 8000).match(/\b[A-Z]{2}\s+(\d{5})\b/g) || []).map(function (z) { return z.slice(-5); }).slice(0, 6);
      out.h1 = (document.querySelector('h1') || {innerText: ''}).innerText.trim().slice(0, 120);
      out.cookieNames = document.cookie.split(';').map(function (c) { return c.trim().split('=')[0]; }).slice(0, 60);
      if (document.readyState !== 'loading' && (out.h1 || out.ldName)) out.kind = 'store';
      if (/404|not found/i.test(document.title)) out.kind = 'missing';
      return out;
    };

    PF.directory = function (retailer) {
      var out = {kind: 'loading', path: location.pathname, title: document.title || '', stores: []};
      if (!document.body) return out;
      if (PF.blocked()) { out.kind = 'blocked'; return out; }
      var seen = {};
      if (retailer === 'hd') {
        document.querySelectorAll('a[href*="/l/"]').forEach(function (a) {
          var m = PF.clean(a.pathname || '').match(/^\/l\/([^\/]+)\/([A-Z]{2})\/([^\/]+)\/(\d{5})\/(\d+)$/);
          if (!m || seen[m[5]]) return;
          seen[m[5]] = 1;
          out.stores.push({name: m[1], state: m[2], city: m[3], zip: m[4], num: m[5]});
        });
      } else {
        document.querySelectorAll('a[href*="/store/"]').forEach(function (a) {
          var m = PF.clean(a.pathname || '').match(/^\/store\/([A-Z]{2})-([^\/]+)\/(\d{3,4})$/);
          if (!m || seen[m[3]]) return;
          seen[m[3]] = 1;
          out.stores.push({name: (a.innerText || '').trim().slice(0, 60), state: m[1], city: m[2], zip: null, num: m[3]});
        });
      }
      if (out.stores.length) out.kind = 'directory';
      return out;
    };

    // The community penny list. Each result is a card carrying its SKU; the page also shows
    // the total for the current filters and, once a state is chosen, the cities with reports.
    PF.pennyList = function () {
      var out = {kind: 'loading', title: document.title || '', items: [], cities: []};
      if (!document.body) return out;
      // A checkpoint page is the site asking for a person; it is not a slow list.
      if (PF.blocked()) { out.kind = 'blocked'; return out; }
      var body = PF.body();
      var total = PF.first(/Showing all ([\d,]+) items/i, body) || PF.first(/of ([\d,]+) (?:results|items)/i, body);
      out.total = total ? total.replace(/,/g, '') : null;
      var city = document.getElementById('city-filter');
      if (city) {
        [].slice.call(city.options).forEach(function (o) { if (o.value) out.cities.push(o.value); });
      }
      var cards = [].slice.call(document.querySelectorAll('[data-pc-id="penny-list.card"][data-sku]'));
      cards.forEach(function (card) {
        var sku = (card.getAttribute('data-sku') || '').replace(/\D/g, '');
        var link = card.querySelector('h3 a[href*="/sku/"]') || card.querySelector('a[href*="/sku/"]');
        var text = card.innerText || '';
        var title = link ? PF.text(link) : '';
        if (!sku || !title) return;
        var brand = card.querySelector('[data-testid="penny-card-brand"]');
        var time = card.querySelector('time[datetime]');
        var states = [], counts = [];
        [].slice.call(card.querySelectorAll('[data-pc-state]')).forEach(function (e) {
          var code = e.getAttribute('data-pc-state');
          if (!code || states.indexOf(code) >= 0) return;
          states.push(code);
          counts.push(PF.first(/(\d+)/, (e.innerText || '').replace(code, '')) || '');
        });
        var img = card.querySelector('img'), image = null;
        if (img) {
          var src = img.getAttribute('src') || '';
          var inner = src.match(/[?&]url=([^&]+)/);
          try { image = inner ? decodeURIComponent(inner[1]) : src; } catch (e) { image = null; }
          if (image && !/^https:/.test(image)) image = null;
        }
        var hd = card.querySelector('a[href*="homedepot.com/p/"]');
        out.items.push({
          sku: sku,
          title: title.slice(0, 200),
          brand: brand ? PF.text(brand) : null,
          prices: (text.match(/\$[\d,]+\.\d{2}/g) || []).slice(0, 4),
          reports: PF.first(/(\d+)\s+reports?\b/i, text),
          lastSeen: time ? PF.text(time) : PF.first(/Last seen[:\s]*([^\n]+)/i, text),
          lastSeenAt: time ? time.getAttribute('datetime') : null,
          states: states,
          stateReports: counts,
          stateCount: PF.first(/(?:\+\s*)?(\d+)\s+states\b/i, text),
          plusStates: /[A-Z]{2}\s*\+\s*\d+\s+states/.test(text),
          image: image,
          itemID: hd ? PF.first(/\/(\d+)\/?$/, PF.clean(hd.getAttribute('href'))) : null
        });
      });
      if (out.items.length) out.kind = 'list';
      // The filters are on the page but nothing matched them.
      else if (document.getElementById('sort-filter')) out.kind = 'empty';
      return out;
    };

    // PennyCentral's Clearance Finder (pennycentral.com/clearance?stores=<number>). The page
    // marks its parts with data-testid / data-clearance-* attributes:
    //   [data-testid="clearance-count-line"]   "73 clearance items at North Fort Worth #6814", or
    //       in the possible-penny view "281 possible penny items at Houston Hwy 290 #6525 · plus
    //       2,281 other clearance items below" ("0 possible penny items at … · showing 2,141
    //       other clearance items" when the store has none)
    //   [data-testid="clearance-store-bar"]    "North Fort Worth #6814"
    //   button[data-clearance-card][data-item-number]   one result; lines are the price, "Regular
    //       price", that price, "85% OFF", "From an earlier check" for a last recorded price,
    //       the brand, the title, "<category> · Item <internet #>", then an optional
    //       [data-clearance-penny-signal] "Possible penny · Today". An earlier layout put the
    //       brand and title first and wrote "83% OFF then"; both are read.
    //   [data-testid="clearance-penny-fallback-divider"]   in the possible-penny view, where
    //       the possible pennies end and the store's other clearance begins
    // The page arrives with its first batch of results. That batch is all the app reads: it
    // presses nothing on this page.
    PF.finderCard = function (card) {
      var item = (card.getAttribute('data-item-number') || '').replace(/\D/g, '');
      var img = card.querySelector('img');
      var label = (card.getAttribute('aria-label') || '').replace(/\s+[—-]\s+open details$/i, '');
      var title = ((img && img.getAttribute('alt')) || label || '').replace(/\s+/g, ' ').trim();
      var lines = (card.innerText || '').split('\n').map(function (l) { return l.replace(/\s+/g, ' ').trim(); })
        .filter(function (l) { return l; });
      if (!item || !title) return null;
      // The brand is the line the card prints just above the title, when that line is a
      // name and not a price, a percentage or a note about the price.
      var at = lines.indexOf(title), brand = at > 0 ? lines[at - 1] : null;
      if (brand && (/[$%]|\bOFF\b|regular price|earlier check|^then$/i.test(brand) || brand.length > 40)) brand = null;
      var meta = lines.filter(function (l) { return /(^|\s)Item\s+\d+$/.test(l); })[0] || '';
      var category = meta.replace(/\s*(·\s*)?Item\s+\d+$/, '').trim() || null;
      var priceEl = card.querySelector('[data-clearance-price]');
      var text = lines.join('\n');
      var penny = card.querySelector('[data-clearance-penny-signal]');
      var image = null;
      if (img) {
        // The sharpest picture the card offers (its 2x candidate).
        var set = (img.getAttribute('srcset') || '').split(',').map(function (c) { return c.trim().split(/\s+/)[0]; })
          .filter(function (u) { return /^https:/.test(u); });
        image = set.length ? set[set.length - 1] : (img.getAttribute('src') || null);
        if (image && !/^https:/.test(image)) image = null;
      }
      return {
        item: item,
        title: title.slice(0, 220),
        brand: brand,
        category: category,
        price: priceEl ? PF.text(priceEl) : PF.first(/(\$[\d,]+\.\d{2})/, text),
        percent: PF.first(/(\d{1,3})%\s*OFF/i, text),
        // The regular price, when the card prints it under "Regular price".
        regular: PF.first(/Regular\s+price[\s:]*(\$[\d,]+\.\d{2})/i, text),
        // "From an earlier check" (once "83% OFF then"): the price is the last clearance
        // price recorded, not a current one.
        lastRecorded: /%\s*OFF\s+then\b|from an earlier check/i.test(text),
        penny: penny ? PF.text(penny) : PF.first(/(Possible penny[^\n]*)/i, text),
        pennyFreshness: penny ? penny.getAttribute('data-clearance-penny-freshness') : null,
        image: image
      };
    };

    PF.finder = function () {
      var out = {kind: 'loading', title: document.title || '', href: location.href, items: []};
      if (!document.body) return out;
      // A checkpoint page ("verifying your browser") is the site asking for a person.
      if (PF.blocked()) {
        out.kind = 'blocked';
        return out;
      }
      var line = document.querySelector('[data-testid="clearance-count-line"]');
      out.countText = line ? PF.text(line) : null;
      // "163 clearance items at …" or "281 possible penny items at …": the first number is
      // how many items the view itself holds.
      var total = PF.first(/^([\d,]+)\s+(?:[A-Za-z-]+\s+){0,3}items?\b/i, out.countText || '');
      out.total = total ? total.replace(/,/g, '') : null;
      // The possible-penny view carries on into the store's other clearance. Only the cards
      // the page itself marks as possible pennies, above its divider, belong to the view.
      var pennyView = /possible penny/i.test(out.countText || '');
      var divider = document.querySelector('[data-testid="clearance-penny-fallback-divider"]');
      var bar = document.querySelector('[data-testid="clearance-store-bar"]');
      if (bar) {
        var m = (bar.innerText || '').match(/^\s*([^\n]*?)\s*#(\d{3,4})\s*$/m);
        if (m) { out.storeName = m[1] || null; out.storeNum = m[2]; }
      }
      [].slice.call(document.querySelectorAll('[data-clearance-card][data-item-number]')).forEach(function (card) {
        if (pennyView) {
          if (divider && !(card.compareDocumentPosition(divider) & Node.DOCUMENT_POSITION_FOLLOWING)) return;
          if (!card.querySelector('[data-clearance-penny-signal]') && !/possible penny/i.test(card.innerText || '')) return;
        }
        var item = PF.finderCard(card);
        if (item) out.items.push(item);
      });
      // The page with no store chosen shows its store picker instead of results.
      if (!line && document.querySelector('[data-testid="clearance-apply-stores"]')) out.kind = 'picker';
      else if (out.total === null) out.kind = 'loading';
      else if (out.items.length) out.kind = 'list';
      // The count says none. (A possible-penny view with none still shows other clearance
      // below its divider; those cards were left out above.)
      else if (out.total === '0') out.kind = 'empty';
      return out;
    };

    // An item's sheet ([data-testid="clearance-product-sheet"]). It shows the item's
    // numbers ([data-clearance-identifier="sku|item|upc"]) and one [data-store-number] block per
    // chosen store: [data-clearance-store-price] with the price, a struck-through "Retail
    // reference" and the percent off; [data-clearance-stock-tone] "In stock · 5" / "Out of
    // stock"; the shelf location ("Aisle 49 - Bay 17" or "Front Wall - Bay 5"); and
    // [data-clearance-evidence-clock] "Updated 4 hours ago". The page shows the sheet when it
    // is loaded at the item's own address (&item=<number>), which is the only way the app
    // ever sees one.
    PF.finderSheet = function (store) {
      var sheet = document.querySelector('[data-testid="clearance-product-sheet"]');
      if (!sheet) return {open: false};
      var ident = function (kind) {
        var el = sheet.querySelector('[data-clearance-identifier="' + kind + '"]');
        if (!el) return null;
        var spans = el.querySelectorAll('span');
        var digits = ((spans.length ? spans[spans.length - 1].textContent : el.textContent) || '').replace(/\D/g, '');
        return digits || null;
      };
      var out = {open: true, item: ident('item'), sku: ident('sku'), upc: ident('upc'), stores: 0};
      var blocks = [].slice.call(sheet.querySelectorAll('[data-store-number]'));
      out.stores = blocks.length;
      var block = blocks.filter(function (b) { return parseInt(b.getAttribute('data-store-number'), 10) === parseInt(store, 10); })[0];
      if (!block) return out;
      out.storeNum = block.getAttribute('data-store-number');
      var box = block.querySelector('[data-clearance-store-price]');
      if (box) {
        var boxText = PF.prices(box.innerText || '');
        out.price = PF.first(/(\$[\d,]+\.\d{2})/, boxText);
        var struck = box.querySelector('s, del');
        out.was = struck ? PF.first(/(\$[\d,]+\.\d{2})/, PF.prices(struck.textContent || '')) : null;
        out.percent = PF.first(/(\d{1,3})%\s*OFF/i, boxText);
        var basis = box.querySelector('p');
        // "Clearance price" or "Last recorded clearance price", ahead of the page's caution.
        out.priceBasis = basis ? PF.text(basis).split('·')[0].trim() : null;
      }
      var penny = block.querySelector('[data-clearance-penny-signal]');
      out.penny = penny ? PF.text(penny) : null;
      var onset = block.querySelector('[data-clearance-penny-onset]');
      out.pennyOnset = onset ? PF.text(onset) : null;
      var stock = block.querySelector('[data-clearance-stock-tone]');
      if (stock) {
        out.stockText = PF.text(stock);
        out.stockTone = stock.getAttribute('data-clearance-stock-tone');
        out.stock = PF.first(/In stock\s*·\s*([\d,]+)/i, out.stockText);
      }
      // The shelf location is a line of its own: "Aisle 49 - Bay 17", or a named place such as
      // "Front Wall - Bay 5". The whole line is kept; aisle and bay are picked out when present.
      var place = (block.innerText || '').split('\n').map(function (l) { return l.replace(/\s+/g, ' ').trim(); })
        .filter(function (l) { return l.length < 60 && /^Aisle\b|\bBay\s+[A-Za-z0-9]+$/i.test(l); })[0] || null;
      out.location = place;
      out.aisle = PF.first(/^Aisle\s+([A-Za-z0-9]+)\b/i, place);
      out.bay = PF.first(/\bBay\s+([A-Za-z0-9]+)$/i, place);
      var clock = block.querySelector('[data-clearance-evidence-clock]');
      out.checked = clock ? PF.text(clock) : null;
      var link = block.querySelector('[data-testid="clearance-home-depot-link"]');
      out.link = link ? PF.clean(link.getAttribute('href')) : null;
      return out;
    };
    """#
}

extension Retailer {
    var scriptKey: String {
        switch self {
        case .homeDepot: "hd"
        case .lowes: "lowes"
        }
    }
}

// MARK: - What the scripts return

struct PageProduct: Decodable {
    var name: String?
    var brand: String?
    var image: String?
    var ldPrice: Double?
    var itemID: String?
    var sku: String?
    var gtin: String?
    var model: String?
    var branch: String?
    var storeNum: String?
    var storeName: String?
    var stock: String?
    var outOfStock: Bool?
    var limited: Bool?
    var unavailable: Bool?
    var aisle: String?
    var bay: String?
    /// "empty" or "filled" when the page has a shelf section of its own (Home Depot).
    var shelfSection: String?
    /// The address of the store map the shelf section links to, when it has one.
    var storeMap: String?
    var saveAmount: String?
    var savePercent: String?
    var was: [String]?
    var prices: [String]?
    var clearance: [String]?
    var pickup: String?
    var settled: Bool?
    var main: String?
}

struct PageState: Decodable {
    var kind: String
    var path: String?
    var href: String?
    var title: String?
    var links: [String]?
    var product: PageProduct?
}

struct PageListing: Decodable {
    struct Item: Decodable {
        var id: String
        var path: String?
        var title: String
        var prices: [String]
        /// An earlier price the card states outright ("Was $X") or shows struck through.
        var was: String?
        var saveAmount: String?
        var savePercent: String?
        var stock: String?
        /// Stock that is only at another store, as "5 at Keller (3.8 mi)".
        var nearby: String?
        var availability: String?
        var clearance: Bool?
        /// The card says this store has the item as in-store clearance ("In-Store Clearance: 27 at …").
        var clearanceHere: Bool?
        /// The card shows the online price and says the clearance price is only shown in store.
        var onlinePriceOnly: Bool?
        /// The card is an advertisement placed among the results.
        var sponsored: Bool?
        /// The price of a whole case, when the card leads with a price per square foot.
        var casePrice: String?
        var brand: String?
        var model: String?
        var image: String?
    }

    var kind: String
    var path: String?
    var title: String?
    var storeNum: String?
    var storeName: String?
    /// How many results the site says the whole listing has.
    var total: String?
    /// Cards in the page's own results, whether or not they have filled in yet.
    var cards: Int?
    /// Of those, cards with no price yet, and cards with no stock or delivery line yet.
    var unpriced: Int?
    var unstocked: Int?
    /// Rows the page has reserved but not drawn (Home Depot draws them as they come into view).
    var placeholders: Int?
    /// A short summary of what each card shows so far; it stops changing once the page is done.
    var progress: String?
    /// The document's own loading state: "loading", "interactive" or "complete".
    var ready: String?
    var items: [Item]
}

struct PageStore: Decodable {
    var kind: String
    var path: String?
    var title: String?
    var storeNum: String?
    var storeName: String?
    var canSet: Bool?
    var isMine: Bool?
    var ldName: String?
    var ldStreet: String?
    var ldZip: String?
    var zips: [String]?
    var h1: String?
    var cookieNames: [String]?
}

struct PageDirectory: Decodable {
    struct Entry: Decodable {
        var name: String
        var state: String
        var city: String
        var zip: String?
        var num: String
    }

    var kind: String
    var path: String?
    var title: String?
    var stores: [Entry]
}

struct PagePennyList: Decodable {
    struct Item: Decodable {
        var sku: String
        var title: String
        var brand: String?
        var prices: [String]
        var reports: String?
        var lastSeen: String?
        /// ISO 8601 time of the latest report.
        var lastSeenAt: String?
        /// The states the card names, most reports first, and the report count for each.
        var states: [String]
        var stateReports: [String]?
        /// How many states have reports ("17 states"), or how many besides the first when the
        /// card reads "TX + 29 states" (`plusStates`).
        var stateCount: String?
        var plusStates: Bool?
        var image: String?
        var itemID: String?
    }

    var kind: String
    var title: String?
    /// How many entries match the current filters, across all pages.
    var total: String?
    /// Cities with reports in the chosen state.
    var cities: [String]?
    var items: [Item]
}

struct PagePress: Decodable {
    var pressed: Bool
}

struct PageScroll: Decodable {
    var height: Double
    var atEnd: Bool?
}

/// The Clearance Finder's result list (see `PF.finder`).
struct PageFinder: Decodable {
    struct Item: Decodable {
        /// Home Depot's "Internet #".
        var item: String
        var title: String
        var brand: String?
        var category: String?
        var price: String?
        var percent: String?
        /// The regular price, when the card prints one.
        var regular: String?
        /// The price is the last clearance price recorded rather than a current one.
        var lastRecorded: Bool?
        /// The card's "Possible penny · Today" label, when it has one.
        var penny: String?
        var pennyFreshness: String?
        var image: String?
    }

    var kind: String
    var title: String?
    var href: String?
    var countText: String?
    /// How many items match on the site, across every batch.
    var total: String?
    var storeName: String?
    var storeNum: String?
    var items: [Item]
}

/// A store's map as its site draws it (see `PF.storeMap`).
struct PageStoreMap: Decodable {
    struct Aisle: Decodable {
        var number: String
        var names: [String]
    }

    struct Drawing: Decodable {
        var view: [Double]
        var spin: String
        var base: String
        var css: String
        var shapes: String
    }

    var open: Bool
    var store: String?
    var aisles: [Aisle]
    var drawing: Drawing?
}

/// One item's detail sheet on the Clearance Finder, for one store (see `PF.finderSheet`).
struct PageFinderSheet: Decodable {
    var open: Bool
    var item: String?
    var sku: String?
    var upc: String?
    /// How many stores the sheet lists.
    var stores: Int?
    var storeNum: String?
    var price: String?
    /// The struck-through "Retail reference" price.
    var was: String?
    var percent: String?
    var priceBasis: String?
    var penny: String?
    var pennyOnset: String?
    var stockText: String?
    var stockTone: String?
    var stock: String?
    /// The shelf location line as the sheet words it ("Aisle 49 - Bay 17", "Front Wall - Bay 5").
    var location: String?
    var aisle: String?
    var bay: String?
    /// "Updated 4 hours ago".
    var checked: String?
    var link: String?
}
