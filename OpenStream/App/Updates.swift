import Foundation
import Observation
import OpenStreamCore
import SwiftUI

/// Looks for a newer OpenStream among the project's GitHub releases: once a day by itself (Settings
/// → General), or when asked (OpenStream → Check for Updates…). It only offers the download page;
/// the build is ad-hoc signed, so the viewer installs it as they installed this one.
@Observable
final class UpdateChecker {
    struct Release: Decodable, Identifiable {
        let tagName: String
        let name: String?
        let body: String?
        let htmlUrl: URL
        let draft: Bool
        let prerelease: Bool

        var id: String { tagName }
        var version: String { tagName.hasPrefix("v") ? String(tagName.dropFirst()) : tagName }
    }

    /// What the window shows: a newer release, or (after a check that was asked for) that there is none.
    enum Offer: Identifiable {
        case available(Release)
        case upToDate
        case failed(String)

        var id: String {
            switch self {
            case .available(let release): release.tagName
            case .upToDate: "upToDate"
            case .failed: "failed"
            }
        }
    }

    var offer: Offer?
    private(set) var isChecking = false

    @ObservationIgnored private let defaults = UserDefaults.standard
    private static let latestURL = URL(string: "https://api.github.com/repos/Ivorisnoob/openstream-apple/releases/latest")!
    private enum Keys {
        static let lastCheck = "openstream.updates.lastCheck"
        static let skipped = "openstream.updates.skipped"
    }

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// At launch: a check a day at most, quietly, and never offering a version the viewer skipped.
    func checkIfDue(enabled: Bool) {
        guard enabled else { return }
        if let last = defaults.object(forKey: Keys.lastCheck) as? Date, Date.now.timeIntervalSince(last) < 86_400 { return }
        Task { await check(asked: false) }
    }

    func check(asked: Bool) async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        do {
            var request = URLRequest(url: Self.latestURL)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let release = try decoder.decode(Release.self, from: data)
            defaults.set(Date.now, forKey: Keys.lastCheck)
            let isNewer = !release.draft && !release.prerelease && AppVersion.isNewer(release.version, than: currentVersion)
            if isNewer, asked || defaults.string(forKey: Keys.skipped) != release.version {
                offer = .available(release)
            } else if asked {
                offer = .upToDate
            }
        } catch {
            if asked { offer = .failed("GitHub couldn't be reached. Check your connection and try again.") }
        }
    }

    func skip(_ release: Release) {
        defaults.set(release.version, forKey: Keys.skipped)
        offer = nil
    }
}

/// The update window, as a sheet on the main window: the release's notes and a way to its page.
struct UpdateSheet: View {
    let offer: UpdateChecker.Offer
    let open: (URL) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch offer {
            case .available(let release):
                Text("OpenStream \(release.version) Is Available").font(.headline)
                Text("You have \(app.updates.currentVersion). Download the new version from GitHub, then drag it to Applications to replace this one.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let notes = release.body?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
                    ScrollView {
                        Text((try? AttributedString(markdown: notes, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(notes))
                            .font(.callout)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 220)
                    .padding(10)
                    .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
                }
                HStack {
                    Button("Skip This Version") { app.updates.skip(release) }
                    Spacer()
                    Button("Later") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Download") {
                        open(release.htmlUrl)
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            case .upToDate:
                Text("OpenStream Is Up to Date").font(.headline)
                Text("Version \(app.updates.currentVersion) is the newest.").foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("OK") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            case .failed(let message):
                Text("Couldn't Check for Updates").font(.headline)
                Text(message).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("OK") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
