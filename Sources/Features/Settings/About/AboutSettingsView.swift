import Foundation
import SwiftUI

/// The About tab: Mew's version, GPL-3.0 license, source code link, and third-party acknowledgments.
struct AboutSettingsView: View {
    let appName: String
    let version: String
    let entries: [ThirdPartyNotice]

    @State private var isShowingLicenseSheet = false

    init(
        appName: String = LicenseCatalog.appName(),
        version: String = LicenseCatalog.appVersion(),
        entries: [ThirdPartyNotice] = LicenseCatalog.entries
    ) {
        self.appName = appName
        self.version = version
        self.entries = entries
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: appName)
                            .font(.headline)
                        Text("GNU General Public License v3.0 (GPL-3.0)", bundle: .module)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Text(verbatim: version)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .textSelection(.enabled)
                }

                LabeledContent {
                    HStack(spacing: 12) {
                        Link(destination: LicenseCatalog.mewSourceURL) {
                            Text("Source Code", bundle: .module)
                        }
                        .help(Text(verbatim: LicenseCatalog.mewSourceURL.absoluteString))

                        Button {
                            isShowingLicenseSheet = true
                        } label: {
                            Text("View GPL-3.0 License…", bundle: .module)
                        }
                    }
                } label: {
                    Text("License & Source", bundle: .module)
                }
            }

            Section {
                ForEach(entries) { entry in
                    NoticeRow(entry: entry)
                }
            } header: {
                Text("Open-Source Acknowledgments", bundle: .module)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .sheet(isPresented: $isShowingLicenseSheet) {
            LicenseSheetView(text: LicenseCatalog.bundledGPL3Text())
        }
    }
}

private struct NoticeRow: View {
    let entry: ThirdPartyNotice

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: entry.name)
                        .font(.body)
                    Text(verbatim: entry.displayVersion)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .help(Text(verbatim: entry.version))
                }
                Text(verbatim: entry.summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(
                Text(verbatim: "\(entry.name) \(entry.displayVersion), \(entry.license). \(entry.summary)"))

            Spacer(minLength: 8)

            HStack(spacing: 10) {
                Text(verbatim: entry.license)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
                    .accessibilityHidden(true)

                Link(destination: entry.sourceURL) {
                    Text("Source", bundle: .module)
                }
                .font(.callout)
                .help(Text(verbatim: entry.sourceURL.absoluteString))
            }
        }
        .accessibilityElement(children: .contain)
    }
}

private struct LicenseSheetView: View {
    let paragraphs: [String]
    @Environment(\.dismiss) private var dismiss

    init(text: String) {
        self.paragraphs =
            text
            .components(separatedBy: "\n\n")
            .filter { !$0.isEmpty }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("GNU General Public License v3.0", bundle: .module)
                    .font(.headline)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Text("Close", bundle: .module)
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding()

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                        Text(verbatim: paragraph)
                            .font(.system(.callout, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .textSelection(.enabled)
                .padding()
            }
        }
        .frame(width: 560, height: 440)
    }
}

#if DEBUG
    #Preview {
        AboutSettingsView(version: "1.2.0 (345)")
    }
#endif
