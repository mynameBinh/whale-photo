import AVFoundation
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
    // Hệ số phóng của từng ống kính sau so với ống kính chính, tính từ góc nhìn, cho màn Quay video.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WhaleLens") {
      let channel = FlutterMethodChannel(name: "whale/lens", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { call, result in
        guard call.method == "factors" else {
          result(FlutterMethodNotImplemented)
          return
        }
        let found = AVCaptureDevice.DiscoverySession(
          deviceTypes: [.builtInWideAngleCamera, .builtInTelephotoCamera, .builtInUltraWideCamera],
          mediaType: .video, position: .back
        ).devices
        func half(_ d: AVCaptureDevice) -> Double { tan(Double(d.activeFormat.videoFieldOfView) * .pi / 360) }
        var out: [String: Double] = [:]
        if let main = found.first(where: { $0.deviceType == .builtInWideAngleCamera }) {
          for d in found where half(d) > 0 { out[d.uniqueID] = half(main) / half(d) }
        }
        result(out)
      }
    }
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
