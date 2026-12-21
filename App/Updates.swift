#if PUBLIC_UPDATES
    import Combine
    import SwiftUI
    import Sparkle

    @MainActor
    final class Updates: ObservableObject {
        static let shared = Updates()
        private let controller: SPUStandardUpdaterController
        var updater: SPUUpdater { controller.updater }
        @Published private(set) var ready = false
        @Published private(set) var checks = false
        @Published private(set) var downloads = false

        private init() {
            controller = SPUStandardUpdaterController(
                startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
            updater.publisher(for: \.canCheckForUpdates).assign(to: &$ready)
            updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$checks)
            updater.publisher(for: \.automaticallyDownloadsUpdates).assign(to: &$downloads)
        }

        func check() { controller.checkForUpdates(nil) }

        // Exercise the embedded framework without starting a network request or opening the vault.
        static func verifyConfiguration() {
            let bundle = Bundle.main
            let settings = bundle.infoDictionary ?? [:]
            let controller = SPUStandardUpdaterController(
                startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
            guard bundle.bundleIdentifier == "it.convallaria.dotconnect",
                let encoded = settings["SUPublicEDKey"] as? String,
                Data(base64Encoded: encoded)?.count == 32,
                settings["SURequireSignedFeed"] as? Bool == true,
                settings["SURequireFeedBundleIdentifier"] as? Bool == true,
                settings["SUVerifyUpdateBeforeExtraction"] as? Bool == true,
                settings["SUEnableSystemProfiling"] as? Bool == false,
                controller.updater.feedURL?.absoluteString == settings["SUFeedURL"] as? String
            else { exit(1) }
            if settings["SUEnableAutomaticChecks"] as? Bool == false {
                // In a local rehearsal, check Sparkle's startup validation before the run loop.
                do { try controller.updater.start() } catch { exit(1) }
            }
            print("Updater OK · signed feed and archive verification enabled")
        }
    }

    struct CheckForUpdates: View {
        @ObservedObject private var updates = Updates.shared
        var body: some View {
            Button("Check for Updates…", action: updates.check).disabled(!updates.ready)
        }
    }

    struct UpdatePreferences: View {
        @ObservedObject private var updates = Updates.shared
        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SectionTitle(title: "Updates")
                    Spacer()
                    CheckForUpdates().controlSize(.small)
                }
                Panel {
                    Toggle(
                        isOn: Binding(
                            get: { updates.checks },
                            set: { updates.updater.automaticallyChecksForUpdates = $0 })
                    ) {
                        InlineRow(
                            icon: "arrow.triangle.2.circlepath", title: "Check automatically",
                            subtitle: "Look for new releases on GitHub.")
                    }.toggleStyle(.switch).controlSize(.small).padding(16)
                    Divider().padding(.leading, 64)
                    Toggle(
                        isOn: Binding(
                            get: { updates.checks && updates.downloads },
                            set: { updates.updater.automaticallyDownloadsUpdates = $0 })
                    ) {
                        InlineRow(
                            icon: "arrow.down.circle", title: "Install updates automatically",
                            subtitle: "Download verified updates and install when you quit.")
                    }.toggleStyle(.switch).controlSize(.small).padding(16).disabled(!updates.checks)
                }
            }
        }
    }
#endif
