(() => {
  const EVENT_NAME = "mdbd-media-request";
  const REPLAY_EVENT = "mdbd-media-observer-replay";
  const seen = [];
  const isSoftwareOnlyCodec = (value) => /(?:vp0?9|av0?1)/i.test(String(value || ""));

  // Make Instagram's own player request an H.264 rendition that AVFoundation
  // can decode through VideoToolbox after the post is saved locally.
  if (globalThis.MediaSource?.isTypeSupported) {
    const nativeIsTypeSupported = MediaSource.isTypeSupported.bind(MediaSource);
    MediaSource.isTypeSupported = (type) =>
      isSoftwareOnlyCodec(type) ? false : nativeIsTypeSupported(type);
  }

  const nativeCanPlayType = HTMLMediaElement.prototype.canPlayType;
  HTMLMediaElement.prototype.canPlayType = function mdbdCanPlayType(type) {
    return isSoftwareOnlyCodec(type) ? "" : nativeCanPlayType.call(this, type);
  };

  if (navigator.mediaCapabilities?.decodingInfo) {
    const nativeDecodingInfo = navigator.mediaCapabilities.decodingInfo.bind(navigator.mediaCapabilities);
    navigator.mediaCapabilities.decodingInfo = async (configuration) => {
      const contentType = configuration?.video?.contentType || "";
      if (isSoftwareOnlyCodec(contentType)) {
        return { supported: false, smooth: false, powerEfficient: false, configuration };
      }
      return nativeDecodingInfo(configuration);
    };
  }

  const isMediaHost = (host, suffix) => host === suffix || host.endsWith(`.${suffix}`);
  const emit = (value) => {
    try {
      const raw = value instanceof Request ? value.url : String(value || "");
      const url = new URL(raw, location.href);
      if (url.protocol !== "https:" || !(isMediaHost(url.hostname, "cdninstagram.com") ||
          isMediaHost(url.hostname, "fbcdn.net"))) return;
      const normalized = url.toString();
      if (seen.at(-1) !== normalized) seen.push(normalized);
      if (seen.length > 500) seen.splice(0, seen.length - 500);
      window.dispatchEvent(new CustomEvent(EVENT_NAME, { detail: normalized }));
    } catch {
      // Ignore non-URL requests.
    }
  };

  const nativeFetch = window.fetch;
  window.fetch = function mdbdObservedFetch(input) {
    emit(input);
    return nativeFetch.apply(this, arguments);
  };

  const nativeOpen = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function mdbdObservedOpen(_method, url) {
    emit(url);
    return nativeOpen.apply(this, arguments);
  };

  try {
    performance.setResourceTimingBufferSize(3000);
    const observer = new PerformanceObserver((list) => {
      list.getEntries().forEach((entry) => emit(entry.name));
    });
    observer.observe({ type: "resource", buffered: true });
  } catch {
    // Resource Timing is supplementary to fetch and XHR observation.
  }

  window.addEventListener(REPLAY_EVENT, () => {
    seen.forEach((url) => window.dispatchEvent(new CustomEvent(EVENT_NAME, { detail: url })));
  });
})();
