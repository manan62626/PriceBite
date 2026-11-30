# Flutter & PriceBite Proguard rules
-keep class com.pricebite.pricebite.** { *; }
-keep class androidx.core.content.FileProvider { *; }
-keepattributes *Annotation*
-keepclassmembers class * {
    @com.google.mlkit.** *;
}
-dontwarn com.google.mlkit.vision.text.**
-dontwarn com.google.mlkit.**
