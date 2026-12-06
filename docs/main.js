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

  // From a GitHub /releases/latest response: the first .dmg asset's download
  // URL, or null if there is no response, no assets, or no dmg.
  function pickDownloadUrl(releases) {
    const asset = releases && releases.assets &&
      releases.assets.find(a => typeof a.name === "string" && a.name.endsWith(".dmg"));
    return asset ? asset.browser_download_url : null;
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

    // Upgrade the download button to the newest release's exact DMG.
    // Any failure keeps the static releases-page href already in the HTML.
    fetch("https://api.github.com/repos/platten/tom/releases/latest")
      .then(res => { if (!res.ok) throw new Error(String(res.status)); return res.json(); })
      .then(releases => {
        const url = pickDownloadUrl(releases);
        if (url) document.getElementById("download-btn").href = url;
      })
      .catch(() => {});

    document.querySelectorAll(".copy").forEach(btn => {
      btn.addEventListener("click", async () => {
        const text = btn.parentElement.querySelector("code").textContent;
        try { await navigator.clipboard.writeText(text); } catch { return; }
        btn.textContent = "Copied";
        setTimeout(() => { btn.textContent = "copy"; }, 1500);
      });
    });
  }

  return { readStored, resolveTheme, pickDownloadUrl };
});
