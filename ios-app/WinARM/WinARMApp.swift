import SwiftUI

@main
struct WinARMApp: App {
    @StateObject private var store = VMStore()
    @StateObject private var images = ImageManager()
    @StateObject private var jit = JITManager()
    @StateObject private var sharedServer = SharedFolderServer()

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(store)
                .environmentObject(images)
                .environmentObject(jit)
                .environmentObject(sharedServer)
                .preferredColorScheme(.dark)
                .onAppear {
                    jit.refresh()
                    images.scanLocalImages()
                    sharedServer.ensureDirectoryExists()
                }
        }
    }
}
