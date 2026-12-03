import SwiftUI

enum SettingsSupport {
    /// The Integrations row's detail: Athena's address, or that there is none.
    @MainActor
    static func athenaSubtitle(_ preferences: UserPreferences) -> String {
        guard let url = AthenaClient(address: preferences.athenaAddress)?.baseURL,
              let host = url.host(percentEncoded: false) else {
            return "Not set"
        }
        return url.port.map { "\(host):\($0)" } ?? host
    }

    static let playbackDefaultsFooterText = "Forced Only: automatic subtitles use forced tracks only.\nSize, Background, Color and Position style subtitles drawn on this device.\nSubtitles burned into a transcode can't be styled."

    #if os(tvOS)
    static let playbackBehaviorFooterText = "Play Starts: what Play does for something you've started.\nAuto-Skip: skips intros and credits after a short countdown.\nContinuous Play: shows Up Next after an episode and can start the next one.\nPause After: pauses autoplay after this many episodes, counting the current one.\nTrailer Previews: plays a muted trailer behind a title's page; also follows Auto-Play Video Previews in Accessibility."
    #else
    static let playbackBehaviorFooterText = "Play Starts: what Play does for something you've started.\nAuto-Skip: skips intros and credits after a short countdown.\nContinuous Play: shows Up Next after an episode and can start the next one.\nPause After: pauses autoplay after this many episodes, counting the current one.\nEpisode Buttons: Previous and Next Episode beside Play.\nDouble-Tap to Seek: seek zones on the left and right of the player."
    #endif

    #if os(tvOS)
    static let playbackAdvancedFooterText = "Dolby Atmos: plays Atmos tracks in MKV and similar files through Apple's player, which sends Atmos to your receiver or TV.\nHDR & Dolby Vision: plays HDR10, HDR10+, HLG and Dolby Vision through Apple's player.\nDolby Vision 7 → 8.1: converts UHD Blu-ray Dolby Vision so a Dolby Vision display doesn't fall back to HDR10. Turn it off if those titles misbehave.\nPlex repackages the file without re-encoding, so quality stays the original's.\nForce AVPlayer and Force VLCKit skip automatic engine selection; only one can be on. AVPlayer may fail on formats it can't handle."
    #else
    static let playbackAdvancedFooterText = "Dolby Atmos & Spatial Audio: plays Atmos and surround Dolby tracks through Apple's player, which enables spatial audio on AirPods.\nHDR & Dolby Vision: plays HDR10, HDR10+, HLG and Dolby Vision through Apple's player.\nDolby Vision 7 → 8.1: converts UHD Blu-ray Dolby Vision so a Dolby Vision display doesn't fall back to HDR10. Turn it off if those titles misbehave.\nPlex repackages the file without re-encoding, so quality stays the original's.\nForce AVPlayer and Force VLCKit skip automatic engine selection; only one can be on. AVPlayer may fail on formats it can't handle."
    #endif
    static let downloadsFooterText = "Download Quality: which Plex version is saved.\nWi-Fi Only: waits for a non-cellular network.\nSmart Downloads: keeps the next episodes of downloaded shows ready, and removes an episode once you've watched it.\nNothing is deleted from your server."
    static let navigationFooterText = "Navigation Tabs: which libraries and Live TV appear in the navigation bar, and their order.\nLibrary Order: the order of your libraries everywhere in Ithaca. Saved to your Plex account.\nServer Priority: which server Ithaca uses, and which plays a title on more than one."
    static let homeFooterText = "Personalized shelves: recommendations on Home from what you watch and rate.\nAsk for Ratings: asks how a title was when it ends, while Seerr is connected.\nShow Live TV: a row of channels airing now. The Live TV tab is set in Navigation Tabs.\nShow Pick Something and Show Your Requests: turn those rows on or off."
    static let appearanceFooterText = "System follows your device. Light and Dark override it for the whole app.\nHide Spoilers: blurs pictures and hides summaries of episodes you haven't started."
    static let aboutFooterText = "Ithaca is open source. Visit the repository."
    static let accountFooterText = "Clears the saved Plex session and returns to the sign-in flow."
    static let accountManagementFooterText = "Opens your Plex account settings inside Ithaca. Plex account deletion is available there."
    static let githubURL = URL(string: "https://github.com/inceptyon-labs/ithaca")!
    static let plexAccountURL = URL(string: "https://app.plex.tv/desktop/#!/settings/account")!

    static var subtitleLanguageOptions: [String] {
        var options = [""] + CommonLanguage.allCases.map(\.code)

        if let systemLanguageCode = UserPreferences.systemPreferredSubtitleLanguageCode,
           !options.contains(systemLanguageCode) {
            options.insert(systemLanguageCode, at: 1)
        }

        return options
    }

    static var audioLanguageOptions: [String] {
        CommonLanguage.allCases.map(\.code)
    }

    static var passoutProtectionEpisodeOptions: [Int?] {
        [nil] + Array(1...10).map(Optional.some)
    }

    @MainActor
    static func libraryTabsSummary(_ preferences: UserPreferences) -> String {
        let visibleCount = preferences.libraryTabOrder.filter {
            preferences.isLibraryTabVisible($0)
        }.count

        if visibleCount == preferences.libraryTabOrder.count {
            return "All Visible"
        }
        return "\(visibleCount) Visible"
    }

    /// Reflects every section of the connected server, including the music and
    /// photo libraries Ithaca itself does not browse, because the order is shared
    /// with the Plex account.
    @MainActor
    static func libraryOrderSummary(_ plexService: PlexService) -> String {
        let count = plexService.libraryOrder.sections.count
        guard count > 0 else { return "" }
        let hidden = plexService.libraryOrder.hiddenSectionIdentities.count
        return hidden == 0 ? "\(count) Libraries" : "\(count) Libraries, \(hidden) Hidden"
    }

    /// Names the server on a single-server account — the count would be noise
    /// there — and otherwise says how many of them Ithaca is using.
    @MainActor
    static func serverPrioritySummary(_ plexService: PlexService) -> String {
        let servers = plexService.pool.servers
        guard !servers.isEmpty else { return "" }

        if servers.count == 1, let name = servers.values.first?.name.nilIfEmpty {
            return name
        }

        let enabled = servers.keys.filter { plexService.serverPriority.isEnabled($0) }.count
        return enabled == servers.count ? "\(servers.count) Servers" : "\(enabled) of \(servers.count)"
    }

    @MainActor
    static func subtitleLanguageBinding(_ preferences: UserPreferences) -> Binding<String> {
        Binding(
            get: { preferences.defaultSubtitleLanguage ?? "" },
            set: { preferences.defaultSubtitleLanguage = $0.isEmpty ? nil : $0 }
        )
    }

    static func subtitleDisplayName(for code: String) -> String {
        code.isEmpty ? "None" : languageDisplayName(for: code)
    }

    static func languageDisplayName(for code: String) -> String {
        if let commonLanguage = CommonLanguage(rawValue: code) {
            return commonLanguage.displayName
        }

        return Locale.current.localizedString(forLanguageCode: code) ?? code.uppercased()
    }

    static func passoutProtectionDisplayName(for episodeLimit: Int?) -> String {
        guard let episodeLimit else { return "Disabled" }
        return episodeLimit == 1 ? "1 Episode" : "\(episodeLimit) Episodes"
    }
}

enum CommonLanguage: String, CaseIterable, Identifiable {
    case english = "en"
    case spanish = "es"
    case french = "fr"
    case german = "de"
    case italian = "it"
    case portuguese = "pt"
    case dutch = "nl"
    case russian = "ru"
    case japanese = "ja"
    case korean = "ko"
    case chinese = "zh"
    case arabic = "ar"
    case hindi = "hi"
    case swedish = "sv"
    case norwegian = "no"
    case danish = "da"
    case finnish = "fi"
    case polish = "pl"
    case czech = "cs"
    case romanian = "ro"
    case turkish = "tr"
    case thai = "th"
    case vietnamese = "vi"
    case indonesian = "id"
    case malay = "ms"
    case hebrew = "he"

    var id: String { rawValue }
    var code: String { rawValue }

    var displayName: String {
        switch self {
        case .english: "English"
        case .spanish: "Spanish"
        case .french: "French"
        case .german: "German"
        case .italian: "Italian"
        case .portuguese: "Portuguese"
        case .dutch: "Dutch"
        case .russian: "Russian"
        case .japanese: "Japanese"
        case .korean: "Korean"
        case .chinese: "Chinese"
        case .arabic: "Arabic"
        case .hindi: "Hindi"
        case .swedish: "Swedish"
        case .norwegian: "Norwegian"
        case .danish: "Danish"
        case .finnish: "Finnish"
        case .polish: "Polish"
        case .czech: "Czech"
        case .romanian: "Romanian"
        case .turkish: "Turkish"
        case .thai: "Thai"
        case .vietnamese: "Vietnamese"
        case .indonesian: "Indonesian"
        case .malay: "Malay"
        case .hebrew: "Hebrew"
        }
    }
}
