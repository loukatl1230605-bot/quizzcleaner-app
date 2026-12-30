import SwiftUI

enum SwipeDeckSource: Hashable {
    case allPhotos
    case tempPhotos
    case lockscreens
    case screenshots
    case blurryDark
    case month(String)

    var title: String {
        switch self {
        case .allPhotos: return "Alle Fotos"
        case .tempPhotos: return "Temp-Fotos (KI)"
        case .lockscreens: return "Sperrbildschirme"
        case .screenshots: return "Screenshots"
        case .blurryDark: return "Unscharf & Dunkel"
        case .month(let label): return label
        }
    }
}

private struct SwipeDecision {
    let itemID: String
    let markedForTrash: Bool
}

struct SwipeCleanView: View {
    @ObservedObject var scanner: MediaScannerService
    @ObservedObject var storageMonitor: StorageMonitorService
    @ObservedObject var settings: CleanerSettings
    let onToast: (String, String, Color) -> Void

    @State private var deckSource: SwipeDeckSource = .allPhotos
    @State private var reviewedIDs: Set<String> = []
    @State private var trashTrayIDs: [String] = []
    @State private var history: [SwipeDecision] = []

    @State private var dragOffset: CGSize = .zero
    @State private var showReviewTraySheet: Bool = false
    @State private var isDeletingTray: Bool = false

    private var availableMonths: [String] {
        var seen = Set<String>()
        var months: [String] = []
        for item in scanner.allPhotoItems {
            let label = CleanerFormat.monthYear(item.creationDate)
            if seen.insert(label).inserted {
                months.append(label)
            }
        }
        return Array(months.prefix(18))
    }

    private var activeDeck: [MediaItem] {
        let base: [MediaItem]
        switch deckSource {
        case .allPhotos:
            base = scanner.allPhotoItems
        case .tempPhotos:
            base = scanner.tempPhotoItems
        case .lockscreens:
            base = scanner.lockscreenItems
        case .screenshots:
            base = scanner.screenshotItems
        case .blurryDark:
            base = scanner.blurryDarkItems
        case .month(let label):
            base = scanner.allPhotoItems.filter { CleanerFormat.monthYear($0.creationDate) == label }
        }
        return base.filter { !reviewedIDs.contains($0.id) }
    }

    private var trashTrayItems: [MediaItem] {
        trashTrayIDs.compactMap { scanner.item(for: $0) }
    }

    private var trashTrayBytes: Int64 {
        trashTrayItems.reduce(Int64(0)) { $0 + $1.fileSize }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                StudioColors.canvas.ignoresSafeArea()

                VStack(spacing: 14) {
                    // Deck Picker Row
                    deckHeaderBar

                    if !scanner.hasCompletedScan && !scanner.isScanning {
                        Spacer()
                        CleanEmptyStateCard(
                            icon: "rectangle.stack.fill",
                            title: "Swipe-Modus bereit",
                            subtitle: "Scanne zuerst deine Mediathek, um Fotos blitzschnell per Wischgeste auszusortieren.",
                            tint: StudioColors.emerald,
                            actionTitle: "Jetzt scannen"
                        ) {
                            scanner.startScan(settings: settings)
                        }
                        .padding(.horizontal, 16)
                        Spacer()
                    } else if activeDeck.isEmpty {
                        Spacer()
                        CleanEmptyStateCard(
                            icon: "checkmark.seal.fill",
                            title: "Stapel komplett durchgesehen!",
                            subtitle: trashTrayItems.isEmpty
                                ? "Du hast alle Fotos in „\(deckSource.title)“ durchgearbeitet."
                                : "Prüfe jetzt deine \(trashTrayItems.count) vorgemerkten Fotos im Papierkorb unten.",
                            tint: StudioColors.emerald,
                            actionTitle: reviewedIDs.isEmpty ? nil : "Stapel neu starten"
                        ) {
                            reviewedIDs.removeAll()
                            history.removeAll()
                        }
                        .padding(.horizontal, 16)
                        Spacer()
                    } else {
                        // Swipe Card Stack
                        cardStackStage
                            .padding(.horizontal, 16)

                        // Tactile Controls Row (Trash / Undo / Keep)
                        swipeControlsRow
                    }

                    // Bottom Staged Trash Review Tray
                    if !trashTrayItems.isEmpty {
                        trashTrayBanner
                            .padding(.horizontal, 16)
                            .padding(.bottom, 8)
                    } else {
                        Spacer(minLength: 6)
                    }
                }
                .padding(.top, 8)
            }
            .navigationTitle("Swipe-Aufräumen")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showReviewTraySheet) {
                reviewTraySheet
            }
        }
    }

    // MARK: - Deck Selector Header

    private var deckHeaderBar: some View {
        HStack(spacing: 10) {
            Menu {
                Section("Kategorien") {
                    Button("Alle Fotos (\(scanner.allPhotoItems.count))") { deckSource = .allPhotos }
                    Button("Temp-Fotos KI (\(scanner.tempPhotoItems.count))") { deckSource = .tempPhotos }
                    Button("Sperrbildschirme (\(scanner.lockscreenItems.count))") { deckSource = .lockscreens }
                    Button("Screenshots (\(scanner.screenshotItems.count))") { deckSource = .screenshots }
                    Button("Unscharf & Dunkel (\(scanner.blurryDarkItems.count))") { deckSource = .blurryDark }
                }
                if !availableMonths.isEmpty {
                    Section("Nach Monat") {
                        ForEach(availableMonths, id: \.self) { m in
                            Button(m) { deckSource = .month(m) }
                        }
                    }
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "line.3.horizontal.decrease.circle.fill")
                        .foregroundColor(StudioColors.emerald)
                    Text(deckSource.title)
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundColor(StudioColors.inkPrimary)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(StudioColors.inkSecondary)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .background(
                    Capsule().fill(StudioColors.surface)
                )
                .overlay(
                    Capsule().strokeBorder(StudioColors.hairline, lineWidth: 1)
                )
            }

            Spacer()

            Text("\(activeDeck.count) übrig")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundColor(StudioColors.inkSecondary)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(Capsule().fill(StudioColors.surfaceMuted))
        }
        .padding(.horizontal, 16)
    }

    // MARK: - Interactive Card Stack

    private var cardStackStage: some View {
        ZStack {
            // Next card peeking behind
            if activeDeck.count > 1 {
                let nextItem = activeDeck[1]
                swipeCardBody(for: nextItem, isTopCard: false)
                    .scaleEffect(0.94)
                    .offset(y: 14)
                    .opacity(0.68)
                    .allowsHitTesting(false)
            }

            // Active top card
            if let current = activeDeck.first {
                swipeCardBody(for: current, isTopCard: true)
                    .offset(x: dragOffset.width, y: dragOffset.height * 0.25)
                    .rotationEffect(.degrees(Double(dragOffset.width / 22.0)))
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                dragOffset = value.translation
                            }
                            .onEnded { value in
                                if value.translation.width < -105 {
                                    commitSwipe(item: current, delete: true)
                                } else if value.translation.width > 105 {
                                    commitSwipe(item: current, delete: false)
                                } else {
                                    withAnimation(.spring(response: 0.32, dampingFraction: 0.72)) {
                                        dragOffset = .zero
                                    }
                                }
                            }
                    )
            }
        }
        .frame(maxWidth: .infinity, minHeight: 330, maxHeight: .infinity)
    }

    private func swipeCardBody(for item: MediaItem, isTopCard: Bool) -> some View {
        let deleteIntensity = isTopCard ? min(1.0, max(0.0, Double(-dragOffset.width) / 110.0)) : 0
        let keepIntensity = isTopCard ? min(1.0, max(0.0, Double(dragOffset.width) / 110.0)) : 0

        return GeometryReader { geo in
            ZStack {
                AssetThumbnailView(
                    asset: item.asset,
                    targetSize: CGSize(width: 720, height: 960),
                    contentMode: .fill
                )
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()

                // Bottom readable gradient for metadata
                VStack {
                    Spacer()
                    LinearGradient(
                        colors: [.clear, Color.black.opacity(0.75)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 110)
                }

                // Swipe Stamps
                VStack {
                    HStack {
                        if keepIntensity > 0.08 {
                            stampPill(text: "BEHALTEN", icon: "checkmark", color: StudioColors.emerald)
                                .opacity(keepIntensity)
                        }
                        Spacer()
                        if deleteIntensity > 0.08 {
                            stampPill(text: "LÖSCHEN", icon: "trash.fill", color: StudioColors.rose)
                                .opacity(deleteIntensity)
                        }
                    }
                    .padding(18)
                    Spacer()
                }

                // Bottom Card Metadata
                VStack {
                    Spacer()
                    HStack(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(CleanerFormat.shortDate(item.creationDate))
                                    .font(.system(size: 16, weight: .bold, design: .rounded))
                                    .foregroundColor(.white)
                                if item.isFavorite {
                                    Image(systemName: "heart.fill")
                                        .font(.system(size: 13))
                                        .foregroundColor(StudioColors.rose)
                                }
                            }
                            HStack(spacing: 8) {
                                Text(CleanerFormat.bytes(item.fileSize))
                                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundColor(.white.opacity(0.88))
                                if let badge = item.badgeText {
                                    Text("• \(badge)")
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundColor(.white.opacity(0.88))
                                }
                            }
                        }
                        Spacer()
                    }
                    .padding(18)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(
                        deleteIntensity > 0.2 ? StudioColors.rose.opacity(0.85) :
                        (keepIntensity > 0.2 ? StudioColors.emerald.opacity(0.85) : Color.white.opacity(0.18)),
                        lineWidth: 2.5
                    )
            )
            .shadow(color: Color.black.opacity(0.18), radius: 18, x: 0, y: 10)
        }
    }

    private func stampPill(text: String, icon: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .bold))
            Text(text)
                .font(.system(size: 14, weight: .heavy, design: .rounded))
        }
        .foregroundColor(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Capsule().fill(color))
        .shadow(color: color.opacity(0.45), radius: 8, y: 3)
    }

    // MARK: - Tap Controls

    private var swipeControlsRow: some View {
        HStack(spacing: 24) {
            Button {
                if let current = activeDeck.first {
                    commitSwipe(item: current, delete: true)
                }
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "trash.fill")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(StudioColors.rose)
                        .frame(width: 60, height: 60)
                        .background(Circle().fill(StudioColors.surface))
                        .overlay(Circle().strokeBorder(StudioColors.rose.opacity(0.32), lineWidth: 1.5))
                        .shadow(color: StudioColors.cardShadow, radius: 10, y: 4)
                    Text("Löschen")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundColor(StudioColors.inkSecondary)
                }
            }
            .buttonStyle(.plain)

            Button {
                undoLastSwipe()
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(history.isEmpty ? StudioColors.inkTertiary : StudioColors.inkPrimary)
                        .frame(width: 46, height: 46)
                        .background(Circle().fill(StudioColors.surface))
                        .overlay(Circle().strokeBorder(StudioColors.hairline, lineWidth: 1))
                    Text("Zurück")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundColor(StudioColors.inkTertiary)
                }
            }
            .buttonStyle(.plain)
            .disabled(history.isEmpty)

            Button {
                if let current = activeDeck.first {
                    commitSwipe(item: current, delete: false)
                }
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(StudioColors.emerald)
                        .frame(width: 60, height: 60)
                        .background(Circle().fill(StudioColors.surface))
                        .overlay(Circle().strokeBorder(StudioColors.emerald.opacity(0.36), lineWidth: 1.5))
                        .shadow(color: StudioColors.cardShadow, radius: 10, y: 4)
                    Text("Behalten")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundColor(StudioColors.inkSecondary)
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 4)
    }

    // MARK: - Trash Review Tray Banner & Sheet

    private var trashTrayBanner: some View {
        Button {
            CleanerHaptics.light()
            showReviewTraySheet = true
        } label: {
            HStack(spacing: 12) {
                CategoryIconBadge(systemName: "trash.fill", tint: StudioColors.rose, size: 36)

                VStack(alignment: .leading, spacing: 2) {
                    Text("\(trashTrayItems.count) zum Löschen vorgemerkt")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundColor(StudioColors.inkPrimary)
                    Text("\(CleanerFormat.bytes(trashTrayBytes)) • Tippen zum Prüfen & Löschen")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundColor(StudioColors.rose)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(StudioColors.inkTertiary)
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(StudioColors.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(StudioColors.rose.opacity(0.28), lineWidth: 1.2)
            )
        }
        .buttonStyle(.plain)
    }

    private var reviewTraySheet: some View {
        NavigationStack {
            ZStack {
                StudioColors.canvas.ignoresSafeArea()

                VStack(spacing: 0) {
                    if trashTrayItems.isEmpty {
                        Spacer()
                        Text("Keine Fotos im Löschkorb.")
                            .foregroundColor(StudioColors.inkSecondary)
                        Spacer()
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("Tippe auf ein Foto, um es doch zu behalten.")
                                    .font(.system(size: 13))
                                    .foregroundColor(StudioColors.inkSecondary)
                                    .padding(.horizontal, 16)

                                LazyVGrid(columns: [
                                    GridItem(.flexible(), spacing: 8),
                                    GridItem(.flexible(), spacing: 8),
                                    GridItem(.flexible(), spacing: 8)
                                ], spacing: 8) {
                                    ForEach(trashTrayItems) { item in
                                        ZStack(alignment: .topTrailing) {
                                            AssetThumbnailView(asset: item.asset, targetSize: CGSize(width: 220, height: 220))
                                                .aspectRatio(1, contentMode: .fill)
                                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                                            Image(systemName: "xmark.circle.fill")
                                                .font(.system(size: 18))
                                                .foregroundColor(.white)
                                                .shadow(radius: 3)
                                                .padding(5)
                                        }
                                        .onTapGesture {
                                            CleanerHaptics.selection()
                                            trashTrayIDs.removeAll { $0 == item.id }
                                            reviewedIDs.remove(item.id)
                                        }
                                    }
                                }
                                .padding(.horizontal, 16)
                            }
                            .padding(.vertical, 12)
                        }

                        VStack(spacing: 10) {
                            Button {
                                Task {
                                    isDeletingTray = true
                                    let ids = Set(trashTrayIDs)
                                    let result = await scanner.deleteItems(ids: ids, storageMonitor: storageMonitor)
                                    isDeletingTray = false
                                    if result.deletedCount > 0 {
                                        trashTrayIDs.removeAll()
                                        showReviewTraySheet = false
                                        onToast(
                                            "trash.fill",
                                            "\(result.deletedCount) Fotos gelöscht • \(CleanerFormat.bytes(result.freedBytes)) freigegeben",
                                            StudioColors.emerald
                                        )
                                    } else if let err = result.errorMessage {
                                        onToast("exclamationmark.triangle.fill", err, StudioColors.rose)
                                    }
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    if isDeletingTray { ProgressView().tint(.white) }
                                    Text("Alle \(trashTrayItems.count) löschen (\(CleanerFormat.bytes(trashTrayBytes)))")
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(StudioPrimaryButtonStyle(tint: StudioColors.rose))
                            .disabled(isDeletingTray)
                        }
                        .padding(16)
                        .background(StudioColors.surface)
                    }
                }
            }
            .navigationTitle("Löschkorb prüfen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Fertig") { showReviewTraySheet = false }
                }
            }
        }
    }

    // MARK: - Swipe Mechanics

    private func commitSwipe(item: MediaItem, delete: Bool) {
        CleanerHaptics.light()
        withAnimation(.easeOut(duration: 0.20)) {
            dragOffset = CGSize(width: delete ? -420 : 420, height: 24)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            reviewedIDs.insert(item.id)
            if delete {
                trashTrayIDs.append(item.id)
            }
            history.append(SwipeDecision(itemID: item.id, markedForTrash: delete))
            dragOffset = .zero
        }
    }

    private func undoLastSwipe() {
        guard let last = history.popLast() else { return }
        CleanerHaptics.selection()
        reviewedIDs.remove(last.itemID)
        if last.markedForTrash {
            trashTrayIDs.removeAll { $0 == last.itemID }
        }
    }
}
