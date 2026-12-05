package tj.myfiles.app

import android.os.StatFs
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "myfiles/device")
            .setMethodCallHandler { call, result ->
                if (call.method == "storageInfo") {
                    try {
                        val stat = StatFs("/storage/emulated/0")
                        result.success(mapOf("total" to stat.totalBytes, "free" to stat.availableBytes))
                    } catch (e: Exception) {
                        result.error("STORAGE_INFO", e.message, null)
                    }
                } else result.notImplemented()
            }
    }
}
