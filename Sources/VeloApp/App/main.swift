import Cocoa

let app = NSApplication.shared
let coordinator = AppCoordinator.shared
app.delegate = coordinator
app.setActivationPolicy(.accessory)
app.run()
