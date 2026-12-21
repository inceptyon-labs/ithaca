import AVFoundation
import Foundation
import SwiftUI
import Testing
@testable import Ithaca

@MainActor
struct PlayerScrubTests {
    @Test func releasingAScrubShowsTheTargetBeforeTheNextSync() {
        let engine = SeekingPlaybackEngine()
        let viewModel = PlayerViewModel(engine: engine)
        viewModel.sync()
        defer { viewModel.cleanup() }

        viewModel.beginScrub()
        viewModel.updateScrub(to: 400)
        viewModel.endScrub()
        #expect(viewModel.displayPosition == 400)

        viewModel.seek(by: 30)
        viewModel.seek(by: 30)
        #expect(viewModel.displayPosition == 460)
    }

    @Test func scrubMovesFromThePlayheadAndStopsAtTheEndsOfTheBar() {
        let viewModel = PlayerViewModel(engine: SeekingPlaybackEngine())
        viewModel.sync()
        defer { viewModel.cleanup() }

        viewModel.beginScrub()
        #expect(viewModel.displayPosition == 120)
        viewModel.moveScrub(byTrackFraction: 0.1)
        #expect(viewModel.displayPosition == 180)
        viewModel.moveScrub(byTrackFraction: 2)
        #expect(viewModel.displayPosition == 600)
        viewModel.moveScrub(byTrackFraction: -0.5)
        #expect(viewModel.displayPosition == 300)
    }

    @Test func seekIntoTheCreditsRaisesThePosterOnlyOnceItLands() {
        let credits = PlexMarker(id: 7, type: "credits", startTimeOffset: 480_000, endTimeOffset: 600_000)
        let engine = SeekingPlaybackEngine()
        let viewModel = PlayerViewModel(engine: engine, markers: [credits])
        var notified: [Int?] = []
        viewModel.upNextPosterHandler = { notified.append($0?.id) }
        viewModel.sync()
        defer { viewModel.cleanup() }

        engine.isSeekPending = true
        viewModel.seek(to: 500, revealControls: false)
        viewModel.sync()
        #expect(notified.isEmpty)
        engine.isSeekPending = false
        viewModel.sync()
        #expect(notified == [7])

        engine.isSeekPending = true
        viewModel.seek(to: 100, revealControls: false)
        viewModel.sync()
        #expect(notified == [7, nil])
    }

    @Test func stallRecoveryWaitsOutAPause() {
        let engine = SeekingPlaybackEngine()
        let viewModel = PlayerViewModel(engine: engine)
        viewModel.sync()
        defer { viewModel.cleanup() }

        engine.isBuffering = true
        engine.state = .paused
        viewModel.stalledPlaybackStartedAt = .distantPast
        viewModel.lastProgressAt = .distantPast
        viewModel.sync()
        engine.state = .playing
        viewModel.sync()
        #expect(engine.stallRecoveries == 0)

        viewModel.stalledPlaybackStartedAt = .distantPast
        viewModel.sync()
        #expect(engine.stallRecoveries == 1)
    }

    #if !os(tvOS)
    @Test func scrubSlowsAsTheFingerLeavesTheBar() {
        #expect(PlayerSeekBar.dragSpeed(verticalDistance: 0) == 1)
        #expect(PlayerSeekBar.dragSpeed(verticalDistance: 50) == 1)
        #expect(PlayerSeekBar.dragSpeed(verticalDistance: 100) == 0.5)
        #expect(PlayerSeekBar.dragSpeed(verticalDistance: 2_000) == 0.1)
    }
    #endif
}

@MainActor
private final class SeekingPlaybackEngine: PlaybackEngine {
    var state: PlaybackState = .playing
    var isSeekPending = false
    var stallRecoveries = 0
    var currentTime: TimeInterval = 120
    let duration: TimeInterval = 600
    var isBuffering = false
    let error: PlaybackError? = nil
    var onPlaybackEnded: (@MainActor () -> Void)?
    let availableSubtitleTracks: [SubtitleTrack] = []
    let availableAudioTracks: [AudioTrack] = []
    let selectedSubtitleTrackID: Int? = nil
    let selectedAudioTrackID: Int? = nil
    private let player = AVPlayer()

    var playbackCoordinator: AVPlaybackCoordinator { player.playbackCoordinator }

    func load(source: PlaybackSource) {}
    func play() {}
    func pause() {}
    func stop() {}
    func seek(to position: TimeInterval) { currentTime = position }
    func setPlaybackRate(_ rate: Float) {}
    func configureCoordinatedPlayback(itemIdentifier: String?) {}
    func recoverFromStall() { stallRecoveries += 1 }
    func handleReturnToForeground() {}
    func selectSubtitleTrack(_ track: SubtitleTrack?) {}
    func selectAudioTrack(_ track: AudioTrack) {}
    func makePlayerView() -> AnyView { AnyView(EmptyView()) }
}
