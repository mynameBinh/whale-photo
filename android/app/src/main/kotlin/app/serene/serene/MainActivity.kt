package app.serene.serene

import android.Manifest
import android.content.ContentUris
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.provider.Settings
import android.view.OrientationEventListener
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val worker = Executors.newSingleThreadExecutor()
    private var asking: MethodChannel.Result? = null

    private val wanted: Array<String>
        get() = when {
            Build.VERSION.SDK_INT >= 34 -> arrayOf(Manifest.permission.READ_MEDIA_VIDEO, Manifest.permission.READ_MEDIA_VISUAL_USER_SELECTED)
            Build.VERSION.SDK_INT >= 33 -> arrayOf(Manifest.permission.READ_MEDIA_VIDEO)
            else -> arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
        }

    private fun has(p: String) = checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED

    private fun access() = if (has(wanted[0])) "all" else if (wanted.size > 1 && has(wanted[1])) "some" else "none"

    /// Thư viện của máy: tìm các video trong thư mục Camera và chép từng cái cho app.
    private fun roll(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "whale/roll").setMethodCallHandler { call, result ->
            when (call.method) {
                "access" -> if (call.arguments == true && access() != "all" && asking == null) {
                    asking = result
                    requestPermissions(wanted, ASK)
                } else result.success(access())
                "list" -> inBack(result) { list((call.arguments as Number).toLong()) }
                "copy" -> inBack(result) { copy(call.arguments as String) }
                "settings" -> {
                    startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null)))
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun inBack(result: MethodChannel.Result, work: () -> Any?) = worker.execute {
        val (v, e) = try { Pair(work(), null) } catch (e: Exception) { Pair(null, e) }
        runOnUiThread { if (e == null) result.success(v) else result.error("roll", e.message, null) }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != ASK) return
        val now = access()
        // Máy không cho hỏi nữa thì chỉ còn cách mở Cài đặt.
        asking?.success(if (now == "none" && !shouldShowRequestPermissionRationale(wanted[0])) "blocked" else now)
        asking = null
    }

    private fun list(since: Long): List<Map<String, Any>> {
        val out = mutableListOf<Map<String, Any>>()
        val v = MediaStore.Video.Media.EXTERNAL_CONTENT_URI
        val columns = arrayOf(MediaStore.Video.Media._ID, MediaStore.Video.Media.DATE_TAKEN, MediaStore.Video.Media.DATE_ADDED, MediaStore.Video.Media.DURATION)
        val from = "${MediaStore.Video.Media.DATE_ADDED} >= ? AND ${MediaStore.Video.Media.BUCKET_DISPLAY_NAME} = ?"
        contentResolver.query(v, columns, from, arrayOf("${since / 1000}", "Camera"), null)?.use { c ->
            while (c.moveToNext()) {
                val taken = c.getLong(1)
                val at = if (taken > 0) taken else c.getLong(2) * 1000
                if (at >= since) out.add(mapOf("id" to c.getLong(0).toString(), "at" to at, "seconds" to c.getLong(3) / 1000.0))
            }
        }
        return out
    }

    private fun copy(id: String): Map<String, Any> {
        val from = ContentUris.withAppendedId(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, id.toLong())
        val to = File(cacheDir, "whale_roll_$id.mp4")
        try {
            contentResolver.openInputStream(from)!!.use { a -> to.outputStream().use { b -> a.copyTo(b, 1 shl 20) } }
        } catch (e: Exception) {
            to.delete()
            throw e
        }
        return mapOf("path" to to.path)
    }

    override fun onDestroy() {
        worker.shutdown()
        super.onDestroy()
    }

    private companion object {
        const val ASK = 4711
    }

    /// Hướng cầm máy cho màn Quay video, đọc từ cảm biến; chỉ chạy khi màn đó đang mở.
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        roll(flutterEngine)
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
