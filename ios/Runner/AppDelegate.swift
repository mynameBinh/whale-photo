import AVFoundation
import CoreMotion
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let tilt = TiltReader()
  private let lens = LensZoom()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // Camera gộp và zoom liền mạch cho màn Quay video.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WhaleLens") {
      let channel = FlutterMethodChannel(name: "whale/lens", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { [lens] call, result in lens.handle(call, result) }
    }
    // Hướng cầm máy cho màn Quay video: chỉ đo khi màn đó đang mở.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WhaleTilt") {
      FlutterEventChannel(name: "whale/tilt", binaryMessenger: registrar.messenger()).setStreamHandler(tilt)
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

/// Zoom như app Camera của iPhone: dùng camera ảo gộp các ống kính sau, máy tự đổi ống kính khi phóng qua mốc.
private final class LensZoom {
  private let queue = DispatchQueue(label: "whale.zoom", qos: .userInteractive)
  private var device: AVCaptureDevice?

  func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "merged":
      result(LensZoom.merged())
    case "zoom":
      guard let a = call.arguments as? [String: Any], let id = a["id"] as? String, let to = a["to"] as? Double else {
        result(false)
        return
      }
      let seconds = a["seconds"] as? Double
      queue.async {
        let ok = self.zoom(id, CGFloat(to), seconds)
        DispatchQueue.main.async { result(ok) }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Camera gộp tốt nhất, mức phóng ứng với ống kính chính (1x) và mốc của từng ống kính tính theo 1x.
  private static func merged() -> [String: Any]? {
    let kinds: [AVCaptureDevice.DeviceType] = [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera]
    for kind in kinds {
      guard let d = AVCaptureDevice.default(kind, for: .video, position: .back) else { continue }
      let starts = [1.0] + d.virtualDeviceSwitchOverVideoZoomFactors.map { $0.doubleValue }
      let lenses = d.constituentDevices
      guard lenses.count == starts.count,
        let main = lenses.firstIndex(where: { $0.deviceType == .builtInWideAngleCamera })
      else { continue }
      return ["id": d.uniqueID, "base": starts[main], "marks": starts.map { $0 / starts[main] }]
    }
    return nil
  }

  private func zoom(_ id: String, _ to: CGFloat, _ seconds: Double?) -> Bool {
    if device?.uniqueID != id { device = AVCaptureDevice(uniqueID: id) }
    guard let d = device, (try? d.lockForConfiguration()) != nil else { return false }
    defer { d.unlockForConfiguration() }
    let z = min(max(to, d.minAvailableVideoZoomFactor), d.maxAvailableVideoZoomFactor)
    if d.isRampingVideoZoom { d.cancelVideoZoomRamp() }
    let from = d.videoZoomFactor
    if let seconds, seconds > 0, from > 0, z != from {
      // Tốc độ tính bằng số lần gấp đôi mỗi giây.
      d.ramp(toVideoZoomFactor: z, withRate: Float(abs(log2(Double(z / from))) / seconds))
    } else {
      d.videoZoomFactor = z
    }
    return true
  }
}

/// Đọc hướng cầm máy từ gia tốc kế, nên vẫn đúng khi người dùng khóa xoay màn hình.
/// Báo số phần tư vòng ngược chiều kim đồng hồ, chỉ khi có thay đổi.
private final class TiltReader: NSObject, FlutterStreamHandler {
  private let motion = CMMotionManager()
  private var last = -1

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    guard motion.isAccelerometerAvailable else { return nil }
    last = -1
    motion.accelerometerUpdateInterval = 0.15
    motion.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
      guard let self, let a = data?.acceleration else { return }
      // Trục nào thắng hẳn mới đổi, để cầm chéo hay đặt máy nằm thì giữ nguyên hướng cũ.
      let turn: Int
      if abs(a.x) > abs(a.y) + 0.25 {
        turn = a.x < 0 ? 1 : 3
      } else if abs(a.y) > abs(a.x) + 0.25 {
        turn = a.y < 0 ? 0 : 2
      } else {
        return
      }
      if turn != self.last {
        self.last = turn
        events(turn)
      }
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    motion.stopAccelerometerUpdates()
    return nil
  }
}
