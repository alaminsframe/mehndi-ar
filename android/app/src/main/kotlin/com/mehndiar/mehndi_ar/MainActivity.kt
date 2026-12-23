package com.mehndiar.mehndi_ar

import com.mehndiar.mehndi_ar.ar.MehndiArEngine
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterFragmentActivity() {
    private var arEngine: MehndiArEngine? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        arEngine = MehndiArEngine(
            activity = this,
            textureRegistry = flutterEngine.renderer,
            messenger = flutterEngine.dartExecutor.binaryMessenger,
        )
    }

    override fun onDestroy() {
        arEngine?.dispose()
        arEngine = null
        super.onDestroy()
    }
}
