const NATIVE_HOST = "com.mdbd.collector";
const MEDIA_SESSION_PREFIX = "media-tab-";
const MAX_CONCURRENT_POST_JOBS = 10;
const MAX_CONCURRENT_COLLECTIONS = 4;
const recentMediaByTab = new Map();
const mediaRequestById = new Map();
const mediaPersistTimers = new Map();
const pendingPostJobs = [];
let activePostJobs = 0;
let activeCollections = 0;
const pendingCollectionSlots = [];

chrome.runtime.onInstalled.addListener(() => {
  recentMediaByTab.clear();
  mediaRequestById.clear();
  void chrome.storage.session.clear();
  chrome.tabs.query({ url: "https://www.instagram.com/*" }, (tabs) => {
    tabs.forEach((tab) => {
      if (Number.isInteger(tab.id)) chrome.tabs.reload(tab.id);
    });
  });
});

chrome.webRequest.onBeforeRequest.addListener(
  (details) => {
    if (details.tabId < 0) return;
    try {
      const url = new URL(details.url);
      if (!isMediaHost(url.hostname)) return;
      const entries = recentMediaByTab.get(details.tabId) || [];
      const entry = {
        requestId: details.requestId,
        url: details.url,
        type: details.type,
        timeStamp: details.timeStamp,
        contentType: ""
      };
      entries.push(entry);
      mediaRequestById.set(details.requestId, entry);
      recentMediaByTab.set(details.tabId, entries.slice(-300));
      scheduleMediaPersist(details.tabId);
    } catch {
      // Ignore malformed requests.
    }
  },
  { urls: ["https://*.instagram.com/*", "https://*.cdninstagram.com/*", "https://*.fbcdn.net/*"] }
);

chrome.webRequest.onHeadersReceived.addListener(
  (details) => {
    const entry = mediaRequestById.get(details.requestId);
    if (!entry) return;
    entry.contentType = details.responseHeaders?.find(
      (header) => header.name.toLowerCase() === "content-type"
    )?.value?.toLowerCase() || "";
    mediaRequestById.delete(details.requestId);
    scheduleMediaPersist(details.tabId);
  },
  { urls: ["https://*.instagram.com/*", "https://*.cdninstagram.com/*", "https://*.fbcdn.net/*"] },
  ["responseHeaders"]
);

chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  const task = message?.type === "media-candidates"
    ? mediaCandidates(sender.tab?.id, message.since)
    : message?.type === "folder-status"
      ? sendNative({ type: "status" })
      : message?.type === "list-collections"
        ? sendNative({ type: "list-collections" })
        : message?.type === "save-post"
          ? sendNative({
              type: "save-post",
              collectionName: message.collectionName,
              post: message.post
            })
          : message?.type === "collect-and-save-post"
            ? schedulePostJob(message.permalink, message.collectionName)
          : message?.type === "capture-diagnostic"
            ? sendNative({ type: "diagnostic", diagnostic: message.diagnostic })
          : null;
  if (!task) return false;
  task.then(sendResponse).catch((error) => {
    sendResponse({ ok: false, error: error?.message || "Mdbd operation failed." });
  });
  return true;
});

chrome.tabs.onRemoved.addListener((tabId) => {
  recentMediaByTab.delete(tabId);
  clearTimeout(mediaPersistTimers.get(tabId));
  mediaPersistTimers.delete(tabId);
  void chrome.storage.session.remove(MEDIA_SESSION_PREFIX + tabId);
});

function scheduleMediaPersist(tabId) {
  clearTimeout(mediaPersistTimers.get(tabId));
  mediaPersistTimers.set(tabId, setTimeout(() => {
    mediaPersistTimers.delete(tabId);
    void persistMedia(tabId);
  }, 150));
}

async function persistMedia(tabId) {
  const entries = recentMediaByTab.get(tabId) || [];
  await chrome.storage.session.set({ [MEDIA_SESSION_PREFIX + tabId]: entries.slice(-300) });
}

async function mediaCandidates(tabId, sinceValue) {
  if (!Number.isInteger(tabId)) return { ok: true, candidates: [] };
  const key = MEDIA_SESSION_PREFIX + tabId;
  const stored = (await chrome.storage.session.get(key))[key] || [];
  const current = recentMediaByTab.get(tabId) || [];
  const byRequest = new Map([...stored, ...current].map((entry) => [entry.requestId, entry]));
  const candidates = [...byRequest.values()]
    .filter((entry) => entry.timeStamp >= Number(sinceValue || 0))
    .sort((first, second) => first.timeStamp - second.timeStamp)
    .slice(-300);
  recentMediaByTab.set(tabId, candidates);
  return { ok: true, candidates };
}

async function collectAndSavePost(permalink, collectionName) {
  const url = new URL(permalink);
  if (url.protocol !== "https:" || !isInstagramHost(url.hostname) ||
      !/^\/(?:p|reel)\//.test(url.pathname)) {
    throw new Error("Invalid Instagram post URL.");
  }
  url.searchParams.delete("img_index");
  url.searchParams.delete("utm_source");
  url.searchParams.delete("igsh");
  const publicPermalink = url.toString();
  url.searchParams.set("mdbd_capture", "1");
  await acquireCollectionSlot();
  let collectionSlotHeld = true;
  let captureWindow = null;
  let tab = null;
  let captureWindowOpen = false;
  try {
    captureWindow = await createCaptureWindow(url.toString());
    captureWindowOpen = Number.isInteger(captureWindow?.id);
    tab = captureWindow.tabs?.[0];
    if (!Number.isInteger(tab?.id)) {
      throw new Error("Mdbd could not create its background capture page.");
    }
    await waitForTabComplete(tab.id, 20000);
    await ensureCaptureRoute(tab.id, url);
    await notifyCaptureStatus(tab.id, "downloading");
    await showCollectionWindow(captureWindow);
    const collected = await withTimeout(sendTabMessage(tab.id, {
      type: "collect-post-media",
      permalink: publicPermalink
    }), 90000, "Instagram background collection timed out.");
    if (!collected?.ok) throw new Error(collected?.error || "Background post collection failed.");
    releaseCollectionSlot();
    collectionSlotHeld = false;
    await showDownloadWindow(captureWindow);
    await notifyCaptureStatus(tab.id, "background");
    const outcome = await sendNative({
      type: "save-post",
      collectionName,
      post: collected.post
    });
    await closeCaptureWindow(captureWindow.id);
    captureWindowOpen = false;
    return outcome;
  } catch (error) {
    if (captureWindowOpen && Number.isInteger(tab?.id)) {
      await notifyCaptureStatus(tab.id, "failed");
      await new Promise((resolve) => setTimeout(resolve, 800));
    }
    try {
      await sendNative({
        type: "diagnostic",
        diagnostic: { stage: "background-capture", error: error?.message || "Unknown capture failure" }
      });
    } catch {
      // Preserve the original capture error when diagnostic logging is unavailable.
    }
    throw error;
  } finally {
    if (collectionSlotHeld) releaseCollectionSlot();
    if (captureWindowOpen) await closeCaptureWindow(captureWindow?.id);
  }
}

async function ensureCaptureRoute(tabId, expectedURL) {
  const expectedPath = expectedURL.pathname.replace(/\/+$/, "");
  for (let attempt = 0; attempt < 2; attempt += 1) {
    const currentTab = await chrome.tabs.get(tabId);
    const currentURL = new URL(currentTab.url || expectedURL.toString());
    if (currentURL.pathname.replace(/\/+$/, "") === expectedPath) return;
    await chrome.tabs.update(tabId, { url: expectedURL.toString() });
    await waitForTabComplete(tabId, 20000);
  }
  const currentTab = await chrome.tabs.get(tabId);
  throw new Error(`Instagram redirected the capture page to ${new URL(currentTab.url).pathname}.`);
}

function acquireCollectionSlot() {
  if (activeCollections < MAX_CONCURRENT_COLLECTIONS) {
    activeCollections += 1;
    return Promise.resolve();
  }
  return new Promise((resolve) => pendingCollectionSlots.push(resolve));
}

function releaseCollectionSlot() {
  const next = pendingCollectionSlots.shift();
  if (next) next();
  else activeCollections = Math.max(0, activeCollections - 1);
}

function schedulePostJob(permalink, collectionName) {
  return new Promise((resolve, reject) => {
    pendingPostJobs.push({ permalink, collectionName, resolve, reject });
    drainPostJobs();
  });
}

function drainPostJobs() {
  while (activePostJobs < MAX_CONCURRENT_POST_JOBS && pendingPostJobs.length) {
    const job = pendingPostJobs.shift();
    activePostJobs += 1;
    collectAndSavePost(job.permalink, job.collectionName)
      .then(job.resolve, job.reject)
      .finally(() => {
        activePostJobs -= 1;
        drainPostJobs();
      });
  }
}

async function closeCaptureWindow(windowId) {
  if (!Number.isInteger(windowId)) return;
  try { await chrome.windows.remove(windowId); } catch { /* Capture window may already be closed. */ }
}

async function notifyCaptureStatus(tabId, status) {
  try {
    await sendTabMessage(tabId, { type: "capture-status", status });
  } catch {
    // Status UI is non-critical to collection and saving.
  }
}

async function createCaptureWindow(url) {
  const anchor = await chrome.windows.getLastFocused();
  const targetLeft = Math.round((anchor.left || 0) + Math.max(0, ((anchor.width || 400) - 400) / 2));
  const targetTop = Math.round((anchor.top || 0) + 20);
  return new Promise((resolve, reject) => {
    chrome.windows.create({
      url,
      type: "popup",
      focused: false,
      left: targetLeft,
      top: targetTop,
      width: 720,
      height: 900
    }, (window) => {
      const error = chrome.runtime.lastError;
      if (error) reject(new Error(error.message));
      else {
        window.mdbdTargetLeft = targetLeft;
        window.mdbdTargetTop = targetTop;
        window.mdbdAnchorId = anchor.id;
        resolve(window);
      }
    });
  });
}

async function showCollectionWindow(window) {
  if (!Number.isInteger(window?.id)) return;
  await chrome.windows.update(window.id, {
    state: "normal",
    focused: false,
    left: window.mdbdTargetLeft,
    top: window.mdbdTargetTop,
    width: 720,
    height: 900
  });
  if (Number.isInteger(window.mdbdAnchorId)) {
    try { await chrome.windows.update(window.mdbdAnchorId, { focused: true }); } catch { /* Anchor closed. */ }
  }
}

async function showDownloadWindow(window) {
  if (!Number.isInteger(window?.id)) return;
  await chrome.windows.update(window.id, {
    state: "normal",
    focused: true,
    left: window.mdbdTargetLeft,
    top: window.mdbdTargetTop,
    width: 400,
    height: 100
  });
}

function waitForTabComplete(tabId, timeout) {
  return new Promise((resolve, reject) => {
    let timer;
    const finish = (error) => {
      clearTimeout(timer);
      chrome.tabs.onUpdated.removeListener(onUpdated);
      if (error) reject(error);
      else resolve();
    };
    const onUpdated = (updatedId, changeInfo) => {
      if (updatedId === tabId && changeInfo.status === "complete") finish();
    };
    chrome.tabs.onUpdated.addListener(onUpdated);
    chrome.tabs.get(tabId, (tab) => {
      if (chrome.runtime.lastError) finish(new Error(chrome.runtime.lastError.message));
      else if (tab.status === "complete") finish();
    });
    timer = setTimeout(() => finish(new Error("Instagram background page timed out.")), timeout);
  });
}

async function sendTabMessage(tabId, message) {
  let lastError;
  for (let attempt = 0; attempt < 20; attempt += 1) {
    try {
      return await new Promise((resolve, reject) => {
        chrome.tabs.sendMessage(tabId, message, (response) => {
          const error = chrome.runtime.lastError;
          if (error) reject(new Error(error.message));
          else resolve(response);
        });
      });
    } catch (error) {
      lastError = error;
      await new Promise((resolve) => setTimeout(resolve, 150));
    }
  }
  throw lastError || new Error("Mdbd could not connect to the background post page.");
}

function withTimeout(task, milliseconds, message) {
  return Promise.race([
    task,
    new Promise((_resolve, reject) => {
      setTimeout(() => reject(new Error(message)), milliseconds);
    })
  ]);
}

function sendNative(message) {
  return new Promise((resolve, reject) => {
    chrome.runtime.sendNativeMessage(NATIVE_HOST, message, (response) => {
      const runtimeError = chrome.runtime.lastError;
      if (runtimeError) {
        reject(new Error(`Mdbd helper unavailable: ${runtimeError.message}`));
        return;
      }
      if (!response) {
        reject(new Error("Mdbd helper returned no response."));
        return;
      }
      resolve(response);
    });
  });
}

function isMediaHost(host) {
  return host === "instagram.com" || host.endsWith(".instagram.com") ||
    host === "cdninstagram.com" || host.endsWith(".cdninstagram.com") ||
    host === "fbcdn.net" || host.endsWith(".fbcdn.net");
}

function isInstagramHost(host) {
  return host === "instagram.com" || host.endsWith(".instagram.com");
}
