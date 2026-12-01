# Ledger Design Tokens

This is the single source of truth for design tokens. Tailwind reads from here via a generated CSS file; any external tooling (Figma Tokens Studio, AI design tools) should read the same JSON.

## Files

- `design/tokens/ledger.tokens.json` — every token, hand-edited (W3C DTCG format).
- `bin/tokens.mjs` — plain Node script, no dependencies. Compiles the JSON into Tailwind v4 CSS.
- `app/assets/stylesheets/tailwind/_generated.css` — build output. Generated, do not edit by hand.

## Workflow

```bash
# Edit a token
$EDITOR design/tokens/ledger.tokens.json

# Regenerate the CSS
npm run tokens:build

# Commit both files together
git add design/tokens/ledger.tokens.json app/assets/stylesheets/tailwind/_generated.css
```

`tailwind.css` imports `_generated.css` in place of a hand-written `@theme` block. Tailwind's own build (`bin/build-css`) then produces `application.css`. CI runs both steps.

## Versioning

The root `$version` follows semver, scoped to the token contract:

- **Major** (`X.0.0`): breaking — token removed or renamed, value type changed, dark variant removed, semantic meaning changed.
- **Minor** (`1.X.0`): additive — new tokens, new groups.
- **Patch** (`1.0.X`): cosmetic value tweaks that consumers need not know about.

Bump it when you commit a token change.

## Schema

W3C DTCG format: `$value`, `$type`, `$description`. Tokens may nest — a node with `$value` emits a CSS variable for its full path, and may also hold child tokens.

```jsonc
{
  "color": {
    "gray": { "500": { "$value": "#737373", "$type": "color" } },
    "surface": {
      "$value": "#f6f7f9",
      "$type": "color",
      "hover": { "$value": "#f1f2f4", "$type": "color" }
    }
  }
}
```

A path like `color.gray.500` becomes `--color-gray-500`; `color.surface.hover` becomes `--color-surface-hover`.

The reserved top-level `keyframes` group holds `@keyframes` definitions (e.g. `stroke-fill`), emitted into the generated `@theme` block.

## Runtime color override

`--color-income` / `--color-expense` are injected at runtime by `color_theme_controller.js` via `document.documentElement.style.setProperty`. The `@theme` values use `var(--color-income, #ef4444)` so Tailwind utilities resolve to the injected value, while `:root` in `tailwind.css` keeps a static fallback for no-JS rendering. Do not move that fallback into the token JSON — they are intentionally two different values.

## Adding a token

1. Pick the right top-level group (or add one).
2. Add `$value` and `$type`.
3. Run `npm run tokens:build`.
4. Review the diff in `_generated.css`.
5. Commit source + generated file together, bump `$version`.
