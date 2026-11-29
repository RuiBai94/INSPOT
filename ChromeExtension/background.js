// INSPOT MV3 Service Worker
// All network traffic to 127.0.0.1:41597 stays inside the service worker to avoid Chrome Private Network Access blocks.

const API_BASE = "http://127.0.0.1:41597";
const ALARM_REFRESH_MENUS = "inspo-refresh-menus";
const COLLECTIONS_CACHE_MS = 30_000;


let cachedCollections = [];
let cachedCollectionsAt = 0;
let lastMenuHash = "";

// MARK: - Local API Helper

async function api(path, body = null, timeoutMs = 8000) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const opts = {
      method: body ? "POST" : "GET",
      headers: body ? { "Content-Type": "application/json" } : {},
      body: body ? JSON.stringify(body) : undefined,
      signal: controller.signal
    };
    const res = await fetch(`${API_BASE}${path}`, opts);
    const data = await res.json().catch(() => ({}));
    return { ok: res.ok, status: res.status, data };
  } finally {
    clearTimeout(timer);
  }
}

async function fetchCollections(force = false) {
  const now = Date.now();
  if (!force && cachedCollections.length > 0 && now - cachedCollectionsAt < COLLECTIONS_CACHE_MS) {
    return cachedCollections;
  }
  try {
    const res = await api("/api/collections", null, 4000);
    if (res.ok && Array.isArray(res.data)) {
      cachedCollections = res.data;
      cachedCollectionsAt = now;
    }
  } catch {
    // App may not be running; keep last known list.
  }
  return cachedCollections;
}

// MARK: - Context Menus

async function rebuildContextMenus(force = false) {
  const collections = await fetchCollections(force);
  const hash = JSON.stringify(collections);
  if (!force && hash === lastMenuHash && lastMenuHash !== "") {
    return;
  }
  lastMenuHash = hash;

  await new Promise((resolve) => chrome.contextMenus.removeAll(resolve));

  const create = (props) =>
    new Promise((resolve) => {
      chrome.contextMenus.create(props, () => {
        void chrome.runtime.lastError;
        resolve();
      });
    });

  // Image collection works on ["image", "link", "page"] so Behance / Pinterest / Dribbble link overlays ALWAYS work!
  await create({
    id: "collect-image",
    title: "收集图片到 INSPOT",
    contexts: ["image", "link", "page"]
  });

  await create({
    id: "collect-to",
    title: "收集图片到文件夹",
    contexts: ["image", "link", "page"]
  });

  await create({
    id: "collect-to:uncategorized",
    parentId: "collect-to",
    title: "未分类",
    contexts: ["image", "link", "page"]
  });

  for (const col of collections.slice(0, 40)) {
    const indent = "　".repeat(Math.min(col.depth || 0, 5));
    await create({
      id: `collect-to:${col.id}`,
      parentId: "collect-to",
      title: `${indent}${col.name}`,
      contexts: ["image", "link", "page"]
    });
  }


  // Top-level one-click "保存到灵感站" (no submenu!) on any webpage or link
  await create({
    id: "save-site",
    title: "保存到灵感站",
    contexts: ["page", "link", "selection", "image"]
  });
}

chrome.runtime.onInstalled.addListener(() => {
  chrome.alarms.create(ALARM_REFRESH_MENUS, { periodInMinutes: 1 });
  rebuildContextMenus(true);
});

chrome.runtime.onStartup.addListener(() => {
  chrome.alarms.create(ALARM_REFRESH_MENUS, { periodInMinutes: 1 });
  rebuildContextMenus(true);
});

chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === ALARM_REFRESH_MENUS) {
    rebuildContextMenus(false);
  }
});

// MARK: - Content Script Query & Notifications

async function getLastContextMedia(tabId) {
  if (!tabId) return null;
  try {
    return await chrome.tabs.sendMessage(tabId, { type: "getLastContextMedia" });
  } catch {
    return null;
  }
}

async function notifyTab(tabId, text, kind = "info") {
  if (!tabId) return;
  try {
    await chrome.tabs.sendMessage(tabId, { type: "toast", text, kind });
  } catch {
    // Restricted page where content script cannot run.
  }
}

function launchSchemeFallback(tabId, host, paramsObj) {
  const params = new URLSearchParams();
  for (const [k, v] of Object.entries(paramsObj)) {
    if (v !== undefined && v !== null && v !== "") {
      params.set(k, String(v));
    }
  }
  const url = `inspo://${host}?${params.toString()}`;
  if (tabId) {
    chrome.tabs.update(tabId, { url });
  }
}

async function handleCollectImage(payload, tabId) {
  try {
    const res = await api("/api/collect-image", payload, 50_000);
    if (res.ok && res.data?.ok) {
      const col = res.data.collection ? `「${res.data.collection}」` : "INSPOT";
      const msg = res.data.duplicate ? `素材已在 ${col} 中` : `已收集到 ${col}`;
      await notifyTab(tabId, msg, "success");
      return { ok: true, data: res.data };
    }
    const errMsg = res.data?.error || "图片收集失败";
    await notifyTab(tabId, errMsg, "error");
    return { ok: false, error: errMsg };
  } catch {
    await notifyTab(tabId, "正在启动 INSPOT…", "info");
    launchSchemeFallback(tabId, "add", {
      url: payload.url,
      page: payload.pageUrl,
      link: payload.linkUrl,
      title: payload.title,
      alt: payload.alt,
      srcset: payload.srcset,
      collection: payload.collectionId
    });
    return { ok: false, fallback: true };
  }
}


async function captureVisibleTabScreenshot(windowId) {
  try {
    return await chrome.tabs.captureVisibleTab(windowId ?? null, { format: "jpeg", quality: 82 });
  } catch {
    return null;
  }
}

async function handleSaveSite(payload, tabId, windowId) {
  try {
    let screenshotDataUrl = payload.screenshotDataUrl || null;
    if (!screenshotDataUrl && payload.captureTab !== false) {
      screenshotDataUrl = await captureVisibleTabScreenshot(windowId);
    }
    const res = await api("/api/collect-site", {
      url: payload.url,
      title: payload.title || "",
      subtitle: payload.subtitle || "",
      categoryTag: payload.categoryTag || "",
      screenshotDataUrl
    }, 15_000);

    if (res.ok && res.data?.ok) {
      const msg = res.data.duplicate ? "网站已在灵感站中" : "已保存到灵感站";
      await notifyTab(tabId, msg, "success");
      return { ok: true, data: res.data };
    }
    const errMsg = res.data?.error || "保存网站失败";
    await notifyTab(tabId, errMsg, "error");
    return { ok: false, error: errMsg };
  } catch {
    await notifyTab(tabId, "正在启动 INSPOT…", "info");
    launchSchemeFallback(tabId, "site", {
      url: payload.url,
      title: payload.title
    });
    return { ok: false, fallback: true };
  }
}


// MARK: - Context Menu Click Handler

chrome.contextMenus.onClicked.addListener(async (info, tab) => {
  const tabId = tab?.id;
  const pageUrl = info.pageUrl || tab?.url || "";
  const title = tab?.title || "";

  // 0. One-click Save Website to 「灵感站」 (top-level item, no submenu)
  if (info.menuItemId === "save-site") {
    const targetUrl = pageUrl;
    if (!targetUrl || !/^https?:\/\//i.test(targetUrl)) {
      await notifyTab(tabId, "当前页面不是可收藏的网页", "error");
      return;
    }
    await handleSaveSite({
      url: targetUrl,
      title,
      captureTab: true
    }, tabId, tab?.windowId);
    return;
  }

  const ctx = await getLastContextMedia(tabId);

  // 1. Collect image (direct or pierced through Behance/Pinterest overlay)
  if (info.menuItemId === "collect-image" || (typeof info.menuItemId === "string" && info.menuItemId.startsWith("collect-to:"))) {
    let collectionId = null;
    if (info.menuItemId.startsWith("collect-to:")) {
      const rawId = info.menuItemId.slice("collect-to:".length);
      collectionId = rawId === "uncategorized" ? null : rawId;
    }

    const imageUrl = (info.mediaType === "image" && info.srcUrl) ? info.srcUrl : ctx?.image?.url;
    if (!imageUrl) {
      await notifyTab(tabId, "鼠标位置未检测到图片，请右键图片或直接拖拽收集", "error");
      return;
    }

    await handleCollectImage({
      url: imageUrl,
      srcset: ctx?.image?.srcset || "",
      alt: ctx?.image?.alt || "",
      pageUrl,
      linkUrl: info.linkUrl || ctx?.linkUrl || "",
      title,
      collectionId
    }, tabId);
    return;
  }

});

// MARK: - Message Bridge (content.js & popup.js)

chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  const tabId = sender?.tab?.id || message.tabId;

  if (message.type === "ping") {
    api("/api/ping", null, 3000)
      .then((res) => sendResponse({ connected: res.ok, info: res.data }))
      .catch(() => sendResponse({ connected: false }));
    return true;
  }

  if (message.type === "getCollections") {
    fetchCollections(Boolean(message.force))
      .then((cols) => sendResponse({ collections: cols }))
      .catch(() => sendResponse({ collections: cachedCollections }));
    return true;
  }

  if (message.type === "collectImage") {
    handleCollectImage(message.payload, tabId).then(sendResponse);
    return true;
  }


  if (message.type === "saveSite") {
    handleSaveSite(message.payload, tabId, sender?.tab?.windowId ?? message.windowId).then(sendResponse);
    return true;
  }

  return false;
});
