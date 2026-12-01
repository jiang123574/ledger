#!/usr/bin/env node
// Generate Tailwind v4 @theme CSS from the DTCG token source.
// Source: design/tokens/ledger.tokens.json (single source of truth)
// Output: app/assets/stylesheets/tailwind/_generated.css (generated, do not edit)
// Only Node built-ins are used so CI (Node 20) can run it without npm install.

import { mkdirSync, readFileSync, writeFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { fileURLToPath } from "node:url"

const __dirname = dirname(fileURLToPath(import.meta.url))
const ROOT = join(__dirname, "..")
const SOURCE = join(ROOT, "design/tokens/ledger.tokens.json")
const OUTPUT = join(ROOT, "app/assets/stylesheets/tailwind/_generated.css")

const lines = []
const keyframes = []

// Walk the DTCG tree. Any node with $value emits `--<path>: <value>;`,
// where <path> is the join of all ancestor names with "-".
// A node may hold both $value (for itself) and child tokens
// (e.g. color.surface has $value plus .hover / .inset children).
function emit(node, path) {
  for (const [name, value] of Object.entries(node)) {
    if (name.startsWith("$")) continue
    if (value === null || typeof value !== "object") continue

    const nextPath = [...path, name]

    if (Object.hasOwn(value, "$value")) {
      lines.push(`  --${nextPath.join("-")}: ${value.$value};`)
    }

    emit(value, nextPath)
  }
}

const tokens = JSON.parse(readFileSync(SOURCE, "utf8"))

for (const [name, group] of Object.entries(tokens)) {
  if (name.startsWith("$")) continue
  emit({ [name]: group }, [])
}

// keyframes live under a reserved top-level group so they survive generation.
if (tokens.keyframes && typeof tokens.keyframes === "object") {
  for (const [frameName, stops] of Object.entries(tokens.keyframes)) {
    if (frameName.startsWith("$")) continue
    const body = Object.entries(stops)
      .filter(([at]) => !at.startsWith("$"))
      .map(([at, decl]) => `      ${at} { ${decl} }`)
      .join("\n")
    keyframes.push(`  @keyframes ${frameName} {\n${body}\n  }`)
  }
}

const block = [
  "@theme {",
  ...lines,
  ...(keyframes.length ? ["", ...keyframes] : []),
  "}",
  "",
].join("\n")

mkdirSync(dirname(OUTPUT), { recursive: true })
writeFileSync(OUTPUT, block)
console.log(`tokens: generated ${lines.length} CSS variables -> ${OUTPUT}`)
