// Whale Photo: một đoạn đang quay lấy hình từ đường chống rung.
//
// Hình chống rung ra trễ hơn thực tế (tới hơn một giây), còn tiếng thì ra ngay. Vì vậy:
// - lúc bấm quay: bỏ các hình thuộc về trước lúc bấm;
// - trong lúc quay: giữ tiếng lại, chờ hình cùng thời điểm rồi mới ghi;
// - lúc bấm dừng: chờ nốt các hình còn đang xử lý cho tới đúng lúc bấm.

import AVFoundation

final class StableTake {
  /// Thời điểm bấm quay và bấm dừng, theo đồng hồ của camera. Chưa biết thì không phải là số.
  let start: CMTime
  var end = CMTime.invalid

  /// Thời điểm của hình đầu tiên đã ghi. Chưa ghi hình nào thì không phải là số.
  var first = CMTime.invalid

  /// Hình mới nhất đã ra khỏi bộ chống rung.
  var latest = CMTime.invalid

  /// Tiếng đang chờ hình.
  var audio: [CMSampleBuffer] = []

  /// Việc cần làm khi tệp xong. Có giá trị nghĩa là đã bấm dừng.
  var done: ((Result<String, any Error>) -> Void)?

  let beganAt = ProcessInfo.processInfo.systemUptime

  private var pauses: [(from: CMTime, to: CMTime)] = []

  init(start: CMTime) {
    self.start = start
  }

  func pause(at time: CMTime) {
    guard CMTIME_IS_NUMERIC(time) else { return }
    if let last = pauses.last, !CMTIME_IS_NUMERIC(last.to) { return }
    pauses.append((from: time, to: CMTime.invalid))
  }

  func resume(at time: CMTime) {
    guard CMTIME_IS_NUMERIC(time), let last = pauses.last, !CMTIME_IS_NUMERIC(last.to) else {
      return
    }
    pauses[pauses.count - 1].to = time
  }

  /// Tổng thời gian đã tạm dừng trước [time]. Nil khi [time] nằm trong lúc tạm dừng.
  func offset(at time: CMTime) -> CMTime? {
    var sum = CMTime.zero
    for pause in pauses where CMTimeCompare(time, pause.from) >= 0 {
      if !CMTIME_IS_NUMERIC(pause.to) || CMTimeCompare(time, pause.to) < 0 {
        return nil
      }
      sum = CMTimeAdd(sum, CMTimeSubtract(pause.to, pause.from))
    }
    return sum
  }
}
