import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // Đổi biểu tượng app theo màu theme (bộ icon phụ AppIcon-<màu> trong Assets.xcassets).
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "SereneAppIcon") {
      let channel = FlutterMethodChannel(name: "serene/app_icon", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        guard call.method == "set" else {
          result(FlutterMethodNotImplemented)
          return
        }
        let name = call.arguments as? String
        guard UIApplication.shared.supportsAlternateIcons else {
          result(false)
          return
        }
        if UIApplication.shared.alternateIconName == name {
          result(true)
          return
        }
        UIApplication.shared.setAlternateIconName(name) { error in
          result(error == nil)
        }
      }
    }
  }
}
