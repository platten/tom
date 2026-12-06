const { readStored, resolveTheme } = require("./main.js");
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
