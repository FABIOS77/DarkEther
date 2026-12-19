# DarkEther R8 / ProGuard rules
# Prevents release shrinking/obfuscation from breaking youtubedl-android,
# embedded FFmpeg, reflective ZIP extraction (ExtraFieldUtils / AsiExtraField),
# Jackson JSON reflection, audio_service, HyperIsland-ToolKit, and Kotlin bridges.

-keep class com.yausername.** { *; }
-keep class org.apache.commons.compress.** { *; }
-keep class org.apache.commons.io.** { *; }
-keep class com.fasterxml.jackson.** { *; }
-keep class com.darkether.darkether.** { *; }
-keep class com.ryanheise.audioservice.** { *; }
-keep class io.github.d4viddf.hyperisland_kit.** { *; }

-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod,Exceptions

-dontwarn com.yausername.**
-dontwarn org.apache.commons.compress.**
-dontwarn org.apache.commons.io.**
-dontwarn com.fasterxml.jackson.**
-dontwarn com.ryanheise.audioservice.**
-dontwarn io.github.d4viddf.hyperisland_kit.**
-dontwarn javax.naming.**
-dontwarn java.nio.file.**
-dontwarn javax.xml.stream.**
