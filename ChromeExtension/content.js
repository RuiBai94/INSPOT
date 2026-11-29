// INSPOT Content Script — Universal Eagle-Style Drag-to-Collect across ALL Websites
// Works identically on Pinterest, Behance, Dribbble, Xiaohongshu, Huaban, ArtStation, Unsplash, X, blogs, etc.
// Supports both native HTML5 drag AND a seamless pointer-drag fallback for sites that disable native drag or use CSS background-image.
(() => {
  if (window.__inspotInjected) return;
  window.__inspotInjected = true;

  let dragPanelEnabled = true;
  let cachedCollections = [];

  chrome.storage?.sync?.get({ dragPanelEnabled: true }, (res) => {
    dragPanelEnabled = res.dragPanelEnabled !== false;
  });
  chrome.storage?.onChanged?.addListener((changes, area) => {
    if (area === "sync" && changes.dragPanelEnabled) {
      dragPanelEnabled = changes.dragPanelEnabled.newValue !== false;
    }
  });

  function warmCollections() {
    try {
      chrome.runtime.sendMessage({ type: "getCollections" }, (resp) => {
        if (!chrome.runtime.lastError && Array.isArray(resp?.collections)) {
          cachedCollections = resp.collections;
        }
      });
    } catch {
      // Extension context may be invalidated after reload.
    }
  }
  warmCollections();
  window.addEventListener("focus", warmCollections);
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "visible") warmCollections();
  });


  // MARK: - Universal Media Detection

  function extractBgImageURL(el) {
    if (!(el instanceof Element)) return null;
    const bg = getComputedStyle(el).backgroundImage;
    if (!bg || bg === "none") return null;
    const m = bg.match(/url\(["']?(https?:\/\/[^"')]+|data:image\/[^"')]+)["']?\)/i);
    return m ? m[1] : null;
  }

  function isBigEnough(el) {
    const rect = el.getBoundingClientRect();
    if (el.tagName === "IMG") {
      const w = Math.max(el.naturalWidth || 0, rect.width || 0);
      const h = Math.max(el.naturalHeight || 0, rect.height || 0);
      return w >= 60 && h >= 60;
    }
    return rect.width >= 60 && rect.height >= 60;
  }

  function rectContainsPoint(rect, x, y, pad = 12) {
    return x >= rect.left - pad && x <= rect.right + pad && y >= rect.top - pad && y <= rect.bottom + pad;
  }

  function imageURLFromElement(img) {
    return (
      img.currentSrc ||
      img.src ||
      img.getAttribute("data-src") ||
      img.getAttribute("data-original") ||
      img.getAttribute("data-lazy-src") ||
      ""
    );
  }

  function findBestImage(x, y, target) {
    const candidates = [];

    if (target instanceof HTMLImageElement) {
      candidates.push(target);
    }

    if (typeof x === "number" && typeof y === "number") {
      for (const el of document.elementsFromPoint(x, y)) {
        if (el === hostEl) continue;
        if (el.tagName === "IMG") {
          candidates.push(el);
        } else if (el.tagName === "PICTURE") {
          const inner = el.querySelector("img");
          if (inner) candidates.push(inner);
        }
      }
    }

    let node = target instanceof Element ? target : null;
    for (let depth = 0; depth < 4 && node; depth++) {
      for (const img of node.querySelectorAll("img")) {
        if (typeof x !== "number" || typeof y !== "number" || rectContainsPoint(img.getBoundingClientRect(), x, y)) {
          candidates.push(img);
        }
      }
      node = node.parentElement;
    }

    const seen = new Set();
    for (const img of candidates) {
      if (seen.has(img)) continue;
      seen.add(img);
      const url = imageURLFromElement(img);
      if (!url || url.startsWith("data:image/svg+xml")) continue;
      if (!isBigEnough(img)) continue;
      return { url, srcset: img.srcset || "", alt: img.alt || "", element: img };
    }

    // Fallback: CSS background-image at cursor (Instagram, Xiaohongshu, portfolio sites, etc.)
    if (typeof x === "number" && typeof y === "number") {
      for (const el of document.elementsFromPoint(x, y)) {
        if (el === hostEl) continue;
        const bgUrl = extractBgImageURL(el);
        if (bgUrl && isBigEnough(el)) {
          return { url: bgUrl, srcset: "", alt: el.getAttribute("aria-label") || "", element: el };
        }
      }
    }
    return null;
  }


  function findEnclosingLink(x, y, target, mediaEl) {
    const el = mediaEl || (target instanceof Element ? target : null);
    const direct = el?.closest?.("a[href]")?.href;
    if (direct) return direct;
    if (typeof x === "number" && typeof y === "number") {
      for (const node of document.elementsFromPoint(x, y)) {
        if (node === hostEl) continue;
        const a = node.closest?.("a[href]");
        if (a?.href) return a.href;
      }
    }
    return "";
  }

  // Convert blob: image URLs to data:image/png so INSPOT can save them from any web app.
  function resolveBlobImageIfNeeded(url, imgEl) {
    if (!url || !url.startsWith("blob:")) return url;
    try {
      if (imgEl instanceof HTMLImageElement && imgEl.naturalWidth > 0 && imgEl.naturalHeight > 0) {
        const canvas = document.createElement("canvas");
        canvas.width = imgEl.naturalWidth;
        canvas.height = imgEl.naturalHeight;
        canvas.getContext("2d").drawImage(imgEl, 0, 0);
        return canvas.toDataURL("image/png");
      }
    } catch {
      // Tainted canvas fallback: return original URL.
    }
    return url;
  }

  let lastContextMedia = null;
  document.addEventListener(
    "contextmenu",
    (e) => {
      const img = findBestImage(e.clientX, e.clientY, e.target);
      const linkUrl = findEnclosingLink(e.clientX, e.clientY, e.target, img?.element);
      lastContextMedia = {
        timestamp: Date.now(),
        pageUrl: location.href,
        title: document.title || "",
        linkUrl,
        image: img ? { url: resolveBlobImageIfNeeded(img.url, img.element), srcset: img.srcset, alt: img.alt } : null
      };
    },
    true
  );

  // MARK: - Closed Shadow DOM Host (Toast + Cursor-Anchored Eagle Classifier Card + Ghost Thumbnail)

  let hostEl = null;
  let shadow = null;
  let toastEl = null;
  let cardEl = null;
  let ghostEl = null;
  let toastTimer = null;
  let activeDragPayload = null;
  let folderRowElements = [];
  let expandedBranchIds = new Set();
  let folderById = new Map();
  let folderChildrenMap = new Map();
  let hoverExpandTimer = null;
  let hoverCollapseTimer = null;
  let currentHoverFolderId = undefined; // undefined = none, null = quick-collect, string = folderId

  function ensureShadow() {
    if (shadow) return shadow;
    hostEl = document.createElement("div");
    hostEl.id = "inspot-overlay-host";
    hostEl.style.cssText = "position:fixed;inset:0;pointer-events:none;z-index:2147483647;";
    shadow = hostEl.attachShadow({ mode: "closed" });

    const style = document.createElement("style");
    style.textContent = `
      * { box-sizing: border-box; font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", sans-serif; }
      .inspo-toast {
        position: fixed;
        right: 22px;
        bottom: 22px;
        padding: 10px 18px;
        border-radius: 999px;
        font-size: 13px;
        font-weight: 500;
        color: #fff;
        background: rgba(28, 28, 30, 0.90);
        backdrop-filter: blur(22px) saturate(180%);
        -webkit-backdrop-filter: blur(22px) saturate(180%);
        box-shadow: 0 10px 30px rgba(0, 0, 0, 0.28), 0 0 0 0.5px rgba(255, 255, 255, 0.18) inset;
        opacity: 0;
        transform: translateY(10px) scale(0.96);
        transition: opacity 0.18s ease, transform 0.22s cubic-bezier(0.2, 0.9, 0.3, 1);
        pointer-events: none;
        max-width: 360px;
      }
      .inspo-toast.visible { opacity: 1; transform: translateY(0) scale(1); }
      .inspo-toast.error { background: rgba(196, 36, 36, 0.92); }

      .inspo-ghost {
        position: fixed;
        width: 44px;
        height: 44px;
        border-radius: 9px;
        object-fit: cover;
        box-shadow: 0 6px 18px rgba(0, 0, 0, 0.22), 0 0 0 1.5px rgba(0, 122, 255, 0.65);
        pointer-events: none;
        opacity: 0;
        transform: translate(-50%, -50%) scale(0.92);
        transition: opacity 0.1s ease;
        z-index: 2;
      }
      .inspo-ghost.visible { opacity: 0.34; }

      /* Cursor-anchored Eagle-style floating drop card */
      .inspo-card {
        position: fixed;
        width: 292px;
        max-height: 420px;
        border-radius: 16px;
        background: rgba(248, 248, 250, 0.93);
        color: #1c1c1e;
        backdrop-filter: blur(26px) saturate(190%);
        -webkit-backdrop-filter: blur(26px) saturate(190%);
        box-shadow: 0 20px 56px rgba(0, 0, 0, 0.28), 0 0 0 1px rgba(0, 0, 0, 0.08);
        display: flex;
        flex-direction: column;
        overflow: hidden;
        pointer-events: none;
        opacity: 0;
        transform: scale(0.94);
        transition: opacity 0.14s ease, transform 0.16s cubic-bezier(0.2, 0.9, 0.3, 1);
      }
      @media (prefers-color-scheme: dark) {
        .inspo-card {
          background: rgba(30, 30, 34, 0.93);
          color: #f5f5f7;
          box-shadow: 0 20px 56px rgba(0, 0, 0, 0.55), 0 0 0 1px rgba(255, 255, 255, 0.14);
        }
      }
      .inspo-card.open {
        opacity: 1;
        transform: scale(1);
        pointer-events: auto;
      }

      .inspo-card-head {
        display: flex;
        align-items: center;
        gap: 10px;
        padding: 11px 12px;
        border-bottom: 1px solid rgba(128, 128, 128, 0.18);
        background: rgba(128, 128, 128, 0.05);
      }
      .inspo-mini-thumb {
        width: 40px;
        height: 40px;
        border-radius: 8px;
        object-fit: cover;
        flex-shrink: 0;
        background: rgba(128, 128, 128, 0.18);
      }
      .inspo-head-text { flex: 1; min-width: 0; }
      .inspo-head-title { font-size: 13px; font-weight: 600; line-height: 1.25; }
      .inspo-head-sub { font-size: 11px; opacity: 0.65; margin-top: 2px; }

      .inspo-folder-list {
        flex: 1;
        overflow-y: auto;
        padding: 8px;
        display: flex;
        flex-direction: column;
        gap: 4px;
      }
      .inspo-node {
        display: flex;
        flex-direction: column;
        flex-shrink: 0;
      }
      .inspo-children {
        display: none;
        flex-direction: column;
        gap: 4px;
        margin-top: 4px;
      }
      .inspo-children.expanded {
        display: flex;
        animation: inspoSlideIn 0.14s cubic-bezier(0.2, 0.9, 0.3, 1);
      }
      @keyframes inspoSlideIn {
        from { opacity: 0; transform: translateY(-4px); }
        to { opacity: 1; transform: translateY(0); }
      }
      .inspo-row {
        height: 36px;
        padding: 0 10px 0 12px;
        border-radius: 9px;
        font-size: 13px;
        font-weight: 500;
        display: flex;
        align-items: center;
        gap: 7px;
        border: 1.5px dashed transparent;
        background: rgba(128, 128, 128, 0.07);
        transition: background 0.1s ease, border-color 0.1s ease, color 0.1s ease, transform 0.1s ease;
        user-select: none;
        flex-shrink: 0;
      }
      .inspo-row.child {
        height: 33px;
        font-size: 12.5px;
        background: rgba(128, 128, 128, 0.045);
      }
      .inspo-row-icon {
        flex-shrink: 0;
        font-size: 12px;
        opacity: 0.9;
      }
      .inspo-row-label {
        flex: 1;
        min-width: 0;
        white-space: nowrap;
        overflow: hidden;
        text-overflow: ellipsis;
      }
      .inspo-row-meta {
        flex-shrink: 0;
        display: inline-flex;
        align-items: center;
        gap: 4px;
        font-size: 11px;
        opacity: 0.6;
      }
      .inspo-chevron {
        display: inline-block;
        font-size: 10px;
        transition: transform 0.14s ease;
      }
      .inspo-row.branch-open .inspo-chevron {
        transform: rotate(90deg);
      }
      .inspo-row.quick {
        background: rgba(0, 122, 255, 0.12);
        border: 1.5px solid rgba(0, 122, 255, 0.35);
        color: #007aff;
        font-weight: 600;
        margin-bottom: 4px;
      }
      .inspo-row.over {
        background: #007aff !important;
        color: #fff !important;
        border-color: #007aff !important;
        border-style: solid !important;
        transform: scale(1.015);
      }
      .inspo-row.over .inspo-row-meta {
        opacity: 0.92;
      }
    `;
    shadow.appendChild(style);

    toastEl = document.createElement("div");
    toastEl.className = "inspo-toast";
    shadow.appendChild(toastEl);

    cardEl = document.createElement("div");
    cardEl.className = "inspo-card";
    shadow.appendChild(cardEl);

    ghostEl = document.createElement("img");
    ghostEl.className = "inspo-ghost";
    shadow.appendChild(ghostEl);

    (document.body || document.documentElement).appendChild(hostEl);
    return shadow;
  }

  function showToast(text, kind = "info") {
    ensureShadow();
    toastEl.textContent = text;
    toastEl.className = `inspo-toast visible ${kind === "error" ? "error" : ""}`;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => {
      toastEl.classList.remove("visible");
    }, 2600);
  }

  function dispatchDrop(dropped, collectionId) {
    if (!dropped) return;
    if (!dropped.url) return;
    chrome.runtime.sendMessage({
      type: "collectImage",
      payload: {
        url: dropped.url,
        srcset: dropped.srcset,
        alt: dropped.alt,
        pageUrl: dropped.pageUrl,
        linkUrl: dropped.linkUrl,
        title: dropped.title,
        collectionId
      }
    });
  }

  function buildFolderTree(collections) {
    folderById = new Map();
    folderChildrenMap = new Map();
    for (const col of collections) {
      folderById.set(col.id, col);
      const pid = col.parentId || null;
      if (!folderChildrenMap.has(pid)) folderChildrenMap.set(pid, []);
      folderChildrenMap.get(pid).push(col);
    }
    // Root folders are those whose parentId is null/missing or not present in the map.
    const roots = [];
    for (const col of collections) {
      if (!col.parentId || !folderById.has(col.parentId)) {
        roots.push(col);
      }
    }
    return roots;
  }

  function ancestorPathSet(folderId) {
    const path = new Set();
    let cur = folderId ? folderById.get(folderId) : null;
    let guard = 0;
    while (cur && guard < 16) {
      path.add(cur.id);
      cur = cur.parentId ? folderById.get(cur.parentId) : null;
      guard++;
    }
    return path;
  }

  function syncExpandedBranchesDOM() {
    for (const entry of folderRowElements) {
      if (!entry.collectionId) continue;
      const isOpen = expandedBranchIds.has(entry.collectionId);
      entry.el.classList.toggle("branch-open", isOpen);
      if (entry.childrenEl) {
        entry.childrenEl.classList.toggle("expanded", isOpen);
      }
    }
  }

  function clearHoverTimers() {
    clearTimeout(hoverExpandTimer);
    clearTimeout(hoverCollapseTimer);
    hoverExpandTimer = null;
    hoverCollapseTimer = null;
  }

  /// Spring-loaded macOS Finder folder behavior:
  /// - Only root folders are shown initially so the menu stays compact.
  /// - Hovering a folder with children expands its subfolders smoothly after a brief 140ms dwell.
  /// - Hovering a different root folder collapses unrelated branches after a short grace period.
  function handleFolderHover(folderId) {
    if (currentHoverFolderId === folderId) return;
    currentHoverFolderId = folderId;
    clearHoverTimers();

    if (!folderId) {
      // Hovering "快速收集" collapses any open branches after a short grace delay.
      hoverCollapseTimer = setTimeout(() => {
        if (currentHoverFolderId === null) {
          expandedBranchIds = new Set();
          syncExpandedBranchesDOM();
        }
      }, 160);
      return;
    }

    const keepAncestors = ancestorPathSet(folderId);
    const hasChildren = (folderChildrenMap.get(folderId) || []).length > 0;

    // Immediately keep the current ancestor chain open; collapse unrelated branches gently.
    hoverCollapseTimer = setTimeout(() => {
      if (currentHoverFolderId !== folderId) return;
      const next = new Set();
      for (const id of expandedBranchIds) {
        if (keepAncestors.has(id)) next.add(id);
      }
      if (next.size !== expandedBranchIds.size) {
        expandedBranchIds = next;
        syncExpandedBranchesDOM();
      }
    }, 140);

    if (hasChildren && !expandedBranchIds.has(folderId)) {
      hoverExpandTimer = setTimeout(() => {
        if (currentHoverFolderId !== folderId) return;
        const next = new Set(keepAncestors);
        next.add(folderId);
        expandedBranchIds = next;
        syncExpandedBranchesDOM();
        const entry = folderRowElements.find((r) => r.collectionId === folderId);
        entry?.childrenEl?.scrollIntoView?.({ block: "nearest", behavior: "smooth" });
      }, 140);
    }
  }

  function positionCardNear(startX, startY, rootCount) {
    const cardW = 292;
    const cardH = Math.min(420, 120 + (rootCount + 1) * 40);
    const vw = window.innerWidth;
    const vh = window.innerHeight;
    const margin = 16;

    let left = startX < vw * 0.55 ? startX + 72 : startX - cardW - 72;
    left = Math.max(margin, Math.min(vw - cardW - margin, left));

    let top = startY - 70;
    top = Math.max(margin, Math.min(vh - cardH - margin, top));

    cardEl.style.left = `${Math.round(left)}px`;
    cardEl.style.top = `${Math.round(top)}px`;
  }

  function createRowElement(col, depth, childCount) {
    const row = document.createElement("div");
    row.className = col.quick ? "inspo-row quick" : (depth > 0 ? "inspo-row child" : "inspo-row");
    const indentPx = col.quick ? 0 : Math.min(depth, 5) * 14;
    if (indentPx > 0) row.style.paddingLeft = `${12 + indentPx}px`;
    row.dataset.collectionId = col.id || "";

    const iconSpan = document.createElement("span");
    iconSpan.className = "inspo-row-icon";
    iconSpan.textContent = col.quick ? "✦" : (depth > 0 ? "↳" : "📁");
    row.appendChild(iconSpan);

    const labelSpan = document.createElement("span");
    labelSpan.className = "inspo-row-label";
    labelSpan.textContent = col.name;
    row.appendChild(labelSpan);

    if (!col.quick && childCount > 0) {
      const meta = document.createElement("span");
      meta.className = "inspo-row-meta";
      meta.innerHTML = `<span>${childCount}</span><span class="inspo-chevron">▸</span>`;
      row.appendChild(meta);
    }

    // Native HTML5 drag-and-drop handlers
    row.addEventListener("dragenter", (e) => {
      e.preventDefault();
      e.stopPropagation();
      for (const r of folderRowElements) r.el.classList.toggle("over", r.el === row);
      handleFolderHover(col.id || null);
    });
    row.addEventListener("dragover", (e) => {
      e.preventDefault();
      e.stopPropagation();
      if (e.dataTransfer) e.dataTransfer.dropEffect = "copy";
      row.classList.add("over");
      handleFolderHover(col.id || null);
    });
    row.addEventListener("dragleave", (e) => {
      if (!row.contains(e.relatedTarget)) {
        row.classList.remove("over");
      }
    });
    row.addEventListener("drop", (e) => {
      e.preventDefault();
      e.stopPropagation();
      row.classList.remove("over");
      const dropped = activeDragPayload;
      hideCard();
      dispatchDrop(dropped, col.id || null);
    });

    return row;
  }

  function renderFolderBranch(col, depth, visited) {
    if (visited.has(col.id)) return null;
    visited.add(col.id);

    const children = (folderChildrenMap.get(col.id) || []).filter((c) => !visited.has(c.id));
    const node = document.createElement("div");
    node.className = "inspo-node";

    const row = createRowElement(col, depth, children.length);
    node.appendChild(row);

    let childrenEl = null;
    if (children.length > 0) {
      childrenEl = document.createElement("div");
      childrenEl.className = "inspo-children";
      for (const child of children) {
        const childNode = renderFolderBranch(child, depth + 1, visited);
        if (childNode) childrenEl.appendChild(childNode);
      }
      node.appendChild(childrenEl);
    }

    folderRowElements.push({ el: row, collectionId: col.id, childrenEl });
    return node;
  }

  function renderCard(payload, collections, startX, startY) {
    ensureShadow();
    cardEl.innerHTML = "";
    folderRowElements = [];
    expandedBranchIds = new Set();
    currentHoverFolderId = undefined;
    clearHoverTimers();

    const head = document.createElement("div");
    head.className = "inspo-card-head";
    if (payload.url) {
      const thumb = document.createElement("img");
      thumb.className = "inspo-mini-thumb";
      thumb.src = payload.url;
      head.appendChild(thumb);
    }
    const headText = document.createElement("div");
    headText.className = "inspo-head-text";
    const titleDiv = document.createElement("div");
    titleDiv.className = "inspo-head-title";
    titleDiv.textContent = "拖入文件夹直接分类";
    const subDiv = document.createElement("div");
    subDiv.className = "inspo-head-sub";
    subDiv.textContent = "悬停主文件夹展开子目录 · 松手即收集";
    headText.appendChild(titleDiv);
    headText.appendChild(subDiv);
    head.appendChild(headText);
    cardEl.appendChild(head);

    const list = document.createElement("div");
    list.className = "inspo-folder-list";

    const quickRow = createRowElement({ id: null, name: "快速收集（未分类）", quick: true }, 0, 0);
    list.appendChild(quickRow);
    folderRowElements.push({ el: quickRow, collectionId: null, childrenEl: null });

    const roots = buildFolderTree(collections);
    const visited = new Set();
    for (const root of roots) {
      const branch = renderFolderBranch(root, 0, visited);
      if (branch) list.appendChild(branch);
    }

    cardEl.appendChild(list);
    positionCardNear(startX, startY, roots.length);
    requestAnimationFrame(() => cardEl.classList.add("open"));
  }

  function hideCard() {
    clearHoverTimers();
    currentHoverFolderId = undefined;
    expandedBranchIds = new Set();
    activeDragPayload = null;
    pointerDragActive = false;
    pointerCandidate = null;
    if (cardEl) cardEl.classList.remove("open");
    if (ghostEl) ghostEl.classList.remove("visible");
    for (const r of folderRowElements) r.el.classList.remove("over");
  }

  function buildPayload(x, y, target) {
    const img = findBestImage(x, y, target);
    if (!img) return null;
    const linkUrl = findEnclosingLink(x, y, target, img.element);
    return {
      url: resolveBlobImageIfNeeded(img.url, img.element),
      srcset: img.srcset || "",
      alt: img.alt || "",
      sourceElement: img.element || null,
      pageUrl: location.href,
      linkUrl,
      title: document.title || ""
    };
  }

  let lastCollectionsFetchAt = 0;

  function openCardWithPayload(payload, startX, startY) {
    activeDragPayload = payload;
    renderCard(payload, cachedCollections, startX, startY);
    const now = Date.now();
    if (cachedCollections.length === 0 || now - lastCollectionsFetchAt > 5000) {
      lastCollectionsFetchAt = now;
      const prevHash = JSON.stringify(cachedCollections);
      chrome.runtime.sendMessage({ type: "getCollections", force: true }, (resp) => {
        if (!chrome.runtime.lastError && Array.isArray(resp?.collections) && activeDragPayload) {
          const nextHash = JSON.stringify(resp.collections);
          cachedCollections = resp.collections;
          if (nextHash !== prevHash) {
            renderCard(activeDragPayload, cachedCollections, startX, startY);
          }
        }
      });
    }
  }

  // MARK: - Block Host-Page Drag Overlays (e.g. Pinterest "上传图片进行搜索") During Drag

  function suppressPageDragOverlays(e) {
    if (!activeDragPayload) return;
    if (e.target === hostEl) return;
    e.stopImmediatePropagation();
  }
  window.addEventListener("dragenter", suppressPageDragOverlays, true);
  window.addEventListener("dragover", suppressPageDragOverlays, true);

  // MARK: - 1) Native HTML5 Drag Lifecycle

  let nativeDragStarted = false;
  let tempDragGhostNode = null;

  /// Replaces Chrome's giant opaque drag image with a tiny, faint (30% opacity) 48×48 thumbnail
  /// so it NEVER obscures the floating INSPOT folder picker card.
  function applySubtleNativeDragImage(e, payload) {
    if (!e.dataTransfer?.setDragImage) return;
    try {
      const size = 48;
      const canvas = document.createElement("canvas");
      canvas.width = size;
      canvas.height = size;
      const ctx = canvas.getContext("2d");
      if (!ctx) return;

      ctx.clearRect(0, 0, size, size);
      ctx.save();
      ctx.globalAlpha = 0.28;

      // Rounded rect clip
      const r = 10;
      ctx.beginPath();
      ctx.moveTo(r, 0);
      ctx.arcTo(size, 0, size, size, r);
      ctx.arcTo(size, size, 0, size, r);
      ctx.arcTo(0, size, 0, 0, r);
      ctx.arcTo(0, 0, size, 0, r);
      ctx.closePath();
      ctx.clip();

      let drewImage = false;
      if (payload.sourceElement instanceof HTMLImageElement && payload.sourceElement.complete && payload.sourceElement.naturalWidth > 0) {
        try {
          const nw = payload.sourceElement.naturalWidth;
          const nh = payload.sourceElement.naturalHeight;
          const scale = Math.max(size / nw, size / nh);
          const dw = nw * scale;
          const dh = nh * scale;
          ctx.drawImage(payload.sourceElement, (size - dw) / 2, (size - dh) / 2, dw, dh);
          drewImage = true;
        } catch {
          drewImage = false;
        }
      }
      if (!drewImage) {
        ctx.fillStyle = "#007aff";
        ctx.fillRect(0, 0, size, size);
      }
      ctx.restore();

      // Subtle border
      ctx.strokeStyle = "rgba(0, 122, 255, 0.45)";
      ctx.lineWidth = 1.5;
      ctx.strokeRect(1, 1, size - 2, size - 2);

      // Chrome requires the drag image element to be briefly attached to the DOM during dragstart.
      if (tempDragGhostNode) tempDragGhostNode.remove();
      canvas.style.cssText = "position:fixed;top:-200px;left:-200px;width:48px;height:48px;pointer-events:none;";
      (document.body || document.documentElement).appendChild(canvas);
      tempDragGhostNode = canvas;

      e.dataTransfer.setDragImage(canvas, 24, 24);
      setTimeout(() => {
        if (tempDragGhostNode === canvas) {
          canvas.remove();
          tempDragGhostNode = null;
        }
      }, 60);
    } catch {
      // Fallback safely if setDragImage is restricted.
    }
  }

  document.addEventListener(
    "dragstart",
    (e) => {
      if (!dragPanelEnabled) return;
      nativeDragStarted = true;
      pointerCandidate = null;
      const payload = buildPayload(e.clientX, e.clientY, e.target);
      if (!payload) return;
      applySubtleNativeDragImage(e, payload);
      openCardWithPayload(payload, e.clientX || window.innerWidth / 2, e.clientY || window.innerHeight / 2);
    },
    true
  );

  document.addEventListener(
    "dragend",
    () => {
      nativeDragStarted = false;
      hideCard();
    },
    true
  );

  // MARK: - 2) Universal Pointer-Drag Fallback (for sites with draggable="false", user-drag:none, or CSS background-image)

  let pointerCandidate = null;
  let pointerDragActive = false;

  function isInteractiveControl(el) {
    if (!(el instanceof Element)) return false;
    return Boolean(el.closest("input, textarea, select, button, [contenteditable='true'], [role='slider'], [role='textbox']"));
  }

  document.addEventListener(
    "mousedown",
    (e) => {
      if (!dragPanelEnabled || e.button !== 0) return;
      if (isInteractiveControl(e.target)) return;
      nativeDragStarted = false;
      pointerDragActive = false;

      const payload = buildPayload(e.clientX, e.clientY, e.target);
      if (!payload) {
        pointerCandidate = null;
        return;
      }
      pointerCandidate = {
        payload,
        startX: e.clientX,
        startY: e.clientY
      };
    },
    true
  );

  document.addEventListener(
    "mousemove",
    (e) => {
      if (!pointerCandidate) return;
      if (nativeDragStarted || (e.buttons & 1) === 0) {
        pointerCandidate = null;
        if (pointerDragActive) hideCard();
        return;
      }

      if (!pointerDragActive) {
        const dx = e.clientX - pointerCandidate.startX;
        const dy = e.clientY - pointerCandidate.startY;
        if (Math.hypot(dx, dy) < 22) return;
        // If user is selecting text, don't hijack
        const sel = window.getSelection();
        if (sel && !sel.isCollapsed && sel.toString().trim().length > 0) {
          pointerCandidate = null;
          return;
        }
        pointerDragActive = true;
        openCardWithPayload(pointerCandidate.payload, pointerCandidate.startX, pointerCandidate.startY);
        if (pointerCandidate.payload.url && ghostEl) {
          ghostEl.src = pointerCandidate.payload.url;
          ghostEl.classList.add("visible");
        }
      }

      // Move ghost preview and highlight hovered visible folder row (with spring-loaded subfolder expand)
      if (ghostEl) {
        ghostEl.style.left = `${e.clientX}px`;
        ghostEl.style.top = `${e.clientY}px`;
      }
      let hoveredTarget = undefined;
      for (const r of folderRowElements) {
        const rect = r.el.getBoundingClientRect();
        const visible = rect.width > 0 && rect.height > 0;
        const inside = visible && e.clientX >= rect.left && e.clientX <= rect.right && e.clientY >= rect.top && e.clientY <= rect.bottom;
        r.el.classList.toggle("over", inside);
        if (inside) hoveredTarget = r.collectionId;
      }
      if (hoveredTarget !== undefined) {
        handleFolderHover(hoveredTarget);
      }
    },
    true
  );

  document.addEventListener(
    "mouseup",
    (e) => {
      if (!pointerDragActive) {
        pointerCandidate = null;
        return;
      }
      let matchedCollectionId = undefined;
      for (const r of folderRowElements) {
        const rect = r.el.getBoundingClientRect();
        if (rect.width > 0 && rect.height > 0 && e.clientX >= rect.left && e.clientX <= rect.right && e.clientY >= rect.top && e.clientY <= rect.bottom) {
          matchedCollectionId = r.collectionId;
          break;
        }
      }
      const dropped = activeDragPayload;
      hideCard();
      if (matchedCollectionId !== undefined) {
        e.preventDefault();
        e.stopPropagation();
        dispatchDrop(dropped, matchedCollectionId);
      }
    },
    true
  );

  document.addEventListener("keydown", (e) => {
    if (e.key === "Escape") hideCard();
  });

  // MARK: - Messages from background.js

  chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
    if (msg?.type === "toast" && msg.text) {
      showToast(msg.text, msg.kind);
      return false;
    }
    if (msg?.type === "getLastContextMedia") {
      const fresh = lastContextMedia && Date.now() - lastContextMedia.timestamp < 15_000;
      sendResponse(fresh ? lastContextMedia : null);
      return false;
    }
    return false;
  });
})();
