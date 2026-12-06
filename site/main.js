(function (root, factory) {
  if (typeof module === "object" && module.exports) module.exports = factory();
  else root.TomSite = factory();
})(typeof self !== "undefined" ? self : this, function () {
  "use strict";

  function readStored(get) {
    try { return get(); } catch { return null; }
  }

  function resolveTheme(stored, systemDark) {
    return stored === "light" || stored === "dark" ? stored : (systemDark ? "dark" : "light");
  }

  if (typeof document !== "undefined") {
    const KEY = "tom-theme";
    const systemDark = () => matchMedia("(prefers-color-scheme: dark)").matches;

    const stored = readStored(() => localStorage.getItem(KEY));
    const theme = resolveTheme(stored, systemDark());
    // No stored pick: leave data-theme unset so the CSS media query drives
    // the page and live OS appearance changes keep working.
    if (stored) document.documentElement.dataset.theme = theme;

    document.getElementById("theme-toggle").addEventListener("click", () => {
      const current = document.documentElement.dataset.theme
        || (systemDark() ? "dark" : "light");
      const next = current === "dark" ? "light" : "dark";
      document.documentElement.dataset.theme = next;
      try { localStorage.setItem(KEY, next); } catch { /* private mode: theme still applies for this session */ }
    });
  }

  return { readStored, resolveTheme };
});
