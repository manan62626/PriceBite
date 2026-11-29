# Flutter & ML Kit Proguard rules
-keepattributes *Annotation*
-keepclassmembers class * {
    @com.google.mlkit.** *;
}
-dontwarn com.google.mlkit.vision.text.**
-dontwarn com.google.mlkit.**
