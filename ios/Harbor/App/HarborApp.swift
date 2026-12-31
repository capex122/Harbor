import SwiftUI

@main
struct HarborApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .task {
                    #if DEBUG
                    if Smoke.isRequested { await Smoke.run(); return }
                    if Smoke.account != nil { await Smoke.signInDemo(); return }
                    #endif
                    await AddonStore.shared.start()
                    await ProfileGate.shared.passed()
                    try? await StremioAccount.shared.sync()
                    await HarborSync.shared.sync()
                    await ResponseCache.shared.trim()
                }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                PlayerController.shared.saveProgress(final: true)
                Library.shared.flush()
                HarborSync.shared.flush()
                SourceEngine.shared.close()
                ProfileGate.shared.left()
            case .active:
                if ProfileGate.shared.returned() { Self.closeSheets() }
                guard !ProfileGate.shared.isOpen else { return }
                Task { try? await StremioAccount.shared.sync(); await HarborSync.shared.sync() }
            default: break
            }
        }
    }
    /// What the last user had open would lie over the question who is watching.
    private static func closeSheets() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for w in scene.windows { w.rootViewController?.dismiss(animated: false) }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        Orientation.mask
    }
    func applicationDidReceiveMemoryWarning(_ application: UIApplication) { ImageStore.shared.dropMemory() }
}

/// Turns an iPhone sideways for video. An iPad stays the way it is held.
@MainActor
enum Orientation {
    private(set) static var mask: UIInterfaceOrientationMask = base
    private static var base: UIInterfaceOrientationMask { UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown }

    static func lock(_ wanted: UIInterfaceOrientationMask?) {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        mask = wanted ?? base
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: wanted ?? .portrait)) { _ in }
            for w in scene.windows {
                var c = w.rootViewController
                while let vc = c { vc.setNeedsUpdateOfSupportedInterfaceOrientations(); c = vc.presentedViewController }
            }
        }
    }
}
