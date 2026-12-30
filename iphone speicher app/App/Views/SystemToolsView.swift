import SwiftUI
import UIKit

struct SystemToolsView: View {
    @ObservedObject var storageMonitor: StorageMonitorService
    @ObservedObject var contactsCleaner: ContactsCleanerService
    @ObservedObject var settings: CleanerSettings
    let onOpenSettings: () -> Void
    let onToast: (String, String, Color) -> Void

    @State private var completedGuideIDs: Set<String> = Set(
        UserDefaults.standard.stringArray(forKey: "qc_completed_guides") ?? []
    )
    @State private var expandedGuideID: String? = "unused_apps"

    private let checklistItems: [SystemChecklistItem] = [
        SystemChecklistItem(
            id: "unused_apps",
            title: "Lange ungenutzte Apps finden & auslagern",
            subtitle: "iOS erlaubt Apps keinen Fremdzugriff — so geht's in 20 Sekunden direkt in iOS",
            estimatedSavings: "2 – 15 GB",
            icon: "apps.iphone",
            tint: StudioColors.indigo,
            steps: [
                "Öffne auf dem iPhone die Einstellungen → Allgemein → iPhone-Speicher.",
                "Tippe oben in der App-Liste auf „Größe“ und stelle um auf „Zuletzt benutzt“.",
                "Ganz unten stehen Apps, die du monatelang nicht geöffnet hast — tippe auf „App auslagern“ oder „App löschen“.",
                "Tipp: Aktiviere oben „Unbenutzte Apps auslagern“, damit iOS das künftig automatisch erledigt (deine Daten bleiben dabei erhalten!)."
            ],
            linkType: .settings,
            deepLinkLabel: "iPhone-Einstellungen öffnen"
        ),
        SystemChecklistItem(
            id: "recently_deleted",
            title: "Papierkorb („Zuletzt gelöscht“) endgültig leeren",
            subtitle: "Gelöschte Fotos & Dateien bleiben sonst noch 30 Tage auf dem Speicher",
            estimatedSavings: "0,5 – 10 GB",
            icon: "trash.circle.fill",
            tint: StudioColors.ochre,
            steps: [
                "Öffne die Apple Fotos-App → scrolle ganz nach unten zu „Zuletzt gelöscht“.",
                "Entsperre mit Face ID → tippe oben auf „Auswählen“ → unten auf „Alle löschen“.",
                "Öffne außerdem die Apple Dateien-App → „Zuletzt gelöscht“ und leere auch dort den Papierkorb."
            ],
            linkType: .photos,
            deepLinkLabel: "Fotos-App öffnen"
        ),
        SystemChecklistItem(
            id: "messenger_media",
            title: "WhatsApp & Telegram Medien-Speicher leeren",
            subtitle: "Weitergeleitete Videos & Sprachnachrichten belegen oft viele Gigabyte",
            estimatedSavings: "1 – 12 GB",
            icon: "message.badge.filled.fill",
            tint: StudioColors.emerald,
            steps: [
                "WhatsApp öffnen → Einstellungen → Speicher und Daten → Speicher verwalten.",
                "Öffne den Bereich „Größer als 5 MB“ und „Häufig weitergeleitet“ und entferne alte Clips.",
                "Telegram: Einstellungen → Daten und Speicher → Speichernutzung → Cache leeren."
            ],
            linkType: nil,
            deepLinkLabel: nil
        ),
        SystemChecklistItem(
            id: "offline_downloads",
            title: "Offline-Downloads prüfen (Netflix, Spotify, YouTube)",
            subtitle: "Alte heruntergeladene Filme, Podcasts und Playlists fressen unbemerkt Speicher",
            estimatedSavings: "1 – 10 GB",
            icon: "arrow.down.circle.fill",
            tint: StudioColors.coral,
            steps: [
                "Netflix / Disney+ / Prime Video: Im Tab „Downloads“ gesehene Folgen & Filme entfernen.",
                "Spotify / Apple Music: In den Einstellungen den Cache leeren und alte Offline-Alben abwählen.",
                "YouTube: Unter „Mein Bereich → Downloads“ alte Videos löschen."
            ],
            linkType: nil,
            deepLinkLabel: nil
        ),
        SystemChecklistItem(
            id: "safari_cache",
            title: "Safari-Cache & Website-Daten aufräumen",
            subtitle: "Befreit den Browser von angesammelten temporären Daten",
            estimatedSavings: "0,2 – 2 GB",
            icon: "safari.fill",
            tint: StudioColors.sky,
            steps: [
                "Öffne Einstellungen → Apps → Safari.",
                "Tippe auf „Verlauf und Website-Daten löschen“ (oder unter „Erweitert → Website-Daten“ nur große Einzel-Webseiten entfernen)."
            ],
            linkType: .settings,
            deepLinkLabel: "iPhone-Einstellungen öffnen"
        ),
        SystemChecklistItem(
            id: "imessage_attachments",
            title: "Große iMessage-Anhänge löschen",
            subtitle: "Alte Videos aus SMS/iMessage-Chats separat entfernen",
            estimatedSavings: "0,5 – 5 GB",
            icon: "bubble.left.and.bubble.right.fill",
            tint: StudioColors.plum,
            steps: [
                "Öffne Einstellungen → Allgemein → iPhone-Speicher → Nachrichten.",
                "Tippe auf „Videos“, „Fotos“ oder „Große Anhänge prüfen“ und lösche nicht mehr benötigte Dateien."
            ],
            linkType: .settings,
            deepLinkLabel: "iPhone-Einstellungen öffnen"
        )
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                StudioColors.canvas.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 18) {
                        // 1. Papierkorb Quick-Action Card
                        trashAssistantCard

                        // 2. Real Contacts Cleaner
                        contactsCleanerCard

                        // 3. Honest iOS Storage & Unused Apps Checklist
                        systemChecklistSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 32)
                }
            }
            .navigationTitle("System & Kontakte")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        onOpenSettings()
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 16, weight: .semibold))
                    }
                }
            }
        }
    }

    // MARK: - 1. Trash Assistant

    private var trashAssistantCard: some View {
        StudioCard(padding: 16, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    CategoryIconBadge(systemName: "trash.slash.fill", tint: StudioColors.ochre, size: 42)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Papierkorb-Assistent")
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .foregroundColor(StudioColors.inkPrimary)
                        Text(storageMonitor.pendingRecentlyDeletedBytes > 0
                             ? "\(CleanerFormat.bytes(storageMonitor.pendingRecentlyDeletedBytes)) warten in „Zuletzt gelöscht“"
                             : "Erinnerung für „Zuletzt gelöscht“ in Fotos & Dateien")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(storageMonitor.pendingRecentlyDeletedBytes > 0 ? StudioColors.ochre : StudioColors.inkSecondary)
                    }
                    Spacer()
                }

                Text("iOS sperrt das automatische Leeren von „Zuletzt gelöscht“ für Dritt-Apps, damit nichts versehentlich unwiderruflich weg ist. Mit einem Tippen springst du direkt in die Fotos-App.")
                    .font(.system(size: 12.5))
                    .foregroundColor(StudioColors.inkSecondary)

                HStack(spacing: 10) {
                    Button {
                        if let url = URL(string: "photos-redirect://") {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label("Fotos öffnen", systemImage: "arrow.up.forward.app")
                    }
                    .buttonStyle(StudioPrimaryButtonStyle(tint: StudioColors.ochre))

                    if storageMonitor.pendingRecentlyDeletedBytes > 0 {
                        Button("Als geleert markieren") {
                            CleanerHaptics.success()
                            storageMonitor.markRecentlyDeletedEmptied()
                            onToast("checkmark.circle.fill", "Papierkorb-Status zurückgesetzt!", StudioColors.emerald)
                        }
                        .buttonStyle(StudioSecondaryButtonStyle())
                    }
                }
            }
        }
    }

    // MARK: - 2. Smart Contacts & Number Activity Checker

    private var contactsCleanerCard: some View {
        StudioCard(padding: 16, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    CategoryIconBadge(systemName: "person.badge.shield.checkmark.fill", tint: StudioColors.teal, size: 42)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Kontakte & Nummern-Check")
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .foregroundColor(StudioColors.inkPrimary)
                        Text(contactsCleaner.hasScanned
                             ? "\(contactsCleaner.totalContactsCount) geprüft • \(contactsCleaner.totalIssuesCount) Auffälligkeiten"
                             : "Findet alte/neue Nummern unter gleichem Namen & kaputte Nummern")
                            .font(.system(size: 12.5))
                            .foregroundColor(StudioColors.inkSecondary)
                    }
                    Spacer()

                    Button {
                        CleanerHaptics.medium()
                        Task { await contactsCleaner.requestAccessAndScan() }
                    } label: {
                        if contactsCleaner.isScanning {
                            ProgressView()
                        } else {
                            Text(contactsCleaner.hasScanned ? "Neu prüfen" : "Prüfen")
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .foregroundColor(.white)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(StudioColors.teal))
                        }
                    }
                    .disabled(contactsCleaner.isScanning)
                }

                // Transparent info box on iOS creation date limits + 1-Tap WhatsApp/iMessage verification
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 13))
                        .foregroundColor(StudioColors.sky)
                        .padding(.top, 1)
                    Text("iOS speichert für Nummern kein öffentliches Erstellungsdatum und erlaubt keine stille SIM-Abfrage. Dafür zeigt dir Quizz Cleaner Speicher-Reihenfolge, Foto/Details & Format-Hinweise („Wahrscheinlich neuer / älter“) — und mit 1 Tippen prüfst du jede Nummer direkt in WhatsApp oder iMessage!")
                        .font(.system(size: 11.5))
                        .foregroundColor(StudioColors.inkSecondary)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12).fill(StudioColors.sky.opacity(0.09)))

                if let msg = contactsCleaner.statusMessage {
                    Text(msg)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(StudioColors.rose)
                }

                if contactsCleaner.hasScanned {
                    if contactsCleaner.totalIssuesCount == 0 {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.seal.fill")
                                .foregroundColor(StudioColors.emerald)
                            Text("Dein Adressbuch ist blitzsauber — keine Nummern-Konflikte oder kaputten Nummern!")
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .foregroundColor(StudioColors.emerald)
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12).fill(StudioColors.emerald.opacity(0.10)))
                    } else {
                        // A. Same Name with 2+ DIFFERENT numbers ("Old vs New Number" Finder!)
                        if !contactsCleaner.numberConflicts.isEmpty {
                            Text("Gleicher Name — verschiedene Nummern (\(contactsCleaner.numberConflicts.count))")
                                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                                .foregroundColor(StudioColors.inkPrimary)

                            ForEach(Array(contactsCleaner.numberConflicts.prefix(30))) { conflict in
                                let maxScore = conflict.entries.map(\.recencyScore).max() ?? 0
                                let minScore = conflict.entries.map(\.recencyScore).min() ?? 0
                                let hasAgeClueDiff = maxScore != minScore

                                VStack(alignment: .leading, spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(conflict.displayName)
                                            .font(.system(size: 14.5, weight: .bold, design: .rounded))
                                            .foregroundColor(StudioColors.inkPrimary)
                                        Text(conflict.reason)
                                            .font(.system(size: 11.5))
                                            .foregroundColor(StudioColors.indigo)
                                    }

                                    ForEach(conflict.entries) { entry in
                                        let isLikelyNewer = hasAgeClueDiff && entry.recencyScore == maxScore
                                        let isLikelyOlder = hasAgeClueDiff && entry.recencyScore == minScore

                                        VStack(alignment: .leading, spacing: 7) {
                                            HStack(alignment: .top) {
                                                VStack(alignment: .leading, spacing: 3) {
                                                    HStack(spacing: 6) {
                                                        Text(entry.rawNumber)
                                                            .font(.system(size: 14, weight: .bold, design: .rounded))
                                                            .monospacedDigit()
                                                            .foregroundColor(StudioColors.inkPrimary)

                                                        if isLikelyNewer {
                                                            Text("Vermutlich neuer")
                                                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                                                .foregroundColor(StudioColors.emerald)
                                                                .padding(.horizontal, 7)
                                                                .padding(.vertical, 2)
                                                                .background(Capsule().fill(StudioColors.emerald.opacity(0.14)))
                                                        } else if isLikelyOlder {
                                                            Text("Vermutlich älter")
                                                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                                                .foregroundColor(StudioColors.ochre)
                                                                .padding(.horizontal, 7)
                                                                .padding(.vertical, 2)
                                                                .background(Capsule().fill(StudioColors.ochre.opacity(0.15)))
                                                        }
                                                    }

                                                    Text(entry.label + (entry.isLikelyMobile ? " • Mobil" : ""))
                                                        .font(.system(size: 11))
                                                        .foregroundColor(StudioColors.inkSecondary)

                                                    HStack(spacing: 4) {
                                                        Image(systemName: "clock.arrow.circlepath")
                                                            .font(.system(size: 10))
                                                            .foregroundColor(isLikelyNewer ? StudioColors.emerald : StudioColors.inkTertiary)
                                                        Text(entry.ageOrderHint)
                                                            .font(.system(size: 11, weight: .medium))
                                                            .foregroundColor(isLikelyNewer ? StudioColors.emerald : StudioColors.inkSecondary)
                                                    }
                                                }
                                                Spacer()
                                                Button {
                                                    Task {
                                                        let res = await contactsCleaner.removePhoneEntry(entry)
                                                        onToast(
                                                            res.success ? "trash.fill" : "exclamationmark.triangle.fill",
                                                            res.message,
                                                            res.success ? StudioColors.emerald : StudioColors.rose
                                                        )
                                                    }
                                                } label: {
                                                    HStack(spacing: 4) {
                                                        Image(systemName: "trash")
                                                            .font(.system(size: 11, weight: .bold))
                                                        Text("Löschen")
                                                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                                    }
                                                    .foregroundColor(StudioColors.rose)
                                                    .padding(.horizontal, 9)
                                                    .padding(.vertical, 5)
                                                    .background(Capsule().fill(StudioColors.rose.opacity(0.12)))
                                                }
                                                .buttonStyle(.plain)
                                            }

                                            // 1-Tap Live Verification Strip (WhatsApp / iMessage / Call)
                                            HStack(spacing: 7) {
                                                if let waURL = ContactsCleanerService.whatsAppCheckURL(for: entry) {
                                                    Button {
                                                        UIApplication.shared.open(waURL)
                                                    } label: {
                                                        Label("WhatsApp-Check", systemImage: "message.fill")
                                                            .font(.system(size: 11, weight: .bold, design: .rounded))
                                                            .foregroundColor(StudioColors.emerald)
                                                            .padding(.horizontal, 9)
                                                            .padding(.vertical, 5)
                                                            .background(Capsule().fill(StudioColors.emerald.opacity(0.12)))
                                                    }
                                                    .buttonStyle(.plain)
                                                }

                                                if let smsURL = ContactsCleanerService.iMessageCheckURL(for: entry) {
                                                    Button {
                                                        UIApplication.shared.open(smsURL)
                                                    } label: {
                                                        Label("iMessage", systemImage: "bubble.left.fill")
                                                            .font(.system(size: 11, weight: .bold, design: .rounded))
                                                            .foregroundColor(StudioColors.sky)
                                                            .padding(.horizontal, 9)
                                                            .padding(.vertical, 5)
                                                            .background(Capsule().fill(StudioColors.sky.opacity(0.12)))
                                                    }
                                                    .buttonStyle(.plain)
                                                }

                                                if let telURL = ContactsCleanerService.callCheckURL(for: entry) {
                                                    Button {
                                                        UIApplication.shared.open(telURL)
                                                    } label: {
                                                        Image(systemName: "phone.fill")
                                                            .font(.system(size: 11, weight: .bold))
                                                            .foregroundColor(StudioColors.inkSecondary)
                                                            .padding(.horizontal, 9)
                                                            .padding(.vertical, 5)
                                                            .background(Capsule().fill(StudioColors.surface))
                                                    }
                                                    .buttonStyle(.plain)
                                                }
                                            }
                                        }
                                        .padding(10)
                                        .background(RoundedRectangle(cornerRadius: 12).fill(StudioColors.surface))
                                    }
                                }
                                .padding(12)
                                .background(RoundedRectangle(cornerRadius: 15).fill(StudioColors.surfaceMuted.opacity(0.75)))
                            }
                        }

                        // B. Invalid / Broken Phone Numbers
                        if !contactsCleaner.invalidNumbers.isEmpty {
                            Text("Ungültige / kaputte Nummern (\(contactsCleaner.invalidNumbers.count))")
                                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                                .foregroundColor(StudioColors.inkPrimary)
                                .padding(.top, 4)

                            ForEach(Array(contactsCleaner.invalidNumbers.prefix(25))) { entry in
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(entry.contactName) • \(entry.rawNumber)")
                                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                                            .foregroundColor(StudioColors.inkPrimary)
                                        Text(entry.formatHint ?? "Ungültiges Nummernformat")
                                            .font(.system(size: 11.5))
                                            .foregroundColor(StudioColors.rose)
                                    }
                                    Spacer()
                                    Button {
                                        Task {
                                            let res = await contactsCleaner.removePhoneEntry(entry)
                                            onToast(
                                                res.success ? "trash.fill" : "exclamationmark.triangle.fill",
                                                res.message,
                                                res.success ? StudioColors.emerald : StudioColors.rose
                                            )
                                        }
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundColor(StudioColors.rose)
                                            .padding(8)
                                            .background(Circle().fill(StudioColors.rose.opacity(0.12)))
                                    }
                                }
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 12).fill(StudioColors.surfaceMuted.opacity(0.65)))
                            }
                        }

                        // C. Exact Duplicate Number Cards (Optional Cleanup)
                        if !contactsCleaner.duplicateGroups.isEmpty {
                            Text("Identische Doppel-Kontakte (\(contactsCleaner.duplicateGroups.count))")
                                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                                .foregroundColor(StudioColors.inkPrimary)
                                .padding(.top, 4)

                            ForEach(contactsCleaner.duplicateGroups) { group in
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(group.matchReason)
                                            .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                                            .foregroundColor(StudioColors.inkPrimary)
                                        Text("\(group.contacts.count) Einträge mit exakt gleicher Nummer")
                                            .font(.system(size: 11.5))
                                            .foregroundColor(StudioColors.inkSecondary)
                                    }
                                    Spacer()
                                    Button("Bereinigen") {
                                        Task {
                                            let ok = await contactsCleaner.mergeDuplicateGroup(group)
                                            if ok {
                                                onToast("person.2.fill", "Doppelten Kontakt bereinigt", StudioColors.teal)
                                            }
                                        }
                                    }
                                    .font(.system(size: 12, weight: .bold, design: .rounded))
                                    .foregroundColor(StudioColors.teal)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Capsule().fill(StudioColors.teal.opacity(0.13)))
                                }
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 12).fill(StudioColors.surfaceMuted.opacity(0.65)))
                            }
                        }

                        // D. Incomplete Contacts
                        if !contactsCleaner.incompleteContacts.isEmpty {
                            Text("Leere / unvollständige Kontakte (\(contactsCleaner.incompleteContacts.count))")
                                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                                .foregroundColor(StudioColors.inkPrimary)
                                .padding(.top, 4)

                            ForEach(Array(contactsCleaner.incompleteContacts.prefix(25))) { record in
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(record.fullName.isEmpty ? "(Ohne Namen)" : record.fullName)
                                            .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                                            .foregroundColor(StudioColors.inkPrimary)
                                        Text(record.displaySubtitle)
                                            .font(.system(size: 11.5))
                                            .foregroundColor(StudioColors.inkSecondary)
                                    }
                                    Spacer()
                                    Button {
                                        Task {
                                            let ok = await contactsCleaner.deleteIncompleteContact(record)
                                            if ok {
                                                onToast("trash.fill", "Unvollständigen Kontakt entfernt", StudioColors.emerald)
                                            }
                                        }
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundColor(StudioColors.rose)
                                            .padding(8)
                                            .background(Circle().fill(StudioColors.rose.opacity(0.12)))
                                    }
                                }
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 12).fill(StudioColors.surfaceMuted.opacity(0.65)))
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - 3. Honest iOS Storage & Unused Apps Checklist

    private var systemChecklistSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("iOS-Speicher Checkliste")
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundColor(StudioColors.inkPrimary)
                    Text("Für System-Bereiche & Apps, auf die iOS Dritt-Apps blockiert")
                        .font(.system(size: 12.5))
                        .foregroundColor(StudioColors.inkSecondary)
                }
                Spacer()
                Text("\(completedGuideIDs.count)/\(checklistItems.count)")
                    .font(.system(size: 13, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(StudioColors.emerald)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(StudioColors.emerald.opacity(0.12)))
            }

            ForEach(checklistItems) { guide in
                let isDone = completedGuideIDs.contains(guide.id)
                let isExpanded = expandedGuideID == guide.id

                StudioCard(padding: 14, cornerRadius: 18) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            Button {
                                toggleGuideCompleted(guide.id)
                            } label: {
                                Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 22, weight: .semibold))
                                    .foregroundColor(isDone ? StudioColors.emerald : StudioColors.inkTertiary)
                            }
                            .buttonStyle(.plain)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(guide.title)
                                    .font(.system(size: 14.5, weight: .bold, design: .rounded))
                                    .foregroundColor(isDone ? StudioColors.inkSecondary : StudioColors.inkPrimary)
                                    .strikethrough(isDone)

                                HStack(spacing: 6) {
                                    Text("Spart ca. \(guide.estimatedSavings)")
                                        .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                        .foregroundColor(guide.tint)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(guide.tint.opacity(0.12)))
                                }
                            }

                            Spacer()

                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(StudioColors.inkTertiary)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            CleanerHaptics.selection()
                            withAnimation(.easeInOut(duration: 0.2)) {
                                expandedGuideID = isExpanded ? nil : guide.id
                            }
                        }

                        if isExpanded {
                            Divider().background(StudioColors.hairline)

                            VStack(alignment: .leading, spacing: 7) {
                                ForEach(Array(guide.steps.enumerated()), id: \.offset) { idx, step in
                                    HStack(alignment: .top, spacing: 8) {
                                        Text("\(idx + 1).")
                                            .font(.system(size: 12.5, weight: .bold, design: .rounded))
                                            .foregroundColor(guide.tint)
                                            .frame(width: 18, alignment: .leading)
                                        Text(step)
                                            .font(.system(size: 13))
                                            .foregroundColor(StudioColors.inkSecondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }

                            if let linkType = guide.linkType,
                               let label = guide.deepLinkLabel {
                                Button {
                                    let urlString = linkType == .settings ? UIApplication.openSettingsURLString : "photos-redirect://"
                                    if let url = URL(string: urlString) {
                                        UIApplication.shared.open(url)
                                    }
                                } label: {
                                    Label(label, systemImage: "arrow.up.forward.app")
                                }
                                .buttonStyle(StudioSecondaryButtonStyle())
                                .padding(.top, 4)
                            }
                        }
                    }
                }
            }
        }
    }

    private func toggleGuideCompleted(_ id: String) {
        CleanerHaptics.selection()
        if completedGuideIDs.contains(id) {
            completedGuideIDs.remove(id)
        } else {
            completedGuideIDs.insert(id)
        }
        UserDefaults.standard.set(Array(completedGuideIDs), forKey: "qc_completed_guides")
    }
}

// MARK: - Settings Sheet

struct CleanerSettingsSheet: View {
    @ObservedObject var settings: CleanerSettings
    @ObservedObject var scanner: MediaScannerService
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                StudioColors.canvas.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        // Appearance Picker
                        StudioCard {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("Erscheinungsbild")
                                    .font(.system(size: 15, weight: .bold, design: .rounded))
                                    .foregroundColor(StudioColors.inkPrimary)

                                Picker("Design", selection: $settings.appearance) {
                                    ForEach(AppearancePreference.allCases) { pref in
                                        Text(pref.label).tag(pref)
                                    }
                                }
                                .pickerStyle(.segmented)
                            }
                        }

                        // Scan & Safety Preferences
                        StudioCard {
                            VStack(alignment: .leading, spacing: 14) {
                                Text("Scan & Sicherheit")
                                    .font(.system(size: 15, weight: .bold, design: .rounded))
                                    .foregroundColor(StudioColors.inkPrimary)

                                Toggle(isOn: $settings.protectFavorites) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Favoriten (❤️) immer schützen")
                                            .font(.system(size: 14.5, weight: .semibold))
                                            .foregroundColor(StudioColors.inkPrimary)
                                        Text("Favorisierte Fotos werden bei „Alle wählen“ niemals markiert.")
                                            .font(.system(size: 12))
                                            .foregroundColor(StudioColors.inkSecondary)
                                    }
                                }
                                .tint(StudioColors.emerald)

                                Divider().background(StudioColors.hairline)

                                Toggle(isOn: $settings.thoroughLockscreenScan) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Gründliche Sperrbildschirm-Erkennung")
                                            .font(.system(size: 14.5, weight: .semibold))
                                            .foregroundColor(StudioColors.inkPrimary)
                                        Text("Prüft auch geteilte/gespeicherte Lockscreen-Bilder ohne Screenshot-Tag.")
                                            .font(.system(size: 12))
                                            .foregroundColor(StudioColors.inkSecondary)
                                    }
                                }
                                .tint(StudioColors.indigo)

                                Divider().background(StudioColors.hairline)

                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Unschärfe-Empfindlichkeit")
                                            .font(.system(size: 14.5, weight: .semibold))
                                            .foregroundColor(StudioColors.inkPrimary)
                                        Text("Snapchat-Filter & Bokeh werden ignoriert")
                                            .font(.system(size: 12))
                                            .foregroundColor(StudioColors.inkSecondary)
                                    }
                                    Spacer()
                                    Picker("Stufe", selection: $settings.blurSensitivity) {
                                        ForEach(BlurSensitivity.allCases) { level in
                                            Text(level.shortLabel).tag(level)
                                        }
                                    }
                                    .pickerStyle(.menu)
                                }

                                Divider().background(StudioColors.hairline)

                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("„Große Videos“ ab")
                                            .font(.system(size: 14.5, weight: .semibold))
                                            .foregroundColor(StudioColors.inkPrimary)
                                        Text("Mindestgröße für den Videos-Filter")
                                            .font(.system(size: 12))
                                            .foregroundColor(StudioColors.inkSecondary)
                                    }
                                    Spacer()
                                    Picker("MB", selection: $settings.minLargeVideoMB) {
                                        Text("30 MB").tag(30)
                                        Text("50 MB").tag(50)
                                        Text("100 MB").tag(100)
                                        Text("250 MB").tag(250)
                                    }
                                    .pickerStyle(.menu)
                                }

                                Divider().background(StudioColors.hairline)

                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("„Lange Videos“ ab")
                                            .font(.system(size: 14.5, weight: .semibold))
                                            .foregroundColor(StudioColors.inkPrimary)
                                        Text("Mindestdauer für lange Aufnahmen")
                                            .font(.system(size: 12))
                                            .foregroundColor(StudioColors.inkSecondary)
                                    }
                                    Spacer()
                                    Picker("Minuten", selection: $settings.minLongVideoMinutes) {
                                        Text("1 Min").tag(1)
                                        Text("3 Min").tag(3)
                                        Text("5 Min").tag(5)
                                        Text("10 Min").tag(10)
                                    }
                                    .pickerStyle(.menu)
                                }
                            }
                        }

                        // Brand Footer Card
                        StudioCard {
                            HStack(spacing: 14) {
                                QuizzBrandMark(size: 48)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Quizz Cleaner")
                                        .font(.system(size: 16, weight: .bold, design: .rounded))
                                        .foregroundColor(StudioColors.inkPrimary)
                                    Text("Version 3.0 • 100 % lokal, mit HD-Objektentferner, Kontur-Gesichtsblur & Vollscan.")
                                        .font(.system(size: 12))
                                        .foregroundColor(StudioColors.inkSecondary)
                                }
                                Spacer()
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Einstellungen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Fertig") {
                        dismiss()
                    }
                    .font(.system(size: 15, weight: .semibold))
                }
            }
        }
    }
}
