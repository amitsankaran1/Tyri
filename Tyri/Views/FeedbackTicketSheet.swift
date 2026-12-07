import Combine
import PhotosUI
import StoreKit
import SwiftUI
import UIKit

/// Tester feedback is offered in DEBUG and TestFlight builds only, never App Store builds.
@MainActor final class FeedbackAvailability: ObservableObject {
    static let shared = FeedbackAvailability()
    @Published private(set) var isAvailable: Bool

    private init() {
        #if DEBUG
        isAvailable = true
        #else
        isAvailable = false
        Task { await resolve() }
        #endif
    }

    private func resolve() async {
        guard let result = try? await AppTransaction.shared else { return }
        let environment: AppStore.Environment
        switch result {
        case .verified(let transaction), .unverified(let transaction, _): environment = transaction.environment
        }
        isAvailable = environment == .sandbox || environment == .xcode
    }
}

/// Adds a subtle "Report a problem" toolbar button that captures the screen, then opens the ticket sheet.
struct FeedbackToolbar: ViewModifier {
    @StateObject private var availability = FeedbackAvailability.shared
    @State private var capture: ScreenCapture?

    /// Item-driven so the sheet always receives the capture taken for this presentation.
    struct ScreenCapture: Identifiable {
        let id = UUID()
        let image: UIImage?
    }

    func body(content: Content) -> some View {
        content
            .toolbar {
                if availability.isAvailable {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button {
                            capture = ScreenCapture(image: Self.captureCurrentScreen())
                        } label: {
                            Label("Report a problem", systemImage: "ladybug")
                        }
                        .accessibilityIdentifier("report-problem")
                    }
                }
            }
            .sheet(item: $capture) { capture in
                FeedbackTicketSheet(initialScreenshot: capture.image)
            }
    }

    static func captureCurrentScreen() -> UIImage? {
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .filter({ $0.activationState == .foregroundActive })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) else { return nil }
        return UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
    }
}

extension View {
    func feedbackToolbar() -> some View { modifier(FeedbackToolbar()) }
}

struct FeedbackTicketSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var details = ""
    @State private var startImmediately = true
    @State private var attachedImage: UIImage?
    @State private var photoItem: PhotosPickerItem?
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var submitted = false
    @State private var submittedURL: URL?
    @State private var isConfigured = NotionBacklogClient.isConfigured

    init(initialScreenshot: UIImage?) {
        _attachedImage = State(initialValue: initialScreenshot)
    }

    private var deviceContext: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return BacklogTicket.deviceContext(version: info["CFBundleShortVersionString"] as? String ?? "?",
                                           build: info["CFBundleVersion"] as? String ?? "?",
                                           systemVersion: UIDevice.current.systemVersion)
    }
    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                if submitted {
                    Section {
                        Label("Ticket added to the Tyri Backlog", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .accessibilityIdentifier("ticket-submitted")
                        if let submittedURL { Link("Open in Notion", destination: submittedURL) }
                    }
                } else {
                    if !isConfigured {
                        Section {
                            NavigationLink {
                                FeedbackSettingsView()
                            } label: {
                                Label("Connect Notion to send tickets", systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                            }
                            .accessibilityIdentifier("connect-notion")
                        }
                    }
                    Section("Problem") {
                        TextField("Short summary", text: $title)
                            .accessibilityIdentifier("ticket-title")
                        TextField("What happened? Steps to reproduce (optional)", text: $details, axis: .vertical)
                            .lineLimit(3...8)
                            .accessibilityIdentifier("ticket-details")
                    }
                    screenshotSection
                    Section {
                        Toggle("Start work immediately", isOn: $startImmediately)
                            .accessibilityIdentifier("start-immediately")
                    } footer: {
                        Text(startImmediately
                             ? "Files the ticket as Next so an agent picks it up automatically."
                             : "Files the ticket in Inbox for later triage.")
                    }
                    Section {
                        LabeledContent("Build", value: deviceContext)
                    }
                    if let errorMessage {
                        Section { Text(errorMessage).foregroundStyle(.red) }
                    }
                }
            }
            .navigationTitle("Report a problem")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(submitted ? "Done" : "Cancel") { dismiss() }
                }
                if !submitted {
                    ToolbarItem(placement: .confirmationAction) {
                        if isSubmitting {
                            ProgressView()
                        } else {
                            Button("Send", action: submit)
                                .disabled(trimmedTitle.isEmpty || !isConfigured)
                                .accessibilityIdentifier("send-ticket")
                        }
                    }
                }
            }
            .onAppear { isConfigured = NotionBacklogClient.isConfigured }
            .onChange(of: photoItem) { item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                        attachedImage = image
                    }
                    photoItem = nil
                }
            }
            .interactiveDismissDisabled(isSubmitting)
        }
    }

    @ViewBuilder private var screenshotSection: some View {
        Section("Screenshot") {
            if let attachedImage {
                HStack(spacing: 14) {
                    Image(uiImage: attachedImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 64, height: 112)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.1)))
                        .accessibilityLabel("Attached screenshot")
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Screenshot attached").font(.subheadline.weight(.medium))
                        HStack(spacing: 16) {
                            PhotosPicker(selection: $photoItem, matching: .images) { Text("Replace") }
                                .accessibilityIdentifier("replace-screenshot")
                            Button("Remove", role: .destructive) { withAnimation { self.attachedImage = nil } }
                                .accessibilityIdentifier("remove-screenshot")
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.borderless)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 4)
            } else {
                PhotosPicker(selection: $photoItem, matching: .images) {
                    Label("Attach a screenshot", systemImage: "photo.badge.plus")
                }
                .accessibilityIdentifier("attach-screenshot")
            }
        }
    }

    private func submit() {
        guard !trimmedTitle.isEmpty else { return }
        isSubmitting = true
        errorMessage = nil
        let jpeg = attachedImage?.jpegData(compressionQuality: 0.8)
        Task {
            defer { isSubmitting = false }
            do {
                submittedURL = try await NotionBacklogClient().createTicket(
                    title: trimmedTitle, details: details, startImmediately: startImmediately,
                    deviceContext: deviceContext, screenshotJPEG: jpeg)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                submitted = true
            } catch {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// Settings screen for the Notion token (Keychain) and Backlog data source.
struct FeedbackSettingsView: View {
    @State private var tokenInput = ""
    @State private var hasToken = NotionTokenKeychain.load() != nil
    @State private var dataSourceID = NotionBacklogClient.dataSourceID
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("Notion token", value: hasToken ? "Saved in Keychain" : "Not set")
                    .accessibilityIdentifier("notion-token-status")
                SecureField(hasToken ? "Paste a new token to replace it" : "Paste integration token", text: $tokenInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("notion-token-field")
                Button(hasToken ? "Replace token" : "Save token") {
                    hasToken = NotionTokenKeychain.save(tokenInput) && NotionTokenKeychain.load() != nil
                    tokenInput = ""
                    message = hasToken ? "Token saved." : "Couldn't save the token."
                }
                .disabled(tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("save-notion-token")
                if hasToken {
                    Button("Remove token", role: .destructive) {
                        NotionTokenKeychain.delete()
                        hasToken = false
                        message = "Token removed."
                    }
                }
            } header: { Text("Notion") } footer: {
                Text("Stored only in this iPhone's Keychain. The integration needs access to the Tyri Backlog.")
            }
            Section {
                TextField("Data source ID", text: $dataSourceID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.footnote.monospaced())
                    .accessibilityIdentifier("backlog-data-source")
                    .onSubmit { NotionBacklogClient.dataSourceID = dataSourceID }
                if dataSourceID != BacklogTicket.defaultDataSourceID {
                    Button("Use Tyri Backlog") { dataSourceID = BacklogTicket.defaultDataSourceID }
                }
            } header: { Text("Backlog") }
            if let message {
                Section { Text(message).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Tester feedback")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { NotionBacklogClient.dataSourceID = dataSourceID }
    }
}
