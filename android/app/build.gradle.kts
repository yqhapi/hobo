plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.hobo.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.hobo.app"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // 真机 release/profile 默认开启 Impeller 以获得原生模糊、液态玻璃与超椭圆硬件加速；
        // debug 包在下方单独关掉，规避部分模拟器 Vulkan 驱动卡死问题。
        manifestPlaceholders["enableImpeller"] = "true"
    }

    val releaseKeystorePath = System.getenv("HOBO_KEYSTORE_PATH") ?: ""
    val releaseKeystoreFile =
        if (releaseKeystorePath.isNotEmpty()) file(releaseKeystorePath) else null
    val hasReleaseSigning =
        releaseKeystoreFile?.exists() == true &&
            !System.getenv("KEYSTORE_PASSWORD").isNullOrEmpty() &&
            !System.getenv("KEY_ALIAS").isNullOrEmpty() &&
            !System.getenv("KEY_PASSWORD").isNullOrEmpty()

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = releaseKeystoreFile
                storePassword = System.getenv("KEYSTORE_PASSWORD")
                keyAlias = System.getenv("KEY_ALIAS")
                keyPassword = System.getenv("KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        debug {
            manifestPlaceholders["enableImpeller"] = "false"
        }
        release {
            // 配置了固定发布签名（CI Secrets）时使用固定证书，否则回退模板 debug 签名。
            signingConfig = if (hasReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    testImplementation("junit:junit:4.13.2")
}
