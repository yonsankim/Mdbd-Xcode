let scanTimer;
let lastScannedURL = location.href;
const POPUP_FADE_DURATION = 500;
const observedMediaRequests = [];
let lastVideoCaptureDiagnostic = null;

window.addEventListener("mdbd-media-request", (event) => {
  if (typeof event.detail !== "string" || !isMediaURL(event.detail)) return;
  observedMediaRequests.push({ url: event.detail, timeStamp: Date.now() });
  if (observedMediaRequests.length > 500) {
    observedMediaRequests.splice(0, observedMediaRequests.length - 500);
  }
});
window.dispatchEvent(new Event("mdbd-media-observer-replay"));

chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
  if (message?.type !== "collect-post-media") return false;
  collectPostFromBackgroundPage(message.permalink)
    .then((post) => sendResponse({ ok: true, post }))
    .catch((error) => sendResponse({ ok: false, error: error?.message || "Post collection failed." }));
  return true;
});
const observer = new MutationObserver(() => {
  clearTimeout(scanTimer);
  scanTimer = setTimeout(scan, 180);
});

observer.observe(document.documentElement, { childList: true, subtree: true });
window.addEventListener("scroll", scheduleScan, { passive: true });
window.addEventListener("pageshow", scheduleScan);
window.addEventListener("popstate", scheduleScan);
setInterval(() => {
  if (location.href === lastScannedURL) return;
  lastScannedURL = location.href;
  scheduleScan();
}, 500);
scan();

function scheduleScan() {
  clearTimeout(scanTimer);
  scanTimer = setTimeout(scan, 100);
}

function scan() {
  lastScannedURL = location.href;
  document.querySelectorAll("article").forEach((article) => {
    const mediaLinks = [...article.querySelectorAll("a[href*='/p/'], a[href*='/reel/']")]
      .filter((link) => link.querySelector("img, video"));
    if (mediaLinks.length > 1) mediaLinks.forEach(attachSaveButton);
    else attachSaveButton(article);
  });
  document.querySelectorAll("a[href*='/p/'], a[href*='/reel/']").forEach((link) => {
    if (!link.closest("article")) attachSaveButton(link);
  });
}

function attachSaveButton(context) {
  if (context.querySelector(":scope > .mdbd-save-button") ||
      context.dataset.mdbdButtonHost === "true") return;
  const link = postLink(context);
  if (!link) return;
  const media = largestMedia(context);
  const isCollectionTile = context === link;
  if (!media && !isCollectionTile) return;
  const host = media ? mediaHost(media, context) : link;
  if (host.dataset.mdbdButtonHost === "true") return;
  host.dataset.mdbdButtonHost = "true";
  host.classList.add("mdbd-save-host");

  const button = document.createElement("button");
  button.type = "button";
  button.className = "mdbd-save-button";
  button.textContent = "Save to Mdbd";
  button.title = "Save this post to Mdbd";
  let activating = false;
  const activate = async (event) => {
    event.preventDefault();
    event.stopImmediatePropagation();
    if (activating) return;
    activating = true;
    button.dataset.state = "working";
    button.textContent = "Opening...";
    const result = await sendMessage({ type: "list-collections" });
    if (!result?.ok) {
      showToast(result?.error || "Choose the Mdbd folder from the extension toolbar first.");
      button.dataset.state = "error";
      button.textContent = "Folder required";
      setTimeout(() => {
        delete button.dataset.state;
        button.textContent = "Save to Mdbd";
      }, 1800);
      activating = false;
      return;
    }
    button.dataset.state = "";
    button.textContent = "Save to Mdbd";
    openCollectionDialog({ context, link, button, collections: result.collections || [] });
    activating = false;
  };
  ["pointerdown", "mousedown", "mouseup"].forEach((name) => {
    button.addEventListener(name, (event) => {
      event.preventDefault();
      event.stopImmediatePropagation();
    }, true);
  });
  button.addEventListener("pointerup", activate, true);
  button.addEventListener("click", (event) => {
    event.preventDefault();
    event.stopImmediatePropagation();
  }, true);
  host.append(button);
}

function openCollectionDialog({ context, link, button, collections }) {
  document.querySelector(".mdbd-modal-backdrop")?.remove();
  const modal = document.createElement("div");
  modal.className = "mdbd-modal-backdrop";
  modal.innerHTML = `
    <section class="mdbd-modal" role="dialog" aria-modal="true" aria-label="Save to Mdbd">
      <h2>Save to Mdbd</h2>
      <label class="mdbd-choice"><input type="radio" name="mode" value="new" checked> New collection</label>
      <input class="mdbd-new-name" aria-label="New collection name" value="${escapeHTML(defaultCollectionName())}">
      <label class="mdbd-choice"><input type="radio" name="mode" value="existing" ${collections.length ? "" : "disabled"}> Existing collection</label>
      <select class="mdbd-existing" aria-label="Existing collection" disabled>
        ${collections.length
          ? collections.map((name) => `<option value="${escapeHTML(name)}">${escapeHTML(name)}</option>`).join("")
          : '<option value="">No collections yet</option>'}
      </select>
      <div class="mdbd-modal-actions">
        <button type="button" class="mdbd-cancel">Cancel</button>
        <button type="button" class="mdbd-confirm">Add</button>
      </div>
    </section>`;
  document.body.append(modal);
  requestAnimationFrame(() => modal.classList.add("is-visible"));

  const newName = modal.querySelector(".mdbd-new-name");
  const existing = modal.querySelector(".mdbd-existing");
  modal.querySelectorAll('input[name="mode"]').forEach((radio) => {
    radio.addEventListener("change", () => {
      const useExisting = radio.value === "existing" && radio.checked;
      newName.disabled = useExisting;
      existing.disabled = !useExisting;
    });
  });
  modal.querySelector(".mdbd-cancel").addEventListener("click", () => closeModal(modal));
  modal.addEventListener("click", (event) => {
    if (event.target === modal) closeModal(modal);
  });
  modal.querySelector(".mdbd-confirm").addEventListener("click", () => {
    const mode = modal.querySelector('input[name="mode"]:checked').value;
    const collectionName = mode === "existing" ? existing.value : sanitizeName(newName.value);
    if (!collectionName) {
      newName.focus();
      return;
    }
    closeModal(modal);
    void collectAndSave({ link, button, collectionName });
  });
}

async function collectAndSave({ link, button, collectionName }) {
  setButtonState(button, "working", "Collecting URLs...");
  try {
    const permalink = canonicalPostURL(link.href);
    if (!permalink) throw new Error("Could not identify this Instagram post link.");
    const result = await sendMessage({
      type: "collect-and-save-post",
      collectionName,
      permalink
    });
    if (!result?.ok) throw new Error(result?.error || "URL collection failed.");
    setButtonState(button, "saved", `Saved ${result.mediaCount} items`);
    showToast(`URL manifest saved to ${result.collectionName}`);
  } catch (error) {
    setButtonState(button, "error", "Save failed");
    showToast(error?.message || "Could not save this post.");
  }
}

async function collectPostFromBackgroundPage(permalink) {
  let root = null;
  for (let attempt = 0; attempt < 200; attempt += 1) {
    root = findPostMediaRoot();
    if (root) break;
    if (attempt === 30 || attempt === 90) {
      window.scrollTo({ top: 0, behavior: "instant" });
      document.body.dispatchEvent(new MouseEvent("mousemove", { bubbles: true, clientX: innerWidth / 2, clientY: innerHeight / 2 }));
    }
    await delay(100);
  }
  if (!root) {
    const diagnostic = {
      stage: "background-root",
      href: location.href,
      title: document.title,
      mediaCount: document.querySelectorAll("video, img").length,
      articleCount: document.querySelectorAll("article").length,
      mainText: document.querySelector("main")?.innerText?.slice(0, 240) || ""
    };
    void sendMessage({ type: "capture-diagnostic", diagnostic });
    throw new Error("Instagram did not render the background post page.");
  }
  const media = await collectCarousel(root, permalink);
  if (!media.length) throw new Error("No downloadable media was found in this post.");
  const postId = new URL(permalink).pathname.split("/").filter(Boolean)[1] || "instagram-post";
  return { id: postId, permalink, media };
}

function findPostMediaRoot() {
  const roots = [...document.querySelectorAll("article, div[role='dialog'], main")];
  const root = roots.find((candidate) => largestMedia(candidate));
  if (root) return root;
  return largestMedia(document.body) ? document.body : null;
}

async function collectCarousel(root, permalink) {
  const media = [];
  let requestSince = Date.now() - 10000;
  for (let step = 0; step < 20; step += 1) {
    await appendCurrentMedia(root, media, permalink, requestSince);
    const next = findNextButton(root);
    if (!next) break;
    const visibleBefore = visibleMediaSignature(root);
    requestSince = Date.now();
    next.click();
    if (!await waitForMediaChange(root, visibleBefore, 2500)) break;
  }
  return media;
}

async function waitForMediaChange(root, previous, timeout) {
  const started = performance.now();
  while (performance.now() - started < timeout) {
    await delay(50);
    if (visibleMediaSignature(root) !== previous) return true;
  }
  return false;
}

function visibleMediaSignature(root) {
  return [...root.querySelectorAll("video, img")]
    .filter(isLargeMedia)
    .sort((a, b) => visibleArea(b) - visibleArea(a))
    .slice(0, 2)
    .map((item) => item instanceof HTMLVideoElement
      ? `video:${item.currentSrc || item.src || item.poster || "pending"}`
      : `image:${bestImageURL(item)}`)
    .join("|");
}

async function appendCurrentMedia(root, output, permalink, requestSince) {
  const candidates = [...root.querySelectorAll("video, img")]
    .filter(isLargeMedia)
    .sort((a, b) => visibleArea(b) - visibleArea(a));
  if (!candidates.length) return;
  const video = candidates.find((item) => item instanceof HTMLVideoElement);
  if (video) {
    const videoURLs = await downloadableVideoURLs(video, requestSince);
    const videoURL = videoURLs[0];
    if (videoURL) {
      if (!output.some((item) => mediaIdentity(item.url) === mediaIdentity(videoURL))) {
        output.push({ type: "video", url: videoURL, alternatives: videoURLs.slice(1) });
      }
      return;
    }
    const diagnostic = lastVideoCaptureDiagnostic || {};
    throw new Error(`Mdbd capture failed: player ${diagnostic.readyState ?? "?"}, ` +
      `network ${diagnostic.networkCandidates ?? "?"}, page ${diagnostic.observedRequests ?? "?"}, ` +
      `timing ${diagnostic.performanceCandidates ?? "?"}.`);
  }

  const image = candidates.find((item) => item instanceof HTMLImageElement);
  const imageURL = image ? bestImageURL(image) : video?.poster || "";
  if (isMediaURL(imageURL) && !output.some((item) => mediaIdentity(item.url) === mediaIdentity(imageURL))) {
    output.push({ type: "image", url: imageURL });
  }
}

function mediaIdentity(value) {
  try {
    const url = new URL(value);
    return `${url.origin}${url.pathname}`;
  } catch {
    return String(value || "");
  }
}

async function downloadableVideoURLs(video, requestSince = Date.now()) {
  const found = [];
  let networkCandidateCount = 0;
  const add = (value) => {
    const normalized = normalizeMediaURL(value);
    if (normalized && !found.includes(normalized)) found.push(normalized);
  };
  const addNetworkCandidates = async (since) => {
    const networkResult = await sendMessage({ type: "media-candidates", since });
    const candidates = (networkResult?.candidates || []).filter(isVideoRequest);
    networkCandidateCount = Math.max(networkCandidateCount, candidates.length);
    candidates
      .sort((a, b) => b.timeStamp - a.timeStamp)
      .forEach((entry) => add(entry.url));
    return candidates.length;
  };

  const probeStarted = Date.now();
  const probePerformanceStarted = performance.now();
  [video.currentSrc, video.src, video.querySelector("source[src]")?.src]
    .filter((url) => isStrongVideoRequest({ url, contentType: "", type: "video" }))
    .forEach(add);

  // Instagram often exposes a signed CDN URL directly. Avoid waking playback when it does.
  if (found.length) {
    lastVideoCaptureDiagnostic = null;
    return found.sort((first, second) => videoCompatibilityScore(second) - videoCompatibilityScore(first));
  }

  // Reuse requests made while the current carousel item rendered before forcing a new request.
  const warmNetworkResult = await sendMessage({
    type: "media-candidates",
    since: requestSince
  });
  const warmCandidates = (warmNetworkResult?.candidates || []).filter(isStrongVideoRequest);
  networkCandidateCount = warmCandidates.length;
  warmCandidates
    .sort((first, second) => second.timeStamp - first.timeStamp)
    .forEach((entry) => add(entry.url));
  if (found.length) {
    lastVideoCaptureDiagnostic = null;
    return found.sort((first, second) => videoCompatibilityScore(second) - videoCompatibilityScore(first));
  }

  const playbackState = {
    paused: video.paused,
    muted: video.muted,
    currentTime: video.currentTime
  };
  video.muted = true;
  try {
    await video.play();
    let freshCandidates = 0;
    for (let attempt = 0; attempt < 10; attempt += 1) {
      await delay(150);
      freshCandidates = await addNetworkCandidates(probeStarted);
      if (freshCandidates) break;
    }
    if (!freshCandidates && seekToUnbufferedRange(video)) {
      await video.play();
      for (let attempt = 0; attempt < 6; attempt += 1) {
        await delay(150);
        if (await addNetworkCandidates(probeStarted)) break;
      }
    }
  } catch {
    await addNetworkCandidates(probeStarted);
  } finally {
    if (playbackState.paused) {
      video.pause();
      if (Number.isFinite(playbackState.currentTime)) {
        try { video.currentTime = playbackState.currentTime; } catch { /* Media may have changed. */ }
      }
    }
    video.muted = playbackState.muted;
  }

  observedMediaRequests
    .filter((entry) => entry.timeStamp >= probeStarted - 500 &&
      isVideoRequest({ url: entry.url, type: "observed", contentType: "" }))
    .sort((first, second) => second.timeStamp - first.timeStamp)
    .forEach((entry) => add(entry.url));

  const performanceCandidates = performance.getEntriesByType("resource")
    .filter((entry) => entry.startTime >= probePerformanceStarted - 500 &&
      isVideoRequest({
        url: entry.name,
        type: entry.initiatorType,
        contentType: ""
      }));
  performanceCandidates
    .sort((first, second) => {
      const sizeDifference = (second.transferSize || second.encodedBodySize || 0) -
        (first.transferSize || first.encodedBodySize || 0);
      return sizeDifference || second.startTime - first.startTime;
    })
    .forEach((entry) => add(entry.name));

  if (!found.length) {
    lastVideoCaptureDiagnostic = {
      readyState: video.readyState,
      networkCandidates: networkCandidateCount,
      observedRequests: observedMediaRequests.length,
      performanceCandidates: performanceCandidates.length,
      currentSourceKind: video.currentSrc.startsWith("blob:") ? "blob" : video.currentSrc ? "url" : "empty"
    };
    await sendMessage({
      type: "capture-diagnostic",
      diagnostic: lastVideoCaptureDiagnostic
    });
  } else {
    lastVideoCaptureDiagnostic = null;
  }

  return found.sort((first, second) => videoCompatibilityScore(second) - videoCompatibilityScore(first));
}

function isStrongVideoRequest(entry) {
  if (!isMediaURL(entry?.url)) return false;
  const value = entry.url.toLowerCase();
  const encodingTag = mediaEncodingTag(entry.url);
  if (entry.contentType?.startsWith("image/") ||
      /\.(?:avif|gif|jpe?g|png|webp)(?:\?|$)/i.test(value) ||
      encodingTag.includes("cover_frame")) return false;
  if (entry.contentType?.startsWith("audio/") || encodingTag.includes("audio")) return false;
  return entry.contentType?.startsWith("video/") ||
    /(?:h264|avc|vp9|av1|video)/.test(encodingTag) ||
    value.includes(".mp4") || value.includes("/v/t16/") || value.includes("/o1/v/");
}

function isVideoRequest(entry) {
  if (!isMediaURL(entry?.url)) return false;
  const value = entry.url.toLowerCase();
  const encodingTag = mediaEncodingTag(entry.url);
  if (entry.contentType?.startsWith("image/") || /\.(?:avif|gif|jpe?g|png|webp)(?:\?|$)/i.test(value)) {
    return false;
  }
  if (entry.contentType?.startsWith("audio/") || encodingTag.includes("audio")) return false;
  if (/(?:h264|avc|vp9|av1|video)/.test(encodingTag)) return true;
  const host = new URL(entry.url).hostname;
  const mediaCDN = isHostOrSubdomain(host, "cdninstagram.com") || isHostOrSubdomain(host, "fbcdn.net");
  return entry.contentType?.startsWith("video/") || entry.type === "media" ||
    entry.type === "video" || value.includes(".mp4") || value.includes("/v/t16/") ||
    value.includes("/o1/v/") || mediaCDN;
}

function seekToUnbufferedRange(video) {
  if (!Number.isFinite(video.duration) || video.duration <= 1) return false;
  const targets = [video.duration * 0.9, video.duration * 0.55, video.duration * 0.2];
  const target = targets.find((value) => !isTimeBuffered(video.buffered, value)) ?? targets[0];
  try {
    video.currentTime = Math.min(video.duration - 0.1, Math.max(0, target));
    return true;
  } catch {
    return false;
  }
}

function isTimeBuffered(ranges, time) {
  for (let index = 0; index < ranges.length; index += 1) {
    if (time >= ranges.start(index) && time <= ranges.end(index)) return true;
  }
  return false;
}

function videoCompatibilityScore(value) {
  const tag = mediaEncodingTag(value);
  if (tag.includes("audio")) return -1000;
  if (tag.includes("h264") || tag.includes("avc")) return 200;
  if (tag.includes("progressive")) return 100;
  if (tag.includes("vp9")) return -100;
  if (tag.includes("av1")) return -200;
  return 0;
}

function mediaEncodingTag(value) {
  try {
    const encoded = new URL(value).searchParams.get("efg");
    if (!encoded) return "";
    const metadata = JSON.parse(atob(encoded));
    return String(metadata.vencode_tag || metadata.encode_tag || metadata.efg_tag || "").toLowerCase();
  } catch {
    return "";
  }
}

function normalizeMediaURL(value) {
  if (!isMediaURL(value)) return "";
  const url = new URL(value);
  url.searchParams.delete("bytestart");
  url.searchParams.delete("byteend");
  return url.toString();
}

function findNextButton(root) {
  return [...root.querySelectorAll("button, div[role='button']")].find((element) => {
    if (element.disabled || element.getAttribute("aria-disabled") === "true") return false;
    const label = `${element.getAttribute("aria-label") || ""} ${element.getAttribute("title") || ""}`.toLowerCase();
    return visibleArea(element) > 0 && (label.includes("next") || label.includes("次へ") || label.includes("다음"));
  });
}

function postLink(context) {
  const candidates = [];
  if (context.matches?.("a[href*='/p/'], a[href*='/reel/']")) candidates.push(context);
  candidates.push(...context.querySelectorAll("a[href*='/p/'], a[href*='/reel/']"));
  const currentPermalink = canonicalPostURL(location.href);
  return candidates.find((link) => currentPermalink && canonicalPostURL(link.href) === currentPermalink) ||
    candidates.find((link) => canonicalPostURL(link.href));
}

function canonicalPostURL(value) {
  try {
    const url = new URL(value, location.origin);
    const route = url.pathname.match(/^\/(?:[^/]+\/)?(p|reel)\/([^/]+)\/?$/);
    return route ? new URL(`/${route[1]}/${route[2]}/`, url.origin).toString() : "";
  } catch {
    return "";
  }
}

function largestMedia(context) {
  return [...context.querySelectorAll("video, img")].filter(isLargeMedia)
    .sort((a, b) => visibleArea(b) - visibleArea(a))[0];
}

function mediaHost(media, boundary) {
  const mediaRect = media.getBoundingClientRect();
  let current = media.parentElement;
  let best = current;
  while (current && current !== boundary) {
    const rect = current.getBoundingClientRect();
    if (rect.width <= mediaRect.width * 1.08 && rect.height <= mediaRect.height * 1.08) best = current;
    else break;
    current = current.parentElement;
  }
  return best || media.parentElement;
}

function isLargeMedia(element) {
  const rect = element.getBoundingClientRect();
  return rect.width >= 120 && rect.height >= 120 && visibleArea(element) >= 12000;
}

function visibleArea(element) {
  const rect = element.getBoundingClientRect();
  return Math.max(0, Math.min(rect.right, innerWidth) - Math.max(rect.left, 0)) *
    Math.max(0, Math.min(rect.bottom, innerHeight) - Math.max(rect.top, 0));
}

function bestImageURL(image) {
  const candidates = (image.srcset || "").split(",").map((item) => {
    const [url, size] = item.trim().split(/\s+/);
    return { url, size: Number.parseInt(size, 10) || 0 };
  }).filter((item) => item.url).sort((a, b) => b.size - a.size);
  return candidates[0]?.url || image.currentSrc || image.src;
}

function isMediaURL(value) {
  try {
    const url = new URL(value);
    return url.protocol === "https:" && (isHostOrSubdomain(url.hostname, "cdninstagram.com") ||
      isHostOrSubdomain(url.hostname, "fbcdn.net") || isHostOrSubdomain(url.hostname, "instagram.com"));
  } catch { return false; }
}

function isHostOrSubdomain(host, suffix) {
  return host === suffix || host.endsWith(`.${suffix}`);
}

function sendMessage(message) {
  return new Promise((resolve, reject) => {
    chrome.runtime.sendMessage(message, (response) => {
      const error = chrome.runtime.lastError;
      if (error) reject(new Error(error.message));
      else resolve(response);
    });
  });
}

function closeModal(modal) {
  modal.classList.remove("is-visible");
  modal.classList.add("is-closing");
  setTimeout(() => modal.remove(), POPUP_FADE_DURATION);
}

function setButtonState(button, state, label) {
  if (state) button.dataset.state = state;
  else delete button.dataset.state;
  button.textContent = label;
  if (state !== "working") setTimeout(() => {
    button.dataset.state = "";
    button.textContent = "Save to Mdbd";
  }, 2200);
}

function showToast(message) {
  const toast = document.createElement("div");
  toast.className = "mdbd-toast";
  toast.textContent = message;
  document.body.append(toast);
  requestAnimationFrame(() => toast.classList.add("is-visible"));
  setTimeout(() => {
    toast.classList.remove("is-visible");
    toast.classList.add("is-closing");
    setTimeout(() => toast.remove(), POPUP_FADE_DURATION);
  }, 2700);
}

function defaultCollectionName() {
  return sanitizeName(location.pathname.split("/").filter(Boolean)[0] || "Instagram");
}

function sanitizeName(value) {
  return String(value || "").trim().replace(/[^a-z0-9._-]+/gi, "-")
    .replace(/^-+|-+$/g, "").slice(0, 80);
}

function escapeHTML(value) {
  return String(value).replaceAll("&", "&amp;").replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;").replaceAll('"', "&quot;");
}

function delay(milliseconds) {
  return new Promise((resolve) => setTimeout(resolve, milliseconds));
}
