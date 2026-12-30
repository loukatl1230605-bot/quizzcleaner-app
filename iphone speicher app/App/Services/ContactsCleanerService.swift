import Contacts
import Foundation

@MainActor
final class ContactsCleanerService: ObservableObject {
    @Published private(set) var authStatus: CNAuthorizationStatus = CNContactStore.authorizationStatus(for: .contacts)
    @Published private(set) var isScanning: Bool = false
    @Published private(set) var hasScanned: Bool = false
    @Published private(set) var totalContactsCount: Int = 0

    /// Same person saved with 2+ DIFFERENT phone numbers (classic "new number saved under same name"!).
    @Published private(set) var numberConflicts: [ContactNumberConflict] = []
    /// Broken, too short, placeholder, or invalidly formatted phone numbers.
    @Published private(set) var invalidNumbers: [ContactPhoneEntry] = []
    /// Identical duplicate contact cards.
    @Published private(set) var duplicateGroups: [ContactDuplicateGroup] = []
    /// Contacts missing name or missing both phone and email.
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
        numberConflicts.count + invalidNumbers.count + duplicateGroups.count + incompleteContacts.count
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

        let result = await Task.detached(priority: .userInitiated) { () -> (Int, [ContactNumberConflict], [ContactPhoneEntry], [ContactDuplicateGroup], [ContactRecord], String?) in
            let bgStore = CNContactStore()
            let keys: [CNKeyDescriptor] = [
                CNContactIdentifierKey as CNKeyDescriptor,
                CNContactGivenNameKey as CNKeyDescriptor,
                CNContactFamilyNameKey as CNKeyDescriptor,
                CNContactOrganizationNameKey as CNKeyDescriptor,
                CNContactPhoneNumbersKey as CNKeyDescriptor,
                CNContactEmailAddressesKey as CNKeyDescriptor,
                CNContactImageDataAvailableKey as CNKeyDescriptor,
                CNContactBirthdayKey as CNKeyDescriptor
            ]

            let request = CNContactFetchRequest(keysToFetch: keys)
            var allRecords: [ContactRecord] = []
            var allPhoneEntries: [ContactPhoneEntry] = []

            do {
                try bgStore.enumerateContacts(with: request) { contact, _ in
                    let nameParts = [contact.givenName, contact.familyName]
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    let orgName = contact.organizationName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let fullName = nameParts.isEmpty ? orgName : nameParts.joined(separator: " ")

                    let phones = contact.phoneNumbers.map { $0.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
                    let emails = contact.emailAddresses.map { ($0.value as String).trimmingCharacters(in: .whitespacesAndNewlines) }

                    let hasPhoto = contact.imageDataAvailable
                    let hasExtra = !emails.isEmpty || contact.birthday != nil || (!orgName.isEmpty && !nameParts.isEmpty)
                    let phoneCountOnCard = contact.phoneNumbers.count

                    allRecords.append(ContactRecord(
                        id: contact.identifier,
                        fullName: fullName,
                        phones: phones,
                        emails: emails
                    ))

                    for (idx, labeled) in contact.phoneNumbers.enumerated() {
                        let raw = labeled.value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !raw.isEmpty else { continue }
                        let norm = Self.normalizePhone(raw)
                        let intl = Self.toInternationalDigits(raw)
                        let validation = Self.validatePhone(raw: raw, normalized: norm)
                        let isMobile = Self.isLikelyMobileNumber(normalized: norm)
                        let localizedLabel = CNLabeledValue<NSString>.localizedString(forLabel: labeled.label ?? "")
                        let cleanLabel = localizedLabel.isEmpty ? "Telefon" : localizedLabel

                        let hasIntlPrefix = raw.hasPrefix("+")
                        var recency = 0
                        if phoneCountOnCard >= 2 {
                            recency += idx * 24
                        }
                        if hasPhoto { recency += 22 }
                        if hasExtra { recency += 14 }
                        if hasIntlPrefix { recency += 12 }
                        if isMobile { recency += 8 }
                        if !validation.isValid { recency -= 30 }

                        let ageHint: String
                        if phoneCountOnCard >= 2 {
                            let orderText = (idx == 0)
                                ? "1. Eintrag im Kontakt (meist älter)"
                                : "Später ergänzt (Eintrag #\(idx + 1))"
                            ageHint = hasIntlPrefix && idx > 0 ? "\(orderText) • +Vorwahl" : orderText
                        } else if hasPhoto && hasExtra {
                            ageHint = "Kontaktkarte mit Foto & Details"
                        } else if hasPhoto {
                            ageHint = "Kontaktkarte mit Foto"
                        } else if hasExtra {
                            ageHint = "Mit E-Mail / Geburtstag / Firma"
                        } else if hasIntlPrefix {
                            ageHint = "+Vorwahl-Format (oft neuer)"
                        } else {
                            ageHint = "Nur Nummer (ohne Foto/Details)"
                        }

                        allPhoneEntries.append(ContactPhoneEntry(
                            id: "\(contact.identifier)_p\(idx)_\(norm)",
                            contactID: contact.identifier,
                            contactName: fullName.isEmpty ? "(Ohne Namen)" : fullName,
                            rawNumber: raw,
                            normalizedDigits: norm,
                            internationalDigits: intl,
                            label: cleanLabel,
                            isLikelyMobile: isMobile,
                            isValidFormat: validation.isValid,
                            formatHint: validation.hint,
                            ageOrderHint: ageHint,
                            hasContactPhoto: hasPhoto,
                            hasExtraDetails: hasExtra,
                            recencyScore: recency
                        ))
                    }
                }
            } catch {
                return (0, [], [], [], [], "Kontakte konnten nicht gelesen werden: \(error.localizedDescription)")
            }

            // 1. Invalid / broken phone numbers
            let invalid = allPhoneEntries.filter { !$0.isValidFormat }

            // 2. Number Conflicts: Same normalized name with 2+ DIFFERENT phone numbers!
            // Catches both: two separate contacts with same name & old/new numbers,
            // AND one contact with multiple different mobile numbers!
            var entriesByName: [String: [ContactPhoneEntry]] = [:]
            for entry in allPhoneEntries {
                let normName = entry.contactName.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
                guard normName.count >= 2, normName != "(ohne namen)" else { continue }
                entriesByName[normName, default: []].append(entry)
            }

            var conflicts: [ContactNumberConflict] = []
            for (normName, list) in entriesByName {
                // Keep unique normalized numbers (preferring higher recency score if duplicates exist)
                let sortedRaw = list.sorted { $0.recencyScore > $1.recencyScore }
                var seenNums = Set<String>()
                var distinctEntries: [ContactPhoneEntry] = []
                for e in sortedRaw where !e.normalizedDigits.isEmpty {
                    if seenNums.insert(e.normalizedDigits).inserted {
                        distinctEntries.append(e)
                    }
                }
                guard distinctEntries.count >= 2 else { continue }

                // Sort entries by recencyScore descending so likely-newer appears first
                distinctEntries.sort {
                    if $0.recencyScore != $1.recencyScore {
                        return $0.recencyScore > $1.recencyScore
                    }
                    return $0.rawNumber < $1.rawNumber
                }

                let distinctContactIDs = Set(distinctEntries.map(\.contactID))
                let mobileCount = distinctEntries.filter(\.isLikelyMobile).count

                // Flag whenever same person exists as multiple cards with different numbers OR has 2+ mobile numbers
                if distinctContactIDs.count >= 2 || mobileCount >= 2 {
                    let reason = distinctContactIDs.count >= 2
                        ? "\(distinctContactIDs.count) Kontakte mit gleichem Namen & verschiedenen Nummern"
                        : "\(mobileCount) verschiedene Handynummern in einem Kontakt"
                    conflicts.append(ContactNumberConflict(
                        id: "conf_\(normName)",
                        displayName: distinctEntries[0].contactName,
                        reason: reason,
                        entries: distinctEntries
                    ))
                }
            }
            conflicts.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }

            // 3. Incomplete contacts: missing name OR missing both phone & email
            let incomplete = allRecords.filter { rec in
                rec.fullName.isEmpty || (rec.phones.isEmpty && rec.emails.isEmpty)
            }

            // 4. Exact duplicate contacts (same normalized phone across multiple cards)
            var byPhone: [String: [ContactRecord]] = [:]
            for rec in allRecords {
                for phone in rec.phones {
                    let normPhone = Self.normalizePhone(phone)
                    if normPhone.count >= 6 {
                        byPhone[normPhone, default: []].append(rec)
                    }
                }
            }

            var groups: [ContactDuplicateGroup] = []
            for (phoneKey, matches) in byPhone where matches.count >= 2 {
                let uniqueMatches = Self.dedupeRecords(matches)
                guard uniqueMatches.count >= 2 else { continue }
                groups.append(ContactDuplicateGroup(
                    id: "phone_\(phoneKey)",
                    matchReason: "Identische Nummer: \(uniqueMatches[0].phones.first ?? phoneKey)",
                    contacts: uniqueMatches
                ))
            }

            return (allRecords.count, conflicts, invalid, groups, incomplete, nil)
        }.value

        totalContactsCount = result.0
        numberConflicts = result.1
        invalidNumbers = result.2
        duplicateGroups = result.3
        incompleteContacts = result.4
        statusMessage = result.5
        hasScanned = true
        isScanning = false
    }

    // MARK: - Live Check Deep Links (WhatsApp, iMessage, Call)

    nonisolated static func whatsAppCheckURL(for entry: ContactPhoneEntry) -> URL? {
        guard !entry.internationalDigits.isEmpty else { return nil }
        return URL(string: "https://wa.me/\(entry.internationalDigits)")
    }

    nonisolated static func iMessageCheckURL(for entry: ContactPhoneEntry) -> URL? {
        let cleaned = entry.rawNumber.filter { $0.isNumber || $0 == "+" }
        guard !cleaned.isEmpty else { return nil }
        return URL(string: "sms:\(cleaned)")
    }

    nonisolated static func callCheckURL(for entry: ContactPhoneEntry) -> URL? {
        let cleaned = entry.rawNumber.filter { $0.isNumber || $0 == "+" }
        guard !cleaned.isEmpty else { return nil }
        return URL(string: "tel://\(cleaned)")
    }

    // MARK: - Targeted Single-Number Deletion (No Lame Merging!)

    /// Removes ONLY the outdated/broken phone number from the contact.
    /// If that was the contact's only phone number and it has no email, cleanly deletes that outdated contact card.
    func removePhoneEntry(_ entry: ContactPhoneEntry) async -> (success: Bool, message: String) {
        let keys: [CNKeyDescriptor] = [
            CNContactIdentifierKey as CNKeyDescriptor,
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor
        ]

        do {
            let contact = try store.unifiedContact(withIdentifier: entry.contactID, keysToFetch: keys)
            guard let mutable = contact.mutableCopy() as? CNMutableContact else {
                return (false, "Kontakt konnte nicht bearbeitet werden.")
            }

            let saveRequest = CNSaveRequest()
            let remainingPhones = mutable.phoneNumbers.filter {
                Self.normalizePhone($0.value.stringValue) != entry.normalizedDigits
            }

            let msg: String
            if remainingPhones.isEmpty && mutable.emailAddresses.isEmpty {
                saveRequest.delete(mutable)
                msg = "Veralteter Kontakt (\(entry.rawNumber)) gelöscht."
            } else {
                mutable.phoneNumbers = remainingPhones
                saveRequest.update(mutable)
                msg = "Alte Nummer \(entry.rawNumber) entfernt."
            }

            try store.execute(saveRequest)

            // Update local state cleanly
            invalidNumbers.removeAll { $0.id == entry.id }
            numberConflicts = numberConflicts.compactMap { conflict in
                let remaining = conflict.entries.filter { $0.id != entry.id }
                guard remaining.count >= 2 else { return nil }
                return ContactNumberConflict(
                    id: conflict.id,
                    displayName: conflict.displayName,
                    reason: conflict.reason,
                    entries: remaining
                )
            }

            CleanerHaptics.success()
            return (true, msg)
        } catch {
            statusMessage = "Fehler beim Entfernen: \(error.localizedDescription)"
            return (false, "Entfernen fehlgeschlagen.")
        }
    }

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

    // MARK: - Phone Normalization & Validation Helpers

    private nonisolated static func normalizePhone(_ raw: String) -> String {
        var digits = raw.filter(\.isNumber)
        if digits.hasPrefix("0049") {
            digits = "0" + String(digits.dropFirst(4))
        } else if digits.hasPrefix("49") && digits.count > 10 {
            digits = "0" + String(digits.dropFirst(2))
        }
        return digits
    }

    private nonisolated static func toInternationalDigits(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = trimmed.filter(\.isNumber)
        if trimmed.hasPrefix("+") {
            return digits
        }
        if digits.hasPrefix("00") {
            return String(digits.dropFirst(2))
        }
        if digits.hasPrefix("0") && digits.count >= 7 {
            // Default German country code (+49) for local 0xxx numbers
            return "49" + String(digits.dropFirst(1))
        }
        return digits
    }

    private nonisolated static func isLikelyMobileNumber(normalized: String) -> Bool {
        if normalized.hasPrefix("015") || normalized.hasPrefix("016") || normalized.hasPrefix("017") {
            return true
        }
        if normalized.hasPrefix("4915") || normalized.hasPrefix("4916") || normalized.hasPrefix("4917") {
            return true
        }
        // Austrian/Swiss mobile prefixes
        if normalized.hasPrefix("436") || normalized.hasPrefix("417") {
            return true
        }
        return false
    }

    private nonisolated static func validatePhone(raw: String, normalized: String) -> (isValid: Bool, hint: String?) {
        // Emergency / short service codes (110, 112, 116117 etc.) are valid
        if normalized == "110" || normalized == "112" || normalized == "116117" {
            return (true, nil)
        }
        if normalized.count < 7 {
            return (false, "Zu kurz (\(normalized.count) Ziffern) — wahrscheinlich unvollständig")
        }
        if normalized.count > 16 {
            return (false, "Zu lang (\(normalized.count) Ziffern) — fehlerhaftes Format")
        }
        // Repeated single digit placeholder (e.g. 0000000, 11111111)
        let uniqueChars = Set(normalized)
        if uniqueChars.count <= 2 && normalized.count >= 7 {
            return (false, "Verdächtige Platzhalter-Nummer")
        }
        if normalized.hasPrefix("015") || normalized.hasPrefix("016") || normalized.hasPrefix("017") {
            if normalized.count < 10 || normalized.count > 13 {
                return (false, "Ungewöhnliche Länge für deutsche Handynummer")
            }
        }
        return (true, nil)
    }

    private nonisolated static func dedupeRecords(_ records: [ContactRecord]) -> [ContactRecord] {
        var seen = Set<String>()
        return records.filter { seen.insert($0.id).inserted }
    }
}
