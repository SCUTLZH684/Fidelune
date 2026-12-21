import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
    override func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        _ = fidelune_meta_bridge_anchor()
        super.scene(scene, willConnectTo: session, options: connectionOptions)
    }
}
