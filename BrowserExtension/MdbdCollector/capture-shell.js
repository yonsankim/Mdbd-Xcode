(() => {
  const captureURL = new URL(location.href);
  if (!captureURL.searchParams.has("mdbd_capture")) return;

  const route = captureURL.pathname.match(/^\/(p|reel)\/([^/]+)\/(?:.+)/);
  if (route) {
    const canonical = new URL(`/${route[1]}/${route[2]}/`, captureURL.origin);
    canonical.searchParams.set("mdbd_capture", "1");
    location.replace(canonical.toString());
    return;
  }

  const host = document.createElement("div");
  host.id = "mdbd-capture-shell";
  const shadow = host.attachShadow({ mode: "closed" });
  shadow.innerHTML = `
    <style>
      :host {
        position: fixed !important;
        z-index: 2147483647 !important;
        inset: 0 !important;
        display: grid !important;
        place-items: start stretch !important;
        background: #0b0d0e !important;
        font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", sans-serif !important;
        opacity: 1;
      }
      .status {
        display: grid;
        place-items: center;
        position: fixed;
        inset: 0;
        width: 100vw;
        height: 100vh;
        box-sizing: border-box;
        padding: 20px 28px;
        border: 1px solid rgba(255, 255, 255, 0.14);
        border-radius: 0;
        color: #f7f7f7;
        background: rgba(42, 44, 46, 0.92);
        box-shadow: 0 20px 60px rgba(0, 0, 0, 0.36);
        backdrop-filter: blur(24px);
        -webkit-backdrop-filter: blur(24px);
        font-size: 18px;
        font-weight: 500;
        letter-spacing: -0.01em;
        transition: background 500ms ease;
      }
      .status[data-state="background"] { background: rgba(32, 74, 92, 0.94); }
      .status[data-state="failed"] { background: rgba(115, 42, 42, 0.94); }
    </style>
    <div class="status" data-state="downloading" role="status" aria-live="polite">Collecting media URLs…</div>
  `;
  document.documentElement.append(host);

  chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
    if (message?.type !== "capture-status") return false;
    const status = shadow.querySelector(".status");
    const state = ["downloading", "background", "closing", "failed"].includes(message.status)
      ? message.status : "downloading";
    host.dataset.state = state;
    status.dataset.state = state;
    status.textContent = state === "background" || state === "closing" ? "Saving URL manifest…" :
      state === "failed" ? "URL collection failed" : "Collecting media URLs…";
    sendResponse({ ok: true });
    return false;
  });
})();
