plugins {
    id("com.android.application")
}

android {
    namespace = "ai.opencode.pad"
    compileSdk = 34

    defaultConfig {
        applicationId = "ai.opencode.pad"
        minSdk = 24
        targetSdk = 34
        versionCode = 5
        versionName = "1.4"
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            // Для личной установки release подписывается debug-ключом.
            // Для публикации замени на свой keystore.
            signingConfig = signingConfigs.getByName("debug")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}
