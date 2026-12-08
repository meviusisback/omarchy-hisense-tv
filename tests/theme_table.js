#!/usr/bin/env node
// Prints the active-colour table for every installed theme, before and after
// ActiveMark.derive (the shared reference derivation, ente-auth 062144b). This is the script that produced the numbers in the PR body, so the
// table can be re-checked on any machine with a different theme set:
//
//   node tests/theme_table.js          # markdown table
//   node tests/theme_table.js --json   # same rows as JSON
//
// It reads the theme files only: no display, no shell, no network. The surface
// is the theme's bar fill (shell.toml [bar] background/background-alpha when the
// theme ships one) composited over its background, and the ink is the theme
// foreground, which is what bar.barForeground is on an opaque or misted bar.

const fs = require("node:fs")
const os = require("node:os")
const path = require("node:path")
const ActiveMark = require("./active_mark.js")
const A = ActiveMark()

const SOURCES = ["/usr/share/omarchy/themes", path.join(os.homedir(), ".config/omarchy/themes")]

function toml(file) {
  const out = {}
  if (!fs.existsSync(file)) return out
  let section = ""
  for (const raw of fs.readFileSync(file, "utf8").split("\n")) {
    const line = raw.trim()
    if (!line || line.startsWith("#")) continue
    const head = line.match(/^\[([^\]]+)\]$/)
    if (head) { section = head[1]; continue }
    const pair = line.match(/^([A-Za-z0-9_.-]+)\s*=\s*(.+)$/)
    if (!pair) continue
    const quoted = pair[2].match(/^"([^"]*)"/) || pair[2].match(/^'([^']*)'/)
    out[section ? section + "." + pair[1] : pair[1]] = quoted ? quoted[1] : pair[2].split(/\s/)[0]
  }
  return out
}

function colour(hex) {
  const n = parseInt(String(hex).replace("#", ""), 16)
  return { r: ((n >> 16) & 255) / 255, g: ((n >> 8) & 255) / 255, b: (n & 255) / 255, a: 1 }
}

function hex(c) {
  const b = (v) => Math.round(v * 255).toString(16).padStart(2, "0")
  return "#" + b(c.r) + b(c.g) + b(c.b)
}

function themes() {
  const found = new Map()
  for (const base of SOURCES) {
    if (!fs.existsSync(base)) continue
    for (const name of fs.readdirSync(base).sort()) {
      const dir = path.join(base, name)
      if (!found.has(name) && fs.existsSync(path.join(dir, "colors.toml"))) found.set(name, dir)
    }
  }
  return [...found.entries()]
}

const rows = []
for (const [name, dir] of themes()) {
  const palette = toml(path.join(dir, "colors.toml"))
  const shell = toml(path.join(dir, "shell.toml"))
  const accent = colour(palette.accent || palette.foreground)
  const ink = colour(palette.foreground || "cacccc")
  const background = colour(palette.background || "101315")
  const fill = shell["bar.background"] && /^#[0-9a-fA-F]{6}$/.test(shell["bar.background"])
    ? colour(shell["bar.background"])
    : background
  const alpha = Number(shell["bar.background-alpha"] === undefined ? 1 : shell["bar.background-alpha"])
  const a = Math.max(0, Math.min(1, isFinite(alpha) ? alpha : 1))
  const surface = {
    r: fill.r * a + background.r * (1 - a),
    g: fill.g * a + background.g * (1 - a),
    b: fill.b * a + background.b * (1 - a),
    a: a
  }
  // The plugin only derives against a surface it can name; a bar whose fill is
  // translucent (a clear or glassy bar) hands the derivation no surface, and the
  // mark keeps the ink there (ActiveMark.js:48).
  const before = A.contrastRatio(accent, surface)
  const after = A.derive(accent, ink, a >= 0.99 ? surface : { r: 0, g: 0, b: 0, a: 0 })
  rows.push({
    theme: name,
    accent: hex(accent),
    surface: hex(surface),
    before: Math.round(before * 100) / 100,
    after: hex(after),
    afterRatio: Math.round(A.contrastRatio(after, surface) * 100) / 100,
    kind: hex(after) === hex(accent) ? "unchanged" : (hex(after) === hex(ink) ? "bar ink" : "mixed")
  })
}

if (process.argv.includes("--json")) {
  console.log(JSON.stringify(rows, null, 2))
  process.exit(0)
}

const under = rows.filter((r) => r.before < A.CONTRAST_FLOOR)
const short = rows.filter((r) => r.afterRatio < A.CONTRAST_FLOOR)

console.log(`| theme | accent on the bar | before | after | at or above 4.5:1 | result |`)
console.log(`| --- | --- | --- | --- | --- | --- |`)
for (const r of rows) {
  const result = r.kind === "unchanged" ? `${r.after} unchanged` : `${r.after} (${r.kind})`
  const floor = r.afterRatio >= A.CONTRAST_FLOOR ? "yes" : "**NO**"
  console.log(`| ${r.theme} | ${r.accent} on ${r.surface} | ${r.before.toFixed(2)}:1 | ${r.afterRatio.toFixed(2)}:1 | ${floor} | ${result} |`)
}
console.log(`\nthemes: ${rows.length}`)
console.log(`below 4.5:1 before: ${under.length}${under.length ? " — " + under.map((r) => `${r.theme} (${r.before.toFixed(2)}:1)`).join(", ") : ""}`)
console.log(`below 4.5:1 after: ${short.length}${short.length ? " — " + short.map((r) => `${r.theme} (${r.afterRatio.toFixed(2)}:1)`).join(", ") : " — none"}`)
console.log(`bar-ink fallback: ${rows.filter((r) => r.kind === "bar ink").map((r) => r.theme).join(", ") || "none"}`)
