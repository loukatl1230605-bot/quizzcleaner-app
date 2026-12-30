import SwiftUI

struct MediaHubView: View {
    @ObservedObject var scanner: MediaScannerService
    @ObservedObject var storageMonitor: StorageMonitorService
    @ObservedObject var settings: CleanerSettings
    @Binding var selectedCategory: CleanCategory
    let onToast: (String, String, Color) -> Void

    @State private var selectedIDs: Set<String> = []
    @State private var inspectedItem: MediaItem? = nil
    @State private var isDeleting: Bool = false
    @State private var convertingLiveID: String? = nil
    @State private var selectedTempKind: TempPhotoKind = .all

    private let gridColumns = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8)
    ]

    private var selectedTotalBytes: Int64 {
        selectedIDs.reduce(Int64(0)) { sum, id in
            sum + (scanner.item(for: id)?.fileSize ?? 0)
        }
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                StudioColors.canvas.ignoresSafeArea()

                VStack(spacing: 0) {
                    // Horizontal Category Switcher Bar
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(CleanCategory.allCases) { category in
                                    let active = selectedCategory == category
                                    let count = scanner.count(for: category)
                                    Button {
                                        CleanerHaptics.selection()
                                        withAnimation(.easeInOut(duration: 0.2)) {
                                            selectedCategory = category
                                        }
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: category.icon)
                                                .font(.system(size: 12.5, weight: .semibold))
                                            Text(category.shortTitle)
                                                .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                                            if count > 0 {
                                                Text("\(count)")
                                                    .font(.system(size: 11, weight: .bold, design: .rounded))
                                                    .monospacedDigit()
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(
                                                        Capsule().fill(active ? Color.white.opacity(0.24) : category.accent.opacity(0.14))
                                                    )
                                            }
                                        }
                                        .foregroundColor(active ? .white : StudioColors.inkPrimary)
                                        .padding(.horizontal, 13)
                                        .padding(.vertical, 9)
                                        .background(
                                            Capsule().fill(active ? category.accent : StudioColors.surface)
                                        )
                                        .overlay(
                                            Capsule().strokeBorder(active ? Color.clear : StudioColors.hairline, lineWidth: 1)
                                        )
                                    }
                                    .id(category)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                        }
                        .onChange(of: selectedCategory) { newCat in
                            withAnimation {
                                proxy.scrollTo(newCat, anchor: .center)
                            }
                        }
                    }

                    // Active Category Content
                    ScrollView {
                        VStack(spacing: 14) {
                            if !scanner.hasCompletedScan && !scanner.isScanning {
                                CleanEmptyStateCard(
                                    icon: "sparkles.rectangle.stack",
                                    title: "Noch nicht gescannt",
                                    subtitle: "Starte einen schnellen lokalen Scan, damit Quizz Cleaner Sperrbildschirme, Duplikate und große Videos sortiert.",
                                    tint: StudioColors.emerald,
                                    actionTitle: "Mediathek jetzt scannen"
                                ) {
                                    scanner.startScan(settings: settings)
                                }
                                .padding(.horizontal, 16)
                                .padding(.top, 12)
                            } else {
                                categoryBody(for: selectedCategory)
                            }
                        }
                        .padding(.top, 4)
                        .padding(.bottom, selectedIDs.isEmpty ? 30 : 108)
                    }
                }

                // Floating Safe Deletion Action Bar
                if !selectedIDs.isEmpty {
                    floatingDeleteBar
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                }
            }
            .navigationTitle("Medien aufräumen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if !selectedIDs.isEmpty {
                        Button("Leeren") {
                            CleanerHaptics.light()
                            selectedIDs.removeAll()
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(StudioColors.inkSecondary)
                    }
                }
            }
            .sheet(item: $inspectedItem) { item in
                MediaDetailSheet(
                    item: item,
                    isSelectedForDeletion: selectedIDs.contains(item.id),
                    onToggleSelect: {
                        toggleSelection(item.id)
                    }
                )
            }
        }
    }

    // MARK: - Category Routing

    @ViewBuilder
    private func categoryBody(for category: CleanCategory) -> some View {
        switch category {
        case .tempPhotos:
            tempPhotosSection
        case .lockscreen:
            lockscreenSection
        case .largeVideos:
            VideoStudioView(
                scanner: scanner,
                storageMonitor: storageMonitor,
                settings: settings,
                selectedIDs: $selectedIDs,
                onInspect: { inspectedItem = $0 },
                onToast: onToast
            )
        case .exactDuplicates:
            groupedSection(
                groups: scanner.exactDuplicateGroups,
                category: .exactDuplicates,
                bestBadgeText: "Original",
                emptyTitle: "Keine exakten Duplikate",
                emptySubtitle: "In deiner Mediathek wurden keine identischen Foto- oder Video-Kopien gefunden."
            )
        case .similarPhotos:
            groupedSection(
                groups: scanner.similarPhotoGroups,
                category: .similarPhotos,
                bestBadgeText: "Bestes",
                emptyTitle: "Keine ähnlichen Fotoserien",
                emptySubtitle: "Alle deine Aufnahmen sind einzigartig — keine doppelten Serienbilder gefunden."
            )
        case .screenshots:
            flatGridSection(
                items: scanner.screenshotItems,
                category: .screenshots,
                infoBanner: "Alle regulären Screenshots (ohne Sperrbildschirme). Tippe auf die Lupe für Vollbild.",
                extraActionTitle: "Älter als 30 Tage",
                extraAction: {
                    let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
                    let oldIDs = scanner.screenshotItems.filter {
                        (!settings.protectFavorites || !$0.isFavorite) && ($0.creationDate ?? Date()) < cutoff
                    }.map(\.id)
                    selectedIDs.formUnion(oldIDs)
                    CleanerHaptics.medium()
                    onToast("checkmark.circle.fill", "\(oldIDs.count) alte Screenshots ausgewählt", StudioColors.plum)
                },
                emptyTitle: "Keine Screenshots gefunden",
                emptySubtitle: "Dein Screenshot-Ordner ist komplett aufgeräumt."
            )
        case .blurryDark:
            blurryDarkProSection
        case .liveAndRaw:
            liveAndRawSection
        }
    }

    // MARK: - 0. Smart AI Temp-Photos Section (Tickets, TV, Homescreens, Lockscreens, Receipts)

    private var filteredTempPhotos: [MediaItem] {
        if selectedTempKind == .all {
            return scanner.tempPhotoItems
        }
        return scanner.tempPhotoItems.filter { $0.tempPhotoKind == selectedTempKind }
    }

    private var tempPhotosSection: some View {
        VStack(spacing: 14) {
            StudioCard(padding: 14, cornerRadius: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        CategoryIconBadge(systemName: "wand.and.stars", tint: StudioColors.teal, size: 38)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("KI Temp-Fotos Erkennung")
                                .font(.system(size: 15, weight: .bold, design: .rounded))
                                .foregroundColor(StudioColors.inkPrimary)
                            let bytes = filteredTempPhotos.reduce(Int64(0)) { $0 + $1.fileSize }
                            Text("\(filteredTempPhotos.count) kurzlebige Fotos • \(CleanerFormat.bytes(bytes))")
                                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                .foregroundColor(StudioColors.teal)
                                .monospacedDigit()
                        }
                        Spacer()
                    }

                    Text("Durchsucht deine komplette Mediathek lokal per Neural Engine nach Zugtickets, QR-Codes, abfotografierten TVs/Monitoren, Homescreens, Sperrbildschirmen & Zetteln. Favoriten & echte Porträts bleiben geschützt.")
                        .font(.system(size: 12.5))
                        .foregroundColor(StudioColors.inkSecondary)

                    // Subcategory Filter Pills
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(TempPhotoKind.allCases) { kind in
                                let active = selectedTempKind == kind
                                let kCount = kind == .all
                                    ? scanner.tempPhotoItems.count
                                    : scanner.tempPhotoItems.filter { $0.tempPhotoKind == kind }.count
                                Button {
                                    CleanerHaptics.selection()
                                    selectedTempKind = kind
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: kind.icon)
                                            .font(.system(size: 11, weight: .semibold))
                                        Text("\(kind.rawValue)\(kCount > 0 ? " (\(kCount))" : "")")
                                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                                    }
                                    .foregroundColor(active ? .white : StudioColors.inkPrimary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Capsule().fill(active ? StudioColors.teal : StudioColors.surfaceMuted))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if !filteredTempPhotos.isEmpty {
                        HStack(spacing: 8) {
                            Button {
                                selectAll(in: filteredTempPhotos)
                            } label: {
                                Label("Alle wählen", systemImage: "checkmark.circle")
                            }
                            .buttonStyle(StudioSecondaryButtonStyle())

                            Button("Älter als 7 Tage") {
                                let cutoff = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
                                let oldIDs = filteredTempPhotos.filter {
                                    (!settings.protectFavorites || !$0.isFavorite) && ($0.creationDate ?? Date()) < cutoff
                                }.map(\.id)
                                selectedIDs.formUnion(oldIDs)
                                CleanerHaptics.medium()
                                onToast("checkmark.circle.fill", "\(oldIDs.count) Temp-Fotos (> 7 Tage) markiert", StudioColors.teal)
                            }
                            .buttonStyle(StudioSecondaryButtonStyle())
                        }
                    }
                }
            }
            .padding(.horizontal, 16)

            if filteredTempPhotos.isEmpty {
                CleanEmptyStateCard(
                    icon: "wand.and.stars",
                    title: selectedTempKind == .all ? "Keine Temp-Fotos gefunden" : "Keine Funde bei „\(selectedTempKind.rawValue)“",
                    subtitle: "Super sauber! Keine kurzlebigen Tickets, TV-Fotos, Zettel oder Homescreens in dieser Auswahl.",
                    tint: StudioColors.teal
                )
                .padding(.horizontal, 16)
            } else {
                LazyVGrid(columns: gridColumns, spacing: 8) {
                    ForEach(filteredTempPhotos) { item in
                        photoGridTile(item: item, accent: StudioColors.teal, showBadgeOverlay: true, tallAspect: item.tempPhotoKind == .lockscreen || item.tempPhotoKind == .homescreen)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: - Pro Blurry & Dark Pocket Section (Snapchat & Bokeh Filter Immune!)

    private var blurryDarkProSection: some View {
        VStack(spacing: 14) {
            StudioCard(padding: 14, cornerRadius: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Echte Unschärfe-Erkennung")
                                .font(.system(size: 15, weight: .bold, design: .rounded))
                                .foregroundColor(StudioColors.inkPrimary)
                            Text("\(scanner.blurryDarkItems.count) Funde • \(CleanerFormat.bytes(scanner.blurryDarkBytes))")
                                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                .foregroundColor(StudioColors.rose)
                                .monospacedDigit()
                        }
                        Spacer()
                    }

                    Text("Prüft 16 Bildbereiche, Kanten-Kontrast & Gesichts-Fokus separat — Snapchat-Beauty-Filter, Story-Texte & Porträt-Bokeh werden automatisch ignoriert.")
                        .font(.system(size: 12.5))
                        .foregroundColor(StudioColors.inkSecondary)

                    HStack(spacing: 8) {
                        Picker("Stufe", selection: $settings.blurSensitivity) {
                            ForEach(BlurSensitivity.allCases) { level in
                                Text(level.shortLabel).tag(level)
                            }
                        }
                        .pickerStyle(.segmented)

                        Button {
                            CleanerHaptics.medium()
                            scanner.startScan(settings: settings)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.white)
                                .padding(8)
                                .background(Circle().fill(StudioColors.rose))
                        }
                    }

                    if !scanner.blurryDarkItems.isEmpty {
                        Button {
                            selectAll(in: scanner.blurryDarkItems)
                        } label: {
                            Label("Alle auswählen", systemImage: "checkmark.circle")
                        }
                        .buttonStyle(StudioSecondaryButtonStyle())
                    }
                }
            }
            .padding(.horizontal, 16)

            if scanner.blurryDarkItems.isEmpty {
                CleanEmptyStateCard(
                    icon: "checkmark.seal.fill",
                    title: "Keine echt unscharfen Fotos",
                    subtitle: "Deine Bilder sind scharf — verwackelte Fehlaufnahmen oder schwarze Hosentaschen-Fotos wurden nicht gefunden.",
                    tint: StudioColors.rose
                )
                .padding(.horizontal, 16)
            } else {
                LazyVGrid(columns: gridColumns, spacing: 8) {
                    ForEach(scanner.blurryDarkItems) { item in
                        photoGridTile(item: item, accent: StudioColors.rose, showBadgeOverlay: true, tallAspect: false)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: - 1. Dedicated Lockscreen Photos Section

    private var lockscreenSection: some View {
        VStack(spacing: 14) {
            // Informative Detection Header
            StudioCard(padding: 14, cornerRadius: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        CategoryIconBadge(systemName: "lock.iphone", tint: StudioColors.indigo, size: 38)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Sperrbildschirm-Erkennung")
                                .font(.system(size: 15, weight: .bold, design: .rounded))
                                .foregroundColor(StudioColors.inkPrimary)
                            Text("\(scanner.lockscreenItems.count) erkannt • \(CleanerFormat.bytes(scanner.lockscreenBytes))")
                                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                .foregroundColor(StudioColors.indigo)
                                .monospacedDigit()
                        }
                        Spacer()
                    }

                    Text("Erkennt versehentliche Lockscreen-Screenshots automatisch anhand der großen Uhrzeit, des Datums und der Sperrbildschirm-Elemente.")
                        .font(.system(size: 12.5))
                        .foregroundColor(StudioColors.inkSecondary)

                    if !scanner.lockscreenItems.isEmpty {
                        HStack(spacing: 8) {
                            Button {
                                selectAll(in: scanner.lockscreenItems)
                            } label: {
                                Label("Alle auswählen", systemImage: "checkmark.circle")
                            }
                            .buttonStyle(StudioSecondaryButtonStyle())

                            Spacer()
                        }
                    }
                }
            }
            .padding(.horizontal, 16)

            if scanner.lockscreenItems.isEmpty {
                CleanEmptyStateCard(
                    icon: "lock.open.fill",
                    title: "Keine Sperrbildschirm-Fotos",
                    subtitle: "Super! Es wurden keine versehentlichen Sperrbildschirm-Screenshots gefunden.",
                    tint: StudioColors.indigo
                )
                .padding(.horizontal, 16)
            } else {
                LazyVGrid(columns: gridColumns, spacing: 8) {
                    ForEach(scanner.lockscreenItems) { item in
                        photoGridTile(item: item, accent: StudioColors.indigo, showBadgeOverlay: true, tallAspect: true)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: - 2. Grouped Duplicates & Similar Photos Section

    private func groupedSection(
        groups: [MediaGroup],
        category: CleanCategory,
        bestBadgeText: String,
        emptyTitle: String,
        emptySubtitle: String
    ) -> some View {
        VStack(spacing: 14) {
            if !groups.isEmpty {
                StudioCard(padding: 14, cornerRadius: 18) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(groups.count) Gruppen gefunden")
                                .font(.system(size: 15, weight: .bold, design: .rounded))
                                .foregroundColor(StudioColors.inkPrimary)
                            Text("Bis zu \(CleanerFormat.bytes(scanner.bytes(for: category))) einsparbar")
                                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                .foregroundColor(category.accent)
                        }
                        Spacer()
                        Button {
                            let allDups = groups.flatMap { group in
                                group.items.filter {
                                    $0.id != group.bestItemID && (!settings.protectFavorites || !$0.isFavorite)
                                }.map(\.id)
                            }
                            selectedIDs.formUnion(allDups)
                            CleanerHaptics.medium()
                            onToast("checkmark.circle.fill", "\(allDups.count) Kopien markiert (Originale bleiben)", category.accent)
                        } label: {
                            Text("Alle Kopien wählen")
                                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(category.accent))
                        }
                    }
                }
                .padding(.horizontal, 16)

                LazyVStack(spacing: 12) {
                    ForEach(groups) { group in
                        StudioCard(padding: 13, cornerRadius: 18) {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(group.title)
                                            .font(.system(size: 14.5, weight: .bold, design: .rounded))
                                            .foregroundColor(StudioColors.inkPrimary)
                                        Text(group.subtitle)
                                            .font(.system(size: 12))
                                            .foregroundColor(StudioColors.inkSecondary)
                                    }
                                    Spacer()
                                    Button("Kopien wählen") {
                                        let ids = group.items.filter {
                                            $0.id != group.bestItemID && (!settings.protectFavorites || !$0.isFavorite)
                                        }.map(\.id)
                                        selectedIDs.formUnion(ids)
                                        CleanerHaptics.selection()
                                    }
                                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                                    .foregroundColor(category.accent)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Capsule().fill(category.accent.opacity(0.12)))
                                }

                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 10) {
                                        ForEach(group.items) { item in
                                            let isBest = item.id == group.bestItemID
                                            let isSelected = selectedIDs.contains(item.id)

                                            ZStack(alignment: .topTrailing) {
                                                AssetThumbnailView(asset: item.asset, targetSize: CGSize(width: 240, height: 240))
                                                    .frame(width: 118, height: 148)
                                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                                    .overlay(
                                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                            .strokeBorder(
                                                                isSelected ? StudioColors.rose : (isBest ? StudioColors.emerald : Color.clear),
                                                                lineWidth: isSelected || isBest ? 2.5 : 0
                                                            )
                                                    )
                                                    .onTapGesture {
                                                        toggleSelection(item.id)
                                                    }

                                                SelectionCheckCircle(isSelected: isSelected, accent: StudioColors.rose)
                                                    .padding(6)
                                                    .onTapGesture {
                                                        toggleSelection(item.id)
                                                    }

                                                VStack {
                                                    HStack {
                                                        if isBest {
                                                            HStack(spacing: 3) {
                                                                Image(systemName: "crown.fill")
                                                                    .font(.system(size: 9))
                                                                Text(bestBadgeText)
                                                                    .font(.system(size: 10, weight: .bold, design: .rounded))
                                                            }
                                                            .foregroundColor(.white)
                                                            .padding(.horizontal, 7)
                                                            .padding(.vertical, 3)
                                                            .background(Capsule().fill(StudioColors.emerald))
                                                        }
                                                        Spacer()
                                                    }
                                                    Spacer()
                                                    HStack {
                                                        Text(CleanerFormat.bytes(item.fileSize))
                                                            .font(.system(size: 10, weight: .bold, design: .rounded))
                                                            .foregroundColor(.white)
                                                            .padding(.horizontal, 6)
                                                            .padding(.vertical, 3)
                                                            .background(Capsule().fill(Color.black.opacity(0.65)))
                                                        Spacer()
                                                        Button {
                                                            inspectedItem = item
                                                        } label: {
                                                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                                                .font(.system(size: 10, weight: .bold))
                                                                .foregroundColor(.white)
                                                                .padding(5)
                                                                .background(Circle().fill(Color.black.opacity(0.62)))
                                                        }
                                                    }
                                                }
                                                .padding(6)
                                            }
                                            .frame(width: 118, height: 148)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            } else {
                CleanEmptyStateCard(
                    icon: "checkmark.seal.fill",
                    title: emptyTitle,
                    subtitle: emptySubtitle,
                    tint: category.accent
                )
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: - 3. Flat Grid Section (Screenshots & Blurry/Dark)

    private func flatGridSection(
        items: [MediaItem],
        category: CleanCategory,
        infoBanner: String,
        extraActionTitle: String?,
        extraAction: (() -> Void)?,
        emptyTitle: String,
        emptySubtitle: String
    ) -> some View {
        VStack(spacing: 14) {
            if !items.isEmpty {
                StudioCard(padding: 14, cornerRadius: 18) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("\(items.count) Elemente • \(CleanerFormat.bytes(scanner.bytes(for: category)))")
                                .font(.system(size: 14.5, weight: .bold, design: .rounded))
                                .foregroundColor(StudioColors.inkPrimary)
                                .monospacedDigit()
                            Spacer()
                        }

                        Text(infoBanner)
                            .font(.system(size: 12.5))
                            .foregroundColor(StudioColors.inkSecondary)

                        HStack(spacing: 8) {
                            Button {
                                selectAll(in: items)
                            } label: {
                                Label("Alle wählen", systemImage: "checkmark.circle")
                            }
                            .buttonStyle(StudioSecondaryButtonStyle())

                            if let extraActionTitle, let extraAction {
                                Button(extraActionTitle, action: extraAction)
                                    .buttonStyle(StudioSecondaryButtonStyle())
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)

                LazyVGrid(columns: gridColumns, spacing: 8) {
                    ForEach(items) { item in
                        photoGridTile(item: item, accent: category.accent, showBadgeOverlay: false, tallAspect: false)
                    }
                }
                .padding(.horizontal, 16)
            } else {
                CleanEmptyStateCard(
                    icon: "checkmark.seal.fill",
                    title: emptyTitle,
                    subtitle: emptySubtitle,
                    tint: category.accent
                )
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: - 4. Live Photos & ProRAW Section

    private var liveAndRawSection: some View {
        VStack(spacing: 14) {
            StudioCard(padding: 14, cornerRadius: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Live Photos & RAW-Dateien")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundColor(StudioColors.inkPrimary)
                    Text("Live Photos speichern ein verstecktes 3-Sekunden-Video mit ab. Wandle sie in normale Fotos um und spare bis zu 60 % Speicher, ohne das Bild zu verlieren.")
                        .font(.system(size: 12.5))
                        .foregroundColor(StudioColors.inkSecondary)
                }
            }
            .padding(.horizontal, 16)

            if scanner.liveAndRawItems.isEmpty {
                CleanEmptyStateCard(
                    icon: "livephoto",
                    title: "Keine schweren Live/RAW-Fotos",
                    subtitle: "Deine Mediathek enthält keine Live Photos oder RAW-Dateien zum Umwandeln.",
                    tint: StudioColors.ochre
                )
                .padding(.horizontal, 16)
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(Array(scanner.liveAndRawItems.prefix(150))) { item in
                        let isSelected = selectedIDs.contains(item.id)
                        StudioCard(padding: 12, cornerRadius: 18) {
                            HStack(spacing: 12) {
                                Button {
                                    inspectedItem = item
                                } label: {
                                    AssetThumbnailView(asset: item.asset, targetSize: CGSize(width: 150, height: 150))
                                        .frame(width: 68, height: 68)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)

                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 6) {
                                        Text(CleanerFormat.bytes(item.fileSize))
                                            .font(.system(size: 16, weight: .bold, design: .rounded))
                                            .foregroundColor(StudioColors.inkPrimary)
                                            .monospacedDigit()

                                        Text(item.isRAW ? "ProRAW" : "Live Photo")
                                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                                            .foregroundColor(StudioColors.ochre)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(StudioColors.ochre.opacity(0.14)))
                                    }

                                    Text(CleanerFormat.shortDate(item.creationDate))
                                        .font(.system(size: 12))
                                        .foregroundColor(StudioColors.inkSecondary)

                                    if item.isLivePhoto {
                                        Button {
                                            Task {
                                                convertingLiveID = item.id
                                                let outcome = await scanner.convertLivePhotoToStill(item, storageMonitor: storageMonitor)
                                                convertingLiveID = nil
                                                if let err = outcome.errorMessage {
                                                    onToast("exclamationmark.triangle.fill", err, StudioColors.ochre)
                                                } else {
                                                    onToast("checkmark.circle.fill", "In normales Foto umgewandelt (\(CleanerFormat.bytes(outcome.savedBytes)) gespart)", StudioColors.emerald)
                                                }
                                            }
                                        } label: {
                                            HStack(spacing: 5) {
                                                if convertingLiveID == item.id {
                                                    ProgressView().scaleEffect(0.7)
                                                } else {
                                                    Image(systemName: "livephoto.slash")
                                                        .font(.system(size: 11, weight: .bold))
                                                }
                                                Text("In Standbild umwandeln")
                                                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                                            }
                                            .foregroundColor(StudioColors.emerald)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(Capsule().fill(StudioColors.emerald.opacity(0.12)))
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(convertingLiveID != nil)
                                    }
                                }

                                Spacer()

                                Button {
                                    toggleSelection(item.id)
                                } label: {
                                    SelectionCheckCircle(isSelected: isSelected, accent: StudioColors.rose)
                                        .padding(4)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: - Reusable Photo Grid Tile

    private func photoGridTile(item: MediaItem, accent: Color, showBadgeOverlay: Bool, tallAspect: Bool) -> some View {
        let isSelected = selectedIDs.contains(item.id)

        return GeometryReader { geo in
            ZStack {
                AssetThumbnailView(asset: item.asset, targetSize: CGSize(width: 240, height: 320))
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                    .onTapGesture {
                        toggleSelection(item.id)
                    }

                // Subtle bottom readability gradient
                VStack {
                    Spacer()
                    LinearGradient(
                        colors: [.clear, Color.black.opacity(0.68)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 50)
                }
                .allowsHitTesting(false)

                // Top Row: Favorite + Selection Circle
                VStack {
                    HStack {
                        if item.isFavorite {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 10))
                                .foregroundColor(.white)
                                .padding(5)
                                .background(Circle().fill(StudioColors.rose))
                        }
                        Spacer()
                        SelectionCheckCircle(isSelected: isSelected, accent: StudioColors.rose)
                            .onTapGesture {
                                toggleSelection(item.id)
                            }
                    }
                    Spacer()
                    // Bottom Row: Size/Badge + Preview Button
                    HStack(alignment: .bottom, spacing: 4) {
                        VStack(alignment: .leading, spacing: 2) {
                            if showBadgeOverlay, let badge = item.badgeText {
                                Text(badge)
                                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                            }
                            Text(CleanerFormat.bytes(item.fileSize))
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundColor(.white.opacity(0.92))
                        }
                        Spacer(minLength: 2)
                        Button {
                            inspectedItem = item
                        } label: {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.white)
                                .padding(5)
                                .background(Circle().fill(Color.black.opacity(0.55)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(6)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(isSelected ? StudioColors.rose : Color.clear, lineWidth: 2.5)
            )
        }
        .aspectRatio(tallAspect ? 0.62 : 0.85, contentMode: .fit)
    }

    // MARK: - Floating Deletion Bar

    private var floatingDeleteBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(selectedIDs.count) ausgewählt")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundColor(StudioColors.inkPrimary)
                Text("\(CleanerFormat.bytes(selectedTotalBytes)) freigeben")
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .foregroundColor(StudioColors.emerald)
                    .monospacedDigit()
            }

            Spacer()

            Button {
                Task {
                    isDeleting = true
                    let idsToDelete = selectedIDs
                    let result = await scanner.deleteItems(ids: idsToDelete, storageMonitor: storageMonitor)
                    isDeleting = false
                    if result.deletedCount > 0 {
                        selectedIDs.subtract(idsToDelete)
                        onToast(
                            "trash.fill",
                            "\(result.deletedCount) gelöscht • \(CleanerFormat.bytes(result.freedBytes)) (Tipp: 'Zuletzt gelöscht' leeren)",
                            StudioColors.emerald
                        )
                    } else if let err = result.errorMessage {
                        onToast("exclamationmark.triangle.fill", err, StudioColors.rose)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    if isDeleting {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "trash.fill")
                    }
                    Text("Löschen")
                }
            }
            .buttonStyle(StudioPrimaryButtonStyle(tint: StudioColors.rose))
            .disabled(isDeleting)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(StudioColors.surface)
                .shadow(color: Color.black.opacity(0.18), radius: 20, x: 0, y: 8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(StudioColors.hairline, lineWidth: 1)
        )
    }

    // MARK: - Selection Helpers

    private func toggleSelection(_ id: String) {
        CleanerHaptics.selection()
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
    }

    private func selectAll(in items: [MediaItem]) {
        let eligible = items.filter { !settings.protectFavorites || !$0.isFavorite }.map(\.id)
        let eligibleSet = Set(eligible)
        if eligibleSet.isSubset(of: selectedIDs) {
            selectedIDs.subtract(eligibleSet)
        } else {
            selectedIDs.formUnion(eligibleSet)
        }
        CleanerHaptics.medium()
    }
}
