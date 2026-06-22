# Mdbd Instagram URL Collector

Chromium Manifest V3 extension for Chrome and Dia. It collects only posts selected
by the user and does not read or export Instagram cookies. It does not call
Instagram private API or GraphQL endpoints and does not traverse an account or
saved collection.

## Install

1. Open `chrome://extensions`.
2. Enable Developer mode.
3. Choose **Load unpacked** and select `MdbdCollector`.
4. Run `native-helper/install.sh` once.
5. Reload the extension, then refresh Instagram.

Hover an Instagram post and click **Save to Mdbd** in its bottom-left corner.
Choose a new or existing collection and click **Add**. The dialog fades away,
the extension opens the post in an unfocused capture page behind the current window.
The capture window starts minimized, receives an opaque shell, and uses a larger
rendering viewport while traversing the carousel. After it has collected the complete
ordered URL list, it changes to the compact 400 × 100 manifest status window. The
native helper does not download media. It normalizes the collected URLs and atomically
publishes a post folder containing only `post.json`, preserving carousel order. Up to
ten post jobs may run at once, while carousel rendering is limited to four concurrent
collectors for reliability. The helper writes directly
to `~/Library/Application Support/MdbdCollector/Instagram Posts/instagram-collection`
without browser or macOS Documents-folder permission prompts. A Finder-visible
shortcut remains at `Documents/Mdbd-Xcode/Instagram Posts/instagram-collection`.

Images use the full-resolution sources exposed by the selected post. Videos use
the fresh media requests Instagram loads in the capture page. The manifest stores
one primary URL per carousel item. Signed Instagram URLs can expire,
so downstream software should begin downloading as soon as the completed folder
appears. Each manifest includes `downloadStatus: "pending"` for that handoff.

Keep the macOS app pointed at the same `MdbdInstagramCollections` folder.

The main-world media observer reports VP9 and AV1 as unavailable so Instagram's
own player requests H.264. Saved videos can then use VideoToolbox hardware
decoding in the native macOS app.
