package app.serene.serene

import android.view.OrientationEventListener
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel

class MainActivity : FlutterActivity() {
    /// Hướng cầm máy cho màn Quay video, đọc từ cảm biến; chỉ chạy khi màn đó đang mở.
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "whale/tilt").setStreamHandler(object : EventChannel.StreamHandler {
            private var listener: OrientationEventListener? = null

            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                var last = -1
                listener = object : OrientationEventListener(this@MainActivity) {
                    override fun onOrientationChanged(degrees: Int) {
                        if (degrees == ORIENTATION_UNKNOWN) return
                        val near = ((degrees + 45) / 90) % 4
                        val off = Math.abs(((degrees - near * 90 + 540) % 360) - 180)
                        val turn = (4 - near) % 4
                        if (off <= 30 && turn != last) {
                            last = turn
                            events.success(turn)
                        }
                    }
                }.apply { enable() }
            }

            override fun onCancel(arguments: Any?) {
                listener?.disable()
                listener = null
            }
        })
    }
}
