// duet.nvim manual: the search box. The index (search-index.js) is a list of
// { t: text, k: "section"|"heading"|"tag", h: href, s: section }. A query matches an entry
// whose text contains it, ignoring case and leading punctuation and treating "-", "_" and
// spaces alike ("Duet rev" finds the tag :Duet-review). Prefix matches come first, then
// matches at a word's start, then the rest; then a match in the case typed; tags before
// headings and sections; shorter texts first. scripts/site/search.lua has the same ranking in
// Lua (M.find), which the tests check: keep the two alike. They agree on ASCII text (the
// manual's tags and headings); on other text JavaScript's case, spaces and lengths differ.
(function () {
  "use strict";

  var index = window.DUET_SEARCH_INDEX;
  var box = document.querySelector(".search");
  if (!box || !Array.isArray(index)) {
    return;
  }
  var input = box.querySelector("input");
  var list = box.querySelector("ul");
  var MAX = 12;
  var KIND = { tag: 0, heading: 1, section: 2 };
  var LABEL = { tag: "tag", heading: "heading", section: "section" };
  var results = [];
  var selected = -1;

  // Without leading punctuation (:Duet, 'option', <Plug>); "-", "_" and spaces one space.
  function fold(s) {
    return s
      .replace(/^[^A-Za-z0-9]+/, "")
      .replace(/[-_\s]+/g, " ")
      .trim();
  }

  var keys = index.map(function (e) {
    return fold(e.t);
  });

  // 0: prefix, 1: at a word's start, 2: elsewhere, -1: no match.
  function rank(key, q) {
    var at = key.indexOf(q);
    if (at < 0) {
      return -1;
    }
    if (at === 0) {
      return 0;
    }
    while (at > 0) {
      if (/[^A-Za-z0-9]/.test(key.charAt(at - 1))) {
        return 1;
      }
      at = key.indexOf(q, at + 1);
    }
    return 2;
  }

  function find(query) {
    var q = fold(query);
    if (!q) {
      return [];
    }
    var lq = q.toLowerCase();
    var found = [];
    for (var i = 0; i < index.length; i++) {
      var r = rank(keys[i].toLowerCase(), lq);
      if (r >= 0) {
        var c = rank(keys[i], q) === r ? 0 : 1;
        found.push({ e: index[i], r: r, c: c, n: keys[i].length, i: i });
      }
    }
    found.sort(function (a, b) {
      return (
        a.r - b.r ||
        a.c - b.c ||
        KIND[a.e.k] - KIND[b.e.k] ||
        a.n - b.n ||
        a.i - b.i
      );
    });
    return found.slice(0, MAX).map(function (f) {
      return f.e;
    });
  }

  function select(n) {
    var links = list.querySelectorAll("a");
    selected = n;
    for (var i = 0; i < links.length; i++) {
      links[i].setAttribute("aria-selected", i === n ? "true" : "false");
    }
    if (links[n]) {
      links[n].scrollIntoView({ block: "nearest" });
      input.setAttribute("aria-activedescendant", links[n].id);
    } else {
      input.removeAttribute("aria-activedescendant");
    }
  }

  function close() {
    list.hidden = true;
    input.setAttribute("aria-expanded", "false");
    input.removeAttribute("aria-activedescendant");
    selected = -1;
    // An Enter on the box after Escape must not jump to an earlier query's result.
    results = [];
  }

  function show() {
    results = find(input.value);
    list.textContent = "";
    if (!input.value.trim()) {
      close();
      return;
    }
    if (results.length === 0) {
      var none = document.createElement("li");
      none.className = "none";
      none.setAttribute("role", "none");
      none.textContent = "No results";
      list.appendChild(none);
    }
    results.forEach(function (e, i) {
      var li = document.createElement("li");
      // The listbox's options are the links, so the items are not list items.
      li.setAttribute("role", "none");
      var a = document.createElement("a");
      a.href = e.h;
      a.id = "search-result-" + i;
      a.setAttribute("role", "option");
      var t = document.createElement("span");
      t.className = "t";
      t.textContent = e.t;
      var k = document.createElement("span");
      k.className = "k";
      k.textContent = LABEL[e.k] + (e.s && e.s !== e.t ? " · " + e.s : "");
      a.appendChild(t);
      a.appendChild(k);
      a.addEventListener("click", close);
      li.appendChild(a);
      list.appendChild(li);
    });
    list.hidden = false;
    input.setAttribute("aria-expanded", "true");
    select(results.length > 0 ? 0 : -1);
  }

  input.addEventListener("input", show);
  input.addEventListener("focus", function () {
    if (input.value.trim()) {
      show();
    }
  });
  input.addEventListener("keydown", function (ev) {
    if (ev.key === "ArrowDown" || ev.key === "ArrowUp") {
      if (results.length > 0) {
        var step = ev.key === "ArrowDown" ? 1 : -1;
        select((selected + step + results.length) % results.length);
      }
      ev.preventDefault();
    } else if (ev.key === "Enter") {
      var target = results[selected] || results[0];
      if (target) {
        close();
        window.location.href = target.h;
      }
      ev.preventDefault();
    } else if (ev.key === "Escape") {
      input.value = "";
      close();
      input.blur();
    }
  });
  document.addEventListener("click", function (ev) {
    if (!box.contains(ev.target)) {
      close();
    }
  });
  // "/" focuses the box, as in many docs sites (not while typing elsewhere).
  document.addEventListener("keydown", function (ev) {
    var tag = document.activeElement && document.activeElement.tagName;
    if (ev.key === "/" && tag !== "INPUT" && tag !== "TEXTAREA" && !ev.ctrlKey && !ev.metaKey) {
      ev.preventDefault();
      input.focus();
    }
  });

  box.hidden = false;
})();
