#!/usr/bin/env node
"use strict";

// Living Universe "Sandbox" options for a NEW world, set before the first start.
//
// The LU Monitor's Sandbox tab changes these through the server's config manager. This helper uses the
// very same code, from the release's own tree, so the options, ranges and files are the release's:
//
//   node evejs-linux-lu-sandbox.js list  --repo <LU folder or unpacked LU release>     -> JSON on stdout
//   node evejs-linux-lu-sandbox.js apply --repo <LU folder> --choices <file.json>      -> JSON on stdout
//
// `list` writes nothing (loading the config manager is read-only). `apply` takes {"<id>": value, ...}, validates every
// value first (nothing is written when any is refused), then saves through config.saveConfig / saveLocalProfile.
// Run it with the Node the install uses. It needs no node_modules.

const fs = require("node:fs");
const path = require("node:path");

// The four owner multipliers of the Sandbox tab. They live in server.js (PLAYER_SETTINGS), which cannot be required
// without starting the server, so the presets and ranges below mirror it (docs/SANDBOX-SETTINGS.md). The config
// schema still validates every value on save, so a drift can only make this list stale, never write a bad value.
const CORE = [
  { id: "skillTrainingSpeed", label: "Skill training speed", unit: "x", choices: [1, 2, 5, 10, 25, 50, 100],
    range: { minimum: 0.01, maximum: 1000, integer: false },
    note: "How fast every character trains skills." },
  { id: "industryJobSpeedMultiplier", label: "Industry and science job speed", unit: "x", choices: [0.5, 1, 2, 5, 10],
    range: { minimum: 0.1, maximum: 100, integer: false },
    note: "Manufacturing, research, copying, invention and reactions. 2 = half the time." },
  { id: "sandboxRatLootChanceMultiplier", label: "Rat loot chance", unit: "x", choices: [0.5, 1, 2, 3, 5],
    range: { minimum: 0.5, maximum: 5, integer: false },
    note: "Chance that a rat wreck (belt, site, mission) drops loot, capped at 100%." },
  { id: "newCharacterStartingIsk", label: "New-player starting ISK", unit: "ISK", choices: [100000, 2000000, 10000000, 100000000],
    range: { minimum: 0, maximum: 1e12, integer: false },
    note: "ISK a character created after this starts with." },
];

function parseArgs(argv) {
  const out = { _: [] };
  for (let i = 0; i < argv.length; i += 1) {
    if (argv[i].startsWith("--")) out[argv[i].slice(2)] = argv[i + 1] !== undefined && !argv[i + 1].startsWith("--") ? argv[++i] : true;
    else out._.push(argv[i]);
  }
  return out;
}

function load(repo) {
  const root = path.resolve(repo);
  const config = require(path.join(root, "server/src/config"));
  const features = require(path.join(root, "server/src/_secondary/luMonitor/featureSettings.js"));
  return { root, config, features };
}

function definitionOf(config, key) {
  try { return config.getConfigDefinitions().find((entry) => entry.key === key) || null; } catch (_error) { return null; }
}

function sources(config) {
  try { return (config.getConfigStateSnapshot() || {}).sources || {}; } catch (_error) { return {}; }
}

function listAll({ config, features }) {
  const src = sources(config);
  const items = [];
  for (const core of CORE) {
    const definition = definitionOf(config, core.id);
    const raw = Number(config[core.id]);
    const source = String(src[core.id] || "default");
    items.push({
      id: core.id, group: "Sandbox options", label: core.label, kind: "number", unit: core.unit,
      value: Number.isFinite(raw) ? raw : Number(definition && definition.defaultValue),
      choices: core.choices, minimum: core.range.minimum, maximum: core.range.maximum, integer: core.range.integer,
      note: core.note, applies: "first start",
      locked: !definition || features.OVERRIDING_SOURCES.includes(source),
      lockedReason: !definition ? "This release does not have this setting." : features.OVERRIDING_SOURCES.includes(source) ? "Fixed by the server's start-up settings." : null,
    });
  }
  const read = features.readFeatureSettings({ config }, "player");
  for (const s of read.settings) {
    items.push({
      id: s.id, group: s.group, label: s.label, kind: s.kind, unit: s.unit || "", value: s.value,
      choices: s.choices, minimum: s.minimum, maximum: s.maximum, integer: s.integer, choicesOnly: s.choicesOnly === true,
      note: s.note, applies: s.appliesText || "", locked: s.locked, lockedReason: s.lockedReason,
      // The release's own per-choice rows (memory estimate, `experimental`, `level`), for the pilot count.
      ...(s.choiceInfo ? { choiceInfo: s.choiceInfo } : {}),
    });
  }
  return { items, revision: read.revision };
}

function checkCore(core, value) {
  if (typeof value !== "number" || !Number.isFinite(value)) throw new Error(`${core.label} takes a number.`);
  if (value < core.range.minimum || value > core.range.maximum) {
    throw new Error(`${core.label} must be from ${core.range.minimum.toLocaleString("en-US")} to ${core.range.maximum.toLocaleString("en-US")}.`);
  }
  return value;
}

// A plain copy of the config manager whose save functions do nothing, so values can be checked without writing.
function dryCopy(config) {
  const copy = {};
  for (const key of Reflect.ownKeys(config)) {
    const value = config[key];
    copy[key] = typeof value === "function" ? value.bind(config) : value;
  }
  copy.saveConfig = () => {};
  copy.saveLocalProfile = () => {};
  return copy;
}

function applyAll(ctx, choices, dry = false) {
  const { config, features } = ctx;
  const listing = listAll(ctx);
  const byId = new Map(listing.items.map((item) => [item.id, item]));
  const refused = [];
  const coreWrites = {};
  const featureChanges = {};
  for (const [id, value] of Object.entries(choices)) {
    const item = byId.get(id);
    if (!item) { refused.push({ id, error: "Not a setting this release offers." }); continue; }
    if (item.value === value) continue;
    if (item.locked) { refused.push({ id, error: `${item.label}: ${item.lockedReason}` }); continue; }
    const core = CORE.find((entry) => entry.id === id);
    if (core) {
      try { coreWrites[id] = checkCore(core, value); } catch (error) { refused.push({ id, error: error.message }); }
    } else {
      featureChanges[id] = value;
    }
  }
  // Validate the feature values with the Monitor's own checks before anything is written (a dry pass on a dummy config).
  const probe = features.applyFeatureSettings({
    config: dryCopy(config),
  }, { expectedRevision: listing.revision, changes: featureChanges }, "player");
  for (const entry of (probe.body.refused || [])) refused.push(entry);
  if (refused.length) return { ok: false, applied: [], refused };
  if (dry) return { ok: true, dry: true, applied: [], refused: [] };

  const applied = [];
  const domainsOf = (keys) => [...new Set(keys.map((key) => (definitionOf(config, key) || {}).configFile).filter(Boolean))];
  if (Object.keys(coreWrites).length) {
    for (const [key, value] of Object.entries(coreWrites)) {
      const domains = domainsOf([key]);
      config.saveConfig({ [key]: value }, domains.length ? { domains } : {});
      applied.push({ id: key, value });
    }
  }
  if (Object.keys(featureChanges).length) {
    const result = features.applyFeatureSettings({ config }, { expectedRevision: listAll(ctx).revision, changes: featureChanges }, "player");
    if (result.body.refused && result.body.refused.length) return { ok: false, applied, refused: result.body.refused };
    applied.push(...result.body.applied.map((entry) => ({ id: entry.id, value: entry.value })));
  }
  return { ok: true, applied, refused: [] };
}

function main() {
  const args = parseArgs(process.argv.slice(2));
  const command = args._[0];
  if (!args.repo || !["list", "apply"].includes(command)) {
    console.error("Usage: evejs-linux-lu-sandbox.js list|apply --repo <folder> [--choices <file.json>] [--dry]");
    process.exit(2);
  }
  const ctx = load(args.repo);
  if (command === "list") {
    process.stdout.write(JSON.stringify(listAll(ctx)) + "\n");
    return;
  }
  const choices = JSON.parse(fs.readFileSync(args.choices, "utf8"));
  const result = applyAll(ctx, choices, args.dry === true);
  process.stdout.write(JSON.stringify(result) + "\n");
  process.exit(result.ok ? 0 : 1);
}

main();
