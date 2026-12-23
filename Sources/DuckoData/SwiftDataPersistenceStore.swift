import DuckoCore
import DuckoXMPP
import Foundation
import SwiftData

enum PersistenceStoreError: Error {
    case parentNotFound(String)
}

@ModelActor
public actor SwiftDataPersistenceStore: PersistenceStore {
    var beforeRosterSaveForTesting: (@Sendable () throws -> Void)?

    func setBeforeRosterSaveForTesting(_ hook: (@Sendable () throws -> Void)?) {
        beforeRosterSaveForTesting = hook
    }

    // MARK: - Accounts

    public func fetchAccounts() throws -> [Account] {
        try fetchAccountRecords().compactMap { $0.toDomain() }
    }

    private func fetchAccountRecords() throws -> [AccountRecord] {
        try modelContext.fetch(FetchDescriptor<AccountRecord>(sortBy: [SortDescriptor(\.position), SortDescriptor(\.createdAt)]))
    }

    public func saveAccount(_ account: Account) throws {
        if let existing = try accountRecord(id: account.id) {
            existing.update(from: account)
        } else {
            let record = AccountRecord(
                id: account.id,
                jid: account.jid.description,
                createdAt: account.createdAt
            )
            record.update(from: account)
            record.rosterVersion = account.rosterVersion
            record.allowsPLAIN = account.allowsPLAIN
            record.signInMethod = account.signInMethod.rawValue
            record.position = try (fetchAccountRecords().last?.position ?? -1) + 1
            modelContext.insert(record)
        }
        try modelContext.save()
    }

    public func insertAccount(_ account: Account) throws -> Bool {
        guard try !fetchAccounts().contains(where: { $0.jid == account.jid }) else { return false }
        do {
            try saveAccount(account)
        } catch {
            // Fetches include unsaved changes, so a failed insert left in the context would refuse the address and
            // could be saved by the next unrelated write.
            modelContext.rollback()
            throw error
        }
        return true
    }

    public func deleteAccount(_ id: UUID) throws {
        if let record = try accountRecord(id: id) {
            modelContext.delete(record)
            try modelContext.save()
        }
    }

    public func updateAccountSetting(_ change: AccountSettingChange, accountID: UUID) throws {
        try updateAccountRecord(accountID) { record in
            switch change {
            case let .displayName(displayName):
                record.displayName = displayName
            case let .endpoint(host, port):
                record.host = host
                record.port = port
            case let .resource(resource):
                record.resource = resource
            case let .isEnabled(isEnabled):
                record.isEnabled = isEnabled
            case let .connectOnLaunch(connectOnLaunch):
                record.connectOnLaunch = connectOnLaunch
            case let .requireTLS(requireTLS):
                record.requireTLS = requireTLS
            }
        }
    }

    public func setCertificateFingerprint(_ fingerprint: String, accountID: UUID) throws {
        try updateAccountRecord(accountID) { $0.certificateFingerprint = fingerprint }
    }

    public func setAllowsPLAIN(_ allowsPLAIN: Bool, accountID: UUID) throws {
        try updateAccountRecord(accountID) { $0.allowsPLAIN = allowsPLAIN }
    }

    public func setSignInMethod(_ method: SignInMethod, accountID: UUID) throws {
        try updateAccountRecord(accountID) { $0.signInMethod = method.rawValue }
    }

    public func setAccountOrder(_ accountIDs: [UUID]) throws {
        let records = try fetchAccountRecords()
        var listed = Set<UUID>()
        let recordsByID = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let listedRecords = accountIDs.compactMap { id in listed.insert(id).inserted ? recordsByID[id] : nil }
        let ordered = listedRecords + records.filter { !listed.contains($0.id) }
        for (position, record) in ordered.enumerated() {
            record.position = position
        }
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    /// Fetches include unsaved changes, so a failed save is rolled back rather than left for the next write to persist.
    private func updateAccountRecord(_ accountID: UUID, _ change: (AccountRecord) -> Void) throws {
        guard let record = try accountRecord(id: accountID) else { throw AccountService.AccountServiceError.accountNotFound(accountID) }
        change(record)
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    public func fetchChannelSearchLimits(accountID: UUID) throws -> [String: ChannelSearchLimit] {
        try accountRecord(id: accountID).map(Self.channelSearchLimits(of:)) ?? [:]
    }

    public func updateChannelSearchLimits(accountID: UUID, _ change: @Sendable (inout [String: ChannelSearchLimit]) -> Void) throws {
        guard let record = try accountRecord(id: accountID) else { return }
        let stored = try Self.channelSearchLimits(of: record)
        var limits = stored
        change(&limits)
        guard limits != stored else { return }
        record.channelSearchLimits = limits.isEmpty ? nil : try JSONEncoder().encode(limits)
        try modelContext.save()
    }

    private static func channelSearchLimits(of record: AccountRecord) throws -> [String: ChannelSearchLimit] {
        guard let data = record.channelSearchLimits else { return [:] }
        return try JSONDecoder().decode([String: ChannelSearchLimit].self, from: data)
    }

    private func accountRecord(id: UUID) throws -> AccountRecord? {
        var descriptor = FetchDescriptor<AccountRecord>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first
    }

    // MARK: - Contacts

    public func fetchContacts(for accountID: UUID) throws -> [Contact] {
        let descriptor = FetchDescriptor<ContactRecord>(
            predicate: #Predicate { $0.account?.id == accountID },
            sortBy: [SortDescriptor(\.jid)]
        )
        let records = try modelContext.fetch(descriptor)
        return records.compactMap { $0.toDomain() }
    }

    public func upsertContact(_ contact: Contact) throws {
        let contactID = contact.id
        var descriptor = FetchDescriptor<ContactRecord>(
            predicate: #Predicate { $0.id == contactID }
        )
        descriptor.fetchLimit = 1

        if let existing = try modelContext.fetch(descriptor).first {
            existing.update(from: contact)
        } else {
            let accountID = contact.accountID
            guard let account = try accountRecord(id: accountID) else {
                throw PersistenceStoreError.parentNotFound("AccountRecord(\(accountID))")
            }

            let record = ContactRecord(
                id: contact.id,
                jid: contact.jid.description,
                name: contact.name,
                localAlias: contact.localAlias,
                subscription: contact.subscription.rawValue,
                ask: contact.ask,
                isPreApproved: contact.isPreApproved,
                groups: contact.groups,
                avatarHash: contact.avatarHash,
                avatarData: contact.avatarData,
                isBlocked: contact.isBlocked,
                account: account,
                lastSeen: contact.lastSeen,
                createdAt: contact.createdAt
            )
            modelContext.insert(record)
        }
        try modelContext.save()
    }

    public func deleteContact(_ id: UUID) throws {
        var descriptor = FetchDescriptor<ContactRecord>(
            predicate: #Predicate { $0.id == id }
        )
        descriptor.fetchLimit = 1

        if let record = try modelContext.fetch(descriptor).first {
            modelContext.delete(record)
            try modelContext.save()
        }
    }

    public func applyRosterMutation(_ mutation: RosterMutation) async throws -> [Contact] {
        try Task.checkCancellation()
        // Without the lock the change still goes ahead: a contact stored twice is merged by the next change, while failed
        // changes can leave the contacts unsynchronized until a reconnect.
        let lock = try await StoreLock.acquire(for: modelContainer)
        defer { lock?.release() }
        let accountID = mutation.accountID
        guard let account = try accountRecord(id: accountID) else {
            throw PersistenceStoreError.parentNotFound("AccountRecord(\(accountID))")
        }
        do {
            let stored = try modelContext.fetch(FetchDescriptor<ContactRecord>(predicate: #Predicate { $0.account?.id == accountID }))
            let records = mergeDuplicates(in: stored)
            let items: [RosterMutation.Item]
            switch mutation.contents {
            case let .snapshot(snapshot):
                items = snapshot
                let retainedJIDs = Set(snapshot.filter { !$0.isRemoval }.map(\.jid.description))
                for record in records.values where !retainedJIDs.contains(record.jid) {
                    modelContext.delete(record)
                }
            case let .delta(item): items = [item]
            }
            for item in items {
                let existing = records[item.jid.description]
                if item.isRemoval {
                    if let existing, !existing.isDeleted { modelContext.delete(existing) }
                } else if let existing {
                    existing.update(from: item.merging(into: existing.toDomain(), accountID: accountID, blockedBareJIDs: mutation.blockedBareJIDs))
                } else {
                    let contact = item.merging(into: nil, accountID: accountID, blockedBareJIDs: mutation.blockedBareJIDs)
                    let record = ContactRecord(id: contact.id, jid: contact.jid.description, subscription: contact.subscription.rawValue, account: account, createdAt: contact.createdAt)
                    record.update(from: contact)
                    modelContext.insert(record)
                }
            }
            account.rosterVersion = mutation.version
            let contacts = try fetchContacts(for: accountID)
            try beforeRosterSaveForTesting?()
            try modelContext.save()
            return contacts
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    /// Deletes all but the oldest record of each address, and returns the kept ones by address. A kept record takes over
    /// what a roster change doesn't carry: the private alias, avatar, last-seen date and block state.
    private func mergeDuplicates(in records: [ContactRecord]) -> [String: ContactRecord] {
        Dictionary(grouping: records, by: \.jid).mapValues { duplicates in
            let oldestFirst = duplicates.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
            let kept = oldestFirst[0]
            for duplicate in oldestFirst.dropFirst() {
                kept.localAlias = kept.localAlias ?? duplicate.localAlias
                if kept.avatarHash == nil {
                    kept.avatarHash = duplicate.avatarHash
                    kept.avatarData = duplicate.avatarData
                }
                kept.lastSeen = [kept.lastSeen, duplicate.lastSeen].compactMap(\.self).max()
                kept.isBlocked = kept.isBlocked || duplicate.isBlocked
                modelContext.delete(duplicate)
            }
            return kept
        }
    }

    @discardableResult
    public func updateContactIfExists(_ id: UUID, accountID: UUID, update: ContactMetadataUpdate) throws -> Bool {
        try Task.checkCancellation()
        var descriptor = FetchDescriptor<ContactRecord>(predicate: #Predicate { $0.id == id && $0.account?.id == accountID })
        descriptor.fetchLimit = 1
        guard let record = try modelContext.fetch(descriptor).first, var contact = record.toDomain() else { return false }
        update.apply(to: &contact)
        do {
            record.update(from: contact)
            try modelContext.save()
            return true
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    // MARK: - Conversations

    public func fetchConversations(for accountID: UUID) throws -> [Conversation] {
        let descriptor = FetchDescriptor<ConversationRecord>(
            predicate: #Predicate { $0.account?.id == accountID },
            sortBy: [SortDescriptor(\.lastMessageDate, order: .reverse)]
        )
        let records: [ConversationRecord] = try modelContext.fetch(descriptor)
        return records.compactMap { $0.toDomain() }
    }

    public func fetchConversation(jid: String, type: Conversation.ConversationType, accountID: UUID?, importSourceJID: String?) throws -> Conversation? {
        let jidString = jid
        let typeString = type.rawValue
        var descriptor = FetchDescriptor<ConversationRecord>(
            predicate: #Predicate { $0.jid == jidString && $0.type == typeString && $0.account?.id == accountID && $0.importSourceJID == importSourceJID }
        )
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first?.toDomain()
    }

    public func fetchConversations(importSourceJID: String) throws -> [Conversation] {
        let sourceJID = importSourceJID
        let descriptor = FetchDescriptor<ConversationRecord>(
            predicate: #Predicate { $0.importSourceJID == sourceJID }
        )
        return try modelContext.fetch(descriptor).compactMap { $0.toDomain() }
    }

    public func upsertConversation(_ conversation: Conversation) throws {
        let conversationID = conversation.id
        var descriptor = FetchDescriptor<ConversationRecord>(
            predicate: #Predicate { $0.id == conversationID }
        )
        descriptor.fetchLimit = 1

        if let existing = try modelContext.fetch(descriptor).first {
            try applyUpdate(to: existing, from: conversation)
        } else {
            var account: AccountRecord?
            if let accountID = conversation.accountID {
                guard let record = try accountRecord(id: accountID) else {
                    throw PersistenceStoreError.parentNotFound("AccountRecord(\(accountID))")
                }
                account = record
            }

            let record = ConversationRecord(
                id: conversation.id,
                jid: conversation.jid.description,
                account: account,
                createdAt: conversation.createdAt
            )
            record.update(from: conversation)
            modelContext.insert(record)
        }
        try modelContext.save()
    }

    public func findOrInsertConversation(_ candidate: Conversation) async throws -> Conversation {
        // Without the lock the insert still goes ahead, also for a cancelled caller, whose message would otherwise be
        // lost. Within this process the actor alone keeps the look-up and the insert together.
        let lock = try? await StoreLock.acquire(for: modelContainer)
        defer { lock?.release() }
        let accountID = candidate.accountID
        let jid = candidate.jid.description
        let type = candidate.type.rawValue
        let occupantNickname = candidate.occupantNickname
        var descriptor = FetchDescriptor<ConversationRecord>(
            predicate: #Predicate {
                $0.jid == jid && $0.type == type && $0.account?.id == accountID && $0.occupantNickname == occupantNickname
            }
        )
        descriptor.fetchLimit = 1
        if let stored = try modelContext.fetch(descriptor).first?.toDomain() { return stored }
        do {
            try upsertConversation(candidate)
        } catch {
            // Fetches include unsaved changes, so a failed insert left in the context would be found as stored.
            modelContext.rollback()
            throw error
        }
        return candidate
    }

    @discardableResult
    public func updateConversation(_ conversationID: UUID, _ change: @Sendable (inout Conversation) -> Void) throws -> Conversation? {
        var descriptor = FetchDescriptor<ConversationRecord>(
            predicate: #Predicate { $0.id == conversationID }
        )
        descriptor.fetchLimit = 1
        guard let existing = try modelContext.fetch(descriptor).first, var conversation = existing.toDomain() else { return nil }

        change(&conversation)
        try applyUpdate(to: existing, from: conversation)
        try modelContext.save()
        return conversation
    }

    /// Applies `conversation`'s fields onto an existing record and reconciles its account
    /// relationship (e.g. auto-linking an imported conversation to a now-present account).
    private func applyUpdate(to existing: ConversationRecord, from conversation: Conversation) throws {
        existing.update(from: conversation)
        guard existing.account?.id != conversation.accountID else { return }
        if let accountID = conversation.accountID {
            existing.account = try accountRecord(id: accountID)
        } else {
            existing.account = nil
        }
    }

    public func fetchAllConversations() throws -> [Conversation] {
        let descriptor = FetchDescriptor<ConversationRecord>(
            sortBy: [SortDescriptor(\.lastMessageDate, order: .reverse)]
        )
        let records = try modelContext.fetch(descriptor)
        return records.compactMap { $0.toDomain() }
    }

    public func deleteConversation(_ conversationID: UUID) throws {
        let descriptor = FetchDescriptor<ConversationRecord>(
            predicate: #Predicate { $0.id == conversationID }
        )
        let records = try modelContext.fetch(descriptor)
        for record in records {
            modelContext.delete(record)
        }
        do {
            try modelContext.save()
        } catch {
            // Fetches include unsaved changes, so a failed delete left in the context would hide the record from a
            // retry.
            modelContext.rollback()
            throw error
        }
    }

    // MARK: - Account Cleanup

    public func unlinkConversations(for accountID: UUID, restoreImportSourceJID: String) throws {
        let descriptor = FetchDescriptor<ConversationRecord>(
            predicate: #Predicate { $0.account?.id == accountID }
        )
        let records = try modelContext.fetch(descriptor)
        for record in records {
            record.account = nil
            record.importSourceJID = restoreImportSourceJID
        }
        try modelContext.save()
    }

    public func deleteConversations(for accountID: UUID) throws {
        let descriptor = FetchDescriptor<ConversationRecord>(
            predicate: #Predicate { $0.account?.id == accountID }
        )
        let records = try modelContext.fetch(descriptor)
        for record in records {
            modelContext.delete(record)
        }
        try modelContext.save()
    }

    public func deleteContacts(for accountID: UUID) throws {
        let descriptor = FetchDescriptor<ContactRecord>(
            predicate: #Predicate { $0.account?.id == accountID }
        )
        let records = try modelContext.fetch(descriptor)
        for record in records {
            modelContext.delete(record)
        }
        try modelContext.save()
    }

    // MARK: - Link Previews

    public func fetchLinkPreview(for url: String) throws -> LinkPreview? {
        var descriptor = FetchDescriptor<LinkPreviewRecord>(
            predicate: #Predicate { $0.url == url }
        )
        descriptor.fetchLimit = 1

        return try modelContext.fetch(descriptor).first?.toDomain()
    }

    public func upsertLinkPreview(_ preview: LinkPreview) throws {
        let previewURL = preview.url
        var descriptor = FetchDescriptor<LinkPreviewRecord>(
            predicate: #Predicate { $0.url == previewURL }
        )
        descriptor.fetchLimit = 1

        if let existing = try modelContext.fetch(descriptor).first {
            existing.update(from: preview)
        } else {
            let record = LinkPreviewRecord(
                url: preview.url,
                title: preview.title,
                imageData: preview.imageData,
                fetchedAt: preview.fetchedAt
            )
            modelContext.insert(record)
        }
        try modelContext.save()
    }
}
