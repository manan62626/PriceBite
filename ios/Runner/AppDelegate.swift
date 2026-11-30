import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  static weak var shared: AppDelegate?

  private var shareChannel: FlutterMethodChannel?
  private var updateChannel: FlutterMethodChannel?
  private var pendingInitialDeepLink: String?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    AppDelegate.shared = self
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func storeColdStartDeepLink(_ url: URL) {
    let raw = url.absoluteString
    guard !raw.isEmpty else { return }
    pendingInitialDeepLink = raw
  }

  func deliverWarmDeepLink(_ url: URL) {
    let raw = url.absoluteString
    guard !raw.isEmpty else { return }
    DispatchQueue.main.async { [weak self] in
      if let channel = self?.shareChannel {
        channel.invokeMethod("onDeepLinkReceived", arguments: raw)
      } else {
        self?.pendingInitialDeepLink = raw
      }
    }
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    AppDelegate.shared = self
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let messenger = engineBridge.applicationRegistrar.messenger()

    let share = FlutterMethodChannel(
      name: "com.pricebite/share_receiver",
      binaryMessenger: messenger
    )
    share.setMethodCallHandler { [weak self] (call: FlutterMethodCall, result: @escaping FlutterResult) in
      switch call.method {
      case "getInitialSharedText":
        result(nil)
      case "getInitialDeepLink":
        let pending = self?.pendingInitialDeepLink
        self?.pendingInitialDeepLink = nil
        result(pending)
      case "shareText":
        guard let args = call.arguments as? [String: Any],
              let text = args["text"] as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
          result(false)
          return
        }
        let subject = (args["subject"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        DispatchQueue.main.async {
          guard let presenter = Self.topViewController() else {
            result(false)
            return
          }
          let activityVC = UIActivityViewController(activityItems: [text], applicationActivities: nil)
          if let subject = subject, !subject.isEmpty {
            activityVC.setValue(subject, forKey: "subject")
          }
          if let popover = activityVC.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(
              x: presenter.view.bounds.midX,
              y: presenter.view.bounds.midY,
              width: 0,
              height: 0
            )
            popover.permittedArrowDirections = []
          }
          presenter.present(activityVC, animated: true) {
            result(true)
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    shareChannel = share

    let updater = FlutterMethodChannel(
      name: "com.pricebite/app_updater",
      binaryMessenger: messenger
    )
    updater.setMethodCallHandler { (call: FlutterMethodCall, result: @escaping FlutterResult) in
      switch call.method {
      case "getAppVersion":
        let info = Bundle.main.infoDictionary
        let versionName = (info?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
        let buildString = (info?["CFBundleVersion"] as? String) ?? "1"
        let versionCode = Int(buildString) ?? 1
        result([
          "versionName": versionName,
          "versionCode": versionCode,
          "abis": ["arm64"],
        ])
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    updateChannel = updater
  }

  private static func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    var root = activeScene?.windows.first { $0.isKeyWindow }?.rootViewController
      ?? activeScene?.windows.first?.rootViewController
    while let presented = root?.presentedViewController {
      root = presented
    }
    return root
  }
}
