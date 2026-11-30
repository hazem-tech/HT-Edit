//
//  FCPXMLExporter.swift
//  HT Edit
//
//  Writes the edit as Final Cut Pro XML: one project whose spine holds a clip
//  for each kept piece, referencing the original files, with the captions as
//  titles above it. For Final Cut Pro (FCPXML 1.13, Final Cut 11 and later) a
//  disabled Adjustment Clip goes over the whole edit; DaVinci Resolve gets
//  FCPXML 1.10, which it imports, without it. Nothing is rendered.
//

import AVFoundation
import CoreMedia

/// What the export needs to know about one media file.
nonisolated struct FCPXMLMedia: Equatable, Sendable {
    var url: URL
    var name: String
    /// Seconds.
    var duration: Double
    /// Display size (rotation applied); `nil` for audio only.
    var videoSize: CGSize?
    /// One video frame; `nil` for audio only.
    var frameDuration: CMTime?
    var hasAudio = true
    var audioChannels = 2
    var audioRate = 48_000
    /// The file's start timecode, as a time (`.zero` without a timecode track).
    var timecodeStart: CMTime = .zero
    /// Final Cut's name for the video's color space.
    var colorSpace = FCPXMLExporter.rec709
}

/// One clip on the timeline, as exported.
nonisolated struct FCPXMLClip: Equatable, Sendable {
    var media: FCPXMLMedia
    /// The kept pieces, in clip seconds.
    var pieces: [KeptPiece]
}

/// The title the captions are written with: Final Cut's Basic Title, or a
/// Motion title template the user picked.
nonisolated struct FCPXMLTitle: Equatable, Sendable {
    /// How FCPXML names the template: `.../` for Final Cut's own, `~/` for one in Motion Templates.
    var uid: String
    var name: String

    static let basic = FCPXMLTitle(
        uid: ".../Titles.localized/Bumper:Opener.localized/Basic Title.localized/Basic Title.moti",
        name: "Basic Title"
    )

    var isBasic: Bool { uid == Self.basic.uid }

    /// The title for a `.moti` template file, or `nil` if it isn't one
    /// Final Cut can find: it has to be in the user's Motion Templates, or
    /// among the titles inside an app.
    static func template(at url: URL) -> FCPXMLTitle? {
        guard url.pathExtension.lowercased() == "moti" else { return nil }
        let components = url.standardizedFileURL.pathComponents
        let name = url.deletingPathExtension().lastPathComponent
        if let index = components.lastIndex(where: { $0 == "Motion Templates.localized" || $0 == "Motion Templates" }), index + 1 < components.count {
            return FCPXMLTitle(uid: "~/" + components[(index + 1)...].joined(separator: "/"), name: name)
        }
        if let index = components.lastIndex(where: { $0 == "Titles.localized" }) {
            return FCPXMLTitle(uid: ".../" + components[index...].joined(separator: "/"), name: name)
        }
        return nil
    }
}

nonisolated enum FCPXMLExporter {

    static let version = "1.13"
    /// Final Cut's own Adjustment Clip, as Final Cut 11 writes it.
    static let adjustmentEffectUID = "FFAdjustmentEffect"
    static let adjustmentEffectName = "Adjustment Clip"
    /// Where generators and titles start in their own time, as Final Cut writes them.
    static let generatorStart = CMTime(value: 3600, timescale: 1)
    /// Used when no clip has video.
    static let defaultFrameDuration = CMTime(value: 1, timescale: 30)
    static let defaultSize = CGSize(width: 1920, height: 1080)

    // MARK: Document

    /// The FCPXML document for `clips` (in timeline order). Every time is
    /// snapped to the sequence's frames; pieces shorter than a frame are left out.
    ///
    /// - Parameters:
    ///   - captions: in edited seconds; each is a `title` on lane 2, connected
    ///     to the clip it starts in.
    ///   - adjustmentClip: adds a disabled Adjustment Clip on lane 1 over the
    ///     whole edit, connected to the first clip.
    ///   - version: the FCPXML version written.
    static func document(
        projectName: String,
        clips: [FCPXMLClip],
        captions: [Caption] = [],
        title: FCPXMLTitle = .basic,
        adjustmentClip: Bool = true,
        version: String = version
    ) -> String {
        let firstVideo = clips.first { $0.media.frameDuration != nil && $0.media.videoSize != nil }?.media
        let sequenceFrame = firstVideo?.frameDuration ?? defaultFrameDuration
        let sequenceSize = firstVideo?.videoSize ?? defaultSize
        let sequenceColorSpace = firstVideo?.colorSpace ?? rec709

        // Resources: formats (shared by matching clips), then one asset per file.
        var resources: [String] = []
        var formatIDs: [FormatKey: String] = [:]
        var nextID = 1
        func formatID(size: CGSize, frame: CMTime, colorSpace: String) -> String {
            let key = FormatKey(width: Int(size.width.rounded()), height: Int(size.height.rounded()), frameValue: frame.value, frameScale: frame.timescale, colorSpace: colorSpace)
            if let id = formatIDs[key] { return id }
            let id = "r\(nextID)"
            nextID += 1
            formatIDs[key] = id
            let attributes = [
                ("id", id),
                ("name", formatName(width: key.width, height: key.height, frame: frame)),
                ("frameDuration", timeString(frame)),
                ("width", "\(key.width)"),
                ("height", "\(key.height)"),
                ("colorSpace", colorSpace),
            ]
            resources.append("<format \(attributeString(attributes))/>")
            return id
        }
        let sequenceFormat = formatID(size: sequenceSize, frame: sequenceFrame, colorSpace: sequenceColorSpace)

        var assetIDs: [URL: String] = [:]
        var assetFormats: [URL: String] = [:]
        for clip in clips where assetIDs[clip.media.url] == nil {
            let media = clip.media
            var format: String?
            if let size = media.videoSize, let frame = media.frameDuration {
                format = formatID(size: size, frame: frame, colorSpace: media.colorSpace)
            }
            let id = "r\(nextID)"
            nextID += 1
            assetIDs[media.url] = id
            assetFormats[media.url] = format
            var attributes = [
                ("id", id),
                ("name", media.name),
                ("start", timeString(media.timecodeStart)),
                ("duration", timeString(snap(media.duration, to: media.frameDuration ?? sequenceFrame))),
                ("hasVideo", format == nil ? "0" : "1"),
            ]
            if let format { attributes.append(("format", format)) }
            if media.hasAudio {
                attributes += [
                    ("hasAudio", "1"),
                    ("audioSources", "1"),
                    ("audioChannels", "\(media.audioChannels)"),
                    ("audioRate", "\(media.audioRate)"),
                ]
            } else {
                attributes.append(("hasAudio", "0"))
            }
            resources.append("<asset \(attributeString(attributes))>\n"
                + "    <media-rep kind=\"original-media\" src=\"\(escape(media.url.absoluteString))\"/>\n"
                + "</asset>")
        }

        // Where each kept piece goes: back to back on the spine.
        struct Placement {
            var clip: FCPXMLClip
            var ref: String
            var startFrames: Int64
            var endFrames: Int64
            var offsetFrames: Int64
            var markers: [Double]
            var lengthFrames: Int64 { endFrames - startFrames }
        }
        var placements: [Placement] = []
        var offsetFrames: Int64 = 0
        for clip in clips {
            guard let ref = assetIDs[clip.media.url] else { continue }
            for piece in clip.pieces {
                let startFrames = frames(piece.range.lowerBound, of: sequenceFrame)
                let endFrames = frames(piece.range.upperBound, of: sequenceFrame)
                guard endFrames > startFrames else { continue }
                placements.append(Placement(clip: clip, ref: ref, startFrames: startFrames, endFrames: endFrames, offsetFrames: offsetFrames, markers: piece.markers))
                offsetFrames += endFrames - startFrames
            }
        }
        let totalFrames = offsetFrames

        // Effects for what's connected above the clips.
        var adjustmentID: String?
        if adjustmentClip, !placements.isEmpty {
            let id = "r\(nextID)"
            nextID += 1
            adjustmentID = id
            resources.append(#"<effect id="\#(id)" name="\#(escape(adjustmentEffectName))" uid="\#(escape(adjustmentEffectUID))"/>"#)
        }
        // Captions on frames, in order; those under a frame are left out.
        let captionFrames = captions
            .map { (start: frames($0.start, of: sequenceFrame), end: frames($0.end, of: sequenceFrame), text: $0.text) }
            .filter { $0.end > $0.start && $0.start < totalFrames && !$0.text.isEmpty }
            .sorted { $0.start < $1.start }
        var titleID: String?
        if !captionFrames.isEmpty, !placements.isEmpty {
            let id = "r\(nextID)"
            nextID += 1
            titleID = id
            resources.append(#"<effect id="\#(id)" name="\#(escape(title.name))" uid="\#(escape(title.uid))"/>"#)
        }

        // The spine: one asset clip per kept piece, with what's connected to it.
        var spine: [String] = []
        var markerCount = 0
        var captionIndex = 0
        var styleCount = 0
        for (index, placement) in placements.enumerated() {
            let clip = placement.clip
            let start = CMTimeAdd(clip.media.timecodeStart, time(frames: placement.startFrames, of: sequenceFrame))
            /// A sequence time in this clip's own time: connected clips are placed that way.
            func local(_ sequenceFrames: Int64) -> CMTime {
                CMTimeAdd(start, time(frames: sequenceFrames - placement.offsetFrames, of: sequenceFrame))
            }
            var attributes = [
                ("ref", placement.ref),
                ("offset", timeString(time(frames: placement.offsetFrames, of: sequenceFrame))),
                ("name", clip.media.name),
                ("start", timeString(start)),
                ("duration", timeString(time(frames: placement.lengthFrames, of: sequenceFrame))),
            ]
            if let format = assetFormats[clip.media.url] { attributes.append(("format", format)) }
            attributes.append(("tcFormat", "NDF"))

            var children: [String] = []
            if index == 0, let adjustmentID {
                let adjustment = [
                    ("ref", adjustmentID),
                    ("lane", "1"),
                    ("offset", timeString(local(0))),
                    ("name", adjustmentEffectName),
                    ("start", timeString(generatorStart)),
                    ("duration", timeString(time(frames: totalFrames, of: sequenceFrame))),
                    ("role", "adjustments"),
                    ("enabled", "0"),
                ]
                children.append("<video \(attributeString(adjustment))/>")
            }
            if let titleID {
                let pieceEnd = placement.offsetFrames + placement.lengthFrames
                let isLast = index == placements.count - 1
                while captionIndex < captionFrames.count, captionFrames[captionIndex].start < pieceEnd || isLast {
                    let caption = captionFrames[captionIndex]
                    captionIndex += 1
                    styleCount += 1
                    let styleID = "ts\(styleCount)"
                    let titleAttributes = [
                        ("ref", titleID),
                        ("lane", "2"),
                        ("offset", timeString(local(caption.start))),
                        ("name", caption.text),
                        ("start", timeString(generatorStart)),
                        ("duration", timeString(time(frames: caption.end - caption.start, of: sequenceFrame))),
                    ]
                    let style = title.isBasic
                        ? #"<text-style font="Helvetica Neue" fontSize="60" fontFace="Bold" fontColor="1 1 1 1" alignment="center"/>"#
                        : "<text-style/>"
                    children.append([
                        "<title \(attributeString(titleAttributes))>",
                        "    <text>",
                        "        <text-style ref=\"\(styleID)\">\(escape(caption.text))</text-style>",
                        "    </text>",
                        "    <text-style-def id=\"\(styleID)\">",
                        "        \(style)",
                        "    </text-style-def>",
                        "</title>",
                    ].joined(separator: "\n"))
                }
            }
            for seconds in placement.markers {
                let markerFrames = frames(seconds, of: sequenceFrame)
                guard markerFrames >= placement.startFrames, markerFrames < placement.endFrames else { continue }
                markerCount += 1
                let markerStart = CMTimeAdd(clip.media.timecodeStart, time(frames: markerFrames, of: sequenceFrame))
                children.append("<marker start=\"\(timeString(markerStart))\" duration=\"\(timeString(sequenceFrame))\" value=\"Marker \(markerCount)\"/>")
            }
            if children.isEmpty {
                spine.append("<asset-clip \(attributeString(attributes))/>")
            } else {
                spine.append("<asset-clip \(attributeString(attributes))>\n" + children.map { indent($0, by: 1) }.joined(separator: "\n") + "\n</asset-clip>")
            }
        }

        let sequenceAttributes = [
            ("format", sequenceFormat),
            ("duration", timeString(time(frames: totalFrames, of: sequenceFrame))),
            ("tcStart", "0s"),
            ("tcFormat", "NDF"),
            ("audioLayout", "stereo"),
            ("audioRate", "48k"),
        ]
        var lines = [
            #"<?xml version="1.0" encoding="UTF-8"?>"#,
            "<!DOCTYPE fcpxml>",
            #"<fcpxml version="\#(escape(version))">"#,
            "    <resources>",
        ]
        lines += resources.map { indent($0, by: 2) }
        lines += [
            "    </resources>",
            "    <library>",
            "        <event name=\"HT Edit\">",
            "            <project name=\"\(escape(projectName))\">",
            "                <sequence \(attributeString(sequenceAttributes))>",
            "                    <spine>",
        ]
        lines += spine.map { indent($0, by: 6) }
        lines += [
            "                    </spine>",
            "                </sequence>",
            "            </project>",
            "        </event>",
            "    </library>",
            "</fcpxml>",
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    private struct FormatKey: Hashable {
        var width: Int
        var height: Int
        var frameValue: CMTimeValue
        var frameScale: CMTimeScale
        var colorSpace: String
    }

    // MARK: Formats

    static let rec709 = "1-1-1 (Rec. 709)"

    /// Final Cut's name for a video format, as it writes them: `FFVideoFormat1080p2997`
    /// for the usual sizes, `FFVideoFormat1080x1920p30` for others (vertical video).
    static func formatName(width: Int, height: Int, frame: CMTime) -> String {
        let rate = rateCode(frame)
        switch (width, height) {
        case (1280, 720): return "FFVideoFormat720p\(rate)"
        case (1920, 1080): return "FFVideoFormat1080p\(rate)"
        default: return "FFVideoFormat\(width)x\(height)p\(rate)"
        }
    }

    /// A frame rate as Final Cut writes it in format names: `2398`, `25`, `2997`, `5994`…
    static func rateCode(_ frame: CMTime) -> String {
        guard frame.value > 0, frame.timescale > 0 else { return "30" }
        let rate = Double(frame.timescale) / Double(frame.value)
        if abs(rate - rate.rounded()) < 0.001 { return "\(Int(rate.rounded()))" }
        // NTSC rates: 23.976 → 2398, 29.97 → 2997, 59.94 → 5994.
        return "\(Int((rate * 100).rounded()))"
    }

    /// Final Cut's name for a video track's color space, from its primaries and transfer function.
    static func colorSpace(primaries: String?, transfer: String?) -> String {
        let rec2020 = kCMFormatDescriptionColorPrimaries_ITU_R_2020 as String
        let hlg = kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String
        let pq = kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String
        guard primaries == rec2020 else { return rec709 }
        if transfer == hlg { return "9-18-9 (Rec. 2020 HLG)" }
        if transfer == pq { return "9-16-9 (Rec. 2020 PQ)" }
        return "9-1-9 (Rec. 2020)"
    }

    // MARK: Time

    /// Whole frames of `frame` nearest to `seconds`.
    static func frames(_ seconds: Double, of frame: CMTime) -> Int64 {
        guard seconds.isFinite, frame.value > 0, frame.timescale > 0 else { return 0 }
        return Int64((seconds * Double(frame.timescale) / Double(frame.value)).rounded())
    }

    static func time(frames: Int64, of frame: CMTime) -> CMTime {
        CMTime(value: frames * frame.value, timescale: frame.timescale)
    }

    /// `seconds` on a frame of `frame`.
    static func snap(_ seconds: Double, to frame: CMTime) -> CMTime {
        time(frames: frames(seconds, of: frame), of: frame)
    }

    /// A time as FCPXML writes it: `0s`, `3s` or `1001/30000s`, reduced.
    static func timeString(_ time: CMTime) -> String {
        guard time.isNumeric, time.value != 0, time.timescale > 0 else { return "0s" }
        let divisor = gcd(abs(time.value), Int64(time.timescale))
        let value = time.value / divisor
        let scale = Int64(time.timescale) / divisor
        return scale == 1 ? "\(value)s" : "\(value)/\(scale)s"
    }

    private static func gcd(_ a: Int64, _ b: Int64) -> Int64 {
        var (a, b) = (a, b)
        while b != 0 { (a, b) = (b, a % b) }
        return max(a, 1)
    }

    /// The usual frame duration for a frame rate: NTSC rates as `1001/N000`.
    static func frameDuration(forRate rate: Float) -> CMTime {
        guard rate.isFinite, rate > 1 else { return defaultFrameDuration }
        for base in [24, 30, 48, 60, 120] where abs(Double(rate) - Double(base) * 1000 / 1001) < 0.01 {
            return CMTime(value: 1001, timescale: CMTimeScale(base * 1000))
        }
        return CMTime(value: 1, timescale: CMTimeScale(rate.rounded()))
    }

    // MARK: XML

    static func escape(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&apos;"
            case "\n", "\r", "\t": result += " "
            default: result.append(character)
            }
        }
        return result
    }

    private static func attributeString(_ attributes: [(String, String)]) -> String {
        attributes.map { "\($0.0)=\"\(escape($0.1))\"" }.joined(separator: " ")
    }

    private static func indent(_ block: String, by levels: Int) -> String {
        let prefix = String(repeating: "    ", count: levels)
        return block.split(separator: "\n", omittingEmptySubsequences: false).map { prefix + $0 }.joined(separator: "\n")
    }

    // MARK: Media

    /// Reads what the export needs from the file: video size and frame rate,
    /// audio layout and start timecode.
    @concurrent
    static func media(url: URL, name: String, duration: Double) async throws -> FCPXMLMedia {
        let asset = AVURLAsset(url: url)
        var media = FCPXMLMedia(url: url, name: name, duration: duration)
        if let video = try await asset.loadTracks(withMediaType: .video).first {
            let (naturalSize, transform, rate) = try await video.load(.naturalSize, .preferredTransform, .nominalFrameRate)
            media.videoSize = CompositionBuilder.presentationSize(naturalSize: naturalSize, transform: transform)
            media.frameDuration = frameDuration(forRate: rate)
            if let description = try await video.load(.formatDescriptions).first {
                let primaries = CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String
                let transfer = CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
                media.colorSpace = colorSpace(primaries: primaries, transfer: transfer)
            }
        }
        if let audio = try await asset.loadTracks(withMediaType: .audio).first {
            let descriptions = try await audio.load(.formatDescriptions)
            if let description = descriptions.first,
               let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee {
                if format.mSampleRate > 0 { media.audioRate = Int(format.mSampleRate.rounded()) }
                if format.mChannelsPerFrame > 0 { media.audioChannels = Int(format.mChannelsPerFrame) }
            }
        } else {
            media.hasAudio = false
        }
        media.timecodeStart = await timecodeStart(of: asset)
        return media
    }

    /// The time of the file's first timecode sample, or `.zero` if it has none.
    @concurrent
    static func timecodeStart(of asset: AVURLAsset) async -> CMTime {
        guard let track = try? await asset.loadTracks(withMediaType: .timecode).first,
              let reader = try? AVAssetReader(asset: asset) else { return .zero }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        let provider = reader.outputProvider(for: output)
        do {
            try reader.start()
            defer {
                if reader.status == .reading { reader.cancelReading() }
            }
            guard let sample = try await provider.next() else { return .zero }
            return try sample.withUnsafeSampleBuffer { try timecodeTime(in: $0) }
        } catch {
            return .zero
        }
    }

    private enum TimecodeError: Error {
        case unreadable
    }

    /// The time a timecode sample stands for: its frame number times its frame duration.
    private static func timecodeTime(in sample: CMSampleBuffer) throws -> CMTime {
        guard let block = CMSampleBufferGetDataBuffer(sample),
              let format = CMSampleBufferGetFormatDescription(sample) else { throw TimecodeError.unreadable }
        let frameNumber: Int64
        switch CMFormatDescriptionGetMediaSubType(format) {
        case kCMTimeCodeFormatType_TimeCode32:
            var value: Int32 = 0
            let status = withUnsafeMutableBytes(of: &value) { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: 4, destination: $0.baseAddress!) }
            guard status == kCMBlockBufferNoErr else { throw TimecodeError.unreadable }
            frameNumber = Int64(Int32(bigEndian: value))
        case kCMTimeCodeFormatType_TimeCode64:
            var value: Int64 = 0
            let status = withUnsafeMutableBytes(of: &value) { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: 8, destination: $0.baseAddress!) }
            guard status == kCMBlockBufferNoErr else { throw TimecodeError.unreadable }
            frameNumber = Int64(bigEndian: value)
        default:
            throw TimecodeError.unreadable
        }
        let frame = CMTimeCodeFormatDescriptionGetFrameDuration(format)
        guard frameNumber > 0, frame.isNumeric, frame.value > 0 else { return .zero }
        return CMTime(value: frameNumber * frame.value, timescale: frame.timescale)
    }

    /// Loads each clip's media and writes the document for `target`.
    static func document(
        projectName: String,
        sources: [(url: URL, name: String, duration: Double, pieces: [KeptPiece])],
        captions: [Caption] = [],
        title: FCPXMLTitle = .basic,
        target: ExportTarget = .finalCut
    ) async throws -> String {
        var clips: [FCPXMLClip] = []
        for source in sources {
            let loaded = try await media(url: source.url, name: source.name, duration: source.duration)
            clips.append(FCPXMLClip(media: loaded, pieces: source.pieces))
        }
        return document(projectName: projectName, clips: clips, captions: captions, target: target, title: title)
    }

    /// The document for `target`: Final Cut gets everything, Resolve a
    /// version it imports, without Final Cut's own effects and templates.
    static func document(
        projectName: String,
        clips: [FCPXMLClip],
        captions: [Caption],
        target: ExportTarget,
        title: FCPXMLTitle = .basic
    ) -> String {
        switch target {
        case .finalCut:
            document(projectName: projectName, clips: clips, captions: captions, title: title)
        case .davinciResolve:
            document(projectName: projectName, clips: clips, captions: captions, title: .basic, adjustmentClip: false, version: resolveVersion)
        }
    }

    /// The newest FCPXML version DaVinci Resolve imports.
    static let resolveVersion = "1.10"
}
