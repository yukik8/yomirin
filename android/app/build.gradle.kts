import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
  id("com.android.application")
  id("org.jetbrains.kotlin.android")
}

android {
  namespace = "yomirin.app"
  compileSdk = 36
  defaultConfig {
    applicationId = "io.github.yukik8.yomirin"
    // 端末の SQLite で RETURNING(3.35 から)を使う(apps/shared/sqlite-ports.js)。Android 14 の SQLite は 3.39、13 は 3.32
    minSdk = providers.gradleProperty("yomirin.minSdk").get().toInt()
    targetSdk = 36
    versionCode = 1
    versionName = "0.1.0"
    testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
  }
  buildFeatures { buildConfig = true }
  buildTypes {
    debug {
      applicationIdSuffix = ".debug" // 開発版の記録を、ふだん使う版の記録と混ぜない
      ndk { abiFilters += listOf("arm64-v8a", "x86_64") } // 字を読む部品が大きいので、使う分だけ入れる
    }
    release { isMinifyEnabled = false }
  }
  compileOptions {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
  }
  // 本文の字を読むモデル(ocr-model/)。出す版には、計測につなぐまで入れない
  sourceSets.getByName("debug").assets.srcDir("../ocr-model/files")
  androidResources { noCompress += "onnx" } // 広げて写さずに、そのまま開く
  lint {
    warningsAsErrors = false
    abortOnError = true
  }
}

kotlin { compilerOptions { jvmTarget.set(JvmTarget.JVM_17) } }

// 核と画面の JS を、同梱のファイル(assets/web/)にする
abstract class WebAssets : Sync() {
  @get:OutputDirectory
  abstract val out: DirectoryProperty
}
val copyWeb = rootProject.tasks.named("copyWeb")
androidComponents.onVariants { v ->
  val task = tasks.register<WebAssets>("${v.name}WebAssets") {
    from(copyWeb)
    out.convention(layout.buildDirectory.dir("generated/web/${v.name}"))
    into(out)
  }
  v.sources.assets?.addGeneratedSourceDirectory(task, WebAssets::out)
}

dependencies {
  implementation(project(":shell"))
  implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.11.0")
  debugImplementation("com.microsoft.onnxruntime:onnxruntime-android:1.28.0") // 統計の送信が入る前の版。上げるときは中身を見直す
  androidTestImplementation("androidx.test:runner:1.6.2")
  androidTestImplementation("androidx.test.ext:junit:1.2.1")
  androidTestImplementation("androidx.test.uiautomator:uiautomator:2.3.0")
}
