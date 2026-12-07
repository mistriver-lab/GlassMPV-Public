import SwiftUI
import UIKit

final class GlassMPVAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        CrashBlackboxRecorder.shared.installAndInspectPreviousSession(
            appVersion: AppReleaseInfo.displayVersion,
            persistedLastReportURL: PlayerCoordinator.persistedLastReportURL
        )
        return true
    }

    func applicationWillTerminate(_ application: UIApplication) {
        CrashBlackboxRecorder.shared.markCleanExit()
    }

    // 内存警告由 PlayerCoordinator+CrashBlackbox 统一监听 didReceiveMemoryWarningNotification 记账并通知光流控制器，避免重复写入黑匣子。

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated {
            OrientationController.shared.supportedMask
        }
    }
}

@main
struct GlassMPVApp: App {
    @UIApplicationDelegateAdaptor(GlassMPVAppDelegate.self) private var appDelegate
    @StateObject private var coordinator = PlayerCoordinator()

    var body: some Scene {
        WindowGroup {
            LiquidGlassPlayerView(coordinator: coordinator)
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    coordinator.handleIncomingURL(url)
                }
        }
    }
}
