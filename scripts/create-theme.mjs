#!/usr/bin/env node

import crypto from "node:crypto";
import fs from "node:fs/promises";
import path from "node:path";
import {
  MAX_LAUNCHER_ICON_BYTES,
  MAX_THEME_IMAGE_BYTES,
  bundleIdentifierFromSeed,
  readThemeDirectory,
  validateBackgroundPosition,
  validateBundleIdentifier,
  validateLauncherIconSource,
  validateThemeImageSource,
} from "./theme-schema.mjs";

const args = process.argv.slice(2);
const FLAG_OPTIONS = new Set(["check", "help"]);
const VALUE_OPTIONS = new Set([
  "image", "output", "name", "brand-subtitle", "tagline", "status", "quote", "icon",
  "launcher-name", "launcher-bundle-id", "background", "panel", "text", "muted", "accent",
  "secondary", "highlight", "sidebar-opacity", "main-opacity", "header-opacity", "blur", "motion",
  "background-position",
]);

function validateArgs() {
  const seen = new Set();
  for (let index = 0; index < args.length; index += 1) {
    const arg = args[index];
    if (!arg.startsWith("--")) throw new Error(`Unexpected positional argument: ${arg}`);
    const name = arg.slice(2);
    if (!FLAG_OPTIONS.has(name) && !VALUE_OPTIONS.has(name)) throw new Error(`Unknown option: ${arg}`);
    if (seen.has(name)) throw new Error(`Duplicate option: ${arg}`);
    seen.add(name);
    if (VALUE_OPTIONS.has(name)) {
      const next = args[index + 1];
      if (next === undefined || next.startsWith("--")) throw new Error(`Missing value for ${arg}`);
      index += 1;
    }
  }
}

validateArgs();

if (args.includes("--check")) {
  const allowed = new Set(["--check", "--output"]);
  for (let index = 0; index < args.length; index += 1) {
    if (!allowed.has(args[index])) throw new Error("--check accepts only --output");
    if (args[index] === "--output") index += 1;
  }
}

function usage() {
  console.log(`Usage:
  create-theme.mjs --image <file> --output <directory> [options]
  create-theme.mjs --check --output <directory>

Identity:
  --name <text>                 Theme name
  --brand-subtitle <text>       Small top label
  --tagline <text>              Home supporting text
  --status <text>               Status decoration
  --quote <text>                Short decorative phrase

Launcher (optional):
  --icon <1024px PNG>           Dedicated launcher icon source
  --launcher-name <text>        User-owned launcher app name
  --launcher-bundle-id <id>     Stable non-OpenAI bundle identifier

Palette (six-digit hex):
  --background --panel --text --muted --accent --secondary --highlight

Effects:
  --sidebar-opacity <0.08..0.92>
  --main-opacity <0.08..0.92>
  --header-opacity <0.12..0.72>
  --blur <0..24>
  --motion <off|subtle|playful>
  --background-position <keywords or percentages>
`);
}

function has(name) {
  return args.includes(`--${name}`);
}

function value(name, fallback = undefined) {
  const index = args.indexOf(`--${name}`);
  if (index < 0) return fallback;
  const result = args[index + 1];
  if (result === undefined || result.startsWith("--")) throw new Error(`Missing value for --${name}`);
  return result;
}

function text(name, fallback, limit, allowEmpty = false) {
  const result = String(value(name, fallback));
  if (/[\u0000-\u001f\u007f]/.test(result)) throw new Error(`--${name} must not contain control characters`);
  const trimmed = result.trim();
  if ((!allowEmpty && !trimmed) || trimmed.length > limit) {
    throw new Error(`--${name} must contain ${allowEmpty ? "0" : "1"} to ${limit} characters`);
  }
  return trimmed;
}

function color(name, fallback) {
  const result = String(value(name, fallback)).trim().toLowerCase();
  if (!/^#[0-9a-f]{6}$/.test(result)) throw new Error(`--${name} must be a six-digit hex color`);
  return result;
}

function number(name, fallback, min, max, integer = false) {
  const result = Number(value(name, fallback));
  if (!Number.isFinite(result) || result < min || result > max || (integer && !Number.isInteger(result))) {
    throw new Error(`--${name} must be ${integer ? "an integer" : "a number"} from ${min} through ${max}`);
  }
  return result;
}

function bundleIdentifier(fallback) {
  const result = String(value("launcher-bundle-id", fallback)).trim();
  return validateBundleIdentifier(result);
}

function backgroundPosition() {
  const result = String(value("background-position", "center center")).trim().toLowerCase();
  try {
    return validateBackgroundPosition(result);
  } catch (error) {
    throw new Error(`--background-position is invalid: ${error.message}`);
  }
}

async function atomicWrite(file, data, mode = 0o600) {
  const temporary = `${file}.${process.pid}.tmp`;
  let created = false;
  try {
    await fs.writeFile(temporary, data, { mode, flag: "wx" });
    created = true;
    await fs.rename(temporary, file);
    created = false;
    await fs.chmod(file, mode);
  } finally {
    if (created) await fs.rm(temporary, { force: true }).catch(() => {});
  }
}

function hasAppBundleSegment(file) {
  return path.resolve(file).split(path.sep).some((segment) => segment.toLowerCase().endsWith(".app"));
}

async function assertSafeOutputDirectory(output) {
  if (hasAppBundleSegment(output)) throw new Error("--output must not be inside an application bundle");
  let current = output;
  while (true) {
    try {
      const stat = await fs.lstat(current);
      if (stat.isSymbolicLink()) throw new Error("--output must not resolve through a symlinked target");
      const resolved = await fs.realpath(current);
      if (hasAppBundleSegment(resolved)) throw new Error("--output must not resolve inside an application bundle");
      return;
    } catch (error) {
      if (error?.code !== "ENOENT") throw error;
      const parent = path.dirname(current);
      if (parent === current) throw new Error("--output has no resolvable parent directory");
      current = parent;
    }
  }
}

if (has("help") || args.length === 0) {
  usage();
  process.exit(0);
}

const outputValue = value("output");
if (!outputValue) throw new Error("--output is required");
const outputDir = path.resolve(outputValue);

if (has("check")) {
  const checked = await readThemeDirectory(outputDir);
  console.log(JSON.stringify({
    pass: true,
    output: outputDir,
    themeId: checked.theme.id,
    themeName: checked.theme.name,
    imageBytes: checked.imageBytes,
    iconBytes: checked.iconBytes,
  }, null, 2));
  process.exit(0);
}

await assertSafeOutputDirectory(outputDir);

const imageValue = value("image");
if (!imageValue) throw new Error("--image is required");
const sourceImage = path.resolve(imageValue);
const sourceStat = await validateThemeImageSource(sourceImage);
if (sourceStat.size > MAX_THEME_IMAGE_BYTES) throw new Error("source image is too large");
const extension = path.extname(sourceImage).toLowerCase();
if (![".png", ".jpg", ".jpeg", ".webp"].includes(extension)) {
  throw new Error("source image must be PNG, JPEG, or WebP");
}

const motion = String(value("motion", "subtle")).toLowerCase();
if (!["off", "subtle", "playful"].includes(motion)) throw new Error("--motion must be off, subtle, or playful");

const name = text("name", "Personal Codex Theme", 80);
const sourceBytes = await fs.readFile(sourceImage);
const imageName = `background${extension === ".jpeg" ? ".jpg" : extension}`;
const iconValue = value("icon", null);
let iconBytes = null;
if (iconValue) {
  const iconSource = path.resolve(iconValue);
  const iconStat = await validateLauncherIconSource(iconSource);
  if (iconStat.size > MAX_LAUNCHER_ICON_BYTES) throw new Error("launcher icon is too large");
  iconBytes = await fs.readFile(iconSource);
}
const launcherName = text("launcher-name", name, 80);
const theme = {
  schemaVersion: 1,
  id: "",
  name,
  brandSubtitle: text("brand-subtitle", "CODEX THEME STUDIO", 80),
  tagline: text("tagline", "A focused workspace with a personal atmosphere.", 160, true),
  statusText: text("status", "THEME ACTIVE", 80),
  quote: text("quote", "MAKE SOMETHING WONDERFUL", 80, true),
  image: imageName,
  colors: {
    background: color("background", "#071525"),
    panel: color("panel", "#10243a"),
    text: color("text", "#f4f8ff"),
    muted: color("muted", "#b4c3d8"),
    accent: color("accent", "#7c9cff"),
    secondary: color("secondary", "#56d6c9"),
    highlight: color("highlight", "#ffb35c"),
  },
  effects: {
    sharedBackground: true,
    sidebarOpacity: number("sidebar-opacity", 0.52, 0.08, 0.92),
    mainOpacity: number("main-opacity", 0.30, 0.08, 0.92),
    headerOpacity: number("header-opacity", 0.30, 0.12, 0.72),
    blur: number("blur", 7, 0, 24, true),
    motion,
    backgroundPosition: backgroundPosition(),
  },
  launcher: {
    name: launcherName,
    bundleIdentifier: bundleIdentifier(bundleIdentifierFromSeed(launcherName)),
    icon: iconBytes ? "icon.png" : null,
  },
};
const visualIdentity = {
  name: theme.name,
  brandSubtitle: theme.brandSubtitle,
  tagline: theme.tagline,
  statusText: theme.statusText,
  quote: theme.quote,
  image: theme.image,
  colors: theme.colors,
  effects: theme.effects,
};
const hash = crypto.createHash("sha256")
  .update(JSON.stringify(visualIdentity))
  .update(sourceBytes)
  .digest("hex")
  .slice(0, 12);
theme.id = `theme-${hash}`;

await fs.mkdir(outputDir, { recursive: true, mode: 0o700 });
for (const candidate of await fs.readdir(outputDir)) {
  if (/^background\.(?:png|jpe?g|webp)$/i.test(candidate) && candidate !== imageName) {
    await fs.rm(path.join(outputDir, candidate), { force: true });
  }
}
await atomicWrite(path.join(outputDir, imageName), sourceBytes);
if (iconBytes) await atomicWrite(path.join(outputDir, "icon.png"), iconBytes);
else await fs.rm(path.join(outputDir, "icon.png"), { force: true });
await atomicWrite(path.join(outputDir, "theme.json"), `${JSON.stringify(theme, null, 2)}\n`);

const checked = await readThemeDirectory(outputDir);
console.log(JSON.stringify({
  pass: true,
  output: outputDir,
  themeId: theme.id,
  themeName: theme.name,
  image: checked.imagePath,
  imageBytes: checked.imageBytes,
  icon: checked.iconPath,
  iconBytes: checked.iconBytes,
}, null, 2));
