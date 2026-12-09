
plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.subscribermanager.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.subscribermanager.app"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // مفتاح توقيع ثابت: حتى تتحدّث النسخ فوق بعض ويشتغل تسجيل Google
    signingConfigs {
        create("wakeel") {
            // المفتاح الأصلي لا يُحفظ في المستودع. يُمرَّر عبر متغيرات بيئة (محلياً أو أسرار CI):
            //   MILANO_KEYSTORE_PATH, MILANO_KEYSTORE_PASSWORD, MILANO_KEY_ALIAS (افتراضي wakeel), MILANO_KEY_PASSWORD
            // وإن لم تُضبط يبقى المسار القديم android/app/wakeel-release.keystore (ملف محلي خارج Git).
            val ksPath = System.getenv("MILANO_KEYSTORE_PATH")
            storeFile = if (ksPath != null) file(ksPath) else file("wakeel-release.keystore")
            storePassword = System.getenv("MILANO_KEYSTORE_PASSWORD") ?: ""
            keyAlias = System.getenv("MILANO_KEY_ALIAS") ?: "wakeel"
            keyPassword = System.getenv("MILANO_KEY_PASSWORD") ?: ""
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("wakeel")
            // بدون R8: يمنع كرش المكتبات (الإشعارات/Gson) في نسخة الريليز
            isMinifyEnabled = false
            isShrinkResources = false
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    implementation("androidx.work:work-runtime-ktx:2.9.1")
}

flutter {
    source = "../.."
}
