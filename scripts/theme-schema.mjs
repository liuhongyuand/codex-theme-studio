import crypto from "node:crypto";
import { execFile } from "node:child_process";
import fs from "node:fs/promises";
import path from "node:path";
import { promisify } from "node:util";

export const RUNTIME_VERSION = "1.3.1";
export const THEME_SCHEMA_VERSION = 1;
export const MAX_THEME_IMAGE_BYTES = 20 * 1024 * 1024;
export const MAX_LAUNCHER_ICON_BYTES = 10 * 1024 * 1024;

const COLOR_FIELDS = ["background", "panel", "text", "muted", "accent", "secondary", "highlight"];
const ROOT_FIELDS = new Set([
  "schemaVersion", "id", "name", "brandSubtitle", "tagline", "statusText", "quote", "image",
  "colors", "effects", "launcher",
]);
const EFFECT_FIELDS = new Set([
  "sharedBackground", "sidebarOpacity", "mainOpacity", "headerOpacity", "blur", "motion",
  "backgroundPosition",
]);
const LAUNCHER_FIELDS = new Set(["name", "bundleIdentifier", "icon"]);
const BUNDLE_COMPONENT = "[a-zA-Z0-9](?:[a-zA-Z0-9-]*[a-zA-Z0-9])?";
const BUNDLE_PATTERN = new RegExp(`^${BUNDLE_COMPONENT}(?:\\.${BUNDLE_COMPONENT})+$`);
const POSITION_PERCENTAGE = /^-?\d+(?:\.\d+)?%$/;
const POSITION_KEYWORDS = new Set(["left", "right", "top", "bottom", "center"]);
const execFileAsync = promisify(execFile);

const isRecord = (value) => value && typeof value === "object" && !Array.isArray(value);

function requiredText(value, field, limit, allowEmpty = false) {
  if (typeof value !== "string" || /[\u0000-\u001f\u007f]/.test(value)) {
    throw new Error(`${field} must be text without control characters`);
  }
  const result = value.trim();
  if ((!allowEmpty && !result) || result.length > limit) throw new Error(`${field} is invalid`);
  return result;
}

function opacity(value, field, min, max, fallback = undefined) {
  if (value === undefined && fallback !== undefined) return fallback;
  if (!Number.isFinite(value) || value < min || value > max) throw new Error(`${field} is invalid`);
  return value;
}

export function validateBundleIdentifier(value) {
  const lower = typeof value === "string" ? value.toLowerCase() : "";
  if (typeof value !== "string" || !BUNDLE_PATTERN.test(value) || lower === "com.openai" || lower.startsWith("com.openai.")) {
    throw new Error("launcher.bundleIdentifier must be a non-OpenAI reverse-DNS identifier");
  }
  return value;
}

function safeAssetBasename(value, field) {
  if (typeof value !== "string" || /[\u0000-\u001f\u007f]/.test(value) ||
      !value || value === "." || value === ".." || path.basename(value) !== value) {
    throw new Error(`${field} must be a safe basename stored beside theme.json`);
  }
  return value;
}

export function bundleIdentifierFromSeed(seed) {
  const hash = crypto.createHash("sha256").update(String(seed)).digest("hex").slice(0, 12);
  return `local.codex-theme-studio.theme-${hash}`;
}

export function validateBackgroundPosition(value) {
  if (typeof value !== "string") {
    throw new Error("effects.backgroundPosition accepts one or two position keywords or percentages");
  }
  const normalized = value.trim().toLowerCase();
  const tokens = normalized.split(/\s+/).filter(Boolean);
  const validToken = (token) => POSITION_KEYWORDS.has(token) || POSITION_PERCENTAGE.test(token);
  if (tokens.length < 1 || tokens.length > 2 || tokens.some((token) => !validToken(token))) {
    throw new Error("effects.backgroundPosition accepts one or two position keywords or percentages");
  }
  if (tokens.length === 2) {
    const [first, second] = tokens;
    const firstKeyword = POSITION_KEYWORDS.has(first);
    const secondKeyword = POSITION_KEYWORDS.has(second);
    if (firstKeyword && secondKeyword) {
      const bothHorizontal = [first, second].every((token) => token === "left" || token === "right");
      const bothVertical = [first, second].every((token) => token === "top" || token === "bottom");
      if (bothHorizontal || bothVertical) throw new Error("effects.backgroundPosition keyword axes conflict");
    } else if (first === "top" || first === "bottom" || second === "left" || second === "right") {
      throw new Error("effects.backgroundPosition percentages use horizontal then vertical order");
    }
  }
  return normalized;
}

function imageKind(bytes) {
  if (bytes.length >= 8 && bytes.subarray(0, 8).equals(Buffer.from("89504e470d0a1a0a", "hex"))) return "png";
  if (bytes.length >= 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) return "jpeg";
  if (bytes.length >= 12 && bytes.subarray(0, 4).toString("ascii") === "RIFF" &&
      bytes.subarray(8, 12).toString("ascii") === "WEBP") return "webp";
  return null;
}

function extensionKind(file) {
  const extension = path.extname(file).toLowerCase();
  if (extension === ".png") return "png";
  if (extension === ".jpg" || extension === ".jpeg") return "jpeg";
  if (extension === ".webp") return "webp";
  return null;
}

async function decodedImageInfo(file, label) {
  if (process.platform !== "darwin") {
    throw new Error(`${label} decoding requires macOS sips`);
  }
  let stdout;
  try {
    ({ stdout } = await execFileAsync("/usr/bin/sips", [
      "-g", "pixelWidth", "-g", "pixelHeight", "-g", "format", file,
    ], { encoding: "utf8", maxBuffer: 64 * 1024 }));
  } catch {
    throw new Error(`${label} could not be decoded by macOS ImageIO`);
  }
  const width = Number(/^\s*pixelWidth:\s*(\d+)\s*$/mi.exec(stdout)?.[1]);
  const height = Number(/^\s*pixelHeight:\s*(\d+)\s*$/mi.exec(stdout)?.[1]);
  const format = /^\s*format:\s*(\S+)\s*$/mi.exec(stdout)?.[1]?.toLowerCase();
  if (!Number.isInteger(width) || !Number.isInteger(height) || width < 1 || height < 1 ||
      width > 16384 || height > 16384 || !format) {
    throw new Error(`${label} has invalid decoded dimensions or format`);
  }
  return { width, height, kind: format === "jpg" ? "jpeg" : format };
}

async function validateImageFile(file, { label, maxBytes, kinds, expectedKind, width, height }) {
  const stat = await fs.lstat(file);
  if (!stat.isFile() || stat.size < 1 || stat.size > maxBytes) {
    throw new Error(`${label} must be a non-empty file no larger than ${maxBytes} bytes`);
  }
  const handle = await fs.open(file, "r");
  try {
    const header = Buffer.alloc(16);
    const { bytesRead } = await handle.read(header, 0, header.length, 0);
    const kind = imageKind(header.subarray(0, bytesRead));
    if (!kind || !kinds.has(kind) || (expectedKind && kind !== expectedKind)) {
      throw new Error(`${label} contents do not match its supported filename extension`);
    }
  } finally {
    await handle.close();
  }
  const decoded = await decodedImageInfo(file, label);
  if (!kinds.has(decoded.kind) || (expectedKind && decoded.kind !== expectedKind)) {
    throw new Error(`${label} decoded format does not match its filename extension`);
  }
  if ((width && decoded.width !== width) || (height && decoded.height !== height)) {
    throw new Error(`${label} must be exactly ${width}x${height} pixels`);
  }
  return stat;
}

export async function validateThemeImageSource(file) {
  const resolved = path.resolve(file);
  const expectedKind = extensionKind(resolved);
  if (!expectedKind) throw new Error("theme image extension is unsupported");
  return validateImageFile(resolved, {
    label: "theme image",
    maxBytes: MAX_THEME_IMAGE_BYTES,
    kinds: new Set(["png", "jpeg", "webp"]),
    expectedKind,
  });
}

export async function validateLauncherIconSource(file) {
  const resolved = path.resolve(file);
  if (extensionKind(resolved) !== "png") throw new Error("launcher icon extension must be PNG");
  return validateImageFile(resolved, {
    label: "launcher icon",
    maxBytes: MAX_LAUNCHER_ICON_BYTES,
    kinds: new Set(["png"]),
    expectedKind: "png",
    width: 1024,
    height: 1024,
  });
}

function rejectUnknownFields(value, allowed, label) {
  for (const field of Object.keys(value)) {
    if (!allowed.has(field)) throw new Error(`${label}.${field} is not supported`);
  }
}

export function normalizeTheme(raw) {
  if (!isRecord(raw) || raw.schemaVersion !== THEME_SCHEMA_VERSION) {
    throw new Error(`theme.json schemaVersion must be ${THEME_SCHEMA_VERSION}`);
  }
  rejectUnknownFields(raw, ROOT_FIELDS, "theme");
  const id = requiredText(raw.id, "id", 80);
  const name = requiredText(raw.name, "name", 80);
  safeAssetBasename(raw.image, "image");
  const extension = path.extname(raw.image).toLowerCase();
  if (![".png", ".jpg", ".jpeg", ".webp"].includes(extension)) throw new Error("image extension is unsupported");
  if (!isRecord(raw.colors)) throw new Error("colors must be an object");
  rejectUnknownFields(raw.colors, new Set(COLOR_FIELDS), "colors");
  const colors = {};
  for (const field of COLOR_FIELDS) {
    if (typeof raw.colors[field] !== "string" || !/^#[0-9a-f]{6}$/i.test(raw.colors[field])) {
      throw new Error(`colors.${field} is invalid`);
    }
    colors[field] = raw.colors[field].toLowerCase();
  }
  if (!isRecord(raw.effects)) throw new Error("effects must be an object");
  rejectUnknownFields(raw.effects, EFFECT_FIELDS, "effects");
  if (raw.effects.sharedBackground !== true) throw new Error("effects.sharedBackground must be true");
  if (!Number.isInteger(raw.effects.blur) || raw.effects.blur < 0 || raw.effects.blur > 24) {
    throw new Error("effects.blur is invalid");
  }
  if (!["off", "subtle", "playful"].includes(raw.effects.motion)) throw new Error("effects.motion is invalid");
  const launcherRaw = raw.launcher === undefined ? {} : raw.launcher;
  if (!isRecord(launcherRaw)) throw new Error("launcher must be an object");
  rejectUnknownFields(launcherRaw, LAUNCHER_FIELDS, "launcher");
  const launcherIcon = launcherRaw.icon ?? null;
  if (launcherIcon !== null && (safeAssetBasename(launcherIcon, "launcher.icon") !== launcherIcon ||
      path.extname(launcherIcon).toLowerCase() !== ".png")) {
    throw new Error("launcher.icon must be null or a PNG basename stored beside theme.json");
  }
  return {
    schemaVersion: THEME_SCHEMA_VERSION,
    id,
    name,
    brandSubtitle: requiredText(raw.brandSubtitle, "brandSubtitle", 80),
    tagline: requiredText(raw.tagline, "tagline", 160, true),
    statusText: requiredText(raw.statusText, "statusText", 80),
    quote: requiredText(raw.quote, "quote", 80, true),
    image: raw.image,
    colors,
    effects: {
      sharedBackground: true,
      sidebarOpacity: opacity(raw.effects.sidebarOpacity, "effects.sidebarOpacity", 0.08, 0.92),
      mainOpacity: opacity(raw.effects.mainOpacity, "effects.mainOpacity", 0.08, 0.92),
      headerOpacity: opacity(raw.effects.headerOpacity, "effects.headerOpacity", 0.12, 0.72, 0.30),
      blur: raw.effects.blur,
      motion: raw.effects.motion,
      backgroundPosition: validateBackgroundPosition(raw.effects.backgroundPosition),
    },
    launcher: {
      name: requiredText(launcherRaw.name ?? name, "launcher.name", 80),
      bundleIdentifier: validateBundleIdentifier(
        launcherRaw.bundleIdentifier ?? bundleIdentifierFromSeed(name),
      ),
      icon: launcherIcon,
    },
  };
}

export async function readThemeDirectory(themeDirectory) {
  const outputDir = path.resolve(themeDirectory);
  const configPath = path.join(outputDir, "theme.json");
  const theme = normalizeTheme(JSON.parse(await fs.readFile(configPath, "utf8")));
  const imagePath = path.join(outputDir, theme.image);
  const imageStat = await validateImageFile(imagePath, {
    label: "theme image",
    maxBytes: MAX_THEME_IMAGE_BYTES,
    kinds: new Set(["png", "jpeg", "webp"]),
    expectedKind: extensionKind(theme.image),
  });
  let iconPath = null;
  let iconBytes = 0;
  if (theme.launcher.icon) {
    iconPath = path.join(outputDir, theme.launcher.icon);
    const iconStat = await validateImageFile(iconPath, {
      label: "launcher icon",
      maxBytes: MAX_LAUNCHER_ICON_BYTES,
      kinds: new Set(["png"]),
      expectedKind: "png",
      width: 1024,
      height: 1024,
    });
    iconBytes = iconStat.size;
  }
  return {
    outputDir,
    configPath,
    imagePath,
    imageBytes: imageStat.size,
    iconPath,
    iconBytes,
    theme,
  };
}
