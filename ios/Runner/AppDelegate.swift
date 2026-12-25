import AVFoundation
import CoreMotion
import Flutter
import Photos
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let tilt = TiltReader()
  private let lens = LensZoom()
  private let roll = CameraRoll()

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
    // Video quay bằng camera của máy, để daily tự thêm vào.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "WhaleRoll") {
      let channel = FlutterMethodChannel(name: "whale/roll", binaryMessenger: registrar.messenger())
      channel.setMethodCallHandler { [roll] call, result in roll.handle(call, result) }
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

/// Thư viện của máy: tìm các video quay bằng camera từ một lúc nào đó và chép từng cái cho app.
private final class CameraRoll {
  private let queue = DispatchQueue(label: "whale.roll", qos: .utility)

  /// Lượt đổi màu đang chạy (chỉ đụng tới ở luồng chính).
  private var export: AVAssetExportSession?

  func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let reply: (Any?) -> Void = { v in DispatchQueue.main.async { result(v) } }
    switch call.method {
    case "access":
      let now = PHPhotoLibrary.authorizationStatus(for: .readWrite)
      if now == .notDetermined, call.arguments as? Bool == true {
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { reply(CameraRoll.name($0)) }
      } else {
        result(CameraRoll.name(now))
      }
    case "list":
      let ms = (call.arguments as? NSNumber)?.doubleValue ?? 0
      queue.async { reply(CameraRoll.list(Date(timeIntervalSince1970: ms / 1000))) }
    case "copy":
      let id = call.arguments as? String ?? ""
      queue.async { self.copy(id, reply) }
    case "plain":
      plain(call.arguments as? String ?? "", result)
    case "stop":
      export?.cancelExport()
      result(nil)
    case "settings":
      if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Đổi clip HDR sang màu thường, vừa khung 1080p, bằng bộ đổi màu của máy: kiểu H.264 của Apple luôn ra màu BT.709.
  /// Trả về tệp mới, nil nếu máy không đổi được, lỗi "later" nếu bị dừng giữa chừng.
  private func plain(_ path: String, _ result: @escaping FlutterResult) {
    guard export == nil, let e = AVAssetExportSession(asset: AVURLAsset(url: URL(fileURLWithPath: path)), presetName: AVAssetExportPreset1920x1080) else { return result(nil) }
    let to = FileManager.default.temporaryDirectory.appendingPathComponent("whale_roll_\(UUID().uuidString).mp4")
    e.outputURL = to
    e.outputFileType = .mp4
    export = e
    e.exportAsynchronously {
      DispatchQueue.main.async {
        self.export = nil
        if e.status == .completed { return result(to.path) }
        try? FileManager.default.removeItem(at: to)
        // Rời app thì máy ngắt việc này: để lần sau làm lại, không phải là không đổi được.
        let cut = e.status == .cancelled || UIApplication.shared.applicationState != .active
        result(cut ? FlutterError(code: "later", message: "Bị dừng giữa chừng", details: nil) : nil)
      }
    }
  }

  private static func name(_ s: PHAuthorizationStatus) -> String {
    switch s {
    case .authorized: return "all"
    case .limited: return "some"
    case .notDetermined: return "unknown"
    default: return "blocked"
    }
  }

  private static func list(_ since: Date) -> [[String: Any]] {
    let o = PHFetchOptions()
    o.predicate = NSPredicate(format: "creationDate >= %@", since as NSDate)
    o.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
    o.includeAssetSourceTypes = .typeUserLibrary
    var out: [[String: Any]] = []
    PHAsset.fetchAssets(with: .video, options: o).enumerateObjects { a, _, _ in
      guard let at = a.creationDate else { return }
      out.append(["id": a.localIdentifier, "at": Int64(at.timeIntervalSince1970 * 1000), "seconds": a.duration])
    }
    return out
  }

  /// Trả về ["path": tệp], ["later": true] nếu video còn nằm trên iCloud, hoặc rỗng nếu không phải quay bằng camera.
  private func copy(_ id: String, _ reply: @escaping (Any?) -> Void) {
    guard let a = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return reply([String: Any]()) }
    load(a, .current) { asset in
      guard let asset else { return reply(["later": true]) }
      if CameraRoll.shot(a, asset) { return self.write(a, asset, reply) }
      guard a.hasAdjustments else { return reply([String: Any]()) }
      // Đã cắt gọn trong app Ảnh: bản sửa có thể mất tên máy quay, xem lại bản gốc.
      self.load(a, .original) { first in
        guard let first, CameraRoll.shot(a, first) else { return reply([String: Any]()) }
        self.write(a, asset, reply)
      }
    }
  }

  private func load(_ a: PHAsset, _ version: PHVideoRequestOptionsVersion, _ done: @escaping (AVAsset?) -> Void) {
    let o = PHVideoRequestOptions()
    o.version = version
    o.deliveryMode = .highQualityFormat
    // Không âm thầm tải video từ iCloud bằng mạng của người dùng.
    o.isNetworkAccessAllowed = false
    PHImageManager.default().requestAVAsset(forVideo: a, options: o) { asset, _, _ in
      self.queue.async { done(asset) }
    }
  }

  /// Camera ghi hãng máy vào video; video tải về, quay màn hình hay app khác xuất ra thì không có.
  private static func shot(_ a: PHAsset, _ asset: AVAsset) -> Bool {
    if a.mediaSubtypes.contains(.videoHighFrameRate) || a.mediaSubtypes.contains(.videoTimelapse) { return true }
    return !AVMetadataItem.metadataItems(from: asset.metadata, filteredByIdentifier: .quickTimeMetadataMake).isEmpty
  }

  private func write(_ a: PHAsset, _ asset: AVAsset, _ reply: @escaping (Any?) -> Void) {
    let to = FileManager.default.temporaryDirectory.appendingPathComponent("whale_roll_\(UUID().uuidString).mov")
    if let from = (asset as? AVURLAsset)?.url {
      do {
        // Cùng ổ đĩa nên máy chỉ nhân bản, không tốn thêm chỗ khi video gốc còn trong thư viện.
        try FileManager.default.copyItem(at: from, to: to)
        // Giờ của tệp là giờ quay: đặt lại, kẻo bị coi là tệp tạm cũ mà dọn mất.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: to.path)
        reply(["path": to.path])
      } catch {
        reply(["later": true])
      }
      return
    }
    // Quay chậm: máy ghép nhiều đoạn tốc độ khác nhau, phải xuất ra một tệp.
    guard let e = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else { return reply(["later": true]) }
    e.outputURL = to
    e.outputFileType = .mov
    e.exportAsynchronously {
      if e.status == .completed { reply(["path": to.path]) } else { reply(["later": true]) }
    }
  }
}
