import Foundation
import Photos
import SwiftUI

// MARK: - Appearance Preference

enum AppearancePreference: String, CaseIterable, Identifiable {
    case light = "light"
    case dark = "dark"
    case system = "system"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .light: return "Studio Hell"
        case .dark: return "Carbon Dunkel"
        case .system: return "System"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
    }
}

// MARK: - Clean Categories

enum CleanCategory: String, CaseIterable, Identifiable {
    case lockscreen
    case largeVideos
    case exactDuplicates
    case similarPhotos
    case screenshots
    case blurryDark
    case liveAndRaw

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lockscreen: return "Sperrbildschirme"
        case .largeVideos: return "Große Videos"
        case .exactDuplicates: return "Duplikate"
        case .similarPhotos: return "Ähnliche Fotos"
        case .screenshots: return "Screenshots"
        case .blurryDark: return "Unscharf & Dunkel"
        case .liveAndRaw: return "Live & RAW"
        }
    }

    var shortTitle: String {
        switch self {
        case .lockscreen: return "Sperrbild"
        case .largeVideos: return "Videos"
        case .exactDuplicates: return "Duplikate"
        case .similarPhotos: return "Ähnliche"
        case .screenshots: return "Screens"
        case .blurryDark: return "Unscharf"
        case .liveAndRaw: return "Live/RAW"
        }
    }

    var subtitle: String {
        switch self {
        case .lockscreen: return "Versehentliche Lockscreen-Fotos"
        case .largeVideos: return "Lange & riesige Clips + Kompressor"
        case .exactDuplicates: return "Identische Kopien sicher entfernen"
        case .similarPhotos: return "Serienbilder mit Best-Shot-Auswahl"
        case .screenshots: return "Alte Bildschirmfotos & Aufnahmen"
        case .blurryDark: return "Verwackelt & schwarze Hosentasche"
        case .liveAndRaw: return "Live Photos & schwere RAW-Dateien"
        }
    }

    var icon: String {
        switch self {
        case .lockscreen: return "lock.iphone"
        case .largeVideos: return "film.stack"
        case .exactDuplicates: return "square.on.square"
        case .similarPhotos: return "photo.stack"
        case .screenshots: return "camera.viewfinder"
        case .blurryDark: return "eye.slash"
        case .liveAndRaw: return "livephoto"
        }
    }

    var accent: Color {
        switch self {
        case .lockscreen: return StudioColors.indigo
        case .largeVideos: return StudioColors.coral
        case .exactDuplicates: return StudioColors.emerald
        case .similarPhotos: return StudioColors.sky
        case .screenshots: return StudioColors.plum
        case .blurryDark: return StudioColors.rose
        case .liveAndRaw: return StudioColors.ochre
        }
    }
}

// MARK: - Media Item Model

struct MediaItem: Identifiable, Hashable {
    let id: String
    let asset: PHAsset
    let fileSize: Int64
    let creationDate: Date?
    let duration: TimeInterval
    let pixelWidth: Int
    let pixelHeight: Int
    let isVideo: Bool
    let isFavorite: Bool
    let isScreenshot: Bool
    let isLivePhoto: Bool
    let isRAW: Bool
    let filename: String
    var badgeText: String?
    var lockscreenConfidence: Int = 0
    var lockscreenReasons: [String] = []
    var qualityScore: Double = 0.0

    var is4KVideo: Bool {
        isVideo && max(pixelWidth, pixelHeight) >= 3800
    }

    var resolutionLabel: String {
        if pixelWidth == 0 || pixelHeight == 0 { return "Unbekannt" }
        if is4KVideo { return "4K (\(pixelWidth)×\(pixelHeight))" }
        return "\(pixelWidth)×\(pixelHeight)"
    }

    static func == (lhs: MediaItem, rhs: MediaItem) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

// MARK: - Grouped Media (Exact Duplicates / Similar Series)

struct MediaGroup: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let bestItemID: String
    let items: [MediaItem]

    var totalBytes: Int64 {
        items.reduce(Int64(0)) { $0 + $1.fileSize }
    }

    var reclaimableBytes: Int64 {
        items.filter { $0.id != bestItemID }.reduce(Int64(0)) { $0 + $1.fileSize }
    }

    var duplicateItemIDs: [String] {
        items.filter { $0.id != bestItemID && !$0.isFavorite }.map(\.id)
    }
}

// MARK: - Video Filters & Compression

enum VideoFilterMode: String, CaseIterable, Identifiable {
    case all = "Alle"
    case overFiveMin = "≥ 5 Min"
    case overThreeMin = "≥ 3 Min"
    case over100MB = "≥ 100 MB"
    case fourK = "4K Videos"

    var id: String { rawValue }
}

enum VideoSortMode: String, CaseIterable, Identifiable {
    case largest = "Größte"
    case longest = "Längste"
    case oldest = "Älteste"
    case newest = "Neueste"

    var id: String { rawValue }
}

enum VideoCompressionPreset: String, CaseIterable, Identifiable {
    case balanced1080p
    case compact720p
    case maximum540p

    var id: String { rawValue }

    var title: String {
        switch self {
        case .balanced1080p: return "Ausgewogen (1080p)"
        case .compact720p: return "Stark sparen (720p)"
        case .maximum540p: return "Maximal sparen (Kompakt)"
        }
    }

    var detail: String {
        switch self {
        case .balanced1080p: return "Ideal für 4K-Videos • ca. 50–70 % kleiner"
        case .compact720p: return "Sehr gute Handy-Qualität • ca. 70–85 % kleiner"
        case .maximum540p: return "Für lange Clips & Memos • bis 90 % kleiner"
        }
    }
}

// MARK: - Storage Overview Stats

struct StorageStats {
    let totalBytes: Int64
    let availableBytes: Int64

    var usedBytes: Int64 {
        max(0, totalBytes - availableBytes)
    }

    var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(totalBytes)))
    }

    var freePercentage: Int {
        guard totalBytes > 0 else { return 0 }
        return max(0, min(100, Int((Double(availableBytes) / Double(totalBytes) * 100).rounded())))
    }

    var statusLabel: String {
        if usedFraction >= 0.90 { return "Speicher fast voll" }
        if usedFraction >= 0.78 { return "Aufräumen empfohlen" }
        return "Guter Zustand"
    }

    var statusColor: Color {
        if usedFraction >= 0.90 { return StudioColors.rose }
        if usedFraction >= 0.78 { return StudioColors.ochre }
        return StudioColors.emerald
    }

    static let empty = StorageStats(totalBytes: 0, availableBytes: 0)
}

// MARK: - Contacts Cleaner Models

struct ContactRecord: Identifiable, Hashable {
    let id: String
    let fullName: String
    let phones: [String]
    let emails: [String]

    var displaySubtitle: String {
        if let p = phones.first, !p.isEmpty { return p }
        if let e = emails.first, !e.isEmpty { return e }
        return "Keine Nummer oder E-Mail"
    }
}

struct ContactDuplicateGroup: Identifiable {
    let id: String
    let matchReason: String
    let contacts: [ContactRecord]
}

// MARK: - System Storage Checklist Guide

enum SystemChecklistLink {
    case settings
    case photos
}

struct SystemChecklistItem: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let estimatedSavings: String
    let icon: String
    let tint: Color
    let steps: [String]
    let linkType: SystemChecklistLink?
    let deepLinkLabel: String?
}

// MARK: - Persistent App Settings

@MainActor
final class CleanerSettings: ObservableObject {
    @Published var appearance: AppearancePreference {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: Keys.appearance) }
    }
    @Published var protectFavorites: Bool {
        didSet { UserDefaults.standard.set(protectFavorites, forKey: Keys.protectFavorites) }
    }
    @Published var thoroughLockscreenScan: Bool {
        didSet { UserDefaults.standard.set(thoroughLockscreenScan, forKey: Keys.thoroughLockscreen) }
    }
    @Published var minLargeVideoMB: Int {
        didSet { UserDefaults.standard.set(minLargeVideoMB, forKey: Keys.minLargeVideoMB) }
    }
    @Published var minLongVideoMinutes: Int {
        didSet { UserDefaults.standard.set(minLongVideoMinutes, forKey: Keys.minLongVideoMinutes) }
    }

    private enum Keys {
        static let appearance = "qc_appearance"
        static let protectFavorites = "qc_protect_favorites"
        static let thoroughLockscreen = "qc_thorough_lockscreen"
        static let minLargeVideoMB = "qc_min_video_mb"
        static let minLongVideoMinutes = "qc_min_video_min"
    }

    init() {
        let savedAppearance = UserDefaults.standard.string(forKey: Keys.appearance) ?? AppearancePreference.light.rawValue
        self.appearance = AppearancePreference(rawValue: savedAppearance) ?? .light

        if UserDefaults.standard.object(forKey: Keys.protectFavorites) == nil {
            self.protectFavorites = true
        } else {
            self.protectFavorites = UserDefaults.standard.bool(forKey: Keys.protectFavorites)
        }

        if UserDefaults.standard.object(forKey: Keys.thoroughLockscreen) == nil {
            self.thoroughLockscreenScan = true
        } else {
            self.thoroughLockscreenScan = UserDefaults.standard.bool(forKey: Keys.thoroughLockscreen)
        }

        let mb = UserDefaults.standard.integer(forKey: Keys.minLargeVideoMB)
        self.minLargeVideoMB = mb > 0 ? mb : 50

        let mins = UserDefaults.standard.integer(forKey: Keys.minLongVideoMinutes)
        self.minLongVideoMinutes = mins > 0 ? mins : 3
    }
}
