
document.addEventListener("DOMContentLoaded", async () => {
  const dot = document.getElementById("dot");
  const statusText = document.getElementById("statusText");
  const dragToggle = document.getElementById("dragToggle");

  // Drag panel preference
  chrome.storage.sync.get({ dragPanelEnabled: true, lastQuality: "bestCompatible" }, (res) => {
    dragToggle.checked = res.dragPanelEnabled !== false;
  });

  dragToggle.addEventListener("change", () => {
    chrome.storage.sync.set({ dragPanelEnabled: dragToggle.checked });
  });


  // Ping INSPOT app
  chrome.runtime.sendMessage({ type: "ping" }, (resp) => {
    if (resp?.connected) {
      dot.classList.add("ok");
      statusText.textContent = "已连接";
    } else {
      dot.classList.remove("ok");
      statusText.textContent = "INSPOT 未运行";
    }
  });


  // Check active tab
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  const activeUrl = tab?.url || "";

  // One-click Save Website to 「灵感站」 for any http(s) webpage
  const siteCard = document.getElementById("siteCard");
  const saveSiteBtn = document.getElementById("saveSiteBtn");
  if (/^https?:\/\//i.test(activeUrl) && siteCard && saveSiteBtn) {
    siteCard.classList.remove("hidden");
    saveSiteBtn.addEventListener("click", () => {
      saveSiteBtn.disabled = true;
      saveSiteBtn.textContent = "已保存到灵感站 ✓";
      chrome.runtime.sendMessage({
        type: "saveSite",
        tabId: tab.id,
        windowId: tab.windowId,
        payload: {
          url: activeUrl,
          title: tab.title || "",
          captureTab: true
        }
      });
      setTimeout(() => window.close(), 700);
    });
  }

});
