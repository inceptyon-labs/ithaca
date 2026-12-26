import SwiftUI

/// Reorders the connected servers' libraries and hides the ones the user does
/// not want on Home or in the library list. Both are account-level Plex
/// settings (the sidebar's pinned sources), so they also drive the sidebar in
/// Plex Web and the other Plex apps.
///
/// This view owns the view model and its load/error states for both platforms;
/// the editors differ because the input models do. iOS/iPadOS use native list
/// editing (`EditButton` + `onMove`). tvOS uses per-row position menus — the same
/// pattern as Navigation Tabs. **Do not replace the tvOS menus with a
/// focus-driven pick-up**: the previous Home layout editor did that and it was
/// unusable on a real remote (directional commands only reach an `onMoveCommand`
/// handler when the focus engine has no candidate, and the tab bar sits above
/// this screen).
struct LibraryOrderSettingsView: View {
    @Environment(PlexService.self) private var plexService
    @State private var viewModel: LibraryOrderSettingsViewModel?

    var body: some View {
        content
            .background(Color.ithacaBackground.ignoresSafeArea())
            .ithacaNavigationTitle("Library Order")
            .ithacaNavigationBarTitleDisplayModeInline()
            .task {
                let model = viewModel ?? LibraryOrderSettingsViewModel(plexService: plexService)
                viewModel = model
                // tvOS re-runs this after every option-list pop; reloading then
                // would overwrite the edit still waiting on its write.
                if model.libraries.isEmpty {
                    await model.load()
                } else {
                    model.refreshIfServersChanged()
                }
            }
            // Picks up a server that connected after the list was read. Until
            // it is listed, writes leave that server's pins alone.
            .onChange(of: plexService.libraryOrder.machineIdentifiers) {
                viewModel?.refreshIfServersChanged()
            }
            .onChange(of: plexService.libraryOrder.isOrderReadable) {
                viewModel?.refreshIfServersChanged()
            }
            .onDisappear {
                guard let viewModel else { return }
                // The debounce may still be counting down; leaving the screen
                // must not drop the edit.
                Task { await viewModel.flushPendingWrite() }
            }
    }

    @ViewBuilder
    private var content: some View {
        if let viewModel {
            if viewModel.isLoading, viewModel.libraries.isEmpty {
                FeatureLoadingView()
            } else if let error = viewModel.error, viewModel.libraries.isEmpty {
                FeatureErrorView(message: error) {
                    Task { await viewModel.load() }
                }
            } else {
                editor(viewModel)
            }
        } else {
            FeatureLoadingView()
        }
    }

    @ViewBuilder
    private func editor(_ viewModel: LibraryOrderSettingsViewModel) -> some View {
        #if os(tvOS)
        tvEditor(viewModel)
        #else
        iosEditor(viewModel)
        #endif
    }

    // MARK: - iOS

    #if !os(tvOS)
    private func iosEditor(_ viewModel: LibraryOrderSettingsViewModel) -> some View {
        List {
            Section {
                ForEach(viewModel.shownLibraries) { library in
                    iosRow(viewModel, library: library, isHidden: false)
                }
                .onMove { offsets, destination in
                    viewModel.moveShown(fromOffsets: offsets, toOffset: destination)
                }
            } header: {
                HStack {
                    Text("Order")
                        .foregroundStyle(Color.ithacaTextSecondary)

                    Spacer()

                    if viewModel.isSaving {
                        ProgressView()
                    }
                }
            } footer: {
                Text("Drag to set the order of your libraries. Hidden libraries stay off Home and the library list. Both are saved to your Plex account, so other Plex apps use them too.")
                    .foregroundStyle(Color.ithacaTextSecondary)
            }
            .listRowBackground(Color.ithacaSurface)

            if !viewModel.hiddenLibraries.isEmpty {
                Section {
                    ForEach(viewModel.hiddenLibraries) { library in
                        iosRow(viewModel, library: library, isHidden: true)
                    }
                } header: {
                    Text("Hidden")
                        .foregroundStyle(Color.ithacaTextSecondary)
                }
                .listRowBackground(Color.ithacaSurface)
            }

            if let saveError = viewModel.saveError {
                Section {
                    Text(saveError)
                        .foregroundStyle(Color.ithacaTextSecondary)
                }
                .listRowBackground(Color.ithacaSurface)
            }
        }
        .contentMargins(.top, 12, for: .scrollContent)
        .ithacaScrollContentBackgroundHidden()
        .toolbar {
            EditButton()
        }
    }

    private func iosRow(
        _ viewModel: LibraryOrderSettingsViewModel,
        library: PlexLibrary,
        isHidden: Bool
    ) -> some View {
        HStack {
            Label(
                viewModel.displayTitle(for: library),
                systemImage: Self.iconName(for: library)
            )
            .foregroundStyle(isHidden ? Color.ithacaTextSecondary : Color.ithacaTextPrimary)

            Spacer()

            Button(isHidden ? "Show" : "Hide") {
                viewModel.setHidden(library, !isHidden)
            }
            .buttonStyle(.borderless)
        }
    }
    #endif

    // MARK: - tvOS

    #if os(tvOS)
    private func tvEditor(_ viewModel: LibraryOrderSettingsViewModel) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TVSettingsMetrics.sectionSpacing) {
                TVSettingsSection(
                    title: "Order",
                    footer: "Choose the position of each library, or hide it from Home and the library list. Both are saved to your Plex account, so other Plex apps use them too."
                ) {
                    tvRows(viewModel, libraries: viewModel.shownLibraries)
                }

                if !viewModel.hiddenLibraries.isEmpty {
                    TVSettingsSection(title: "Hidden") {
                        tvRows(viewModel, libraries: viewModel.hiddenLibraries)
                    }
                }

                if let saveError = viewModel.saveError {
                    Text(saveError)
                        .font(IthacaFont.TV.caption)
                        .foregroundStyle(Color.ithacaTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, TVSettingsMetrics.contentInset)
                }
            }
            .frame(maxWidth: 980, alignment: .leading)
            .padding(.horizontal, 60)
            .padding(.top, 48)
            .padding(.bottom, 88)
        }
    }

    private var tvRowDivider: some View {
        Rectangle()
            .fill(Color.ithacaTextSecondary.opacity(0.16))
            .frame(height: 1)
    }

    private func tvRows(
        _ viewModel: LibraryOrderSettingsViewModel,
        libraries: [PlexLibrary]
    ) -> some View {
        // Keyed on the library's own id (`serverID|key`); `key` alone
        // repeats across servers.
        ForEach(Array(libraries.enumerated()), id: \.element.id) { index, library in
            if index > 0 {
                tvRowDivider
            }

            TVSettingsMenuRow(
                title: viewModel.displayTitle(for: library),
                options: viewModel.slots(for: library),
                selection: slotBinding(viewModel, for: library),
                selectedTitle: LibraryOrderPositionName.label(for: viewModel.slot(of: library))
            ) {
                LibraryOrderPositionName.label(for: $0)
            }
        }
    }

    private func slotBinding(
        _ viewModel: LibraryOrderSettingsViewModel,
        for library: PlexLibrary
    ) -> Binding<LibraryOrderSettingsViewModel.LibrarySlot> {
        Binding(
            get: { viewModel.slot(of: library) },
            set: { viewModel.move(library, to: $0) }
        )
    }
    #endif

    // MARK: - Shared

    /// Music and photo sections are listed here even though Ithaca cannot browse
    /// them, so they need icons `PlexLibraryType` does not model.
    private static func iconName(for library: PlexLibrary) -> String {
        if let systemImage = library.libraryType?.systemImage {
            return systemImage
        }

        switch library.type {
        case "artist":
            return "music.note"
        case "photo":
            return "photo"
        default:
            return "folder"
        }
    }
}

#if os(tvOS)
/// Position labels for the tvOS order menus. Formatted rather than hardcoded so
/// the list is not capped at a handful of names — a server can have any number of
/// sections. `NumberFormatter` is not `Sendable`, so the cached instance is
/// pinned to the main actor.
@MainActor
private enum LibraryOrderPositionName {
    private static let formatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .ordinal
        return formatter
    }()

    static func label(for slot: LibraryOrderSettingsViewModel.LibrarySlot) -> String {
        switch slot {
        case .position(let index):
            formatter.string(from: NSNumber(value: index + 1)) ?? "\(index + 1)"
        case .hidden:
            "Hidden"
        }
    }
}
#endif
