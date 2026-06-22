#!/usr/bin/python3
import datetime
import json
import os
import pathlib
import re
import shutil
import struct
import sys
import tempfile
import urllib.parse

HOST_NAME = "com.mdbd.collector"
APP_SUPPORT = pathlib.Path.home() / "Library/Application Support/MdbdCollector"
DEFAULT_ROOT = APP_SUPPORT / "Instagram Posts/instagram-collection"
CONFIG_PATH = APP_SUPPORT / "native-helper.json"
LOG_PATH = pathlib.Path.home() / "Library/Logs/MdbdCollector/native-helper.log"
MAX_MESSAGE_BYTES = 1024 * 1024
ALLOWED_MEDIA_HOSTS = ("instagram.com", "cdninstagram.com", "fbcdn.net")


def log_error(error):
    try:
        LOG_PATH.parent.mkdir(parents=True, exist_ok=True)
        timestamp = datetime.datetime.now().isoformat(timespec="seconds")
        with LOG_PATH.open("a", encoding="utf-8") as output:
            output.write(f"{timestamp} {type(error).__name__}: {error}\n")
    except Exception:
        pass


def log_diagnostic(value):
    try:
        LOG_PATH.parent.mkdir(parents=True, exist_ok=True)
        timestamp = datetime.datetime.now().isoformat(timespec="seconds")
        safe = value if isinstance(value, dict) else {}
        with LOG_PATH.open("a", encoding="utf-8") as output:
            output.write(f"{timestamp} CaptureDiagnostic: {json.dumps(safe, sort_keys=True)}\n")
    except Exception:
        pass


def send_message(message):
    payload = json.dumps(message, ensure_ascii=False).encode("utf-8")
    sys.stdout.buffer.write(struct.pack("<I", len(payload)))
    sys.stdout.buffer.write(payload)
    sys.stdout.buffer.flush()


def read_message():
    header = sys.stdin.buffer.read(4)
    if not header:
        return None
    if len(header) != 4:
        raise ValueError("Incomplete native-message header.")
    length = struct.unpack("<I", header)[0]
    if length < 1 or length > MAX_MESSAGE_BYTES:
        raise ValueError("Native message is too large.")
    payload = sys.stdin.buffer.read(length)
    if len(payload) != length:
        raise ValueError("Incomplete native-message body.")
    return json.loads(payload.decode("utf-8"))


def configured_root():
    if CONFIG_PATH.exists():
        data = json.loads(CONFIG_PATH.read_text(encoding="utf-8"))
        root = pathlib.Path(data.get("root", "")).expanduser()
    else:
        root = DEFAULT_ROOT
    root = root.resolve()
    app_support = APP_SUPPORT.resolve()
    if root != app_support and app_support not in root.parents:
        raise ValueError("The configured Mdbd folder must be inside MdbdCollector Application Support.")
    root.mkdir(parents=True, exist_ok=True)
    return root


def sanitize_name(value, fallback=""):
    cleaned = re.sub(r"[^A-Za-z0-9._-]+", "-", str(value or "").strip())
    return cleaned.strip("-")[:80] or fallback


def valid_host(host, suffix):
    return host == suffix or host.endswith("." + suffix)


def validate_permalink(value):
    parsed = urllib.parse.urlsplit(str(value or ""))
    if parsed.scheme != "https" or not valid_host((parsed.hostname or "").lower(), "instagram.com"):
        raise ValueError("Invalid Instagram post URL.")
    if not re.match(r"^/(?:p|reel)/[^/]+/?", parsed.path):
        raise ValueError("Invalid Instagram post URL.")


def normalize_media_url(value):
    parsed = urllib.parse.urlsplit(str(value or ""))
    host = (parsed.hostname or "").lower()
    if parsed.scheme != "https" or parsed.username or parsed.password or not any(
        valid_host(host, suffix) for suffix in ALLOWED_MEDIA_HOSTS
    ):
        raise ValueError("Blocked an untrusted media URL.")
    query = [(key, item) for key, item in urllib.parse.parse_qsl(parsed.query, keep_blank_values=True)
             if key not in ("bytestart", "byteend")]
    return urllib.parse.urlunsplit((parsed.scheme, parsed.netloc, parsed.path,
                                    urllib.parse.urlencode(query), ""))


def candidate_urls(item):
    values = [item.get("url"), *(item.get("alternatives") or [])]
    output = []
    for value in values:
        try:
            normalized = normalize_media_url(value)
        except ValueError:
            continue
        if normalized not in output:
            output.append(normalized)
    if not output:
        raise ValueError("No trusted media source was found.")
    return output


def validate_post(post):
    if not isinstance(post, dict) or not isinstance(post.get("id"), str):
        raise ValueError("Invalid post data.")
    validate_permalink(post.get("permalink"))
    media = post.get("media")
    if not isinstance(media, list) or not 1 <= len(media) <= 20:
        raise ValueError("No downloadable post media was found.")
    for item in media:
        if not isinstance(item, dict) or item.get("type") not in ("image", "video"):
            raise ValueError("Invalid post media data.")
        candidate_urls(item)


def normalized_media_item(item):
    sources = candidate_urls(item)
    return {"type": item["type"], "url": sources[0]}


def save_post_manifest(message):
    post = message.get("post")
    validate_post(post)
    collection_name = sanitize_name(message.get("collectionName"))
    if not collection_name:
        raise ValueError("Enter a collection name.")
    root = configured_root()
    collection = root / collection_name
    collection.mkdir(parents=True, exist_ok=True)
    timestamp = datetime.datetime.now().strftime("%Y%m%d%H%M%S%f")[:-3]
    folder_name = timestamp + "-" + sanitize_name(post["id"], "instagram-post")
    folder = collection / folder_name
    staging = pathlib.Path(tempfile.mkdtemp(prefix=f".{folder_name}.pending-", dir=str(collection)))
    try:
        media = [normalized_media_item(item) for item in post["media"]]
        manifest = {
            **post,
            "schemaVersion": 1,
            "createdAt": datetime.datetime.now(datetime.timezone.utc).isoformat(),
            "downloadStatus": "pending",
            "media": media,
        }
        (staging / "post.json").write_text(
            json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8"
        )
        os.replace(staging, folder)
    except Exception:
        shutil.rmtree(staging, ignore_errors=True)
        raise
    return {"ok": True, "collectionName": collection_name, "mediaCount": len(media),
            "folder": str(folder), "manifestPath": str(folder / "post.json")}


def handle(message):
    message_type = message.get("type") if isinstance(message, dict) else None
    if message_type == "status":
        root = configured_root()
        return {"ok": True, "name": root.name, "path": str(root)}
    if message_type == "list-collections":
        root = configured_root()
        collections = sorted(item.name for item in root.iterdir() if item.is_dir())
        return {"ok": True, "collections": collections}
    if message_type == "save-post":
        return save_post_manifest(message)
    if message_type == "diagnostic":
        log_diagnostic(message.get("diagnostic"))
        return {"ok": True}
    raise ValueError("Unsupported Mdbd helper operation.")


def main():
    while True:
        try:
            message = read_message()
            if message is None:
                return
            send_message(handle(message))
        except Exception as error:
            log_error(error)
            send_message({"ok": False, "error": str(error) or "Mdbd helper failed."})


if __name__ == "__main__":
    main()
