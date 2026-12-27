# Keep MediaPipe Tasks Vision classes and JNI callbacks
-keep class com.google.mediapipe.** { *; }
-keep interface com.google.mediapipe.** { *; }
-keep class com.google.protobuf.** { *; }
-keep class com.google.android.gms.** { *; }
-dontwarn com.google.mediapipe.**
-dontwarn com.google.protobuf.**

# Keep CameraX reflection-loaded providers and use cases
-keep class androidx.camera.** { *; }
-keep interface androidx.camera.** { *; }
-keepclassmembers class * implements androidx.camera.core.impl.CameraConfigProvider {
    public <init>(...);
}

# Keep our Native AR Engine & Flutter Platform Channel entrypoints
-keep class com.mehndiar.mehndi_ar.** { *; }
