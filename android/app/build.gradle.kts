plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("dev.flutter.flutter-gradle-plugin")
    id("com.google.gms.google-services") // ถ้าใช้ Firebase
}

android {
    // 👇 ใส่ namespace ให้ตรงกับ package ของคุณ
    namespace = "com.example.flutter_application_2"

    compileSdk = 35

    defaultConfig {
        applicationId = "com.example.flutter_application_2" // ให้ตรงกับ namespace หรือค่าที่คุณใช้จริง
        minSdk = 23
        targetSdk = 35
        versionCode = 1
        versionName = "1.0"
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
}
