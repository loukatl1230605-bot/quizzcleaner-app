import CoreGraphics
import Foundation
import Photos
import SwiftUI
import UIKit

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

// MARK: - Blur Sensitivity

enum BlurSensitivity: String, CaseIterable, Identifiable {
    case strict = "strict"
    case balanced = "balanced"
    case sensitive = "sensitive"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .strict: return "Streng (nur extrem unscharf)"
        case .balanced: return "Ausgewogen (Empfohlen)"
        case .sensitive: return "Empfindlich"
        }
    }

    var shortLabel: String {
        switch self {
        case .strict: return "Streng"
        case .balanced: return "Normal"
        case .sensitive: return "Empfindlich"
        }
    }
}

// MARK: - Clean Categories

enum CleanCategory: String, CaseIterable, Identifiable {
    case tempPhotos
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
        case .tempPhotos: return "Temp-Fotos (KI)"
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
        case .tempPhotos: return "Temp-KI"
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
        case .tempPhotos: return "Tickets, TV-Fotos, Homescreens & Zettel"
        case .lockscreen: return "Versehentliche Lockscreen-Fotos"
        case .largeVideos: return "Lange & riesige Clips + Kompressor"
        case .exactDuplicates: return "Identische Kopien sicher entfernen"
        case .similarPhotos: return "Serienbilder mit Best-Shot-Auswahl"
        case .screenshots: return "Alte Bildschirmfotos & Aufnahmen"
        case .blurryDark: return "Echt verwackelt (ohne Filter-Fehlalarme)"
        case .liveAndRaw: return "Live Photos & schwere RAW-Dateien"
        }
    }

    var icon: String {
        switch self {
        case .tempPhotos: return "wand.and.stars"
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
        case .tempPhotos: return StudioColors.teal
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

// MARK: - Temp Photo Subcategories

enum TempPhotoKind: String, CaseIterable, Identifiable {
    case all = "Alle"
    case ticketQR = "Tickets & QR"
    case tvScreen = "TV & Bildschirm"
    case homescreen = "Homescreen"
    case lockscreen = "Sperrbild"
    case notesReceipts = "Zettel & Bons"
    case quickSnap = "Kurzlebig"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .all: return "sparkles"
        case .ticketQR: return "qrcode"
        case .tvScreen: return "tv"
        case .homescreen: return "apps.iphone"
        case .lockscreen: return "lock.iphone"
        case .notesReceipts: return "doc.text.viewfinder"
        case .quickSnap: return "tag"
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
    var tempPhotoKind: TempPhotoKind? = nil
    var tempPhotoReason: String? = nil
    var tempConfidence: Int = 0
    var blurScore: Int? = nil // 0 = extrem unscharf, 100 = knackscharf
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

// MARK: - Contacts Cleaner & Number Verification Models

struct ContactPhoneEntry: Identifiable, Hashable {
    let id: String
    let contactID: String
    let contactName: String
    let rawNumber: String
    let normalizedDigits: String
    let internationalDigits: String
    let label: String
    let isLikelyMobile: Bool
    let isValidFormat: Bool
    let formatHint: String?
    let ageOrderHint: String
    let hasContactPhoto: Bool
    let hasExtraDetails: Bool
    let recencyScore: Int // Higher = stronger clues that this entry is newer
}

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

/// Same person saved with 2+ DIFFERENT numbers (classic "new phone number" scenario!).
struct ContactNumberConflict: Identifiable {
    let id: String
    let displayName: String
    let reason: String
    let entries: [ContactPhoneEntry]
}

struct ContactDuplicateGroup: Identifiable {
    let id: String
    let matchReason: String
    let contacts: [ContactRecord]
}

// MARK: - AI Photo Ranker & Studio Editor Models

struct PhotoRankResult: Identifiable {
    let id: UUID
    let originalIndex: Int
    let image: UIImage
    let totalScore: Int // 0..100
    let sharpnessScore: Int
    let lightingScore: Int
    let compositionScore: Int
    let colorScore: Int
    let faceScore: Int? // nil if no face detected
    let hasFace: Bool
    let headline: String
    let verdict: String
    let tips: [String]
}

enum FaceAnonymizeStyle: String, CaseIterable, Identifiable {
    case softBlur = "Sanft"
    case frosted = "Milchglas"
    case pixel = "Pixel"
    case twirl = "Wirbel"
    case bokeh = "Bokeh"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .softBlur: return "drop.fill"
        case .frosted: return "snowflake"
        case .pixel: return "squareshape.split.3x3"
        case .twirl: return "tornado"
        case .bokeh: return "camera.aperture"
        }
    }
}

enum FaceBrushMode: String, CaseIterable, Identifiable {
    case addBlur = "Nachmalen"
    case eraseBlur = "Radierer"

    var id: String { rawValue }
}

struct FaceMaskTarget: Identifiable, Equatable {
    let id: UUID
    /// Normalized bounding box in UIImage top-left coordinates (0..1)
    var normalizedRect: CGRect
    /// Exact anatomical face contour polygon (jawline + forehead curve) in normalized top-left coordinates (0..1)
    var contourPoints: [CGPoint]
    var isEnabled: Bool
    let isAutoDetected: Bool
}

enum EditorFilterPreset: String, CaseIterable, Identifiable {
    case original = "Original"
    case blackAndWhite = "Schwarz-Weiß"
    case noir = "Noir"
    case warmFilm = "Film Warm"
    case coolStudio = "Kühl"
    case vivid = "Lebendig"
    case fade = "Matt"
    case chrome = "Chrom"

    var id: String { rawValue }
}

struct ColorAdjustments: Equatable {
    var exposure: Double = 0.0      // -1.5 ... +1.5
    var brightness: Double = 0.0    // -0.35 ... +0.35
    var contrast: Double = 1.0      // 0.6 ... 1.5
    var saturation: Double = 1.0    // 0.0 ... 2.0
    var warmth: Double = 0.0        // -1.0 (kühl) ... +1.0 (warm)
    var tint: Double = 0.0          // -1.0 (grün) ... +1.0 (magenta)
    var vibrance: Double = 0.0      // -1.0 ... +1.0
    var sharpness: Double = 0.0     // 0.0 ... 1.5
    var vignette: Double = 0.0      // 0.0 ... 1.5

    var isDefault: Bool {
        self == ColorAdjustments()
    }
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
    @Published var blurSensitivity: BlurSensitivity {
        didSet { UserDefaults.standard.set(blurSensitivity.rawValue, forKey: Keys.blurSensitivity) }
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
        static let blurSensitivity = "qc_blur_sensitivity"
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

        let savedBlur = UserDefaults.standard.string(forKey: Keys.blurSensitivity) ?? BlurSensitivity.balanced.rawValue
        self.blurSensitivity = BlurSensitivity(rawValue: savedBlur) ?? .balanced

        let mb = UserDefaults.standard.integer(forKey: Keys.minLargeVideoMB)
        self.minLargeVideoMB = mb > 0 ? mb : 50

        let mins = UserDefaults.standard.integer(forKey: Keys.minLongVideoMinutes)
        self.minLongVideoMinutes = mins > 0 ? mins : 3
    }
}
