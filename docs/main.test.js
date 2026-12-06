const { readStored, resolveTheme, pickDownloadUrl } = require("./main.js");
const test = require("node:test");
const assert = require("node:assert");

test("readStored returns the stored value", () =>
  assert.equal(readStored(() => "dark"), "dark"));

test("readStored returns null when storage throws", () =>
  assert.equal(readStored(() => { throw new Error("denied"); }), null));

test("resolveTheme: stored choice wins over system", () => {
  assert.equal(resolveTheme("light", true), "light");
  assert.equal(resolveTheme("dark", false), "dark");
});

test("resolveTheme: follows system when nothing stored", () => {
  assert.equal(resolveTheme(null, true), "dark");
  assert.equal(resolveTheme(null, false), "light");
});

test("pickDownloadUrl finds the dmg among other assets", () =>
  assert.equal(
    pickDownloadUrl({ assets: [
      { name: "checksums.txt", browser_download_url: "u1" },
      { name: "tom-1.4.0.dmg", browser_download_url: "u2" },
    ]}),
    "u2"));

test("pickDownloadUrl returns null with no dmg", () =>
  assert.equal(pickDownloadUrl({ assets: [{ name: "checksums.txt", browser_download_url: "u1" }] }), null));

test("pickDownloadUrl returns null for a failed or missing response", () =>
  assert.equal(pickDownloadUrl(null), null));
