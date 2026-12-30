import SwiftUI

enum CleanerTab: Int {
    case dashboard = 0
    case media = 1
    case aiStudio = 2
    case swipe = 3
    case system = 4
}

struct MainTabView: View {
    @ObservedObject var settings: CleanerSettings

    @StateObject private var storageMonitor = StorageMonitorService()
    @StateObject private var scanner = MediaScannerService()
    @StateObject private var contactsCleaner = ContactsCleanerService()

    @State private var activeTab: CleanerTab = .dashboard
    @State private var activeMediaCategory: CleanCategory = .tempPhotos
    @State private var showSettingsSheet: Bool = false

    // Minimalist Studio Launch Reveal (~0.85s, tap to skip)
    @State private var showSplash: Bool = true
    @State private var splashScale: CGFloat = 0.88
    @State private var splashOpacity: Double = 1.0

    // Global Toast
    @State private var toastItem: (icon: String, message: String, tint: Color)? = nil
    @State private var toastDismissTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            TabView(selection: $activeTab) {
                DashboardView(
                    scanner: scanner,
                    storageMonitor: storageMonitor,
                    settings: settings,
                    onOpenCategory: { category in
                        activeMediaCategory = category
                        activeTab = .media
                    },
                    onOpenAIStudio: {
                        activeTab = .aiStudio
                    },
                    onOpenSystemTab: {
                        activeTab = .system
                    },
                    onOpenSettings: {
                        showSettingsSheet = true
                    }
                )
                .tabItem {
                    Label("Übersicht", systemImage: "chart.pie.fill")
                }
                .tag(CleanerTab.dashboard)

                MediaHubView(
                    scanner: scanner,
                    storageMonitor: storageMonitor,
                    settings: settings,
                    selectedCategory: $activeMediaCategory,
                    onToast: showToast
                )
                .tabItem {
                    Label("Medien", systemImage: "square.grid.2x2.fill")
                }
                .tag(CleanerTab.media)

                AIStudioView(onToast: showToast)
                    .tabItem {
                        Label("KI-Studio", systemImage: "wand.and.stars")
                    }
                    .tag(CleanerTab.aiStudio)

                SwipeCleanView(
                    scanner: scanner,
                    storageMonitor: storageMonitor,
                    settings: settings,
                    onToast: showToast
                )
                .tabItem {
                    Label("Swipe", systemImage: "rectangle.stack.fill")
                }
                .tag(CleanerTab.swipe)

                SystemToolsView(
                    storageMonitor: storageMonitor,
                    contactsCleaner: contactsCleaner,
                    settings: settings,
                    onOpenSettings: {
                        showSettingsSheet = true
                    },
                    onToast: showToast
                )
                .tabItem {
                    Label("System", systemImage: "checklist")
                }
                .tag(CleanerTab.system)
            }
            .tint(StudioColors.emerald)

            // Global Top Toast Overlay
            if let toast = toastItem {
                VStack {
                    StudioToastBanner(icon: toast.icon, message: toast.message, tint: toast.tint)
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    Spacer()
                }
                .zIndex(50)
                .allowsHitTesting(false)
            }

            // Crisp Porcelain Studio Launch Splash
            if showSplash {
                ZStack {
                    StudioColors.canvas.ignoresSafeArea()
                    VStack(spacing: 18) {
                        QuizzBrandMark(size: 86, cornerRadius: 24)
                            .scaleEffect(splashScale)

                        VStack(spacing: 4) {
                            Text("Quizz Cleaner")
                                .font(.system(size: 26, weight: .bold, design: .rounded))
                                .foregroundColor(StudioColors.inkPrimary)
                            Text("Aufgeräumt. Smart. Lokal.")
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundColor(StudioColors.inkSecondary)
                        }
                    }
                }
                .opacity(splashOpacity)
                .zIndex(100)
                .onTapGesture {
                    dismissSplashImmediately()
                }
            }
        }
        .sheet(isPresented: $showSettingsSheet) {
            CleanerSettingsSheet(settings: settings, scanner: scanner)
        }
        .onAppear {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.78)) {
                splashScale = 1.0
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) {
                dismissSplashImmediately()
            }
            if scanner.hasPhotoAccess && !scanner.hasCompletedScan && !scanner.isScanning {
                scanner.startScan(settings: settings)
            }
        }
    }

    private func dismissSplashImmediately() {
        guard showSplash else { return }
        withAnimation(.easeOut(duration: 0.28)) {
            splashOpacity = 0.0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
            showSplash = false
        }
    }

    private func showToast(icon: String, message: String, tint: Color) {
        toastDismissTask?.cancel()
        withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
            toastItem = (icon, message, tint)
        }
        toastDismissTask = Task {
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.25)) {
                    toastItem = nil
                }
            }
        }
    }
}
