import UIKit
import Capacitor

/// The app's bridge view controller: registers the local GdxPunch plugin (it is not an npm package, so
/// Capacitor does not discover it on its own).
class MainViewController: CAPBridgeViewController {
    override open func capacitorDidLoad() {
        bridge?.registerPluginInstance(GdxPunchPlugin())
    }
}
