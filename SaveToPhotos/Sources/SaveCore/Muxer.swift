import Foundation
import AVFoundation
import CoreMedia

/// yt-dlp can only merge separate video and audio streams by shelling out to an
/// ffmpeg binary, and iOS does not let an app execute one. So the streams are
/// downloaded separately and merged here with AVFoundation, which keeps the
/// output inside the h264/HEVC + AAC mp4 policy Photos accepts.
public enum Muxer {
    public static func merge(video: URL, audio: URL, to destination: URL, log: RunLog) async -> URL? {
        let videoAsset = AVURLAsset(url: video)
        let audioAsset = AVURLAsset(url: audio)
        let composition = AVMutableComposition()

        do {
            let videoTracks = try await videoAsset.loadTracks(withMediaType: .video)
            guard let sourceVideo = videoTracks.first else {
                log.add("mux", "the video file has no video track", isError: true)
                return nil
            }
            if videoTracks.count > 1 {
                log.add("mux", "dropped \(videoTracks.count - 1) extra video track(s)")
            }
            guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                return nil
            }

            // DASH output carries edit lists, so the track's own range is what
            // has to be inserted, clamped to the asset duration.
            let assetDuration = try await videoAsset.load(.duration)
            let trackRange = try await sourceVideo.load(.timeRange)
            var usableVideo = trackRange.duration
            let assetSeconds = CMTimeGetSeconds(assetDuration)
            let trackSeconds = CMTimeGetSeconds(trackRange.duration)
            if trackSeconds.isFinite == false || trackSeconds <= 0 {
                usableVideo = assetDuration
            } else if assetSeconds.isFinite, assetSeconds > 0, trackSeconds > assetSeconds {
                usableVideo = assetDuration
            }
            guard CMTimeGetSeconds(usableVideo).isFinite, CMTimeGetSeconds(usableVideo) > 0 else {
                log.add("mux", "the video track has no usable duration", isError: true)
                return nil
            }
            try videoTrack.insertTimeRange(CMTimeRange(start: .zero, duration: usableVideo), of: sourceVideo, at: .zero)
            videoTrack.preferredTransform = try await sourceVideo.load(.preferredTransform)

            let audioTracks = try await audioAsset.loadTracks(withMediaType: .audio)
            if audioTracks.count > 1 {
                log.add("mux", "dropped \(audioTracks.count - 1) extra audio track(s)")
            }
            if let sourceAudio = audioTracks.first,
               let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                let audioDuration = try await audioAsset.load(.duration)
                let audioSeconds = CMTimeGetSeconds(audioDuration)
                let limit = CMTimeGetSeconds(usableVideo)
                if audioSeconds.isFinite, audioSeconds > 0, limit.isFinite, limit > 0 {
                    let seconds = min(audioSeconds, limit)
                    try audioTrack.insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(seconds: seconds, preferredTimescale: 600)),
                                                   of: sourceAudio, at: .zero)
                } else {
                    log.add("mux", "audio track had no usable duration, saving the video without it", isError: true)
                    composition.removeTrack(audioTrack)
                }
            } else {
                log.add("mux", "the audio file has no audio track", isError: true)
            }

            guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
                log.add("mux", "no export session for the composition", isError: true)
                return nil
            }
            let fileType: AVFileType = session.supportedFileTypes.contains(.mp4) ? .mp4 : .mov
            guard session.supportedFileTypes.contains(fileType) else {
                log.add("mux", "the exporter supports neither mp4 nor mov", isError: true)
                return nil
            }
            let partial = destination.deletingLastPathComponent()
                .appendingPathComponent("partial-\(UUID().uuidString).\(fileType == .mp4 ? "mp4" : "mov")")
            try? FileManager.default.removeItem(at: partial)
            session.outputURL = partial
            session.outputFileType = fileType
            session.shouldOptimizeForNetworkUse = true

            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously { continuation.resume() }
            }
            if session.status != .completed {
                let reason = session.error?.localizedDescription ?? "status \(session.status.rawValue)"
                log.add("mux", "export failed: \(reason)", isError: true)
                try? FileManager.default.removeItem(at: partial)
                return nil
            }
            let attributes = (try? FileManager.default.attributesOfItem(atPath: partial.path)) ?? [:]
            let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            guard size > 0 else {
                log.add("mux", "export produced an empty file", isError: true)
                try? FileManager.default.removeItem(at: partial)
                return nil
            }
            let final = destination.deletingPathExtension().appendingPathExtension(fileType == .mp4 ? "mp4" : "mov")
            try? FileManager.default.removeItem(at: final)
            do {
                try FileManager.default.moveItem(at: partial, to: final)
            } catch {
                log.add("mux", "could not move the merged file: \(error.localizedDescription)", isError: true)
                try? FileManager.default.removeItem(at: partial)
                return nil
            }
            log.add("mux", "merged into \(final.lastPathComponent) (\(size) bytes)")
            return final
        } catch {
            log.add("mux", "merge threw: \(error.localizedDescription)", isError: true)
            return nil
        }
    }
}
