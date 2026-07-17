((cssText, artDataUrl, themeConfig, version, fingerprint) => {
  const STATE_KEY = "__CODEX_THEME_STUDIO_STATE__";
  const STYLE_ID = "codex-theme-studio-style";
  const CHROME_ID = "codex-theme-studio-chrome";
  const SHADOW_STYLE_ID = "codex-theme-studio-panel-style";
  const SHADOW_INLINE_MARKER = "data-codex-theme-studio-inline-background";
  const SHADOW_HOST_SELECTOR = [
    'aside[data-app-shell-focus-area="right-panel"] diffs-container',
    'aside[data-app-shell-focus-area="right-panel"] file-tree-container',
  ].join(", ");
  const THEME = themeConfig && typeof themeConfig === "object" ? themeConfig : {};
  const root = document.documentElement;

  const previous = window[STATE_KEY];
  const shadowInlineSnapshots = previous?.shadowInlineSnapshots instanceof Map
    ? previous.shadowInlineSnapshots
    : new Map();
  const shadowHosts = previous?.shadowHosts instanceof Set
    ? previous.shadowHosts
    : new Set();
  previous?.observer?.disconnect();
  if (previous?.timer) clearInterval(previous.timer);
  if (previous?.scheduled) clearTimeout(previous.scheduled);
  if (previous?.resizeHandler) removeEventListener("resize", previous.resizeHandler);
  if (previous?.artUrl) URL.revokeObjectURL(previous.artUrl);

  const toBlobUrl = (dataUrl) => {
    const comma = dataUrl.indexOf(",");
    const mime = /^data:([^;,]+)/.exec(dataUrl)?.[1] || "image/png";
    const binary = atob(dataUrl.slice(comma + 1));
    const bytes = new Uint8Array(binary.length);
    for (let index = 0; index < binary.length; index += 1) bytes[index] = binary.charCodeAt(index);
    return URL.createObjectURL(new Blob([bytes], { type: mime }));
  };

  const hexRgb = (hex, fallback) => {
    const source = /^#[0-9a-f]{6}$/i.test(hex || "") ? hex : fallback;
    const value = Number.parseInt(source.slice(1), 16);
    return `${value >> 16}, ${(value >> 8) & 255}, ${value & 255}`;
  };

  const cssString = (input) => JSON.stringify(String(input ?? ""));
  const artUrl = toBlobUrl(artDataUrl);

  const SHADOW_PANEL_CSS = {
    "DIFFS-CONTAINER": `
      :host { background: transparent !important; background-color: transparent !important; }
      pre[data-file], code[data-code] {
        background: transparent !important;
        background-color: transparent !important;
      }
      [data-gutter] {
        --diffs-bg: transparent !important;
        background-color: transparent !important;
      }
    `,
    "FILE-TREE-CONTAINER": `
      :host {
        --trees-bg-override: transparent !important;
        --color-token-main-surface-primary: transparent !important;
        background: transparent !important;
        background-color: transparent !important;
      }
      [data-file-tree-virtualized-list="true"] {
        background: transparent !important;
        background-color: transparent !important;
      }
    `,
  };

  const patchShadowBaseBackground = (node) => {
    if (!shadowInlineSnapshots.has(node)) {
      shadowInlineSnapshots.set(node, {
        backgroundColor: node.style.getPropertyValue("background-color"),
        backgroundColorPriority: node.style.getPropertyPriority("background-color"),
        markerPresent: node.hasAttribute(SHADOW_INLINE_MARKER),
        markerValue: node.getAttribute(SHADOW_INLINE_MARKER),
      });
    }
    node.setAttribute(SHADOW_INLINE_MARKER, "");
    node.style.setProperty("background-color", "transparent", "important");
  };

  const restoreShadowBaseBackground = (node, snapshot) => {
    if (snapshot.backgroundColor) {
      node.style.setProperty("background-color", snapshot.backgroundColor, snapshot.backgroundColorPriority);
    } else {
      node.style.removeProperty("background-color");
    }
    if (snapshot.markerPresent) {
      node.setAttribute(SHADOW_INLINE_MARKER, snapshot.markerValue ?? "");
    } else {
      node.removeAttribute(SHADOW_INLINE_MARKER);
    }
  };

  const restoreShadowBaseBackgrounds = () => {
    for (const [node, snapshot] of shadowInlineSnapshots) {
      restoreShadowBaseBackground(node, snapshot);
    }
    shadowInlineSnapshots.clear();
  };

  const pruneShadowState = (eligibleHosts, eligibleBaseNodes) => {
    for (const host of shadowHosts) {
      if (host.isConnected && eligibleHosts.has(host)) continue;
      host.shadowRoot?.getElementById(SHADOW_STYLE_ID)?.remove();
      shadowHosts.delete(host);
    }
    for (const [node, snapshot] of shadowInlineSnapshots) {
      const owner = node.getRootNode()?.host;
      if (node.isConnected && eligibleHosts.has(owner) && eligibleBaseNodes.has(node)) continue;
      restoreShadowBaseBackground(node, snapshot);
      shadowInlineSnapshots.delete(node);
    }
  };

  /** Patch only open Shadow DOM base surfaces. Vendor row/diff state tokens
      remain intact so selection, hover, active lines, and diff colors survive. */
  const ensureShadowPanelStyles = () => {
    const eligibleHosts = new Set(document.querySelectorAll(SHADOW_HOST_SELECTOR));
    const eligibleBaseNodes = new Set();
    for (const host of eligibleHosts) {
      if (host.tagName !== "DIFFS-CONTAINER" || !host.shadowRoot) continue;
      host.shadowRoot.querySelectorAll("pre[data-file], code[data-code]").forEach((node) => {
        eligibleBaseNodes.add(node);
      });
    }
    pruneShadowState(eligibleHosts, eligibleBaseNodes);
    for (const host of eligibleHosts) {
      const shadow = host.shadowRoot;
      const shadowCss = SHADOW_PANEL_CSS[host.tagName];
      if (!shadow || !shadowCss) continue;
      shadowHosts.add(host);
      let style = shadow.getElementById(SHADOW_STYLE_ID);
      if (!style) {
        style = document.createElement("style");
        style.id = SHADOW_STYLE_ID;
        shadow.appendChild(style);
      }
      if (style.dataset.version !== version || style.textContent !== shadowCss) {
        style.textContent = shadowCss;
        style.dataset.version = version;
      }
      if (host.tagName === "DIFFS-CONTAINER") {
        shadow.querySelectorAll("pre[data-file], code[data-code]").forEach((node) => {
          if (shadowInlineSnapshots.has(node) || getComputedStyle(node).backgroundColor !== "rgba(0, 0, 0, 0)") {
            patchShadowBaseBackground(node);
          }
        });
      }
    }
  };

  const detectShell = () => {
    const tokens = `${root.className || ""} ${document.body?.className || ""}`.toLowerCase();
    if (/\b(?:dark|theme-dark|appearance-dark)\b/.test(tokens)) return "dark";
    if (/\b(?:light|theme-light|appearance-light)\b/.test(tokens)) return "light";
    const dataTheme = [
      root.dataset.theme,
      root.dataset.appearance,
      root.dataset.colorMode,
      document.body?.dataset.theme,
    ].filter(Boolean).join(" ").toLowerCase();
    if (dataTheme.includes("dark")) return "dark";
    if (dataTheme.includes("light")) return "light";
    try {
      const scheme = getComputedStyle(root).colorScheme;
      if (scheme === "dark" || scheme === "light") return scheme;
      return matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light";
    } catch {
      return "dark";
    }
  };

  const setVariables = () => {
    const colors = THEME.colors || {};
    const effects = THEME.effects || {};
    const mainOpacity = Number.isFinite(effects.mainOpacity) ? effects.mainOpacity : 0.30;
    const clampOpacity = (value) => Math.min(0.92, Math.max(0.04, value));
    root.style.setProperty("--cts-art", `url("${artUrl}")`);
    root.style.setProperty("--cts-bg-rgb", hexRgb(colors.background, "#071525"));
    root.style.setProperty("--cts-panel-rgb", hexRgb(colors.panel, "#10243a"));
    root.style.setProperty("--cts-text", colors.text || "#f4f8ff");
    root.style.setProperty("--cts-muted", colors.muted || "#b4c3d8");
    root.style.setProperty("--cts-accent", colors.accent || "#7c9cff");
    root.style.setProperty("--cts-secondary", colors.secondary || "#56d6c9");
    root.style.setProperty("--cts-highlight", colors.highlight || "#ffb35c");
    root.style.setProperty("--cts-sidebar-opacity", String(effects.sidebarOpacity ?? 0.52));
    root.style.setProperty("--cts-main-opacity", String(mainOpacity));
    root.style.setProperty("--cts-header-opacity", String(effects.headerOpacity ?? 0.30));
    root.style.setProperty("--cts-thread-opacity", String(clampOpacity(mainOpacity * 0.60)));
    root.style.setProperty("--cts-thread-fade-opacity", String(clampOpacity(mainOpacity * 0.20)));
    root.style.setProperty("--cts-composer-opacity", String(clampOpacity(mainOpacity + 0.34)));
    root.style.setProperty("--cts-light-thread-opacity", String(clampOpacity(mainOpacity * 0.70)));
    root.style.setProperty("--cts-blur", `${effects.blur ?? 7}px`);
    root.style.setProperty("--cts-background-position", effects.backgroundPosition || "center center");
    root.style.setProperty("--cts-theme-name", cssString(THEME.name || "Personal Codex Theme"));
    root.style.setProperty("--cts-tagline", cssString(THEME.tagline || ""));
    root.dataset.ctsMotion = effects.motion || "subtle";
    root.dataset.ctsShell = detectShell();
  };

  const ensureChrome = (shellMain, home) => {
    let chrome = document.getElementById(CHROME_ID);
    if (!chrome || chrome.parentElement !== document.body) {
      chrome?.remove();
      chrome = document.createElement("div");
      chrome.id = CHROME_ID;
      chrome.setAttribute("aria-hidden", "true");
      chrome.innerHTML = `
        <div class="cts-brand">
          <span class="cts-brand-mark">◉</span>
          <span><b></b><small></small></span>
        </div>
        <div class="cts-status"><i></i><span></span></div>
        <div class="cts-quote"></div>
        <div class="cts-particles"><i></i><i></i><i></i><i></i><i></i><i></i></div>`;
      document.body.appendChild(chrome);
    }
    chrome.querySelector(".cts-brand b").textContent = THEME.name || "Personal Codex Theme";
    chrome.querySelector(".cts-brand small").textContent = THEME.brandSubtitle || "CODEX THEME STUDIO";
    chrome.querySelector(".cts-status span").textContent = THEME.statusText || "THEME ACTIVE";
    chrome.querySelector(".cts-quote").textContent = THEME.quote || "";
    const box = shellMain.getBoundingClientRect();
    chrome.style.left = `${Math.round(box.left)}px`;
    chrome.style.top = `${Math.round(box.top)}px`;
    chrome.style.width = `${Math.round(box.width)}px`;
    chrome.style.height = `${Math.round(box.height)}px`;
    chrome.classList.toggle("cts-home-shell", Boolean(home));
  };

  const ensure = () => {
    if (!document.body || !root) return;
    root.classList.add("codex-theme-studio");
    setVariables();

    let style = document.getElementById(STYLE_ID);
    if (!style) {
      style = document.createElement("style");
      style.id = STYLE_ID;
      (document.head || root).appendChild(style);
    }
    if (style.dataset.version !== version || style.textContent !== cssText) {
      style.textContent = cssText;
      style.dataset.version = version;
    }

    const shellMain = document.querySelector("main.main-surface") || document.querySelector("main");
    const homeIndicator = document.querySelector('[data-testid="home-icon"]');
    const home = homeIndicator?.closest('[role="main"]') ||
      [...document.querySelectorAll('[role="main"]')].find((candidate) =>
        candidate.querySelector('[data-feature="game-source"]') &&
        candidate.querySelector('.group\\/home-suggestions')) || null;
    document.querySelectorAll(".cts-home").forEach((candidate) => {
      if (candidate !== home) candidate.classList.remove("cts-home");
    });
    home?.classList.add("cts-home");
    shellMain?.classList.toggle("cts-home-shell", Boolean(home));
    ensureShadowPanelStyles();
    if (shellMain) ensureChrome(shellMain, home);
  };

  const cleanup = () => {
    const state = window[STATE_KEY];
    state?.observer?.disconnect();
    if (state?.timer) clearInterval(state.timer);
    if (state?.scheduled) clearTimeout(state.scheduled);
    if (state?.resizeHandler) removeEventListener("resize", state.resizeHandler);
    for (const host of new Set([
      ...shadowHosts,
      ...document.querySelectorAll(SHADOW_HOST_SELECTOR),
    ])) {
      host.shadowRoot?.getElementById(SHADOW_STYLE_ID)?.remove();
    }
    shadowHosts.clear();
    restoreShadowBaseBackgrounds();
    document.querySelectorAll(".cts-home, .cts-home-shell").forEach((node) => {
      node.classList.remove("cts-home", "cts-home-shell");
    });
    document.getElementById(STYLE_ID)?.remove();
    document.getElementById(CHROME_ID)?.remove();
    root.classList.remove("codex-theme-studio");
    delete root.dataset.ctsMotion;
    delete root.dataset.ctsShell;
    [
      "--cts-art", "--cts-bg-rgb", "--cts-panel-rgb", "--cts-text", "--cts-muted",
      "--cts-accent", "--cts-secondary", "--cts-highlight", "--cts-sidebar-opacity",
      "--cts-main-opacity", "--cts-header-opacity", "--cts-thread-opacity", "--cts-thread-fade-opacity",
      "--cts-composer-opacity", "--cts-light-thread-opacity", "--cts-blur",
      "--cts-background-position", "--cts-theme-name", "--cts-tagline",
    ].forEach((name) => root.style.removeProperty(name));
    if (state?.artUrl) URL.revokeObjectURL(state.artUrl);
    delete window[STATE_KEY];
    return true;
  };

  let scheduled = null;
  const schedule = () => {
    if (scheduled) clearTimeout(scheduled);
    scheduled = setTimeout(() => {
      scheduled = null;
      if (window[STATE_KEY]) window[STATE_KEY].scheduled = null;
      ensure();
    }, 180);
    if (window[STATE_KEY]) window[STATE_KEY].scheduled = scheduled;
  };
  const observer = new MutationObserver(schedule);
  observer.observe(root, {
    childList: true,
    subtree: true,
    attributes: true,
    attributeFilter: ["class", "data-theme", "data-appearance", "data-color-mode"],
  });
  const timer = setInterval(ensure, 4000);
  const resizeHandler = schedule;
  addEventListener("resize", resizeHandler, { passive: true });

  window[STATE_KEY] = {
    cleanup,
    ensure,
    observer,
    timer,
    scheduled,
    resizeHandler,
    artUrl,
    version,
    themeId: THEME.id || "custom",
    themeFingerprint: fingerprint,
    shadowInlineSnapshots,
    shadowHosts,
  };
  ensure();
  return { installed: true, version, themeId: THEME.id || "custom", themeFingerprint: fingerprint };
})(__CTS_CSS_JSON__, __CTS_ART_JSON__, __CTS_THEME_JSON__, __CTS_VERSION_JSON__, __CTS_FINGERPRINT_JSON__)
