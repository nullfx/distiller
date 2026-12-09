// Run with: node --test site/tests/
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  CATALOGUE_BASE, chipFamily, coverPath, describeHardwareKey, describeRecipe, facets, filterGames,
  highlightYAML, installLink, mediaURL, officialInstaller, openLink, rankRecipes, recipeRawURL, recipeSourceURL, safeHttpsURL, sortGames, scoreInfo, reportScore,
  isConfigurationOf, recipeHeading, targetSummary, galleryPictures, MAX_GALLERY_PICTURES, stackLabel, extraName,
} from "../assets/catalogue-data.js";

const games = [
  {
    slug: "guild-wars-2", title: "Guild Wars 2", publisher: "ArenaNet", genres: ["mmo", "rpg"],
    graphics: ["dxvk"], summary: { rating: 82, ranked: 81.6, stars: 4, reports: 1 }, updated: "2026-11-07",
    recipes: [
      { id: "dxvk", summary: { rating: 82, stars: 4, reports: 1 }, screenshots: ["media/guild-wars-2/dxvk/1.jpg"] },
      { id: "wined3d", summary: { rating: null, reports: 0 } },
    ],
  },
  { slug: "another-game", title: "another Game", genres: ["puzzle"], graphics: ["d3dmetal"], summary: { rating: 95, ranked: 61.3, stars: 4.7, reports: 3 }, updated: "2026-10-01", recipes: [] },
  { slug: "old-game", title: "Zebra Quest", description: "A quest with zebras.", genres: ["rpg"], graphics: ["wined3d"], summary: { rating: null, reports: 0 }, recipes: [] },
];

test("links to Distiller only for the game's configuration IDs", () => {
  assert.equal(installLink("guild-wars-2", "guild-wars-2-0123abcd"), "distiller://install?game=guild-wars-2&recipe=guild-wars-2-0123abcd");
  assert.equal(installLink("guild-wars-2", "guild-wars-2-0123abcd-2"), "distiller://install?game=guild-wars-2&recipe=guild-wars-2-0123abcd-2");
  assert.equal(installLink("guild-wars-2", "dxvk"), null, "not a configuration ID");
  assert.equal(installLink("guild-wars-2", "guild-wars-0123abcd"), null, "another game's");
  assert.equal(installLink("guild-wars-2", "guild-wars-2-0123abcd-1"), null);
  assert.equal(installLink("Guild Wars", "guild-wars-2-0123abcd"), null);
  assert.equal(installLink("guild-wars-2", "x&game=evil"), null);
  assert.equal(isConfigurationOf("guild-wars-2", "guild-wars-2-0123abcd4567"), true);
  assert.equal(openLink("guild-wars-2"), "distiller://game/guild-wars-2");
  assert.equal(openLink("../x"), null);
});

test("only https links and catalogue pictures are followed", () => {
  assert.equal(safeHttpsURL("https://www.guildwars2.com/"), "https://www.guildwars2.com/");
  assert.equal(safeHttpsURL("javascript:alert(1)"), null);
  assert.equal(safeHttpsURL("http://example.com"), null);
  assert.equal(safeHttpsURL("data:text/html,hi"), null);
  assert.equal(mediaURL("media/guild-wars-2/icon.png"), CATALOGUE_BASE + "media/guild-wars-2/icon.png");
  assert.equal(mediaURL("media/../index.json"), null);
  assert.equal(mediaURL("https://evil.example/x.png"), null);
  assert.equal(mediaURL(undefined), null);
  assert.equal(recipeSourceURL("recipes/guild-wars-2/dxvk.yaml"), "https://github.com/nullfx/distiller-recipes/blob/main/recipes/guild-wars-2/dxvk.yaml");
  assert.equal(recipeSourceURL("scripts/build_index.py"), null);
});

test("describes Macs from report hardware keys", () => {
  assert.equal(describeHardwareKey("M3-Pro-18gpu-36gb-macos27"), "M3 Pro · 18-core GPU · 36 GB · macOS 27");
  assert.equal(describeHardwareKey("M1-Base-8gpu-8gb-macos26"), "M1 · 8-core GPU · 8 GB · macOS 26");
  assert.equal(describeHardwareKey("something-else"), "something-else");
  assert.equal(chipFamily("M4-Max-40gpu-64gb-macos27"), "M4");
});

test("filters by text, genre, graphics layer and rating", () => {
  const titles = (list) => list.map((game) => game.title);
  assert.deepEqual(titles(filterGames(games, { query: "guild" })), ["Guild Wars 2"]);
  assert.deepEqual(titles(filterGames(games, { query: "zebras" })), ["Zebra Quest"], "descriptions are searched");
  assert.deepEqual(titles(filterGames(games, { query: "arena guild" })), ["Guild Wars 2"], "every word must match");
  assert.deepEqual(titles(filterGames(games, { genre: "rpg" })), ["Guild Wars 2", "Zebra Quest"]);
  assert.deepEqual(titles(filterGames(games, { graphics: "d3dmetal" })), ["another Game"]);
  assert.deepEqual(titles(filterGames(games, { minScore: "75" })), ["Guild Wars 2", "another Game"]);
  assert.deepEqual(titles(filterGames(games, { minScore: 90 })), ["another Game"]);
  assert.deepEqual(facets(games), { genres: ["mmo", "puzzle", "rpg"], graphics: ["d3dmetal", "dxvk", "wined3d"] });
});

test("sorts by title, rating and newest report", () => {
  const titles = (list) => list.map((game) => game.title);
  assert.deepEqual(titles(sortGames(games, "title")), ["another Game", "Guild Wars 2", "Zebra Quest"]);
  assert.deepEqual(titles(sortGames(games, "rating")), ["Guild Wars 2", "another Game", "Zebra Quest"]); // by the ranking number
  assert.deepEqual(titles(sortGames(games, "updated")), ["Guild Wars 2", "another Game", "Zebra Quest"]);
});

test("ranks recipes and picks a cover", () => {
  assert.deepEqual(rankRecipes(games[0].recipes).map((recipe) => recipe.id), ["dxvk", "wined3d"]);
  assert.equal(coverPath(games[0]), "media/guild-wars-2/dxvk/1.jpg");
  assert.equal(coverPath(games[1]), null);
  assert.equal(scoreInfo({ rating: 87.4, stars: 4.25, reports: 2 }).label, "87 · 4.3★");
  assert.equal(scoreInfo({ rating: 87.4, reports: 2 }).level, "high");
  assert.equal(scoreInfo({ rating: 40, reports: 1 }).level, "low");
  assert.equal(scoreInfo(null).label, "Not rated");
  assert.equal(scoreInfo({ tier: "gold", score: 3, reports: 2 }).label, "Not rated", "An older catalogue's medals aren't read as a score");
  assert.deepEqual(reportScore({ score: 97, stars: 5, measured: { fps_avg: 58.4 } }), { label: "97 · ★★★★★", fps: 58, crashed: false });
  assert.deepEqual(reportScore({ stars: 2, crashed: true }), { label: "★★☆☆☆", fps: null, crashed: true });
});

test("summarises a recipe", () => {
  const lines = Object.fromEntries(describeRecipe({
    stack: { runner: { family: "winehq", min_version: "11.0" }, graphics: "dxvk", sync: "msync" },
    prefix: { windows: "win11", winetricks: ["corefonts"] },
    env: { DXVK_ASYNC: "1" },
    launch: { exe: "C:\\Program Files\\Guild Wars 2\\Gw2-64.exe", args: ["-mapLoadinfo"] },
  }));
  assert.equal(lines.Wine, "WineHQ 11.0 or later");
  assert.equal(lines.Graphics, "DXVK");
  assert.equal(lines["Windows version"], "Windows 11");
  assert.equal(lines.Environment, "DXVK_ASYNC=1");
  assert.equal(lines.Arguments, "-mapLoadinfo");
});

test("recipe files are fetched only from the recipes folder", () => {
  assert.equal(recipeRawURL("recipes/guild-wars-2/dxvk.yaml"), "https://raw.githubusercontent.com/nullfx/distiller-recipes/main/recipes/guild-wars-2/dxvk.yaml");
  assert.equal(recipeRawURL("recipes/../scripts/x.yaml"), null);
  assert.equal(recipeRawURL("https://evil.example/x.yaml"), null);
});

test("highlights YAML without changing it", () => {
  const source = [
    "# A comment",
    "schema: 1",
    "id: dxvk",
    "game:",
    "  title: Guild Wars 2  # trailing comment",
    "  installer: { url: \"https://cdn.example.com/Setup.exe\" }",
    "prefix:",
    "  winetricks: [corefonts, vcrun2022]",
    "  retina: true",
    "install:",
    "  - download: { url: https://cdn.example.com/a.exe, sha256: \"ab\", to: cache/a.exe }",
    "launch:",
    "  exe: 'C:\\Program Files\\Game\\Game.exe'",
    "  args: [\"-a\", '-b']",
    "notes: |",
    "  Text with: a colon and # not a comment",
    "",
    "  - <script>alert(1)</script>",
  ].join("\n");
  const lines = highlightYAML(source);
  assert.equal(lines.map((tokens) => tokens.map((token) => token.text).join("")).join("\n"), source, "round trip");
  const types = (n) => lines[n].filter((token) => token.text.trim()).map((token) => `${token.type}:${token.text.trim()}`);
  assert.deepEqual(types(0), ["comment:# A comment"]);
  assert.deepEqual(types(1), ["key:schema", "punct::", "number:1"]);
  assert.deepEqual(types(4), ["key:title", "punct::", "string:Guild Wars 2", "comment:# trailing comment"]);
  assert.deepEqual(types(5), ["key:installer", "punct::", "punct:{", "key:url", "punct::", "string:\"https://cdn.example.com/Setup.exe\"", "punct:}"]);
  assert.deepEqual(types(7), ["key:winetricks", "punct::", "punct:[", "string:corefonts", "punct:,", "string:vcrun2022", "punct:]"]);
  assert.deepEqual(types(8), ["key:retina", "punct::", "literal:true"]);
  assert.equal(types(10)[0], "punct:-");
  assert.deepEqual(types(12), ["key:exe", "punct::", "string:'C:\\Program Files\\Game\\Game.exe'"]);
  assert.deepEqual(types(14), ["key:notes", "punct::", "punct:|"]);
  assert.deepEqual(types(15), ["string:Text with: a colon and # not a comment"], "a block scalar's lines are text");
  assert.ok(types(17).join(" ").includes("<script>"), "markup stays text for the page to show as text");
});

test("officialInstaller reads a link or, published separately, only a download page", () => {
  const direct = { url: "https://cdn.example.com/Setup.exe", page: "https://www.example.com/download" };
  assert.deepEqual(officialInstaller({ installer: direct }), direct);
  assert.deepEqual(officialInstaller({ download_page: "https://www.example.com/download", download_page_updates: true }),
    { page: "https://www.example.com/download", updates: true });
  assert.equal(officialInstaller({}), null);
});

test("recipes rank by the ranking number and read as their stack", () => {
  const recipes = [
    { id: "g-00000001", summary: { rating: 100, ranked: 62.5, reports: 1 } },
    { id: "g-00000002", summary: { rating: 85, ranked: 84.8, reports: 200 } },
    { id: "g-00000003", summary: { rating: null, reports: 0 } },
  ];
  assert.deepEqual(rankRecipes(recipes).map((r) => r.id), ["g-00000002", "g-00000001", "g-00000003"]);
  const recipe = { runner_family: "winehq", runner_source: "wine-staging", runner_version: "11.21", graphics: "dxvk", graphics_version: "1.10.3", variant: 2, name: "High settings" };
  assert.equal(recipeHeading(recipe, "Guild Wars 2"), "wine-staging 11.21 + DXVK 1.10.3 · variant 2 · High settings");
  assert.equal(recipeHeading({ runner_family: "crossover", graphics: "d3dmetal", variant: 1, name: "Guild Wars 2" }, "Guild Wars 2"), "crossover + D3DMetal");
  // A game its launcher installs names the launcher it runs in.
  const staged = { runner_family: "sikarugir", graphics: "dxvk", stages: [{ uses: "steam/steam-3f9a1c07", with: { id: "1086940" } }] };
  assert.equal(recipeHeading(staged, "Baldur's Gate 3"), "Steam · sikarugir + DXVK");
  assert.equal(recipeHeading({ ...staged, stages: [{ uses: "example-launcher/example-launcher-bb1f37ed" }] }, "X").split(" · ")[0], "Example Launcher");
  assert.equal(targetSummary({ max_memory_gb: 8 }), "Macs with 8 GB of memory or less");
  assert.equal(targetSummary({ min_memory_gb: 32, chip_tier: ["Max", "Ultra"] }), "Macs with 32 GB of memory or more, Max or Ultra chips");
  assert.equal(targetSummary(null), null);
  const lines = describeRecipe({ stack: { runner: { family: "sikarugir", source: "sikarugir", version: "10.0_8" }, graphics: "d3dmetal", graphics_version: "4.0b3" }, target: { max_memory_gb: 8 } });
  assert.deepEqual(lines.slice(0, 3), [["Wine", "sikarugir 10.0_8 (sikarugir)"], ["Graphics", "D3DMetal 4.0b3"], ["Built for", "Macs with 8 GB of memory or less"]]);
});

test("a game's gallery shows every recipe's cover first and stops at nine", () => {
  const recipe = (id, count) => ({ id, screenshots: Array.from({ length: count }, (_, n) => `media/g/${id}/${n + 1}.jpg`) });
  const pictures = galleryPictures([recipe("a", 3), { id: "b" }, recipe("c", 2)]);
  assert.deepEqual(pictures.map((p) => p.path), ["media/g/a/1.jpg", "media/g/c/1.jpg", "media/g/a/2.jpg", "media/g/c/2.jpg", "media/g/a/3.jpg"]);
  assert.deepEqual(pictures.map((p) => p.recipe.id), ["a", "c", "a", "c", "a"]);
  const many = galleryPictures(Array.from({ length: 10 }, (_, n) => recipe(`r${n + 1}`, 3)));
  assert.equal(many.length, MAX_GALLERY_PICTURES);
  assert.deepEqual(many.map((p) => p.path), Array.from({ length: 9 }, (_, n) => `media/g/r${n + 1}/1.jpg`));
  assert.deepEqual(galleryPictures([]), []);
  assert.deepEqual(galleryPictures(undefined), []);
});

test("a recipe's Direct3D wrapper and Vulkan driver are part of its stack", () => {
  assert.equal(stackLabel({ runner_family: "crossover", graphics: "dxmt", wrapper: "dgvoodoo2", wrapper_version: "2.87.6" }).endsWith(" + dgVoodoo2 2.87.6"), true);
  assert.equal(stackLabel({ runner_family: "winehq", graphics: "dxvk", vulkan_driver: "moltenvk", vulkan_driver_version: "1.4.2" }), "winehq + DXVK + MoltenVK 1.4.2",
    "DXVK's own name says MoltenVK; the chosen driver is named once");
  assert.equal(stackLabel({ runner_family: "winehq", graphics: "dxvk" }).split(" + ").length, 2, "nothing added without them");
  assert.equal(extraName("some-wrapper", "1.0"), "some-wrapper 1.0", "others by their tag");
  const lines = Object.fromEntries(describeRecipe({ stack: { runner: { family: "crossover" }, graphics: "dxmt", wrapper: "dgvoodoo2", vulkan_driver: "moltenvk", vulkan_driver_version: "1.4.2" } }));
  assert.equal(lines["Older Direct3D"], "dgVoodoo2");
  assert.equal(lines["Vulkan driver"], "MoltenVK 1.4.2");
});
