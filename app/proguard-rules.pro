# Keep JNI & native bindings for ONNX Runtime, TensorFlow Lite, and ML Kit
-keep class ai.onnxruntime.** { *; }
-dontwarn ai.onnxruntime.**

-keep class org.tensorflow.lite.** { *; }
-dontwarn org.tensorflow.lite.**

-keep class com.google.mlkit.** { *; }
-keep class com.google.android.gms.** { *; }
-dontwarn com.google.mlkit.**

-keep class com.tlparasayar.app.domain.model.** { *; }
