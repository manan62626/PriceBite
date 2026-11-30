import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    if let url = Self.extractIncomingUrl(from: connectionOptions) {
      AppDelegate.shared?.storeColdStartDeepLink(url)
    }
    super.scene(scene, willConnectTo: session, options: connectionOptions)
  }

  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    if let url = URLContexts.first?.url {
      AppDelegate.shared?.deliverWarmDeepLink(url)
    }
    super.scene(scene, openURLContexts: URLContexts)
  }

  private static func extractIncomingUrl(from options: UIScene.ConnectionOptions) -> URL? {
    if let urlContext = options.urlContexts.first {
      return urlContext.url
    }
    for activity in options.userActivities where activity.activityType == NSUserActivityTypeBrowsingWeb {
      if let webpageURL = activity.webpageURL {
        return webpageURL
      }
    }
    return nil
  }
}
