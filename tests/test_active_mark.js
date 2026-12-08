#!/usr/bin/env node
// Tests for ActiveMark.js — the active mark's colour on the bar slot.
//
// ActiveMark.js is the shared reference implementation (ente-auth 062144b) and
// is tested as shipped: the loader runs the real file in a vm with a Qt.rgba
// stub. The fixtures are the real palette values from the themes that shape this
// rule, embedded so the test needs no theme install and no display:
//
//   node tests/test_active_mark.js

const assert = require("node:assert/strict")
const fs = require("node:fs")
const path = require("node:path")
const loadActiveMark = require("./active_mark.js")

const A = loadActiveMark()

function rgba(hex) {
  const n = parseInt(hex.replace("#", ""), 16)
  return { r: ((n >> 16) & 255) / 255, g: ((n >> 8) & 255) / 255, b: (n & 255) / 255, a: 1 }
}

function hex(c) {
  const b = (v) => Math.round(v * 255).toString(16).padStart(2, "0")
  return "#" + b(c.r) + b(c.g) + b(c.b)
}

// The walk ActiveMark.derive performs, recomputed here so the test can assert
// the result is the FIRST step that clears the floor, not merely any colour.
function firstStep(accent, ink, surface) {
  for (let step = 0; step <= A.MIX_STEPS; step++) {
    const candidate = A.mix(accent, ink, step / A.MIX_STEPS)
    if (A.contrastRatio(candidate, surface) >= A.CONTRAST_FLOOR) return { step: step, colour: candidate }
  }
  return { step: null, colour: ink }
}

let passed = 0
let failed = 0

function check(label, run) {
  try {
    run()
    passed++
    console.log("ok   " + label)
  } catch (e) {
    failed++
    console.log("FAIL " + label + "\n     " + e.message)
  }
}

// ---- the ruler ------------------------------------------------------------

check("contrastRatio: black on white is 21:1", () => {
  assert.equal(Math.round(A.contrastRatio(rgba("#000000"), rgba("#ffffff"))), 21)
})

check("floor is 4.5, walk is 20 steps", () => {
  assert.equal(A.CONTRAST_FLOOR, 4.5)
  assert.equal(A.MIX_STEPS, 20)
})

// ---- the reference's branches ---------------------------------------------

check("an accent that already clears is returned unchanged (step 0)", () => {
  const accent = rgba("#89b4fa")
  const surface = rgba("#1e1e2e")
  assert.ok(A.contrastRatio(accent, surface) >= 4.5)
  assert.equal(hex(A.derive(accent, rgba("#cdd6f4"), surface)), "#89b4fa")
})

check("a failing accent is walked toward the ink, first step that clears", () => {
  const accent = rgba("#1e66f5")
  const ink = rgba("#4c4f69")
  const surface = rgba("#eff1f5")
  const expected = firstStep(accent, ink, surface)
  assert.ok(expected.step > 0, "fixture should fail at step 0")
  assert.equal(hex(A.derive(accent, ink, surface)), hex(expected.colour))
  assert.ok(A.contrastRatio(A.derive(accent, ink, surface), surface) >= 4.5)
})

check("an alpha-0 surface (clear or glassy bar) returns the bar ink", () => {
  const clear = { r: 0, g: 0, b: 0, a: 0 }
  assert.equal(hex(A.derive(rgba("#89b4fa"), rgba("#1e1e2e"), clear)), "#1e1e2e")
  const half = { r: 0.1, g: 0.1, b: 0.1, a: 0.5 } // glassy: blended with a wallpaper
  assert.equal(hex(A.derive(rgba("#89b4fa"), rgba("#1e1e2e"), half)), "#1e1e2e")
})

check("a missing surface returns the bar ink", () => {
  assert.equal(hex(A.derive(rgba("#89b4fa"), rgba("#1e1e2e"), undefined)), "#1e1e2e")
})

// ---- the two-part surface copy, asserted on the plugin --------------------
// The reference's surface rule lives in its widget, not in ActiveMark.js, so the
// plugin must carry it. A future edit that drops the transparent-bar half would
// silently derive against the theme background on a clear bar.

const panel = fs.readFileSync(path.join(__dirname, "..", "Panel.qml"), "utf8")

check("Panel.qml gates the surface on bar.transparent and alpha 0.99", () => {
  assert.match(panel, /!bar\.transparent && bar\.background\.a >= 0\.99 \? bar\.background : "transparent"/)
})

check("Panel.qml passes that surface to the reference derivation", () => {
  assert.match(panel, /ActiveMark\.derive\(root\.accent, root\.barInk, root\.barSurface\)/)
})

check("Panel.qml draws a shape mark, not only a tint", () => {
  assert.match(panel, /id: openMark/)
  assert.match(panel, /opacity: root\.barActive \? 0\.9 : 0/)
})

// ---- per-theme behaviour --------------------------------------------------
// ink is the bar's opaque colour, i.e. the theme foreground, so the surface is
// the theme background. before/after are the measured ratios on that surface.

const THEMES = [
  { name: "japan-night", accent: "#2b5e8f", fg: "#b9b6a7", bg: "#0b1b2b", before: 2.57 },
  { name: "rose-pine", accent: "#56949f", fg: "#575279", bg: "#faf4ed", before: 3.14 },
  { name: "miasma", accent: "#78824b", fg: "#c2c2b0", bg: "#222222", before: 3.86 },
  { name: "catppuccin-latte", accent: "#1e66f5", fg: "#4c4f69", bg: "#eff1f5", before: 4.34 },
  { name: "catppuccin", accent: "#89b4fa", fg: "#cdd6f4", bg: "#1e1e2e", before: 7.79 },
  { name: "frost", accent: "#9bb0c2", fg: "#d4d5d9", bg: "#0a0f1c", before: 8.55 }
]

for (const t of THEMES) {
  const accent = rgba(t.accent)
  const ink = rgba(t.fg)
  const surface = rgba(t.bg)
  const before = A.contrastRatio(accent, surface)
  const mark = A.derive(accent, ink, surface)

  check(`${t.name}: measured before matches the table (${t.before}:1)`, () => {
    assert.ok(Math.abs(before - t.before) < 0.02, `got ${before.toFixed(2)}:1`)
  })

  check(`${t.name}: the mark clears 4.5:1 on the bar surface`, () => {
    assert.ok(A.contrastRatio(mark, surface) >= 4.5, `got ${A.contrastRatio(mark, surface).toFixed(2)}:1`)
  })

  check(`${t.name}: the mark is the walk's first clearing step`, () => {
    assert.equal(hex(mark), hex(firstStep(accent, ink, surface).colour))
  })
}

// ---- a clear bar over a pale wallpaper ------------------------------------
// The shell samples the wallpaper and hands the slot one of the theme's two
// ends; the facade cannot name that surface, so the mark keeps the ink, at the
// ink's own ratio which the shell chose for that wallpaper.

check("clear bar: the mark is the bar ink, whatever the accent", () => {
  const ink = rgba("#1e1e2e") // what the shell hands a dark theme over a pale strip
  const mark = A.derive(rgba("#89b4fa"), ink, { r: 0, g: 0, b: 0, a: 0 })
  assert.equal(hex(mark), hex(ink))
})

// ---- the glassy bar is the blind spot --------------------------------------
// A glassy bar keeps transparent=false (plugins/bar/Bar.qml:841 sets the
// requested transparency only for background "none"; 845 sets glassy instead),
// so the surface expression hands over the theme's bar fill and the derivation
// returns the accent unchanged. The surface a glassy bar really paints is that
// fill at min(alpha, 0.35) over the wallpaper, which the plugin cannot see.

check("glassy bar: an opaque theme fill leaves the accent unchanged (blind spot)", () => {
  const accent = rgba("#89b4fa")
  const themeFill = rgba("#1e1e2e")
  assert.equal(hex(A.derive(accent, rgba("#cdd6f4"), themeFill)), "#89b4fa")
  assert.ok(A.contrastRatio(accent, themeFill) >= 4.5, "legible on the fill it is told about")
  const glassOverPale = {
    r: 0.35 * themeFill.r + 0.65 * 1,
    g: 0.35 * themeFill.g + 0.65 * 1,
    b: 0.35 * themeFill.b + 0.65 * 1,
    a: 1
  }
  assert.ok(A.contrastRatio(accent, glassOverPale) < 4.5, "and wrong over a pale wallpaper")
})

check("achromatic accent still walks (grey theme accent)", () => {
  const mark = A.derive(rgba("#6e6e6e"), rgba("#111111"), { r: 1, g: 1, b: 1, a: 1 })
  assert.ok(A.contrastRatio(mark, { r: 1, g: 1, b: 1, a: 1 }) >= 4.5)
})

console.log(`\n${passed} passed, ${failed} failed`)
process.exit(failed === 0 ? 0 : 1)
