#!/usr/bin/env node

import crypto from "node:crypto";
import fs from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { RUNTIME_VERSION, readThemeDirectory } from "./theme-schema.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, "..");
const VERSION = RUNTIME_VERSION;
const LOOPBACK = new Set(["127.0.0.1", "localhost", "[::1]"]);

function parseArgs(argv) {
  const options = { mode: "watch", port: 9341, timeoutMs: 30000, themeDir: null, screenshot: null };
  const seen = new Set();
  let explicitMode = null;
  for (let index = 0; index < argv.length; index += 1) {
    const arg = argv[index];
    if (["--watch", "--once", "--verify", "--remove", "--check-payload"].includes(arg)) {
      if (explicitMode) throw new Error(`Conflicting modes: ${explicitMode} and ${arg}`);
      explicitMode = arg;
      options.mode = { "--watch": "watch", "--once": "once", "--verify": "verify",
        "--remove": "remove", "--check-payload": "check" }[arg];
    } else if (["--port", "--timeout-ms", "--theme", "--screenshot"].includes(arg)) {
      if (seen.has(arg)) throw new Error(`Duplicate argument: ${arg}`);
      seen.add(arg);
      const next = argv[index + 1];
      if (next === undefined || next.startsWith("--")) throw new Error(`Missing value for ${arg}`);
      index += 1;
      if (arg === "--port") options.port = Number(next);
      else if (arg === "--timeout-ms") options.timeoutMs = Number(next);
      else if (arg === "--theme") options.themeDir = path.resolve(next);
      else options.screenshot = path.resolve(next);
    }
    else throw new Error(`Unknown argument: ${arg}`);
  }
  if (!Number.isInteger(options.port) || options.port < 1024 || options.port > 65535) {
    throw new Error(`Invalid port: ${options.port}`);
  }
  if (!Number.isFinite(options.timeoutMs) || options.timeoutMs < 250 || options.timeoutMs > 120000) {
    throw new Error(`Invalid timeout: ${options.timeoutMs}`);
  }
  if (!options.themeDir && options.mode !== "remove") throw new Error("--theme is required");
  if (options.mode === "remove" && options.themeDir) throw new Error("--remove does not accept --theme");
  if (options.screenshot && options.mode !== "verify") throw new Error("--screenshot requires --verify");
  return options;
}

function debuggerUrl(target, port) {
  const url = new URL(target.webSocketDebuggerUrl);
  if (url.protocol !== "ws:" || !LOOPBACK.has(url.hostname) || Number(url.port) !== port) {
    throw new Error(`Rejected non-loopback debugger URL: ${url.href}`);
  }
  return url.href;
}

class CdpSession {
  constructor(target, port) {
    this.target = target;
    this.socket = new WebSocket(debuggerUrl(target, port));
    this.nextId = 1;
    this.pending = new Map();
    this.listeners = new Map();
    this.closed = false;
  }

  async open() {
    await new Promise((resolve, reject) => {
      const timeout = setTimeout(() => reject(new Error("WebSocket open timed out")), 5000);
      this.socket.addEventListener("open", () => { clearTimeout(timeout); resolve(); }, { once: true });
      this.socket.addEventListener("error", () => { clearTimeout(timeout); reject(new Error("WebSocket open failed")); }, { once: true });
    });
    this.socket.addEventListener("message", (event) => this.onMessage(event));
    this.socket.addEventListener("close", () => {
      this.closed = true;
      for (const pending of this.pending.values()) {
        clearTimeout(pending.timeout);
        pending.reject(new Error("CDP socket closed"));
      }
      this.pending.clear();
    });
    await this.send("Runtime.enable");
    await this.send("Page.enable");
    return this;
  }

  onMessage(event) {
    const message = JSON.parse(String(event.data));
    if (message.id) {
      const pending = this.pending.get(message.id);
      if (!pending) return;
      clearTimeout(pending.timeout);
      this.pending.delete(message.id);
      if (message.error) pending.reject(new Error(`${message.error.message} (${message.error.code})`));
      else pending.resolve(message.result);
      return;
    }
    for (const listener of this.listeners.get(message.method) || []) listener(message.params || {});
  }

  on(method, listener) {
    const listeners = this.listeners.get(method) || [];
    listeners.push(listener);
    this.listeners.set(method, listeners);
  }

  send(method, params = {}) {
    if (this.closed) return Promise.reject(new Error("CDP session is closed"));
    return new Promise((resolve, reject) => {
      const id = this.nextId++;
      const timeout = setTimeout(() => {
        this.pending.delete(id);
        reject(new Error(`CDP command timed out: ${method}`));
      }, 10000);
      this.pending.set(id, { resolve, reject, timeout });
      this.socket.send(JSON.stringify({ id, method, params }));
    });
  }

  async evaluate(expression) {
    const result = await this.send("Runtime.evaluate", {
      expression,
      awaitPromise: true,
      returnByValue: true,
      userGesture: false,
    });
    if (result.exceptionDetails) {
      const detail = result.exceptionDetails.exception?.description || result.exceptionDetails.text;
      throw new Error(`Renderer evaluation failed: ${detail}`);
    }
    return result.result?.value;
  }

  close() {
    if (!this.closed) this.socket.close();
    this.closed = true;
  }
}

async function listTargets(port) {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), 2000);
  try {
    const response = await fetch(`http://127.0.0.1:${port}/json/list`, { signal: controller.signal });
    if (!response.ok) throw new Error(`Debugger HTTP ${response.status}`);
    const targets = await response.json();
    return targets.filter((target) => {
      if (target.type !== "page" || !target.url?.startsWith("app://") || !target.webSocketDebuggerUrl) return false;
      try {
        debuggerUrl(target, port);
        return true;
      } catch {
        return false;
      }
    });
  } finally {
    clearTimeout(timeout);
  }
}

async function probe(session) {
  return session.evaluate(`(() => {
    const shell = Boolean(document.querySelector('main.main-surface'));
    const sidebar = Boolean(document.querySelector('aside.app-shell-left-panel'));
    const composer = Boolean(document.querySelector('.composer-surface-chrome'));
    const main = Boolean(document.querySelector('[role="main"]'));
    return { title: document.title, href: location.href, shell, sidebar, composer, main,
      codex: shell && sidebar && (composer || main) };
  })()`);
}

async function connectCodexTargets(port, timeoutMs) {
  const deadline = Date.now() + timeoutMs;
  let lastError = new Error("No Codex renderer found");
  while (Date.now() < deadline) {
    try {
      const connected = [];
      for (const target of await listTargets(port)) {
        let session;
        try {
          session = await new CdpSession(target, port).open();
          const identity = await probe(session);
          if (identity.codex) connected.push({ target, session, identity });
          else session.close();
        } catch (error) {
          session?.close();
          lastError = error;
        }
      }
      if (connected.length) return connected;
    } catch (error) {
      lastError = error;
    }
    await new Promise((resolve) => setTimeout(resolve, 350));
  }
  throw new Error(`No verified Codex renderer on 127.0.0.1:${port}: ${lastError.message}`);
}

async function loadTheme(themeDir) {
  return readThemeDirectory(themeDir);
}

async function loadPayload(themeDir) {
  const [css, renderer, loaded] = await Promise.all([
    fs.readFile(path.join(root, "assets", "runtime", "theme.css"), "utf8"),
    fs.readFile(path.join(root, "assets", "runtime", "renderer-inject.js"), "utf8"),
    loadTheme(themeDir),
  ]);
  const image = await fs.readFile(loaded.imagePath);
  const extension = path.extname(loaded.imagePath).toLowerCase();
  const mime = extension === ".jpg" || extension === ".jpeg" ? "image/jpeg"
    : extension === ".webp" ? "image/webp" : "image/png";
  const dataUrl = `data:${mime};base64,${image.toString("base64")}`;
  const { launcher: _launcher, ...rendererTheme } = loaded.theme;
  const fingerprint = crypto.createHash("sha256")
    .update(JSON.stringify(rendererTheme))
    .update(image)
    .update(css)
    .update(renderer)
    .digest("hex");
  const payload = renderer
    .replace("__CTS_CSS_JSON__", JSON.stringify(css))
    .replace("__CTS_ART_JSON__", JSON.stringify(dataUrl))
    .replace("__CTS_THEME_JSON__", JSON.stringify(loaded.theme))
    .replace("__CTS_VERSION_JSON__", JSON.stringify(VERSION))
    .replace("__CTS_FINGERPRINT_JSON__", JSON.stringify(fingerprint));
  return { ...loaded, fingerprint, payload, payloadBytes: Buffer.byteLength(payload) };
}

async function verify(session, expectedThemeId, expectedFingerprint) {
  return session.evaluate(`(() => {
    const detail = (node) => {
      if (!node) return { present: false, visible: false };
      const rect = node.getBoundingClientRect();
      const style = getComputedStyle(node);
      return {
        present: true,
        visible: rect.width > 0 && rect.height > 0 && style.display !== 'none' &&
          style.visibility !== 'hidden' && style.opacity !== '0',
        rect: { x: rect.x, y: rect.y, width: rect.width, height: rect.height },
        display: style.display,
        visibility: style.visibility,
        opacity: style.opacity,
        background: style.background,
        borderTopWidth: style.borderTopWidth,
        borderBottomWidth: style.borderBottomWidth,
        boxShadow: style.boxShadow,
        backdropFilter: style.backdropFilter || style.webkitBackdropFilter || 'none',
        overflowX: style.overflowX,
        overflowY: style.overflowY,
        clipPath: style.clipPath,
        pointerEvents: style.pointerEvents,
      };
    };
    const visible = (selector) => {
      const node = document.querySelector(selector);
      if (!node) return false;
      return detail(node).visible;
    };
    const transparentColor = (value) => {
      const normalized = String(value || '').toLowerCase().replaceAll(' ', '');
      if (normalized === 'transparent') return true;
      const slash = normalized.lastIndexOf('/');
      if (slash >= 0) return Number.parseFloat(normalized.slice(slash + 1)) === 0;
      if (!normalized.startsWith('rgba(') && !normalized.startsWith('hsla(')) return false;
      const parts = normalized.slice(normalized.indexOf('(') + 1, -1).split(',');
      return parts.length === 4 && Number.parseFloat(parts[3]) === 0;
    };
    const backgroundDetail = (style) => ({
      color: style.backgroundColor,
      image: style.backgroundImage,
      transparent: transparentColor(style.backgroundColor) && style.backgroundImage === 'none',
    });
    const pseudoDetail = (style) => {
      const background = backgroundDetail(style);
      const backdropFilter = style.backdropFilter || style.webkitBackdropFilter || 'none';
      const generated = style.content !== 'none' && style.content !== 'normal';
      const outlinePaint = style.outlineStyle !== 'none' &&
        Number.parseFloat(style.outlineWidth || '0') > 0 && !transparentColor(style.outlineColor);
      const effectPaint = style.boxShadow !== 'none' || outlinePaint;
      return {
        ...background,
        content: style.content,
        display: style.display,
        visibility: style.visibility,
        opacity: style.opacity,
        backdropFilter,
        boxShadow: style.boxShadow,
        outlineStyle: style.outlineStyle,
        outlineWidth: style.outlineWidth,
        outlineColor: style.outlineColor,
        visiblePaint: generated && style.display !== 'none' && style.visibility !== 'hidden' &&
          style.opacity !== '0' && (!background.transparent || effectPaint),
      };
    };
    const surfaceDetail = (node) => {
      if (!node) return { present: false };
      const style = getComputedStyle(node);
      const rect = node.getBoundingClientRect();
      const background = backgroundDetail(style);
      const before = pseudoDetail(getComputedStyle(node, '::before'));
      const after = pseudoDetail(getComputedStyle(node, '::after'));
      const outlinePaint = style.outlineStyle !== 'none' &&
        Number.parseFloat(style.outlineWidth || '0') > 0 && !transparentColor(style.outlineColor);
      return {
        present: true,
        visible: rect.width > 0 && rect.height > 0 && style.display !== 'none' &&
          style.visibility !== 'hidden' && style.opacity !== '0',
        tag: node.tagName.toLowerCase(),
        role: node.getAttribute('role'),
        ariaSelected: node.getAttribute('aria-selected'),
        lineType: node.getAttribute('data-line-type'),
        position: style.position,
        backdropFilter: style.backdropFilter || style.webkitBackdropFilter || 'none',
        boxShadow: style.boxShadow,
        outlineStyle: style.outlineStyle,
        outlineWidth: style.outlineWidth,
        outlineColor: style.outlineColor,
        background,
        before,
        after,
        semanticPaint: !background.transparent || style.boxShadow !== 'none' || outlinePaint ||
          before.visiblePaint || after.visiblePaint,
      };
    };
    const surfaceGroup = (nodes) => {
      const values = [...nodes];
      if (values.length === 0) return { present: false, count: 0 };
      const details = values.map(surfaceDetail);
      const visibleValues = details.filter((value) => value.visible);
      const opaque = visibleValues.filter((value) => !value.background.transparent);
      const painted = visibleValues.filter((value) => value.semanticPaint);
      return {
        present: true,
        count: values.length,
        visibleCount: visibleValues.length,
        hiddenCount: values.length - visibleValues.length,
        paintedCount: painted.length,
        allTransparent: visibleValues.length > 0 ? opaque.length === 0 : null,
        sample: visibleValues[0] || details[0],
        opaqueSample: opaque[0] || null,
      };
    };
    const requiredGroupSafe = (group) => group.present && group.visibleCount > 0 && group.allTransparent;
    const optionalGroupSafe = (group) => !group.present || group.visibleCount === 0 || group.allTransparent;
    const stateGroupSafe = (group) => !group.present || group.visibleCount === 0 ||
      group.paintedCount === group.visibleCount;
    const panelReport = (selector) => {
      const nodes = [...document.querySelectorAll(selector)];
      if (nodes.length === 0) return { present: false, count: 0, safe: true };
      const instances = nodes.map((node) => {
        const surface = surfaceDetail(node);
        const before = surface.before;
        const safe = !surface.visible || (surface.position !== 'static' &&
          surface.background.transparent && before.visiblePaint && before.backdropFilter !== 'none');
        return { surface, safe };
      });
      return { present: true, count: instances.length, instances,
        safe: instances.every((instance) => instance.safe) };
    };
    const summaryGlassReport = () => {
      const obstacles = [...document.querySelectorAll('[data-pip-obstacle="thread-summary-panel"]')];
      if (obstacles.length === 0) return { present: false, count: 0, safe: true };
      const instances = obstacles.map((obstacle) => {
        const obstacleSurface = surfaceDetail(obstacle);
        const targets = [];
        if (obstacle.matches('[class~="bg-token-main-surface-primary"]')) targets.push(obstacle);
        targets.push(...obstacle.querySelectorAll(
          ':scope > div > [class~="bg-token-dropdown-background"]'
        ));
        const visibleTargets = targets.map(surfaceDetail).filter((surface) => surface.visible);
        const visibleHeaders = [...obstacle.querySelectorAll(
          'header[class~="bg-token-dropdown-background"]'
        )].map(surfaceDetail).filter((surface) => surface.visible);
        const target = visibleTargets[0] || null;
        const headersSafe = visibleHeaders.every((header) => header.backdropFilter === 'none');
        const safe = !obstacleSurface.visible || (visibleTargets.length === 1 &&
          !target.background.transparent && target.backdropFilter !== 'none' && headersSafe);
        return { obstacle: obstacleSurface, targetCount: targets.length,
          visibleTargetCount: visibleTargets.length, visibleHeaders, headersSafe, target, safe };
      });
      return { present: true, count: instances.length, instances,
        safe: instances.every((instance) => instance.safe) };
    };
    const shadowToken = (host, name) => getComputedStyle(host).getPropertyValue(name).trim() || null;
    const shadowStyleId = 'codex-theme-studio-panel-style';
    const inspectFileTree = (host) => {
      const hostSurface = surfaceDetail(host);
      const shadow = host.shadowRoot;
      if (!shadow) {
        return { present: true, openShadowRoot: false, styleId: shadowStyleId, stylePresent: false,
          host: hostSurface, safe: !hostSurface.visible };
      }
      const rows = [...shadow.querySelectorAll('button[role="treeitem"]')];
      const selectedRows = rows.filter((node) => node.getAttribute('aria-selected') === 'true' ||
        node.matches('[data-state="selected"], [data-selected="true"]'));
      const interactiveRows = rows.filter((node) => !selectedRows.includes(node) &&
        node.matches(':hover, :active, [data-item-context-hover="true"]'));
      const focusedRows = rows.filter((node) => !selectedRows.includes(node) &&
        !interactiveRows.includes(node) && node.matches(':focus, :focus-visible'));
      const ordinaryRows = rows.filter((node) => !selectedRows.includes(node) &&
        !interactiveRows.includes(node) && !focusedRows.includes(node));
      const stickyRows = [...shadow.querySelectorAll('[data-file-tree-sticky-row="true"]')];
      const stickyStateRows = stickyRows.filter((node) =>
        (node.hasAttribute('data-item-selected') && node.getAttribute('data-item-selected') !== 'false') ||
        node.getAttribute('aria-selected') === 'true' ||
        node.matches('[data-state="selected"], [data-selected="true"], :hover, :active, ' +
          '[data-item-context-hover="true"]')
      );
      const stickyFocusRows = stickyRows.filter((node) => !stickyStateRows.includes(node) &&
        node.matches(':focus, :focus-visible'));
      const ordinaryStickyRows = stickyRows.filter((node) => !stickyStateRows.includes(node) &&
        !stickyFocusRows.includes(node));
      const virtualList = surfaceGroup(shadow.querySelectorAll('[data-file-tree-virtualized-list="true"]'));
      const ordinary = surfaceGroup(ordinaryRows);
      const selected = surfaceGroup(selectedRows);
      const interactive = surfaceGroup(interactiveRows);
      const focused = surfaceGroup(focusedRows);
      const stickyOverlay = surfaceGroup(
        shadow.querySelectorAll('[data-file-tree-sticky-overlay-content="true"]')
      );
      const ordinarySticky = surfaceGroup(ordinaryStickyRows);
      const stickyState = surfaceGroup(stickyStateRows);
      const stickyFocus = surfaceGroup(stickyFocusRows);
      const stylePresent = Boolean(shadow.getElementById(shadowStyleId));
      const safe = !hostSurface.visible || (stylePresent && hostSurface.background.transparent &&
        requiredGroupSafe(virtualList) && optionalGroupSafe(ordinary) &&
        optionalGroupSafe(stickyOverlay) && optionalGroupSafe(ordinarySticky) &&
        stateGroupSafe(selected) && stateGroupSafe(interactive) && stateGroupSafe(focused) &&
        stateGroupSafe(stickyState) && stateGroupSafe(stickyFocus));
      return {
        present: true,
        openShadowRoot: true,
        styleId: shadowStyleId,
        stylePresent,
        host: hostSurface,
        tokens: {
          treeBackgroundOverride: shadowToken(host, '--trees-bg-override'),
          mainSurfacePrimary: shadowToken(host, '--color-token-main-surface-primary'),
          sideBarBackground: shadowToken(host, '--vscode-sideBar-background'),
        },
        virtualList,
        ordinaryRows: ordinary,
        selectedRows: selected,
        interactiveRows: interactive,
        focusedRows: focused,
        stickyOverlay,
        ordinaryStickyRows: ordinarySticky,
        stickyStateRows: stickyState,
        stickyFocusRows: stickyFocus,
        safe,
      };
    };
    const inspectDiff = (host) => {
      const hostSurface = surfaceDetail(host);
      const shadow = host.shadowRoot;
      if (!shadow) {
        return { present: true, openShadowRoot: false, styleId: shadowStyleId, stylePresent: false,
          host: hostSurface, safe: !hostSurface.visible };
      }
      const pre = surfaceGroup(shadow.querySelectorAll('pre[data-file]'));
      const code = surfaceGroup(shadow.querySelectorAll('code[data-code]'));
      const gutterNodes = shadow.querySelectorAll('[data-gutter]');
      const gutter = surfaceGroup(gutterNodes);
      const context = surfaceGroup(shadow.querySelectorAll('[data-gutter] > [data-line-type="context"]'));
      const changed = surfaceGroup(shadow.querySelectorAll(
        '[data-gutter] > [data-line-type*="addition"], [data-gutter] > [data-line-type*="deletion"]'
      ));
      const stylePresent = Boolean(shadow.getElementById(shadowStyleId));
      const safe = !hostSurface.visible || (stylePresent && hostSurface.background.transparent &&
        requiredGroupSafe(pre) && requiredGroupSafe(code) && requiredGroupSafe(gutter) &&
        optionalGroupSafe(context) && stateGroupSafe(changed));
      return {
        present: true,
        openShadowRoot: true,
        styleId: shadowStyleId,
        stylePresent,
        host: hostSurface,
        tokens: {
          diffBackground: shadowToken(gutterNodes[0] || host, '--diffs-bg'),
          editorBackground: shadowToken(host, '--vscode-editor-background'),
          editorGutterBackground: shadowToken(host, '--vscode-editorGutter-background'),
        },
        pre,
        code,
        gutter,
        context,
        changedLines: changed,
        safe,
      };
    };
    const shadowHostReport = (selector, inspect) => {
      const hosts = [...document.querySelectorAll(selector)];
      if (hosts.length === 0) return { present: false, count: 0, safe: true };
      const instances = hosts.map(inspect);
      return { present: true, count: instances.length, instances,
        safe: instances.every((instance) => instance.safe) };
    };
    const clippingBetween = (start, boundary) => {
      let current = start;
      while (current) {
        const style = getComputedStyle(current);
        if (['hidden', 'clip'].includes(style.overflowY) || ['hidden', 'clip'].includes(style.overflowX)) {
          return { tag: current.tagName, className: current.className,
            overflowX: style.overflowX, overflowY: style.overflowY };
        }
        if (current === boundary) break;
        current = current.parentElement;
      }
      return null;
    };
    const cropBetween = (node, boundary) => {
      if (!node) return null;
      const subject = node.getBoundingClientRect();
      let current = node.parentElement;
      while (current) {
        const style = getComputedStyle(current);
        const clipsX = ['hidden', 'clip'].includes(style.overflowX);
        const clipsY = ['hidden', 'clip'].includes(style.overflowY);
        const hasClipPath = style.clipPath && style.clipPath !== 'none';
        const rect = current.getBoundingClientRect();
        const cropped = (clipsX && (subject.left < rect.left - .5 || subject.right > rect.right + .5)) ||
          (clipsY && (subject.top < rect.top - .5 || subject.bottom > rect.bottom + .5)) || hasClipPath;
        if (cropped) {
          return { tag: current.tagName, className: current.className, overflowX: style.overflowX,
            overflowY: style.overflowY, clipPath: style.clipPath,
            rect: { x: rect.x, y: rect.y, width: rect.width, height: rect.height } };
        }
        if (current === boundary) break;
        current = current.parentElement;
      }
      return null;
    };
    const chrome = document.getElementById('codex-theme-studio-chrome');
    const mainSurface = document.querySelector('main.main-surface');
    const header = mainSurface?.querySelector(':scope > header.app-header-tint') || null;
    const homeShell = Boolean(mainSurface?.classList.contains('cts-home-shell'));
    const homeSurface = document.querySelector('.cts-home');
    const homeTopFade = homeShell ? mainSurface.querySelector('.app-shell-main-content-top-fade') : null;
    const tablist = mainSurface?.querySelector('[role="tablist"]') || null;
    const composer = document.querySelector('.composer-surface-chrome');
    const footer = composer?.closest('.sticky.bottom-0') || null;
    const fullThreadFade = footer?.querySelector(
      ':scope > .pointer-events-none.absolute.inset-x-0.bottom-0:has(> [class~="bg-gradient-to-t"])'
    ) || null;
    const statusFade = footer?.querySelector(
      '[class~="pointer-events-none"][class~="absolute"][class~="inset-x-0"][class~="-bottom-1"][class~="h-7"][class~="bg-gradient-to-t"]'
    ) || null;
    const statusWrapper = statusFade?.parentElement || null;
    const floatingPill = statusWrapper ? [...statusWrapper.children].find((candidate) => {
      if (candidate === statusFade || composer?.contains(candidate)) return false;
      const candidateDetail = detail(candidate);
      return candidateDetail.visible && Boolean(candidate.textContent?.trim());
    }) || null : null;
    const composerInput = composer?.querySelector('textarea, input, [contenteditable="true"]') || null;
    const mainDetail = detail(mainSurface);
    const headerDetail = detail(header);
    const composerDetail = detail(composer);
    const inputDetail = detail(composerInput);
    const tabDetail = detail(tablist);
    const homeFadeDetail = detail(homeTopFade);
    const fullFadeDetail = detail(fullThreadFade);
    const statusFadeDetail = detail(statusFade);
    const statusWrapperDetail = detail(statusWrapper);
    const floatingPillDetail = detail(floatingPill);
    const clippingAncestor = composer && footer ? clippingBetween(composer.parentElement, footer) : null;
    const pillClippingAncestor = floatingPill && footer ? cropBetween(floatingPill, footer) : null;
    const headerGap = mainDetail.present && headerDetail.present
      ? Math.abs(headerDetail.rect.y - mainDetail.rect.y) : null;
    const route = homeShell ? 'home' : statusFade ? 'thread-status' : footer ? 'thread' : 'main';
    const fileTrees = shadowHostReport(
      'aside[data-app-shell-focus-area="right-panel"] file-tree-container', inspectFileTree
    );
    const diffs = shadowHostReport(
      'aside[data-app-shell-focus-area="right-panel"] diffs-container', inspectDiff
    );
    const auxiliaryPanels = {
      right: panelReport('aside[data-app-shell-focus-area="right-panel"]'),
      bottom: panelReport('[data-app-shell-focus-area="bottom-panel"]'),
      summary: summaryGlassReport(),
      fileTrees,
      diffs,
    };
    const result = {
      installed: document.documentElement.classList.contains('codex-theme-studio'),
      version: window.__CODEX_THEME_STUDIO_STATE__?.version || null,
      themeId: window.__CODEX_THEME_STUDIO_STATE__?.themeId || null,
      expectedThemeId: ${JSON.stringify(expectedThemeId)},
      themeFingerprint: window.__CODEX_THEME_STUDIO_STATE__?.themeFingerprint || null,
      expectedFingerprint: ${JSON.stringify(expectedFingerprint)},
      stylePresent: Boolean(document.getElementById('codex-theme-studio-style')),
      chromePresent: Boolean(chrome),
      chromePointerEvents: chrome ? getComputedStyle(chrome).pointerEvents : null,
      sidebarVisible: visible('aside.app-shell-left-panel'),
      mainVisible: mainDetail.visible,
      composerOrMainVisible: visible('.composer-surface-chrome') || visible('[role="main"]'),
      route,
      main: mainDetail,
      header: headerDetail,
      headerGap,
      homeShell,
      homeSurfacePresent: Boolean(homeSurface),
      homeTopFade: homeFadeDetail,
      tablist: tabDetail,
      composer: composerDetail,
      composerInput: inputDetail,
      threadComposer: Boolean(footer),
      fullThreadFade: fullFadeDetail,
      statusFade: statusFadeDetail,
      statusWrapper: statusWrapperDetail,
      floatingPill: floatingPillDetail,
      clippingAncestor,
      pillClippingAncestor,
      auxiliaryPanels,
      horizontalOverflow: document.documentElement.scrollWidth > document.documentElement.clientWidth,
      viewport: { width: innerWidth, height: innerHeight },
    };
    result.themeMatches = result.themeId === result.expectedThemeId;
    result.fingerprintMatches = result.themeFingerprint === result.expectedFingerprint;
    result.headerSafe = result.header.present && result.header.visible && result.headerGap <= 0.5 &&
      Number.parseFloat(result.main.borderTopWidth || '0') === 0 && result.main.boxShadow === 'none' &&
      Number.parseFloat(result.header.borderBottomWidth || '0') === 0 && result.header.boxShadow === 'none';
    result.homeSafe = !result.homeShell ||
      (result.homeSurfacePresent && (!result.homeTopFade.present || !result.homeTopFade.visible));
    result.tablistSafe = !result.tablist.present ||
      (result.tablist.visible && result.header.backdropFilter === 'none');
    result.composerInputSafe = !composer ||
      (result.composerInput.visible && result.composerInput.pointerEvents !== 'none');
    result.threadComposerSafe = !result.threadComposer ||
      (!result.fullThreadFade.visible && !result.statusFade.visible && !result.clippingAncestor &&
        (!result.statusFade.present || (result.floatingPill.visible && !result.pillClippingAncestor)));
    result.auxPanelsSafe = result.auxiliaryPanels.right.safe && result.auxiliaryPanels.bottom.safe &&
      result.auxiliaryPanels.summary.safe && result.auxiliaryPanels.fileTrees.safe &&
      result.auxiliaryPanels.diffs.safe;
    result.pass = result.installed && result.version === ${JSON.stringify(VERSION)} && result.themeMatches &&
      result.fingerprintMatches &&
      result.stylePresent && result.chromePresent && result.chromePointerEvents === 'none' &&
      result.sidebarVisible && result.mainVisible && result.composerOrMainVisible &&
      result.headerSafe && result.homeSafe && result.tablistSafe && result.composerInputSafe &&
      result.threadComposerSafe && result.auxPanelsSafe && !result.horizontalOverflow;
    return result;
  })()`);
}

async function capture(session, output) {
  await fs.mkdir(path.dirname(output), { recursive: true });
  const screenshot = await session.send("Page.captureScreenshot", {
    format: "png",
    fromSurface: true,
    captureBeyondViewport: false,
  });
  await fs.writeFile(output, Buffer.from(screenshot.data, "base64"));
}

async function runOne(options) {
  const connected = await connectCodexTargets(options.port, options.timeoutMs);
  const loaded = options.mode === "remove" ? null : await loadPayload(options.themeDir);
  const results = [];
  let captured = false;
  for (const { target, session, identity } of connected) {
    try {
      if (options.mode === "once") await session.evaluate(loaded.payload);
      let cleanupComplete = true;
      if (options.mode === "remove") {
        cleanupComplete = await session.evaluate(`(() => {
          const state = window.__CODEX_THEME_STUDIO_STATE__;
          if (state?.cleanup) return state.cleanup();
          let orphanedInlinePatch = false;
          for (const host of document.querySelectorAll('diffs-container, file-tree-container')) {
            const shadow = host.shadowRoot;
            if (!shadow) continue;
            shadow.getElementById('codex-theme-studio-panel-style')?.remove();
            if (shadow.querySelector('[data-codex-theme-studio-inline-background]')) {
              orphanedInlinePatch = true;
            }
          }
          document.getElementById('codex-theme-studio-style')?.remove();
          document.getElementById('codex-theme-studio-chrome')?.remove();
          document.documentElement.classList.remove('codex-theme-studio');
          return !orphanedInlinePatch;
        })()`);
      }
      let result;
      if (options.mode === "remove") {
        const rendererClean = await session.evaluate(`(() => {
          if (document.documentElement.classList.contains('codex-theme-studio') ||
              document.getElementById('codex-theme-studio-style')) return false;
          for (const host of document.querySelectorAll('diffs-container, file-tree-container')) {
            const shadow = host.shadowRoot;
            if (!shadow) continue;
            if (shadow.getElementById('codex-theme-studio-panel-style') ||
                shadow.querySelector('[data-codex-theme-studio-inline-background]')) return false;
          }
          return true;
        })()`);
        result = cleanupComplete === true && rendererClean === true;
      } else {
        const deadline = Date.now() + options.timeoutMs;
        do {
          result = await verify(session, loaded.theme.id, loaded.fingerprint);
          if (result.pass) break;
          await new Promise((resolve) => setTimeout(resolve, 350));
        } while (Date.now() < deadline);
      }
      if (options.screenshot && !captured) {
        await capture(session, options.screenshot);
        captured = true;
      }
      results.push({ targetId: target.id, identity, result });
    } finally {
      session.close();
    }
  }
  const pass = results.length > 0 && results.every((item) => options.mode === "remove" ? item.result === true : item.result?.pass);
  console.log(JSON.stringify({ pass, mode: options.mode, version: VERSION, port: options.port, results }, null, 2));
  if (!pass) process.exitCode = 2;
}

async function runWatch(options) {
  const loaded = await loadPayload(options.themeDir);
  const sessions = new Map();
  let stopping = false;
  const stop = () => { stopping = true; };
  process.on("SIGINT", stop);
  process.on("SIGTERM", stop);
  while (!stopping) {
    try {
      const targets = await listTargets(options.port);
      const active = new Set(targets.map((target) => target.id));
      for (const [id, session] of sessions) {
        if (!active.has(id) || session.closed) {
          session.close();
          sessions.delete(id);
        }
      }
      for (const target of targets) {
        if (sessions.has(target.id)) continue;
        let session;
        try {
          session = await new CdpSession(target, options.port).open();
          const identity = await probe(session);
          if (!identity.codex) {
            session.close();
            continue;
          }
          session.on("Page.loadEventFired", () => {
            setTimeout(() => session.evaluate(loaded.payload).catch((error) => console.error(error.message)), 250);
          });
          await session.evaluate(loaded.payload);
          sessions.set(target.id, session);
        } catch (error) {
          session?.close();
          console.error(`[codex-theme-studio] ${error.message}`);
        }
      }
    } catch (error) {
      console.error(`[codex-theme-studio] ${error.message}`);
    }
    await new Promise((resolve) => setTimeout(resolve, 900));
  }
  for (const session of sessions.values()) session.close();
}

try {
  const options = parseArgs(process.argv.slice(2));
  if (options.mode === "check") {
    const loaded = await loadPayload(options.themeDir);
    console.log(JSON.stringify({
      pass: true,
      version: VERSION,
      themeId: loaded.theme.id,
      themeName: loaded.theme.name,
      themeFingerprint: loaded.fingerprint,
      imageBytes: loaded.imageBytes,
      payloadBytes: loaded.payloadBytes,
    }, null, 2));
  } else if (options.mode === "watch") {
    await runWatch(options);
  } else {
    await runOne(options);
  }
} catch (error) {
  console.error(`[codex-theme-studio] ${error.stack || error.message}`);
  process.exitCode = 1;
}
