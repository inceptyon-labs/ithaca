import Foundation
import OSLog

private let playbackDeliveryLogger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Ithaca", category: "PlaybackSession")

/// How a session gets its media: the URL and engine, and what the server set
/// up behind it.
struct PlaybackDelivery {
    var url: URL
    var sanitizedURL: String
    var decision: PlaybackDecision
    var engine: PlaybackEngineType
    var reason: String
    /// The server session behind the URL. Whoever drops the delivery stops it.
    var transcodeSessionID: String?
    /// The streams an AirPlay stream or a remux was built around.
    var audioStreamID: Int?
    var subtitleStreamID: Int?
    var remux: PlaybackCoordinator.SpatialAudioRemux?
}

enum PlaybackDeliveryResult {
    case ready(PlaybackDelivery)
    case failed(String)
}

/// The item, version and part one attempt wants to stream.
struct PlaybackDeliveryRequest {
    let ratingKey: String
    let details: PlexMediaDetails
    let media: PlexMedia
    let part: PlexMediaPart
    let partIndex: Int
    let resolverDecision: StreamResolver.Decision
    let sessionIdentifier: String
    let serverID: String?

    var mediaIndex: Int { details.media.firstIndex { $0.id == media.id } ?? 0 }
}

/// The choice of how `startPlaybackSession` streams an item from its server.
/// Nothing here changes the coordinator's state: the attempt can still be
/// superseded, and the session that is playing stays intact until the commit.
extension PlaybackCoordinator {
    func streamDelivery(
        for request: PlaybackDeliveryRequest,
        wantsAirPlay: Bool
    ) async throws -> PlaybackDeliveryResult {
        // The Plex Pass remote-streaming gate is resolved per candidate
        // by `PlaybackSourceResolver` before we get here, so a
        // restricted server is only reached when it is the last resort.
        if wantsAirPlay, plexService.pool.connection(for: request.serverID) == nil {
            return .failed("Connect to the matching Plex server to AirPlay this item.")
        }

        guard let directPlayURL = plexService.directPlayURL(for: request.part, serverID: request.serverID) else {
            playbackDeliveryLogger.error(
                "Playback attempt failed before engine selection for ratingKey \(request.ratingKey, privacy: .public): could not construct direct play URL for media \(request.media.id, privacy: .public), part \(request.part.id, privacy: .public)"
            )
            return .failed("Could not construct playback URL.")
        }

        if wantsAirPlay {
            return try await airPlayDelivery(for: request)
        }
        let serverDelivery = request.resolverDecision.requiresServerTranscode
            ? await serverRequiredDelivery(for: request)
            : await remuxDelivery(for: request)
        return .ready(serverDelivery ?? PlaybackDelivery(
            url: directPlayURL,
            sanitizedURL: plexService.sanitizedPlaybackURLString(for: directPlayURL),
            decision: .directPlay,
            engine: request.resolverDecision.engine,
            reason: request.resolverDecision.reason
        ))
    }

    private func airPlayDelivery(for request: PlaybackDeliveryRequest) async throws -> PlaybackDeliveryResult {
        let transcodeSessionID = UUID().uuidString
        let audioStreamID = PlayerViewModel.preferredAudioStreamID(
            inPart: request.part,
            preferredLanguage: preferences.defaultAudioLanguage
        )
        let subtitleStreamID = preferredSubtitleStreamID(in: request.part)
        let result = try await plexService.airPlayStreamURL(
            ratingKey: request.ratingKey,
            mediaIndex: request.mediaIndex,
            partIndex: request.partIndex,
            sessionIdentifier: request.sessionIdentifier,
            transcodeSessionID: transcodeSessionID,
            audioStreamID: audioStreamID,
            subtitleStreamID: subtitleStreamID,
            serverID: request.serverID
        )
        guard case .transcodeAvailable = result.outcome else {
            stopTranscodeSessionInBackground(transcodeSessionID, serverID: request.serverID)
            return .failed(airPlayUnavailableMessage(for: result.outcome))
        }
        return .ready(PlaybackDelivery(
            url: result.url,
            sanitizedURL: plexService.sanitizedPlaybackURLString(for: result.url),
            decision: .airPlay,
            engine: .avPlayer,
            reason: "AirPlay route selected; Plex receiver-compatible HLS",
            transcodeSessionID: transcodeSessionID,
            audioStreamID: audioStreamID,
            subtitleStreamID: subtitleStreamID
        ))
    }

    /// Delivery ladder: direct play cannot render this media correctly (Dolby
    /// Vision profile 5). First try a video-copy remux AVPlayer renders as
    /// Dolby Vision, then the server-stream rung. nil on any failure or
    /// ambiguity: direct play, so playback still starts.
    private func serverRequiredDelivery(for request: PlaybackDeliveryRequest) async -> PlaybackDelivery? {
        let audioStreamID = PlayerViewModel.preferredRemuxAudioStream(
            inPart: request.part,
            preferredLanguage: preferences.defaultAudioLanguage
        )?.id
        // A bitmap subtitle Ithaca cannot draw itself would force a video
        // re-encode; start without it rather than lose Dolby Vision.
        let preferredSubtitleID = preferredSubtitleStreamID(in: request.part)
        let subtitleStream = request.part.streams.first {
            $0.streamType == .subtitle && $0.id == preferredSubtitleID
        }
        let drawsSubtitle = subtitleStream.map {
            StreamResolver.isOverlaySubtitle($0, in: request.media)
        } ?? false
        let remuxSubtitleID = subtitleStream.flatMap {
            drawsSubtitle || StreamResolver.canRideRemux(subtitle: $0, with: request.part.streams) ? $0.id : nil
        }
        if let remux = await requestedRemux(
            for: request, audioStreamID: audioStreamID, subtitleStreamID: remuxSubtitleID
        ) {
            return remux
        }
        // Most likely the file's index cannot serve the subtitle: the remux
        // without it still beats a transcode.
        if drawsSubtitle, let remux = await requestedRemux(
            for: request, audioStreamID: audioStreamID, subtitleStreamID: nil
        ) {
            return remux
        }
        return await serverStreamDelivery(for: request)
    }

    private func serverStreamDelivery(for request: PlaybackDeliveryRequest) async -> PlaybackDelivery? {
        do {
            let result = try await requestServerStream(
                ratingKey: request.ratingKey,
                mediaIndex: request.mediaIndex,
                partIndex: request.partIndex,
                part: request.part,
                sessionIdentifier: request.sessionIdentifier,
                transcodeSessionID: UUID().uuidString,
                audioStreamID: PlayerViewModel.preferredAudioStreamID(
                    inPart: request.part,
                    preferredLanguage: preferences.defaultAudioLanguage
                ),
                // Text rides as segments, a bitmap one is burned, so any
                // subtitle is fine here.
                subtitleStreamID: preferredSubtitleStreamID(in: request.part),
                serverID: request.serverID
            )
            guard case .transcodeAvailable = result.outcome else {
                playbackDeliveryLogger.notice(
                    "Server stream unavailable for ratingKey \(request.ratingKey, privacy: .public) (outcome \(String(describing: result.outcome), privacy: .public)); proceeding with direct play"
                )
                return nil
            }
            return PlaybackDelivery(
                url: result.url,
                sanitizedURL: plexService.sanitizedPlaybackURLString(for: result.url),
                decision: .serverStream,
                engine: preferences.forceVLCKit ? .vlcKit : .avPlayer,
                reason: "Server stream: \(request.resolverDecision.reason)",
                transcodeSessionID: result.sessionID
            )
        } catch {
            playbackDeliveryLogger.error(
                "Server stream request failed for ratingKey \(request.ratingKey, privacy: .public): \(error.localizedDescription, privacy: .public); proceeding with direct play"
            )
            return nil
        }
    }

    /// Dolby Atmos / spatial audio and HDR video: a VLCKit-only file whose
    /// audio is Dolby, or whose video is HDR (HDR10, HDR10+, HLG, Dolby Vision
    /// 7/8), goes to AVPlayer through a lossless Plex remux. nil for anything
    /// short of a confirmed copy-remux, which keeps plain direct play.
    private func remuxDelivery(for request: PlaybackDeliveryRequest) async -> PlaybackDelivery? {
        await requestedRemux(
            for: request,
            audioStreamID: PlayerViewModel.preferredRemuxAudioStream(
                inPart: request.part,
                preferredLanguage: preferences.defaultAudioLanguage
            )?.id,
            subtitleStreamID: preferredSubtitleStreamID(in: request.part)
        )
    }

    /// `requestSpatialAudioRemux` decides conversion before contacting Plex:
    /// DV7 + TrueHD starts on AVPlayer with E-AC-3 audio.
    private func requestedRemux(
        for request: PlaybackDeliveryRequest,
        audioStreamID: Int?,
        subtitleStreamID: Int?
    ) async -> PlaybackDelivery? {
        guard let remux = await requestSpatialAudioRemux(
            ratingKey: request.ratingKey,
            mediaIndex: request.mediaIndex,
            media: request.media,
            part: request.part,
            audioStreamID: audioStreamID,
            subtitleStreamID: subtitleStreamID,
            persistsAudioSelection: false,
            sessionIdentifier: request.sessionIdentifier,
            serverID: request.serverID
        ) else { return nil }
        return PlaybackDelivery(
            url: remux.url,
            sanitizedURL: plexService.sanitizedPlaybackURLString(for: remux.url),
            decision: .spatialAudio,
            engine: .avPlayer,
            reason: remux.reason,
            transcodeSessionID: remux.transcodeSessionID,
            audioStreamID: audioStreamID,
            subtitleStreamID: subtitleStreamID,
            remux: remux
        )
    }

    private func preferredSubtitleStreamID(in part: PlexMediaPart) -> Int? {
        PlayerViewModel.preferredSubtitleStreamID(
            inPart: part,
            preferredLanguage: preferences.defaultSubtitleLanguage,
            forcedOnly: preferences.subtitleForcedOnly
        )
    }
}
