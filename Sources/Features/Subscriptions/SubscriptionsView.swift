import AppKit
import DesignSystem
import Platform
import Profiles
import SwiftUI

private struct AddSheetDraft: Identifiable {
    let id = UUID()
    let initialURL: String
}

/// The main window's Subscriptions page: every subscription in the user's order, or why
/// there is none to show, plus native toolbar and context-menu management actions.
public struct SubscriptionsView: View {
    /// The page's name in the sidebar and the window's title.
    public static var title: Text { Text("Subscriptions", bundle: .module) }
    /// The page's sidebar symbol, the one the panel's subscription row uses.
    public static let symbol = "link"

    private let model: SubscriptionsModel
    @State private var selectedID: Subscription.ID?
    @State private var addDraft: AddSheetDraft?
    @State private var renamingSubscription: Subscription?
    @State private var deletingSubscription: Subscription?

    public init(model: SubscriptionsModel) {
        self.model = model
    }

    public var body: some View {
        Group {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onAppear { model.load() }
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button {
                            addDraft = AddSheetDraft(initialURL: "")
                        } label: {
                            Label {
                                Text("Add Subscription…", bundle: .module)
                            } icon: {
                                Image(systemName: "plus")
                            }
                        }
                        .help(Text("Add a subscription from an HTTPS URL", bundle: .module))
                        .disabled(isStoreFailed)

                        Button {
                            importFromClipboard()
                        } label: {
                            Label {
                                Text("Import from Clipboard", bundle: .module)
                            } icon: {
                                Image(systemName: "doc.on.clipboard")
                            }
                        }
                        .help(Text("Import a subscription URL from the clipboard", bundle: .module))
                        .disabled(isStoreFailed)

                        Button {
                            Task { await model.updateAll() }
                        } label: {
                            Label {
                                Text("Update All", bundle: .module)
                            } icon: {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                        .help(Text("Download the latest profiles for all subscriptions", bundle: .module))
                        .disabled(loadedSubscriptions.isEmpty || model.isUpdatingAll || !model.updatingIDs.isEmpty)
                    }
                }
                .sheet(item: $addDraft) { draft in
                    AddSubscriptionSheet(model: model, initialURL: draft.initialURL)
                }
                .sheet(item: $renamingSubscription) { subscription in
                    RenameSubscriptionSheet(subscription: subscription) { newName in
                        model.rename(id: subscription.id, to: newName)
                    }
                }
                .alert(
                    deleteAlertTitle,
                    isPresented: Binding(
                        get: { deletingSubscription != nil },
                        set: { if !$0 { deletingSubscription = nil } }
                    ),
                    presenting: deletingSubscription
                ) { subscription in
                    Button(role: .destructive) {
                        model.delete(id: subscription.id)
                        deletingSubscription = nil
                    } label: {
                        Text("Delete", bundle: .module)
                    }
                    Button(role: .cancel) {
                        deletingSubscription = nil
                    } label: {
                        Text("Cancel", bundle: .module)
                    }
                } message: { _ in
                    Text("This removes the subscription and its downloaded profile.", bundle: .module)
                }
        }
        .alert(
            Text("Action Failed", bundle: .module),
            isPresented: Binding(
                get: { model.actionError != nil },
                set: { if !$0 { model.actionError = nil } }
            ),
            presenting: model.actionError
        ) { _ in
            Button(role: .cancel) {
                model.actionError = nil
            } label: {
                Text("OK", bundle: .module)
            }
        } message: { message in
            Text(verbatim: message)
        }
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .idle:
            Color.clear
        case .loaded(let subscriptions) where subscriptions.isEmpty:
            ContentUnavailableView {
                Label {
                    Text("No Subscriptions", bundle: .module)
                } icon: {
                    Image(systemName: Self.symbol)
                }
            } description: {
                Text("Add a subscription URL to download your proxy profile.", bundle: .module)
            } actions: {
                HStack(spacing: 12) {
                    Button {
                        addDraft = AddSheetDraft(initialURL: "")
                    } label: {
                        Text("Add Subscription…", bundle: .module)
                    }

                    Button {
                        importFromClipboard()
                    } label: {
                        Text("Import from Clipboard", bundle: .module)
                    }
                }
                .fixedSize()
            }
        case .loaded(let subscriptions):
            SubscriptionsTable(
                subscriptions: subscriptions,
                activeID: model.activeSubscriptionID,
                updatingIDs: model.updatingIDs,
                selectedID: $selectedID,
                onActivate: { model.selectActive(id: $0) },
                onUpdate: { id in Task { await model.update(id: id) } },
                onSetUpdateInterval: { id, interval in model.setUpdateInterval(id: id, interval: interval) },
                onRequestRename: { renamingSubscription = $0 },
                onRequestDelete: { deletingSubscription = $0 },
                onMove: { ids, destination in model.move(ids: ids, toOffset: destination) }
            )
        case .failed(let error):
            ContentUnavailableView {
                Label {
                    Text("Can’t Read Subscriptions", bundle: .module)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
            } description: {
                SubscriptionsText.problem(error)
                    .textSelection(.enabled)
            }
        }
    }

    private var loadedSubscriptions: [Subscription] {
        if case .loaded(let subscriptions) = model.state { return subscriptions }
        return []
    }

    private var isStoreFailed: Bool {
        if case .failed = model.state { return true }
        return false
    }

    private var deleteAlertTitle: Text {
        let name = deletingSubscription?.name ?? ""
        return Text("Delete “\(name)”?", bundle: .module)
    }

    private func importFromClipboard() {
        let text = NSPasteboard.general.string(forType: .string)
        switch model.importFromClipboard(text) {
        case .valid(let url):
            addDraft = AddSheetDraft(initialURL: url.absoluteString)
        case .invalid(let message):
            model.actionError = message
        }
    }
}

private struct AddSubscriptionSheet: View {
    let model: SubscriptionsModel
    @Environment(\.dismiss) private var dismiss
    @State private var urlString: String
    @State private var name = ""
    @State private var errorMessage: String?
    @State private var isAdding = false
    @State private var addTask: Task<Void, Never>?

    init(model: SubscriptionsModel, initialURL: String) {
        self.model = model
        _urlString = State(initialValue: initialURL)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add Subscription", bundle: .module)
                .font(.headline)

            Form {
                TextField(
                    text: $urlString,
                    prompt: Text(verbatim: "https://example.com/subscription")
                ) {
                    Text("URL", bundle: .module)
                }
                .disabled(isAdding)

                LabeledContent {
                    VStack(alignment: .leading, spacing: 4) {
                        TextField(text: $name) {
                            Text("Name", bundle: .module)
                        }
                        .labelsHidden()
                        .disabled(isAdding)

                        Text("Leave blank to use the name from the subscription, or its domain.", bundle: .module)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } label: {
                    Text("Name", bundle: .module)
                }
            }
            .formStyle(.columns)

            if let errorMessage {
                Label {
                    Text(verbatim: errorMessage)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .foregroundStyle(Color(nsColor: Palette.critical))
                .font(.callout)
            }

            HStack {
                if isAdding {
                    ProgressView()
                        .controlSize(.small)
                    Text("Downloading and verifying profile…", bundle: .module)
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
                Spacer()
                Button(role: .cancel) {
                    addTask?.cancel()
                    dismiss()
                } label: {
                    Text("Cancel", bundle: .module)
                }
                .keyboardShortcut(.cancelAction)

                Button {
                    submit()
                } label: {
                    Text("Add", bundle: .module)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isAdding || urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .onDisappear {
            addTask?.cancel()
        }
    }

    private func submit() {
        guard !isAdding else { return }
        errorMessage = nil
        isAdding = true
        addTask = Task {
            let error = await model.add(urlString: urlString, name: name)
            guard !Task.isCancelled else { return }
            isAdding = false
            if let error {
                errorMessage = error
            } else {
                dismiss()
            }
        }
    }
}

private struct RenameSubscriptionSheet: View {
    let subscription: Subscription
    let onRename: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String

    init(subscription: Subscription, onRename: @escaping (String) -> Void) {
        self.subscription = subscription
        self.onRename = onRename
        _name = State(initialValue: subscription.name)
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Rename Subscription", bundle: .module)
                .font(.headline)

            Form {
                TextField(text: $name) {
                    Text("Name", bundle: .module)
                }
            }
            .formStyle(.columns)

            HStack {
                Spacer()
                Button(role: .cancel) {
                    dismiss()
                } label: {
                    Text("Cancel", bundle: .module)
                }
                .keyboardShortcut(.cancelAction)

                Button {
                    onRename(trimmedName)
                    dismiss()
                } label: {
                    Text("Rename", bundle: .module)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedName.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
    }
}

#if DEBUG
    #Preview {
        SubscriptionsView(
            model: SubscriptionsModel(
                store: MockSubscriptionStore(),
                updater: MockSubscriptionUpdater(),
                preferences: MockPreferencesStore()
            )
        )
    }
#endif
