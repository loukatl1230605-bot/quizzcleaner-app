import Contacts
import Foundation

@MainActor
final class ContactsCleanerService: ObservableObject {
    @Published private(set) var authStatus: CNAuthorizationStatus = CNContactStore.authorizationStatus(for: .contacts)
    @Published private(set) var isScanning: Bool = false
    @Published private(set) var hasScanned: Bool = false
    @Published private(set) var totalContactsCount: Int = 0
    @Published private(set) var duplicateGroups: [ContactDuplicateGroup] = []
    @Published private(set) var incompleteContacts: [ContactRecord] = []
    @Published private(set) var statusMessage: String? = nil

    private let store = CNContactStore()

    var hasAccess: Bool {
        if #available(iOS 18.0, *) {
            return authStatus == .authorized || authStatus == .limited
        }
        return authStatus == .authorized
    }

    var totalIssuesCount: Int {
        duplicateGroups.count + incompleteContacts.count
    }

    func refreshStatus() {
        authStatus = CNContactStore.authorizationStatus(for: .contacts)
    }

    func requestAccessAndScan() async {
        statusMessage = nil
        let current = CNContactStore.authorizationStatus(for: .contacts)
        authStatus = current

        if current == .notDetermined {
            do {
                let granted = try await store.requestAccess(for: .contacts)
                authStatus = CNContactStore.authorizationStatus(for: .contacts)
                if !granted {
                    statusMessage = "Zugriff auf Kontakte wurde abgelehnt."
                    return
                }
            } catch {
                statusMessage = "Kontakte-Berechtigung konnte nicht angefragt werden."
                return
            }
        } else if !hasAccess {
            statusMessage = "Bitte erlaube den Kontakte-Zugriff in den iPhone-Einstellungen."
            return
        }

        await scanContacts()
    }

    func scanContacts() async {
        isScanning = true
        statusMessage = nil

        let result = await Task.detached(priority: .userInitiated) { () -> (Int, [ContactDuplicateGroup], [ContactRecord], String?) in
            let bgStore = CNContactStore()
            let keys: [CNKeyDescriptor] = [
                CNContactIdentifierKey as CNKeyDescriptor,
                CNContactGivenNameKey as CNKeyDescriptor,
                CNContactFamilyNameKey as CNKeyDescriptor,
                CNContactOrganizationNameKey as CNKeyDescriptor,
                CNContactPhoneNumbersKey as CNKeyDescriptor,
                CNContactEmailAddressesKey as CNKeyDescriptor
            ]

            let request = CNContactFetchRequest(keysToFetch: keys)
            var allRecords: [ContactRecord] = []

            do {
                try bgStore.enumerateContacts(with: request) { contact, _ in
                    let nameParts = [contact.givenName, contact.familyName]
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    let fullName = nameParts.isEmpty
                        ? contact.organizationName.trimmingCharacters(in: .whitespacesAndNewlines)
                        : nameParts.joined(separator: " ")

                    let phones = contact.phoneNumbers.map { $0.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
                    let emails = contact.emailAddresses.map { ($0.value as String).trimmingCharacters(in: .whitespacesAndNewlines) }

                    allRecords.append(ContactRecord(
                        id: contact.identifier,
                        fullName: fullName,
                        phones: phones,
                        emails: emails
                    ))
                }
            } catch {
                return (0, [], [], "Kontakte konnten nicht gelesen werden: \(error.localizedDescription)")
            }

            // 1. Incomplete contacts: missing name OR missing both phone & email
            let incomplete = allRecords.filter { rec in
                rec.fullName.isEmpty || (rec.phones.isEmpty && rec.emails.isEmpty)
            }

            // 2. Duplicate contacts by normalized name or normalized phone number
            var byName: [String: [ContactRecord]] = [:]
            var byPhone: [String: [ContactRecord]] = [:]

            for rec in allRecords {
                let normName = rec.fullName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                if normName.count >= 2 {
                    byName[normName, default: []].append(rec)
                }
                for phone in rec.phones {
                    let normPhone = Self.normalizePhone(phone)
                    if normPhone.count >= 6 {
                        byPhone[normPhone, default: []].append(rec)
                    }
                }
            }

            var usedContactIDs = Set<String>()
            var groups: [ContactDuplicateGroup] = []

            for (nameKey, matches) in byName where matches.count >= 2 {
                let uniqueMatches = Self.dedupeRecords(matches)
                guard uniqueMatches.count >= 2 else { continue }
                uniqueMatches.forEach { usedContactIDs.insert($0.id) }
                groups.append(ContactDuplicateGroup(
                    id: "name_\(nameKey)",
                    matchReason: "Gleicher Name: \(uniqueMatches[0].fullName)",
                    contacts: uniqueMatches
                ))
            }

            for (phoneKey, matches) in byPhone where matches.count >= 2 {
                let uniqueMatches = Self.dedupeRecords(matches)
                guard uniqueMatches.count >= 2 else { continue }
                let allAlreadyGrouped = uniqueMatches.allSatisfy { usedContactIDs.contains($0.id) }
                if allAlreadyGrouped { continue }
                groups.append(ContactDuplicateGroup(
                    id: "phone_\(phoneKey)",
                    matchReason: "Gleiche Rufnummer: \(uniqueMatches[0].phones.first ?? phoneKey)",
                    contacts: uniqueMatches
                ))
            }

            return (allRecords.count, groups, incomplete, nil)
        }.value

        totalContactsCount = result.0
        duplicateGroups = result.1
        incompleteContacts = result.2
        statusMessage = result.3
        hasScanned = true
        isScanning = false
    }

    /// Safely merges all phone numbers & emails of a duplicate group into the first contact,
    /// then deletes the redundant duplicate cards so no information is ever lost.
    func mergeDuplicateGroup(_ group: ContactDuplicateGroup) async -> Bool {
        guard group.contacts.count >= 2 else { return false }

        let keys: [CNKeyDescriptor] = [
            CNContactIdentifierKey as CNKeyDescriptor,
            CNContactGivenNameKey as CNKeyDescriptor,
            CNContactFamilyNameKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor
        ]

        do {
            let primaryID = group.contacts[0].id
            let duplicateIDs = group.contacts.dropFirst().map(\.id)

            let primaryCN = try store.unifiedContact(withIdentifier: primaryID, keysToFetch: keys)
            guard let mutablePrimary = primaryCN.mutableCopy() as? CNMutableContact else { return false }

            var existingPhones = Set(mutablePrimary.phoneNumbers.map { Self.normalizePhone($0.value.stringValue) })
            var existingEmails = Set(mutablePrimary.emailAddresses.map { ($0.value as String).lowercased() })

            let saveRequest = CNSaveRequest()

            for dupID in duplicateIDs {
                if let dupCN = try? store.unifiedContact(withIdentifier: dupID, keysToFetch: keys) {
                    for phone in dupCN.phoneNumbers {
                        let norm = Self.normalizePhone(phone.value.stringValue)
                        if !norm.isEmpty && !existingPhones.contains(norm) {
                            mutablePrimary.phoneNumbers.append(phone)
                            existingPhones.insert(norm)
                        }
                    }
                    for email in dupCN.emailAddresses {
                        let norm = (email.value as String).lowercased()
                        if !norm.isEmpty && !existingEmails.contains(norm) {
                            mutablePrimary.emailAddresses.append(email)
                            existingEmails.insert(norm)
                        }
                    }
                    if let mutableDup = dupCN.mutableCopy() as? CNMutableContact {
                        saveRequest.delete(mutableDup)
                    }
                }
            }

            saveRequest.update(mutablePrimary)
            try store.execute(saveRequest)

            duplicateGroups.removeAll { $0.id == group.id }
            CleanerHaptics.success()
            return true
        } catch {
            statusMessage = "Zusammenführen fehlgeschlagen: \(error.localizedDescription)"
            return false
        }
    }

    /// Safely deletes an incomplete contact.
    func deleteIncompleteContact(_ record: ContactRecord) async -> Bool {
        let keys: [CNKeyDescriptor] = [CNContactIdentifierKey as CNKeyDescriptor]
        do {
            let contact = try store.unifiedContact(withIdentifier: record.id, keysToFetch: keys)
            guard let mutable = contact.mutableCopy() as? CNMutableContact else { return false }
            let saveRequest = CNSaveRequest()
            saveRequest.delete(mutable)
            try store.execute(saveRequest)

            incompleteContacts.removeAll { $0.id == record.id }
            totalContactsCount = max(0, totalContactsCount - 1)
            CleanerHaptics.success()
            return true
        } catch {
            statusMessage = "Kontakt konnte nicht gelöscht werden: \(error.localizedDescription)"
            return false
        }
    }

    private nonisolated static func normalizePhone(_ raw: String) -> String {
        var digits = raw.filter(\.isNumber)
        if digits.hasPrefix("0049") {
            digits = "0" + String(digits.dropFirst(4))
        } else if digits.hasPrefix("49") && digits.count > 10 {
            digits = "0" + String(digits.dropFirst(2))
        }
        return digits
    }

    private nonisolated static func dedupeRecords(_ records: [ContactRecord]) -> [ContactRecord] {
        var seen = Set<String>()
        return records.filter { seen.insert($0.id).inserted }
    }
}
