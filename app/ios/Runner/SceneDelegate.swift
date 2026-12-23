import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
    super.scene(scene, willConnectTo: session, options: options)
    NativeBridge.shared.opened(options.urlContexts.map(\.url))
  }

  override func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    super.scene(scene, openURLContexts: contexts)
    NativeBridge.shared.opened(contexts.map(\.url))
  }
}
