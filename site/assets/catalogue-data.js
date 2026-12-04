// The community catalogue's data, without any page code, so it can be tested with `node --test`.
//
// Everything here reads data the community writes (game descriptions, recipe names, report
// notes). Pages must only ever put it on screen as text (textContent), never as HTML, and only
// follow links this module has checked.

/** Where distiller-recipes publishes the catalogue (GitHub Pages). */
export const CATALOGUE_BASE = "https://nullfx.github.io/distiller-recipes/";
/** The recipes repository, for "view the recipe file" links. */
export const RECIPES_REPOSITORY = "https://github.com/nullfx/distiller-recipes";

/** Catalogue slugs and recipe ids, as the recipes repository's schemas define them. */
export const SLUG = /^[a-z0-9][a-z0-9-]{1,63}$/;

/** Minimum scores the games list can filter by. */
export const SCORE_STEPS = [90, 75, 50];

const GRAPHICS = { d3dmetal: "D3DMetal", dxmt: "DXMT", dxvk: "DXVK", wined3d: "WineD3D" };
const GENRE_NAMES = { mmo: "MMO", rpg: "RPG" };
const WINE_FAMILIES = { winehq: "WineHQ", gptk: "Game Porting Toolkit", any: "Any Wine" };

/**
 * A summary's score (0–100, the average of its reports' scores, from the recipes repository's
 * scripts/scoring.py) and stars, for display: `{ score, stars, label, level }`. `score` is -1
 * without reports. Older catalogues (medal tiers) read as not rated.
 */
export function scoreInfo(summary) {
  const rating = summary?.rating;
  if (typeof rating !== "number" || !(summary?.reports > 0)) {
    return { score: -1, stars: null, label: "Not rated", level: "none" };
  }
  const score = Math.round(rating);
  const stars = typeof summary.stars === "number" ? summary.stars : null;
  const label = `${score}` + (stars === null ? "" : ` · ${stars.toFixed(1)}★`);
  return { score, stars, label, level: rating >= 75 ? "high" : rating >= 50 ? "mid" : "low" };
}

/** A report's own score and stars ("97 · ★★★★★"), and whether it was measured. */
export function reportScore(report) {
  const stars = Number.isInteger(report?.stars) ? Math.min(Math.max(report.stars, 0), 5) : 0;
  const score = typeof report?.score === "number" ? Math.round(report.score) : null;
  return {
    label: (score === null ? "" : `${score} · `) + "★".repeat(stars) + "☆".repeat(5 - stars),
    fps: typeof report?.measured?.fps_avg === "number" ? Math.round(report.measured.fps_avg) : null,
    crashed: report?.crashed === true,
  };
}

export function graphicsName(id) {
  return GRAPHICS[id] ?? String(id ?? "");
}

export function genreName(genre) {
  const text = String(genre ?? "");
  return GENRE_NAMES[text] ?? text.charAt(0).toUpperCase() + text.slice(1);
}

export function wineFamilyName(family) {
  // Families not listed here (such as a commercial Wine fork's source builds) are shown as-is.
  return WINE_FAMILIES[family] ?? String(family ?? "");
}

/**
 * A readable Mac description from a report's hardware key, such as
 * "M3-Pro-18gpu-36gb-macos27" → "M3 Pro · 18-core GPU · 36 GB · macOS 27".
 */
export function describeHardwareKey(key) {
  const match = /^(M\d+)-([A-Za-z]+)-(\d+)gpu-(\d+)gb-macos(\d+)$/.exec(String(key ?? ""));
  if (!match) return String(key ?? "");
  const [, family, tier, gpu, memory, macos] = match;
  const chip = tier === "Base" ? family : `${family} ${tier}`;
  return `${chip} · ${gpu}-core GPU · ${memory} GB · macOS ${macos}`;
}

/** The chip family of a hardware key ("M3"), for grouping. */
export function chipFamily(key) {
  return /^(M\d+)-/.exec(String(key ?? ""))?.[1] ?? null;
}

/** An https URL as a string, or null for anything else (javascript:, data:, http:, junk). */
export function safeHttpsURL(text) {
  try {
    const url = new URL(String(text));
    return url.protocol === "https:" ? url.href : null;
  } catch {
    return null;
  }
}

/** The published location of a catalogue picture ("media/…"), or null for anything else. */
export function mediaURL(path) {
  const text = String(path ?? "");
  if (!text.startsWith("media/") || text.split("/").some((part) => part === ".." || part === "")) return null;
  return CATALOGUE_BASE + text;
}

/** The detail file of a game ("games/<slug>.json"). */
export function detailURL(game) {
  return SLUG.test(game?.slug ?? "") ? `${CATALOGUE_BASE}games/${game.slug}.json` : null;
}

/** The recipe file in the repository, for "view the recipe" links. */
export function recipeSourceURL(path) {
  const text = String(path ?? "");
  if (!/^recipes\/[a-z0-9][a-z0-9-]{1,63}\/[a-z0-9][a-z0-9-]{1,63}\.yaml$/.test(text)) return null;
  return `${RECIPES_REPOSITORY}/blob/main/${text}`;
}

/** The recipe file's raw text on GitHub (served with CORS), for showing it on the page. */
export function recipeRawURL(path) {
  const text = String(path ?? "");
  if (!/^recipes\/[a-z0-9][a-z0-9-]{1,63}\/[a-z0-9][a-z0-9-]{1,63}\.yaml$/.test(text)) return null;
  return `https://raw.githubusercontent.com/nullfx/distiller-recipes/main/${text}`;
}

/**
 * Splits YAML into lines of highlighted tokens for display: `{ type, text }`, where type is
 * "key", "string", "number", "literal" (true, false, null), "comment", "punct" or "plain".
 * Joining every token's text gives back each line exactly. Only for display: it never
 * interprets the YAML, and pages put each token on screen as text.
 */
export function highlightYAML(source) {
  const lines = String(source ?? "").replace(/\r\n?/g, "\n").split("\n");
  let blockIndent = null; // inside a block scalar (`key: |`), lines indented deeper than its key are text
  return lines.map((line) => {
    const indent = /^\s*/.exec(line)[0].length;
    if (blockIndent !== null) {
      if (line.trim() === "" || indent > blockIndent) {
        return [{ type: "plain", text: line.slice(0, indent) }, { type: "string", text: line.slice(indent) }].filter((token) => token.text);
      }
      blockIndent = null;
    }
    const tokens = highlightLine(line);
    const last = tokens.filter((token) => token.text.trim()).pop();
    if (last && last.type === "punct" && /^[|>][-+0-9]*$/.test(last.text.trim())) blockIndent = indent;
    return tokens;
  });
}

const LITERAL = /^(?:true|false|null|yes|no|on|off|~)$/i;
const NUMBER = /^[-+]?(?:\d[\d_]*(?:\.\d*)?|\.\d+)(?:[eE][-+]?\d+)?$/;

function highlightLine(line) {
  const tokens = [];
  const push = (type, text) => {
    if (!text) return;
    const last = tokens[tokens.length - 1];
    if (last && last.type === type) last.text += text;
    else tokens.push({ type, text });
  };
  let rest = line;
  const indent = /^\s*/.exec(rest)[0];
  push("plain", indent);
  rest = rest.slice(indent.length);
  if (rest.startsWith("#")) { push("comment", rest); return tokens; }
  // Sequence dashes ("- ", "- - ").
  let dash;
  while ((dash = /^-(?:\s+|$)/.exec(rest))) { push("punct", "-"); push("plain", dash[0].slice(1)); rest = rest.slice(dash[0].length); }
  // A block mapping key: `key:` followed by a space or the end of the line.
  const key = /^((?:"[^"]*"|'[^']*'|[^\s#:{}\[\],"'][^#:{}\[\],]*?))(\s*)(:)(?=\s|$)/.exec(rest);
  if (key) {
    push("key", key[1]); push("plain", key[2]); push("punct", ":");
    rest = rest.slice(key[0].length);
  }
  scanValue(rest, push);
  return tokens;
}

// A value: plain scalars, quoted strings, flow collections ({ a: 1, b: [x] }) and comments.
function scanValue(text, push) {
  let i = 0;
  while (i < text.length) {
    const rest = text.slice(i);
    const space = /^\s+/.exec(rest);
    if (space) {
      // A comment needs a space before it.
      if (rest.slice(space[0].length).startsWith("#")) { push("plain", space[0]); push("comment", rest.slice(space[0].length)); return; }
      push("plain", space[0]); i += space[0].length; continue;
    }
    if (i === 0 && rest.startsWith("#")) { push("comment", rest); return; }
    if (rest[0] === '"' || rest[0] === "'") {
      const quote = rest[0];
      let end = 1;
      while (end < rest.length) {
        if (quote === '"' && rest[end] === "\\") { end += 2; continue; }
        if (rest[end] === quote) {
          if (quote === "'" && rest[end + 1] === "'") { end += 2; continue; }
          end += 1; break;
        }
        end += 1;
      }
      push("string", rest.slice(0, end)); i += end; continue;
    }
    if (/^[{}\[\],]/.test(rest)) { push("punct", rest[0]); i += 1; continue; }
    if (rest[0] === "|" || rest[0] === ">") { push("punct", rest); return; }
    // A word up to the next delimiter; inside flow collections `word:` is a key.
    const word = /^[^\s,{}\[\]]+/.exec(rest)[0];
    const flowKey = /^([^:]+)(:)$/.exec(word);
    if (flowKey) { push("key", flowKey[1]); push("punct", ":"); i += word.length; continue; }
    // Take the rest of a plain scalar up to a comment, a comma or a bracket.
    const scalar = /^[^,{}\[\]#]*?(?=\s+#|[,{}\[\]]|$)/.exec(rest)[0] || word;
    const trimmed = scalar.trimEnd();
    push(LITERAL.test(trimmed) ? "literal" : NUMBER.test(trimmed) ? "number" : "string", trimmed);
    push("plain", scalar.slice(trimmed.length));
    i += scalar.length;
  }
}

/** distiller://install?game=…&recipe=… (see DistillerLink.swift), or null for bad slugs. */
/** The game's official installer: its link and page, or (published as download_page, which
 *  older versions of Distiller don't read) only its download page. */
export function officialInstaller(game) {
  if (game?.installer) return game.installer;
  if (game?.download_page) return { page: game.download_page, updates: game.download_page_updates === true };
  return null;
}

export function installLink(game, recipe) {
  if (!SLUG.test(game ?? "") || !SLUG.test(recipe ?? "")) return null;
  return `distiller://install?game=${game}&recipe=${recipe}`;
}

/** distiller://game/<slug>, or null for a bad slug. */
export function openLink(game) {
  return SLUG.test(game ?? "") ? `distiller://game/${game}` : null;
}

/** The best-scoring recipe first; unrated recipes last. */
export function rankRecipes(recipes) {
  return [...(recipes ?? [])].sort((a, b) => {
    const score = scoreInfo(b.summary).score - scoreInfo(a.summary).score;
    if (score !== 0) return score;
    return (b.summary?.reports ?? 0) - (a.summary?.reports ?? 0);
  });
}

/** The cover picture of a game: its best recipe's first screenshot. */
export function coverPath(game) {
  for (const recipe of rankRecipes(game?.recipes)) {
    if (recipe.screenshots?.length) return recipe.screenshots[0];
  }
  return null;
}

/** Every value of a field across the catalogue, for filter menus. */
export function facets(games) {
  const genres = new Set();
  const graphics = new Set();
  for (const game of games ?? []) {
    for (const genre of game.genres ?? []) genres.add(genre);
    for (const layer of game.graphics ?? []) graphics.add(layer);
  }
  return { genres: [...genres].sort(), graphics: [...graphics].sort() };
}

/**
 * Games matching the filters: `query` (title, publisher, developer, description),
 * `genre`, `graphics` (a layer any recipe uses) and `minScore` (0–100).
 */
export function filterGames(games, { query = "", genre = "", graphics = "", minScore = "" } = {}) {
  const words = String(query).toLowerCase().split(/\s+/).filter(Boolean);
  const minimum = minScore === "" || minScore === null ? -Infinity : Number(minScore);
  return (games ?? []).filter((game) => {
    const text = [game.title, game.publisher, game.developer, game.description].join(" ").toLowerCase();
    if (!words.every((word) => text.includes(word))) return false;
    if (genre && !(game.genres ?? []).includes(genre)) return false;
    if (graphics && !(game.graphics ?? []).includes(graphics)) return false;
    if (scoreInfo(game.summary).score < minimum) return false;
    return true;
  });
}

/** Sorts a copy: "title", "rating" (best first) or "updated" (newest report first). */
export function sortGames(games, by = "title") {
  const byTitle = (a, b) => String(a.title).localeCompare(String(b.title), undefined, { sensitivity: "base" });
  const copy = [...(games ?? [])];
  if (by === "rating") {
    return copy.sort((a, b) => scoreInfo(b.summary).score - scoreInfo(a.summary).score || byTitle(a, b));
  }
  if (by === "updated") {
    return copy.sort((a, b) => String(b.updated ?? "").localeCompare(String(a.updated ?? "")) || byTitle(a, b));
  }
  return copy.sort(byTitle);
}

/** A short, readable summary of what a recipe does, for its details list. */
export function describeRecipe(recipe) {
  const lines = [];
  const stack = recipe?.stack ?? {};
  if (stack.runner) {
    const version = stack.runner.min_version ? ` ${stack.runner.min_version} or later` : "";
    lines.push(["Wine", `${wineFamilyName(stack.runner.family)}${version}`]);
  }
  if (stack.graphics) lines.push(["Graphics", graphicsName(stack.graphics)]);
  if (stack.sync) lines.push(["Sync", String(stack.sync)]);
  const prefix = recipe?.prefix ?? {};
  if (prefix.windows) lines.push(["Windows version", String(prefix.windows).replace(/^win/, "Windows ")]);
  if (prefix.winetricks?.length) lines.push(["Winetricks", prefix.winetricks.join(", ")]);
  if (prefix.dll_overrides && Object.keys(prefix.dll_overrides).length) {
    lines.push(["DLL overrides", Object.entries(prefix.dll_overrides).map(([dll, mode]) => `${dll}=${mode}`).join(", ")]);
  }
  if (recipe?.env && Object.keys(recipe.env).length) {
    lines.push(["Environment", Object.entries(recipe.env).map(([key, value]) => `${key}=${value}`).join(", ")]);
  }
  if (recipe?.launch?.exe) lines.push(["Launches", String(recipe.launch.exe)]);
  if (recipe?.launch?.args?.length) lines.push(["Arguments", recipe.launch.args.join(" ")]);
  if (recipe?.overlays?.length) lines.push(["Hardware overlays", `${recipe.overlays.length} (settings that apply on particular Macs)`]);
  return lines;
}
