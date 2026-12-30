import SwiftUI
import UIKit

struct DashboardView: View {
    @ObservedObject var scanner: MediaScannerService
    @ObservedObject var storageMonitor: StorageMonitorService
    @ObservedObject var settings: CleanerSettings
    let onOpenCategory: (CleanCategory) -> Void
    let onOpenAIStudio: () -> Void
    let onOpenSystemTab: () -> Void
    let onOpenSettings: () -> Void

    private let bentoColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                StudioColors.canvas.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 16) {
                        // Brand Header
                        headerBar

                        // Hero iPhone Storage Donut & Scan Control
                        storageHeroCard

                        // Post-Delete Helpful "Zuletzt gelöscht" Reminder Card
                        if storageMonitor.pendingRecentlyDeletedBytes > 0 {
                            recentlyDeletedReminderCard
                        }

                        // Permission Onboarding / Limited Access Banner
                        if !scanner.hasPhotoAccess {
                            permissionPromptCard
                        } else if scanner.authorizationStatus == .limited {
                            limitedAccessBanner
                        }

                        // Lifetime Savings Trophy Strip
                        if storageMonitor.totalFreedBytesLifetime > 0 {
                            lifetimeSavingsCard
                        }

                        // KI-Studio Feature Spotlight Card
                        aiStudioShortcutCard

                        // Smart Category Bento Grid
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("Speicher-Analyse")
                                    .font(.system(size: 18, weight: .bold, design: .rounded))
                                    .foregroundColor(StudioColors.inkPrimary)
                                Spacer()
                                if scanner.hasCompletedScan {
                                    Text("\(scanner.totalLibraryCount) Medien geprüft")
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundColor(StudioColors.inkSecondary)
                                }
                            }

                            LazyVGrid(columns: bentoColumns, spacing: 12) {
                                ForEach(CleanCategory.allCases) { category in
                                    categoryBentoCard(category)
                                }
                            }
                        }

                        // System & App Storage Quick Shortcut
                        systemGuideShortcutCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        .onAppear {
            storageMonitor.refreshStorage()
            scanner.refreshAuthorization()
        }
    }

    // MARK: - Top Brand Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            QuizzBrandMark(size: 42)

            VStack(alignment: .leading, spacing: 1) {
                Text("Quizz Cleaner")
                    .font(.system(size: 21, weight: .bold, design: .rounded))
                    .foregroundColor(StudioColors.inkPrimary)
                HStack(spacing: 5) {
                    Circle()
                        .fill(StudioColors.emerald)
                        .frame(width: 6, height: 6)
                    Text("100 % lokal auf deinem iPhone")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(StudioColors.inkSecondary)
                }
            }

            Spacer()

            Button {
                CleanerHaptics.light()
                onOpenSettings()
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(StudioColors.inkPrimary)
                    .frame(width: 40, height: 40)
                    .background(
                        Circle().fill(StudioColors.surface)
                    )
                    .overlay(
                        Circle().strokeBorder(StudioColors.hairline, lineWidth: 1)
                    )
            }
        }
        .padding(.top, 4)
    }

    // MARK: - Hero Storage Ring Card

    private var storageHeroCard: some View {
        StudioCard(padding: 20, cornerRadius: 24) {
            VStack(spacing: 18) {
                HStack(spacing: 18) {
                    // Clean Storage Ring
                    ZStack {
                        Circle()
                            .stroke(StudioColors.surfaceMuted, lineWidth: 13)

                        Circle()
                            .trim(from: 0, to: CGFloat(storageMonitor.stats.usedFraction))
                            .stroke(
                                storageMonitor.stats.statusColor,
                                style: StrokeStyle(lineWidth: 13, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                            .animation(.easeOut(duration: 0.8), value: storageMonitor.stats.usedFraction)

                        VStack(spacing: 1) {
                            Text("\(Int((storageMonitor.stats.usedFraction * 100).rounded())) %")
                                .font(.system(size: 24, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundColor(StudioColors.inkPrimary)
                            Text("belegt")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(StudioColors.inkSecondary)
                        }
                    }
                    .frame(width: 114, height: 114)

                    // Right Metrics Stack
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(storageMonitor.stats.statusColor)
                                .frame(width: 8, height: 8)
                            Text(storageMonitor.stats.statusLabel)
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .foregroundColor(storageMonitor.stats.statusColor)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(storageMonitor.stats.statusColor.opacity(0.12)))

                        VStack(alignment: .leading, spacing: 4) {
                            storageStatRow(label: "Frei", value: CleanerFormat.bytes(storageMonitor.stats.availableBytes), bold: true)
                            storageStatRow(label: "Belegt", value: CleanerFormat.bytes(storageMonitor.stats.usedBytes), bold: false)
                            storageStatRow(label: "Gesamt", value: CleanerFormat.bytes(storageMonitor.stats.totalBytes), bold: false)
                        }
                    }
                    Spacer(minLength: 0)
                }

                Divider()
                    .background(StudioColors.hairline)

                // Live Scan Progress OR Ready CTA
                if scanner.isScanning {
                    VStack(spacing: 10) {
                        HStack {
                            Text(scanner.scanPhaseLabel)
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .foregroundColor(StudioColors.inkPrimary)
                                .lineLimit(1)
                            Spacer()
                            Text("\(Int((scanner.scanProgress * 100).rounded())) %")
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundColor(StudioColors.emerald)
                        }

                        ProgressView(value: scanner.scanProgress)
                            .tint(StudioColors.emerald)

                        HStack {
                            Spacer()
                            Button("Abbrechen") {
                                scanner.cancelScan()
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(StudioColors.inkSecondary)
                        }
                    }
                } else {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(scanner.hasCompletedScan ? "Aufräumpotenzial" : "Bereit für Analyse")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(StudioColors.inkSecondary)
                            Text(scanner.hasCompletedScan
                                 ? CleanerFormat.bytes(scanner.totalReclaimableBytes)
                                 : "Tippe zum Scannen")
                                .font(.system(size: 20, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundColor(scanner.hasCompletedScan && scanner.totalReclaimableBytes > 0 ? StudioColors.emerald : StudioColors.inkPrimary)
                        }

                        Spacer()

                        Button {
                            CleanerHaptics.medium()
                            scanner.startScan(settings: settings)
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: scanner.hasCompletedScan ? "arrow.clockwise" : "sparkles")
                                Text(scanner.hasCompletedScan ? "Neu scannen" : "Jetzt scannen")
                            }
                        }
                        .buttonStyle(StudioPrimaryButtonStyle(tint: StudioColors.emerald))
                    }
                }
            }
        }
    }

    private func storageStatRow(label: String, value: String, bold: Bool) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(StudioColors.inkSecondary)
            Spacer()
            Text(value)
                .font(.system(size: bold ? 14.5 : 13, weight: bold ? .bold : .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(bold ? StudioColors.inkPrimary : StudioColors.inkSecondary)
        }
    }

    // MARK: - Recently Deleted Reminder Banner

    private var recentlyDeletedReminderCard: some View {
        StudioCard(padding: 15, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    CategoryIconBadge(systemName: "trash.circle.fill", tint: StudioColors.ochre, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Papierkorb noch leeren!")
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .foregroundColor(StudioColors.inkPrimary)
                        Text("\(storageMonitor.pendingRecentlyDeletedCount) Dateien (\(CleanerFormat.bytes(storageMonitor.pendingRecentlyDeletedBytes))) liegen in „Zuletzt gelöscht“.")
                            .font(.system(size: 12.5))
                            .foregroundColor(StudioColors.inkSecondary)
                    }
                }

                Text("Apple schützt den Papierkorb vor Apps. Öffne kurz Fotos → Alben → Zuletzt gelöscht → Alle löschen, um den Platz sofort freizugeben.")
                    .font(.system(size: 12))
                    .foregroundColor(StudioColors.inkSecondary)

                HStack(spacing: 10) {
                    Button {
                        if let url = URL(string: "photos-redirect://") {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label("Fotos öffnen", systemImage: "arrow.up.forward.app")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundColor(.white)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(StudioColors.ochre))
                    }

                    Button {
                        CleanerHaptics.success()
                        withAnimation {
                            storageMonitor.markRecentlyDeletedEmptied()
                        }
                    } label: {
                        Label("Habe ich geleert", systemImage: "checkmark")
                    }
                    .buttonStyle(StudioSecondaryButtonStyle())
                }
            }
        }
    }

    // MARK: - Permission Cards

    private var permissionPromptCard: some View {
        StudioCard(padding: 16, cornerRadius: 20) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    CategoryIconBadge(systemName: "photo.on.rectangle.angled", tint: StudioColors.emerald, size: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Foto-Zugriff aktivieren")
                            .font(.system(size: 15.5, weight: .bold, design: .rounded))
                            .foregroundColor(StudioColors.inkPrimary)
                        Text("Erforderlich für Sperrbildschirme, Duplikate & Videos")
                            .font(.system(size: 12.5))
                            .foregroundColor(StudioColors.inkSecondary)
                    }
                }

                Button {
                    if scanner.authorizationStatus == .denied || scanner.authorizationStatus == .restricted {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } else {
                        scanner.startScan(settings: settings)
                    }
                } label: {
                    Text(scanner.authorizationStatus == .denied ? "In iPhone-Einstellungen erlauben" : "Zugriff erlauben & scannen")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(StudioPrimaryButtonStyle(tint: StudioColors.emerald))
            }
        }
    }

    private var limitedAccessBanner: some View {
        StudioCard(padding: 13, cornerRadius: 16) {
            HStack(spacing: 10) {
                Image(systemName: "info.circle.fill")
                    .foregroundColor(StudioColors.sky)
                Text("Nur eingeschränkter Foto-Zugriff aktiv. Für den kompletten Scan erlaube „Vollen Zugriff“ in den Einstellungen.")
                    .font(.system(size: 12))
                    .foregroundColor(StudioColors.inkSecondary)
                Spacer(minLength: 4)
                Button("Öffnen") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .font(.system(size: 12.5, weight: .bold))
                .foregroundColor(StudioColors.sky)
            }
        }
    }

    // MARK: - Lifetime Savings Ribbon

    private var lifetimeSavingsCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "leaf.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(StudioColors.emerald)
            Text("Schon **\(CleanerFormat.bytes(storageMonitor.totalFreedBytesLifetime))** mit Quizz Cleaner freigeräumt")
                .font(.system(size: 13.5, design: .rounded))
                .foregroundColor(StudioColors.inkPrimary)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(StudioColors.emerald.opacity(0.11))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(StudioColors.emerald.opacity(0.24), lineWidth: 1)
        )
    }

    // MARK: - Category Bento Card

    private func categoryBentoCard(_ category: CleanCategory) -> some View {
        let count = scanner.count(for: category)
        let bytes = scanner.bytes(for: category)

        return Button {
            CleanerHaptics.light()
            onOpenCategory(category)
        } label: {
            StudioCard(padding: 14, cornerRadius: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        CategoryIconBadge(systemName: category.icon, tint: category.accent, size: 38)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(StudioColors.inkTertiary)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(category.title)
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .foregroundColor(StudioColors.inkPrimary)
                            .lineLimit(1)

                        if scanner.hasCompletedScan {
                            Text(count == 0 ? "Alles sauber" : "\(count) • \(CleanerFormat.bytes(bytes))")
                                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundColor(count == 0 ? StudioColors.emerald : category.accent)
                                .lineLimit(1)
                        } else {
                            Text(category.subtitle)
                                .font(.system(size: 11.5))
                                .foregroundColor(StudioColors.inkSecondary)
                                .lineLimit(2)
                        }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 102, alignment: .topLeading)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - KI-Studio Quick Shortcut Card

    private var aiStudioShortcutCard: some View {
        Button {
            CleanerHaptics.light()
            onOpenAIStudio()
        } label: {
            StudioCard(padding: 15, cornerRadius: 20) {
                HStack(spacing: 13) {
                    CategoryIconBadge(systemName: "wand.and.stars", tint: StudioColors.indigo, size: 44)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("KI-Meinung & Foto-Studio")
                                .font(.system(size: 15.5, weight: .bold, design: .rounded))
                                .foregroundColor(StudioColors.inkPrimary)
                            Text("NEU")
                                .font(.system(size: 9.5, weight: .heavy, design: .rounded))
                                .foregroundColor(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(StudioColors.indigo))
                        }
                        Text("Bestes aus 5 Bildern küren, Gesichter verwirbeln/blurren, eigene Filter & Objekte smart entfernen")
                            .font(.system(size: 12.5))
                            .foregroundColor(StudioColors.inkSecondary)
                            .lineLimit(2)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(StudioColors.inkTertiary)
                }
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - System Guide Shortcut Card

    private var systemGuideShortcutCard: some View {
        Button {
            CleanerHaptics.light()
            onOpenSystemTab()
        } label: {
            StudioCard(padding: 15, cornerRadius: 20) {
                HStack(spacing: 13) {
                    CategoryIconBadge(systemName: "checklist.checked", tint: StudioColors.teal, size: 42)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Papierkorb, Apps & Kontakte")
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .foregroundColor(StudioColors.inkPrimary)
                        Text("Ungenutzte Apps auslagern, WhatsApp-Speicher & doppelte Kontakte bereinigen")
                            .font(.system(size: 12.5))
                            .foregroundColor(StudioColors.inkSecondary)
                            .lineLimit(2)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(StudioColors.inkTertiary)
                }
            }
        }
        .buttonStyle(.plain)
    }
}
