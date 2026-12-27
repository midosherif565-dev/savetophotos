import Foundation

public struct EnginePart {
    public let url: URL
    public let kind: MediaKind
    public let needsAudio: Bool
}

public struct EngineDownload {
    public let parts: [EnginePart]
    public let engine: String
    public let title: String
    public let error: String

    public var isEmpty: Bool { parts.isEmpty }
}

public enum YtDlp {
    /// Extraction and download both happen inside CPython. The script decides
    /// between a single progressive mp4 and a split video+audio pair, because
    /// merging is done natively in Swift afterwards, not by an ffmpeg binary
    /// that iOS would not let us execute.
    public static let script = #"""
import base64, json, os, sys

WORK = "__WORK__"
SCRIPTS = "__SCRIPTS__"
URL = base64.b64decode("__URL_B64__").decode("utf-8", "replace")

out_root = os.path.join(WORK, "downloads")
os.makedirs(out_root, exist_ok=True)
progress_path = os.path.join(WORK, "progress.jsonl")
result_path = os.path.join(WORK, "result.json")

if SCRIPTS and SCRIPTS not in sys.path:
    sys.path.insert(0, SCRIPTS)

MEDIA_EXT = {".mp4", ".m4v", ".m4a", ".mov", ".jpg", ".jpeg", ".png", ".gif", ".webp", ".heic"}

def emit(**fields):
    try:
        with open(progress_path, "a", encoding="utf-8") as handle:
            handle.write(json.dumps(fields, ensure_ascii=False) + "\n")
    except Exception:
        pass

def finish(payload):
    payload.setdefault("files", [])
    temp = result_path + ".tmp"
    try:
        with open(temp, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, ensure_ascii=False)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temp, result_path)
    except Exception:
        try:
            os.replace(temp, result_path)
        except Exception:
            pass

def hook(status):
    try:
        if status.get("status") == "downloading":
            emit(stage="download",
                 percent=str(status.get("_percent_str", "")).strip(),
                 speed=str(status.get("_speed_str", "")).strip(),
                 file=os.path.basename(str(status.get("filename", ""))))
        elif status.get("status") == "finished":
            emit(stage="downloaded", file=os.path.basename(str(status.get("filename", ""))))
    except Exception:
        pass

class Logger:
    def debug(self, message):
        text = str(message)
        if text.startswith("[debug] "):
            return
        if text.strip():
            emit(stage="yt-dlp", detail=text[:200])
    def info(self, message):
        emit(stage="yt-dlp", detail=str(message)[:200])
    def warning(self, message):
        emit(stage="yt-dlp-warning", detail=str(message)[:200])
    def error(self, message):
        emit(stage="yt-dlp-error", detail=str(message)[:200])

def base_options():
    return {
        "quiet": True,
        "no_warnings": False,
        "noprogress": True,
        "progress_hooks": [hook],
        "logger": Logger(),
        "retries": 3,
        "fragment_retries": 3,
        "socket_timeout": 30,
        "overwrites": True,
        "consoletitle": False,
        "noplaylist": True,
    }

def media_files(directory):
    found = []
    for root, _dirs, names in os.walk(directory):
        for name in sorted(names):
            path = os.path.join(root, name)
            if os.path.splitext(name)[1].lower() not in MEDIA_EXT:
                continue
            try:
                size = os.path.getsize(path)
            except OSError:
                size = 0
            if size > 0:
                found.append(path)
    return found

def good_video(fmt):
    vcodec = str(fmt.get("vcodec") or "none")
    if vcodec == "none" or fmt.get("ext") != "mp4":
        return False
    if not (vcodec.startswith("avc1") or vcodec.startswith("hvc1") or vcodec.startswith("hev1")):
        return False
    try:
        depth = int(fmt.get("bits_per_raw_sample") or 0)
    except Exception:
        depth = 0
    if depth and depth > 8:
        return False
    dynamic = str(fmt.get("dynamic_range") or "")
    if dynamic and dynamic.upper() not in ("SDR", "NONE"):
        return False
    return True

def good_audio(fmt):
    acodec = str(fmt.get("acodec") or "none")
    if acodec == "none" or str(fmt.get("vcodec") or "none") != "none":
        return False
    return fmt.get("ext") == "m4a" or acodec.startswith("mp4a")

def choose(info):
    formats = [f for f in (info.get("formats") or []) if f.get("url")]
    emit(stage="formats", detail="%d available" % len(formats))
    videos = [f for f in formats if good_video(f)]
    audios = [f for f in formats if good_audio(f)]
    if videos and audios:
        best_video = max(videos, key=lambda f: (f.get("height") or 0, f.get("tbr") or 0))
        best_audio = max(audios, key=lambda f: (f.get("abr") or 0, f.get("tbr") or 0))
        return {"mode": "split", "video": best_video["format_id"], "audio": best_audio["format_id"],
                "height": best_video.get("height")}
    muxed = [f for f in formats
             if str(f.get("vcodec") or "none") != "none"
             and str(f.get("acodec") or "none") != "none"
             and f.get("ext") == "mp4"]
    if muxed:
        best = max(muxed, key=lambda f: (f.get("height") or 0, f.get("tbr") or 0))
        return {"mode": "single", "format": best["format_id"], "height": best.get("height")}
    return {"mode": "single", "format": "b[ext=mp4]/b", "height": 0}

def download_format(format_id, folder):
    os.makedirs(folder, exist_ok=True)
    options = base_options()
    options["format"] = format_id
    options["outtmpl"] = os.path.join(folder, "%(title).60B-%(id)s.%(ext)s")
    with yt_dlp.YoutubeDL(options) as downloader:
        downloader.extract_info(URL, download=True)
    return media_files(folder)

errors = []
parts = []
mode = "none"
title = ""

try:
    import yt_dlp
    emit(stage="yt-dlp", detail="version " + getattr(yt_dlp.version, "__version__", "?"))
    with yt_dlp.YoutubeDL(base_options()) as probe:
        info = probe.extract_info(URL, download=False)
    if isinstance(info, dict):
        title = str(info.get("title", ""))
        plan = choose(info)
        mode = plan["mode"]
        emit(stage="plan", detail=json.dumps(plan, ensure_ascii=False))

        if mode == "single":
            for path in download_format(plan["format"], os.path.join(out_root, "single")):
                parts.append({"path": path, "kind": "video", "needs_audio": False})
        else:
            video_files = download_format(plan["video"], os.path.join(out_root, "video"))
            for path in video_files:
                parts.append({"path": path, "kind": "video", "needs_audio": True})
            if video_files:
                try:
                    for path in download_format(plan["audio"], os.path.join(out_root, "audio")):
                        parts.append({"path": path, "kind": "audio", "needs_audio": False})
                except Exception as audio_error:
                    message = "%s: %s" % (type(audio_error).__name__, audio_error)
                    errors.append("audio -> " + message)
                    emit(stage="audio-error", detail=message)
                    for part in parts:
                        part["needs_audio"] = False
except Exception as exc:
    message = "%s: %s" % (type(exc).__name__, exc)
    errors.append("yt-dlp -> " + message)
    emit(stage="yt-dlp-error", detail=message)

if not parts:
    try:
        import gallery_dl
        emit(stage="gallery-dl", detail="trying the photo extractor")
        folder = os.path.join(out_root, "gallery")
        os.makedirs(folder, exist_ok=True)
        saved_argv = list(sys.argv)
        sys.argv = ["gallery-dl", "--destination", folder, "--quiet", URL]
        try:
            gallery_dl.main()
        finally:
            sys.argv = saved_argv
        for path in media_files(folder):
            parts.append({"path": path, "kind": "image", "needs_audio": False})
        if parts:
            mode = "gallery"
    except SystemExit:
        for path in media_files(os.path.join(out_root, "gallery")):
            parts.append({"path": path, "kind": "image", "needs_audio": False})
    except Exception as exc:
        errors.append("gallery-dl -> %s: %s" % (type(exc).__name__, exc))

finish({
    "ok": len(parts) > 0,
    "engine": ("gallery-dl" if mode == "gallery" else ("yt-dlp" if parts else "")),
    "mode": mode,
    "title": title,
    "error": " | ".join(errors),
    "files": parts,
})
"""#

    static func pythonEscape(_ value: String) -> String {
        var out = value.replacingOccurrences(of: "\\", with: "\\\\")
        out = out.replacingOccurrences(of: "\"", with: "\\\"")
        out = out.replacingOccurrences(of: "\n", with: "\\n")
        out = out.replacingOccurrences(of: "\r", with: "\\r")
        out = out.replacingOccurrences(of: "\u{0}", with: "")
        return out
    }

    public static func download(link: URL, work: URL, log: RunLog, progress: @escaping (String) -> Void) async -> EngineDownload {
        let status = PythonRuntime.shared.start()
        log.add("python", status.english, isError: status.isReady == false)
        guard status.isReady else {
            return EngineDownload(parts: [], engine: "", title: "", error: "python \(status.english)")
        }

        let resultPath = work.appendingPathComponent("result.json")
        let progressPath = work.appendingPathComponent("progress.jsonl")
        try? FileManager.default.removeItem(at: resultPath)
        try? FileManager.default.removeItem(at: progressPath)

        // The link travels as base64 so no amount of quoting in it can break out
        // of the Python string it lands in.
        let encodedURL = Data(link.absoluteString.utf8).base64EncodedString()
        let source = script
            .replacingOccurrences(of: "__WORK__", with: pythonEscape(work.path))
            .replacingOccurrences(of: "__SCRIPTS__", with: pythonEscape(PythonRuntime.shared.pythonRoot ?? ""))
            .replacingOccurrences(of: "__URL_B64__", with: encodedURL)

        let watcher = Task.detached(priority: .utility) {
            var offset: UInt64 = 0
            var remainder = ""
            for _ in 0..<3600 {
                if Task.isCancelled { break }
                try? await Task.sleep(nanoseconds: 400_000_000)
                if Task.isCancelled { break }
                guard let handle = try? FileHandle(forReadingFrom: progressPath) else { continue }
                defer { try? handle.close() }
                if let end = try? handle.seekToEnd(), end > offset {
                    try? handle.seek(toOffset: offset)
                    if let data = try? handle.readToEnd(), let text = String(data: data, encoding: .utf8) {
                        // Only whole lines count; a half-written line is kept for
                        // the next pass so nothing is parsed twice or cut in half.
                        let combined = remainder + text
                        let pieces = combined.split(separator: "\n", omittingEmptySubsequences: false)
                        let complete = pieces.dropLast()
                        remainder = pieces.last.map(String.init) ?? ""
                        offset += UInt64(text.utf8.count)
                        for line in complete where line.isEmpty == false {
                            if let parsed = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] {
                                let stage = (parsed["stage"] as? String) ?? ""
                                let detail = (parsed["detail"] as? String) ?? ""
                                let percent = (parsed["percent"] as? String) ?? ""
                                let file = (parsed["file"] as? String) ?? ""
                                let line = [stage, detail, percent, file].filter { $0.isEmpty == false }.joined(separator: " ")
                                if line.isEmpty == false { progress(line) }
                            }
                        }
                    }
                }
            }
        }

        let failure = await PythonRuntime.shared.runAsync(source)
        watcher.cancel()

        if failure.isEmpty == false { log.add("python", failure, isError: true) }

        guard let data = try? Data(contentsOf: resultPath),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return EngineDownload(parts: [], engine: "", title: "", error: failure.isEmpty ? "python produced no result.json" : failure)
        }

        let error = (object["error"] as? String) ?? ""
        let title = (object["title"] as? String) ?? ""
        let engine = (object["engine"] as? String) ?? ""
        let mode = (object["mode"] as? String) ?? ""
        var parts: [EnginePart] = []
        if let list = object["files"] as? [[String: Any]] {
            for item in list {
                guard let path = item["path"] as? String else { continue }
                let kindName = (item["kind"] as? String) ?? "video"
                let kind: MediaKind
                switch kindName {
                case "audio": kind = .audio
                case "image": kind = .image
                default: kind = .video
                }
                let needsAudio = (item["needs_audio"] as? Bool) ?? false
                parts.append(EnginePart(url: URL(fileURLWithPath: path), kind: kind, needsAudio: needsAudio))
            }
        }
        log.add("python", "engine \(engine.isEmpty ? "none" : engine), mode \(mode), \(parts.count) part(s), error: \(error.isEmpty ? "none" : error)",
                isError: parts.isEmpty)
        return EngineDownload(parts: parts, engine: engine, title: title, error: error)
    }
}
