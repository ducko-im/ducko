import DuckoCore
import SwiftUI
import UniformTypeIdentifiers

/// Edits the account's own profile. Save publishes it and closes the window, while a photo change publishes at once.
/// A publication can fetch and republish the whole vCard, so two at once could overwrite each other. The window
/// therefore can't close while one runs, which also keeps each result in the opening that started it.
struct ProfileEditView: View {
    private enum Publication {
        case profile
        case photo
        case photoRemoval
    }

    /// One per save, so saving the same profile again closes the window again.
    private struct SavedProfile: Equatable {
        let id = UUID()
        let profile: ProfileInfo
    }

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismissWindow) private var dismissWindow
    let account: Account
    @State private var profile = ProfileInfo()
    /// One token per opening, so a load that finishes after the window closed leaves a later opening alone.
    @State private var loads = SubmissionOpenings()
    /// Whether this opening's load succeeded. Until it does, nothing can be published, so a draft that never loaded
    /// can't replace the profile on the server.
    @State private var isLoaded = false
    @State private var errorMessage: String?
    @State private var publication: Publication?
    @State private var photoErrorMessage: String?
    @State private var isSelectingPhoto = false
    @State private var showsMoreDetails = false
    /// The last profile Save published, until another publication starts. The window closes once closing is allowed
    /// again, unless the draft changed since.
    @State private var savedProfile: SavedProfile?

    private var isPublishing: Bool {
        publication != nil
    }

    private var canPublish: Bool {
        isLoaded && !isPublishing
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                photoSection
                mainSection
                DisclosureGroup(isExpanded: $showsMoreDetails) {
                    ProfileMoreDetails(profile: $profile)
                        // The fields here and in the main card stay editable while Save publishes. Disabling them takes
                        // the focus from a More Details field, and the window then refuses to close.
                        .disabled(!isLoaded)
                } label: {
                    DisclosureLabel("More Details", isExpanded: $showsMoreDetails)
                }
                .containerAccessibilityIdentifier("profile-more-details")
            }
            .formStyle(.grouped)

            bottomRow
        }
        .fileImporter(
            isPresented: $isSelectingPhoto,
            allowedContentTypes: [.png, .jpeg, .gif],
            allowsMultipleSelection: false
        ) { result in
            Task { await handlePhotoSelected(result) }
        }
        .windowDismissBehavior(isPublishing ? .disabled : .enabled)
        // A window whose closing is disabled drops a close from code. It learns that closing is allowed again only some
        // time after the update that ends the publication, so Save's close repeats every 100 ms for up to 2 s, until the
        // window is gone. An edit, another publication or the photo picker meanwhile keeps it open.
        .task(id: savedProfile) {
            guard let saved = savedProfile else { return }
            for _ in 0 ..< 20 {
                guard !Task.isCancelled, savedProfile == saved, profile == saved.profile else { return }
                closeWindow()
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        .task {
            await loadProfile()
        }
        // Closing happens only while nothing publishes, so no result lands after this reset. The next opening loads again.
        .onDisappear {
            loads.close()
            profile = ProfileInfo()
            isLoaded = false
            errorMessage = nil
            photoErrorMessage = nil
            showsMoreDetails = false
            savedProfile = nil
        }
    }

    // MARK: - Photo

    private var photoSection: some View {
        Section {
            VStack(spacing: 12) {
                AvatarView(imageData: profile.photoData, name: profile.fullName ?? account.displayTitle, address: account.jid.description, size: 80)
                    .accessibilityIdentifier("profile-avatar-preview")

                if environment.accountService.enabledAccounts.count > 1 {
                    Text(account.displayTitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .singleLine()
                        .accessibilityIdentifier("profile-account-label")
                }

                HStack(spacing: 12) {
                    ProgressButton(
                        title: "Change Photo…",
                        identifier: "profile-change-photo-button",
                        isDisabled: !canPublish,
                        isInProgress: publication == .photo
                    ) {
                        savedProfile = nil
                        isSelectingPhoto = true
                    }

                    if profile.photoData != nil {
                        ProgressButton(
                            title: "Remove",
                            identifier: "profile-remove-photo-button",
                            isDisabled: !canPublish,
                            isInProgress: publication == .photoRemoval
                        ) {
                            Task { await removePhoto() }
                        }
                        // Red marks Remove as destructive. A push button also draws its bezel in a light shade of
                        // its label's color.
                        .foregroundStyle(.red)
                    }
                }

                if let photoErrorMessage {
                    Text(photoErrorMessage)
                        .inlineErrorText()
                }
            }
            .frame(maxWidth: .infinity)
        } footer: {
            // The vCard is world-readable: any address can fetch it (XEP-0054).
            Text("Anyone who knows your address can see this information.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Main Card

    private var mainSection: some View {
        Section {
            TextField("Full Name", text: $profile.fullName.orEmpty, prompt: Text("Optional"))
                .accessibilityIdentifier("profile-fullname-field")
            TextField("Nickname", text: $profile.nickname.orEmpty, prompt: Text("Optional"))
                .accessibilityIdentifier("profile-nickname-field")
            TextField("Email", text: firstEmailAddress, prompt: Text("Optional"))
                .accessibilityIdentifier("profile-email-field-0")
            TextField("Phone", text: firstPhoneNumber, prompt: Text("Optional"))
                .accessibilityIdentifier("profile-phone-field-0")
        }
        .disabled(!isLoaded)
    }

    /// The first email's address. Typing into it while there is none adds one.
    private var firstEmailAddress: Binding<String> {
        Binding {
            profile.emails.first?.address ?? ""
        } set: { address in
            if profile.emails.isEmpty {
                profile.emails.append(ProfileInfo.EmailEntry(address: address))
            } else {
                profile.emails[0].address = address
            }
        }
    }

    /// The first phone's number. Typing into it while there is none adds one.
    private var firstPhoneNumber: Binding<String> {
        Binding {
            profile.telephones.first?.number ?? ""
        } set: { number in
            if profile.telephones.isEmpty {
                profile.telephones.append(ProfileInfo.TelephoneEntry(number: number))
            } else {
                profile.telephones[0].number = number
            }
        }
    }

    // MARK: - Bottom Row

    private var bottomRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let errorMessage {
                Text(errorMessage)
                    .inlineErrorText()
                    .accessibilityIdentifier("profile-error")
            }

            HStack {
                if loads.isInProgress {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Loading profile")
                } else if !isLoaded {
                    Button("Try Again") {
                        Task { await loadProfile() }
                    }
                    .accessibilityIdentifier("profile-retry-button")
                }

                Spacer()

                Button("Cancel") {
                    closeWindow()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isPublishing)
                .accessibilityIdentifier("profile-cancel-button")

                ProgressButton(
                    title: "Save",
                    identifier: "profile-save-button",
                    isDisabled: !canPublish,
                    isInProgress: publication == .profile
                ) {
                    Task { await saveProfile() }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .taskButtonRowPadding()
    }

    // MARK: - Actions

    private func loadProfile() async {
        let token = loads.begin()
        defer { loads.finish(token) }
        errorMessage = nil
        if let stored = environment.profileService.ownProfile(for: account.id) {
            profile = stored
        }

        do {
            try await environment.profileService.fetchOwnProfile(accountID: account.id)
            guard loads.isCurrent(token) else { return }
            profile = environment.profileService.ownProfile(for: account.id) ?? ProfileInfo()
            isLoaded = true
        } catch {
            guard loads.isCurrent(token) else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func saveProfile() async {
        guard canPublish else { return }
        begin(.profile)
        errorMessage = nil
        defer { publication = nil }

        let submitted = profile
        do {
            try await environment.profileService.publishProfile(Self.publishable(submitted), accountID: account.id)
            savedProfile = SavedProfile(profile: submitted)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func handlePhotoSelected(_ result: Result<[URL], Error>) async {
        guard canPublish else { return }
        begin(.photo)
        photoErrorMessage = nil
        defer { publication = nil }

        do {
            guard let url = try result.get().first else { return }
            let imageData = try await AvatarService.pictureData(at: url)
            let avatar = try await environment.avatarService.publishAvatar(imageData: imageData, accountID: account.id)
            profile.photoData = avatar.data
            profile.photoType = avatar.mimeType
        } catch {
            photoErrorMessage = error.localizedDescription
        }
    }

    private func removePhoto() async {
        guard canPublish else { return }
        begin(.photoRemoval)
        photoErrorMessage = nil
        defer { publication = nil }

        do {
            try await environment.avatarService.removeAvatar(accountID: account.id)
            clearDraftPhoto()
        } catch {
            if case AvatarService.AvatarServiceError.pictureDataKept = error {
                clearDraftPhoto()
            }
            photoErrorMessage = error.localizedDescription
        }
    }

    private func clearDraftPhoto() {
        profile.photoData = nil
        profile.photoType = nil
    }

    /// Starts a publication, and stops any close an earlier Save still repeats, so the window stays open even if this
    /// one fails.
    private func begin(_ kind: Publication) {
        savedProfile = nil
        publication = kind
    }

    private func closeWindow() {
        dismissWindow(id: "profile", value: ProfileWindowRef(accountID: account.id))
    }

    /// The profile as Save publishes it. The vCard keeps every email and phone as it is, so blank ones are left out.
    nonisolated static func publishable(_ profile: ProfileInfo) -> ProfileInfo {
        var profile = profile
        profile.emails.removeAll { $0.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        profile.telephones.removeAll { $0.number.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return profile
    }
}

extension Binding<String?> {
    /// The optional text as a field's text. An empty field stores `nil`.
    var orEmpty: Binding<String> {
        Binding<String> {
            wrappedValue ?? ""
        } set: { newValue in
            wrappedValue = newValue.isEmpty ? nil : newValue
        }
    }
}
