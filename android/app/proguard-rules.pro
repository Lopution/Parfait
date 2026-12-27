# Flutter embedding and generated plugin registrant rely on @androidx.annotation.Keep
# (FlutterJNI, GeneratedPluginRegistrant), Flutter's flutter_proguard_rules.pro,
# AAPT2 aapt_rules.txt (MainActivity, ShareFileProvider, WebViewActivity, etc.),
# and plugin consumer rules (flutter_inappwebview_android, jni, jni_flutter).
# Keep only the verified JNI/reflection seams that lack upstream consumer rules:

# shared_preferences_android 2.5.x looks up Pigeon $Companion classes by exact
# JNI name (`messages*.g.jni.dart`), while StringListResult$Companion omits @Keep.
-keep class io.flutter.plugins.sharedpreferences.**$Companion { *; }

# flutter_secure_storage resolves cipher enum constants by name via valueOf().
-keep enum com.it_nomads.fluttersecurestorage.ciphers.KeyCipherAlgorithm { *; }
-keep enum com.it_nomads.fluttersecurestorage.ciphers.StorageCipherAlgorithm { *; }

# jni_flutter references FlutterPluginBinding / ActivityPluginBinding by JVM
# descriptor in Dart-generated JNI bindings (`generated_plugin.dart`).
-keep class io.flutter.embedding.engine.plugins.FlutterPlugin$FlutterPluginBinding
-keep class io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding

# Kotlin metadata is not needed at runtime (no kotlin-reflect usage).
-dontwarn kotlin.**

# Flutter embedding references Play Core deferred-component classes
# optionally; they are absent outside Play Store builds.
-dontwarn com.google.android.play.core.**

# Keep attributes R8 strips that plugins/libraries may read reflectively.
-keepattributes *Annotation*
-keepattributes Signature
-keepattributes InnerClasses,EnclosingMethod
