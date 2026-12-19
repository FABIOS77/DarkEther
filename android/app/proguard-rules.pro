# DarkEther R8 / ProGuard rules
# Prevents release obfuscation/shrinking from breaking youtubedl-android,
# embedded FFmpeg, Jackson JSON reflection, audio_service, and Kotlin channels.

-keep class com.yausername.** { *; }
-keep class com.fasterxml.jackson.** { *; }
-keep class com.darkether.darkether.** { *; }
-keep class com.ryanheise.audioservice.** { *; }

-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod,Exceptions

-dontwarn com.yausername.**
-dontwarn com.fasterxml.jackson.**
-dontwarn org.apache.commons.**
-dontwarn com.ryanheise.audioservice.**
-dontwarn javax.xml.stream.**
