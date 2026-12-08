pluginManagement {
    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "9.3.1" apply false
    // No module declares KGP. In the current legacy mode (gradle.properties)
    // Flutter applies it from this classpath; under built-in Kotlin it still
    // sets the Kotlin version (AGP alone embeds an older one: 2.2.10 in AGP
    // 9.1, below Flutter's 2.2.20 minimum), so keep it when flipping
    // builtInKotlin. Versions follow the Flutter 3.50.2 template.
    id("org.jetbrains.kotlin.android") version "2.4.20" apply false
}

include(":app")
