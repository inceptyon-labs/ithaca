import Foundation
import Testing
@testable import Ithaca

/// Which way `startPlaybackSession` streams an item, for each answer the
/// server can give. AirPlay isn't covered: it needs a real AirPlay route.
@Suite("Playback session start", .serialized)
@MainActor
struct PlaybackSessionStartTests {
    nonisolated private static let decisionPath = "/video/:/transcode/universal/decision"
    nonisolated private static let stopPath = "/video/:/transcode/universal/stop"

    nonisolated private static let h264 = #"{"id":10,"streamType":1,"codec":"h264"}"#
    nonisolated private static let dolbyVision5 =
        #"{"id":10,"streamType":1,"codec":"hevc","DOVIPresent":true,"DOVIProfile":5,"DOVIBLCompatID":0}"#
    nonisolated private static let aac = #"{"id":11,"streamType":2,"codec":"aac","channels":2,"selected":true}"#
    nonisolated private static let atmos =
        #"{"id":11,"streamType":2,"codec":"eac3","channels":6,"selected":true,"displayTitle":"English (EAC3 5.1 Atmos)"}"#

    nonisolated private static let declined = #"{"MediaContainer":{"generalDecisionCode":2000,"transcodeDecisionCode":2000}}"#

    nonisolated private static func accepted(video: String, audio: String) -> String {
        #"""
        {"MediaContainer":{"generalDecisionCode":1001,"transcodeDecisionCode":1001,"Metadata":[{"Media":[
          {"container":"mp4","Part":[{"container":"mp4","Stream":[
            {"streamType":1,"codec":"h264","decision":"\#(video)"},
            {"streamType":2,"codec":"eac3","decision":"\#(audio)","channels":6}
          ]}]}]}]}}
        """#
    }

    nonisolated private static func movie(container: String, streams: [String]) -> String {
        #"""
        {"MediaContainer":{"Metadata":[{"ratingKey":"1","key":"/library/metadata/1","type":"movie","title":"Clip",
          "duration":600000,"viewOffset":90000,"Media":[{"id":5,"container":"\#(container)","Part":[
            {"id":6,"key":"/library/parts/6/clip.\#(container)","container":"\#(container)",
             "Stream":[\#(streams.joined(separator: ","))]}]}]}]}}
        """#
    }

    private func stub(
        _ details: String,
        decision: @escaping @Sendable () -> String = { PlaybackSessionStartTests.declined }
    ) throws -> PlexServerStub {
        try PlexServerStub { url in
            switch url.path {
            case "/library/metadata/1": details
            case Self.decisionPath: decision()
            default: "{}"
            }
        }
    }

    private func start(
        _ stub: PlexServerStub,
        prepare: (PlaybackCoordinator) -> Void = { _ in }
    ) async -> (PlaybackCoordinator, PlaybackSessionOutcome) {
        // The simulator's saved player settings must not pick the route.
        // Setting a preference saves it, so the old values go back.
        let preferences = UserPreferences()
        let saved = (preferences.forceAVPlayer, preferences.forceVLCKit, preferences.spatialAudioRemuxEnabled)
        preferences.forceAVPlayer = false
        preferences.forceVLCKit = false
        preferences.spatialAudioRemuxEnabled = true
        defer {
            preferences.forceAVPlayer = saved.0
            preferences.forceVLCKit = saved.1
            preferences.spatialAudioRemuxEnabled = saved.2
        }
        let playback = PlaybackCoordinator(plexService: stub.service, preferences: preferences)
        let attemptID = UUID()
        playback.currentPlaybackAttemptID = attemptID
        prepare(playback)
        let outcome = await playback.startPlaybackSession(
            id: PlexItemID(serverID: stub.serverID, ratingKey: "1"),
            startPositionOverride: nil,
            resumeOffsetMilliseconds: nil,
            selectedMediaID: nil,
            attemptID: attemptID
        )
        playback.cancelDirectPlayFallbackWatch()
        playback.timelineTimer?.invalidate()
        return (playback, outcome)
    }

    @Test("An MP4 with standard codecs direct plays on AVPlayer from the saved position, without asking for a transcode")
    func directPlaysMP4() async throws {
        let stub = try stub(Self.movie(container: "mp4", streams: [Self.h264, Self.aac]))
        let (playback, outcome) = await start(stub)
        #expect(outcome.isStarted)
        #expect(playback.debugInfo?.decision.isDirectPlay == true)
        #expect(playback.debugInfo?.engine == .avPlayer)
        #expect(playback.playbackSource?.url.path == "/library/parts/6/clip.mp4")
        #expect(playback.playbackSource?.startPosition == 90)
        #expect(playback.activeTranscodeSessionID == nil)
        #expect(playback.activeAudioStreamID == 11)
        #expect(playback.activePlaybackServerID == stub.serverID)
        #expect(stub.requests(to: Self.decisionPath).isEmpty)
    }

    @Test("An MKV without Dolby audio direct plays on VLCKit")
    func directPlaysMKV() async throws {
        let stub = try stub(Self.movie(container: "mkv", streams: [Self.h264, Self.aac]))
        let (playback, outcome) = await start(stub)
        #expect(outcome.isStarted)
        #expect(playback.debugInfo?.decision.isDirectPlay == true)
        #expect(playback.debugInfo?.engine == .vlcKit)
    }

    @Test("A copied Atmos remux plays on AVPlayer")
    func remuxesAtmos() async throws {
        let stub = try stub(
            Self.movie(container: "mkv", streams: [Self.h264, Self.atmos]),
            decision: { Self.accepted(video: "copy", audio: "copy") }
        )
        let (playback, outcome) = await start(stub)
        #expect(outcome.isStarted)
        #expect(playback.debugInfo?.decision.isSpatialAudio == true)
        #expect(playback.debugInfo?.engine == .avPlayer)
        #expect(playback.playbackSource?.url.path.hasSuffix(".m3u8") == true)
        #expect(playback.activeTranscodeSessionID != nil)
        #expect(playback.activeAudioStreamID == 11)
        #expect(playback.remuxAudioConversion == nil)
    }

    @Test("A remux that would re-encode the video is stopped, and the file direct plays")
    func declinedRemuxDirectPlays() async throws {
        let stub = try stub(
            Self.movie(container: "mkv", streams: [Self.h264, Self.atmos]),
            decision: { Self.accepted(video: "transcode", audio: "copy") }
        )
        let (playback, outcome) = await start(stub)
        #expect(outcome.isStarted)
        #expect(playback.debugInfo?.decision.isDirectPlay == true)
        #expect(playback.debugInfo?.engine == .vlcKit)
        #expect(playback.activeTranscodeSessionID == nil)
        #expect(await stub.receives(Self.stopPath))
    }

    @Test("Dolby Vision 5 that can't be copied plays as a server stream")
    func dolbyVision5ServerStream() async throws {
        let stub = try stub(
            Self.movie(container: "mkv", streams: [Self.dolbyVision5, Self.atmos]),
            decision: { Self.accepted(video: "transcode", audio: "copy") }
        )
        let (playback, outcome) = await start(stub)
        #expect(outcome.isStarted)
        let info = try #require(playback.debugInfo)
        guard case .serverStream = info.decision else {
            Issue.record("expected a server stream, got \(info.decision)")
            return
        }
        #expect(info.engine == .avPlayer)
        #expect(playback.activeTranscodeSessionID != nil)
        #expect(playback.activeAudioStreamID == 11)
    }

    @Test("Dolby Vision 5 still direct plays when the server refuses to stream it")
    func dolbyVision5DirectPlaysWhenRefused() async throws {
        let stub = try stub(Self.movie(container: "mkv", streams: [Self.dolbyVision5, Self.atmos]))
        let (playback, outcome) = await start(stub)
        #expect(outcome.isStarted)
        #expect(playback.debugInfo?.decision.isDirectPlay == true)
        #expect(playback.activeTranscodeSessionID == nil)
        #expect(!stub.requests(to: Self.decisionPath).isEmpty)
    }

    @Test("An item without a file fails without touching the session that was playing")
    func noPlayableMedia() async throws {
        let stub = try stub(#"""
            {"MediaContainer":{"Metadata":[{"ratingKey":"1","key":"/library/metadata/1","type":"movie","title":"Clip"}]}}
            """#)
        let (playback, outcome) = await start(stub) { $0.ratingKey = "playing" }
        #expect(outcome.failureMessage == "No playable media found.")
        #expect(playback.ratingKey == "playing")
        #expect(playback.engine == nil)
    }

    @Test("An attempt replaced while the server decides stops the stream it asked for and leaves the session alone")
    func supersededDuringDecision() async throws {
        final class Box: @unchecked Sendable { weak var playback: PlaybackCoordinator? }
        let box = Box()
        let stub = try stub(
            Self.movie(container: "mkv", streams: [Self.h264, Self.atmos]),
            decision: {
                DispatchQueue.main.sync {
                    MainActor.assumeIsolated { box.playback?.currentPlaybackAttemptID = UUID() }
                }
                return Self.accepted(video: "copy", audio: "copy")
            }
        )
        let (playback, outcome) = await start(stub) {
            box.playback = $0
            $0.ratingKey = "playing"
        }
        #expect(outcome.isSuperseded)
        #expect(playback.ratingKey == "playing")
        #expect(playback.engine == nil)
        #expect(playback.activeTranscodeSessionID == nil)
        #expect(await stub.receives(Self.stopPath))
    }

    @Test("Nothing streams before the Plex profile is verified")
    func unverifiedSession() async throws {
        let stub = try stub(Self.movie(container: "mp4", streams: [Self.h264, Self.aac]))
        stub.service.homeBootstrapCompleted = false
        let (_, outcome) = await start(stub)
        #expect(outcome.failureMessage == PlaybackCoordinator.unverifiedSessionMessage)
        #expect(stub.requests(to: "/library/metadata/1").isEmpty)
    }
}

private extension PlaybackSessionOutcome {
    var isStarted: Bool { if case .started = self { true } else { false } }
    var isSuperseded: Bool { if case .superseded = self { true } else { false } }
    var failureMessage: String? { if case let .hardFailure(message) = self { message } else { nil } }
}
