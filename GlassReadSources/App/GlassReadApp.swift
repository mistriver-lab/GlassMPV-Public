import SwiftUI

@main
public struct GlassReadApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var bookshelfStore = BookshelfStore()
    @StateObject private var settingsStore = ReaderSettingsStore()
    @StateObject private var configStore = SourceConfigStore()
    @StateObject private var bookSourceStore = BookSourceStore()
    @StateObject private var subscriptionStore = SubscriptionStore()
    @State private var selectedTab: Int = 0

    public init() {}

    public var body: some Scene {
        WindowGroup {
            TabView(selection: $selectedTab) {
                FanqieDiscoverView(
                    bookshelfStore: bookshelfStore,
                    settingsStore: settingsStore,
                    configStore: configStore,
                    onTapSearch: { selectedTab = 2 }
                )
                .tabItem {
                    Label("书城", systemImage: "flame.fill")
                }
                .tag(0)

                BookshelfView(
                    bookshelfStore: bookshelfStore,
                    settingsStore: settingsStore,
                    configStore: configStore,
                    onTapAccount: { selectedTab = 3 }
                )
                .tabItem {
                    Label("书架", systemImage: "books.vertical.fill")
                }
                .tag(1)

                SearchView(
                    bookshelfStore: bookshelfStore,
                    settingsStore: settingsStore,
                    configStore: configStore,
                    bookSourceStore: bookSourceStore,
                    onTapSourceSettings: { selectedTab = 3 }
                )
                .tabItem {
                    Label("搜索", systemImage: "magnifyingglass")
                }
                .tag(2)

                AccountSettingsView(
                    configStore: configStore,
                    bookshelfStore: bookshelfStore,
                    settingsStore: settingsStore,
                    bookSourceStore: bookSourceStore,
                    subscriptionStore: subscriptionStore
                )
                .tabItem {
                    Label("我的", systemImage: "person.crop.circle")
                }
                .tag(3)
            }
            .tint(GlassReadPalette.accent)
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .background || newPhase == .inactive {
                    bookshelfStore.flushPendingPersistence()
                }
                if newPhase == .background {
                    Task {
                        await BackupManager.shared.performAutoBackupIfDue(
                            bookshelfStore: bookshelfStore,
                            settingsStore: settingsStore,
                            ttsService: TTSPlayerService.shared,
                            bookSourceStore: bookSourceStore,
                            subscriptionStore: subscriptionStore
                        )
                    }
                }
            }
        }
    }
}
