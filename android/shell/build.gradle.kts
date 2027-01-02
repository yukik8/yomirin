import java.util.Properties
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
  id("org.jetbrains.kotlin.jvm")
}

kotlin { compilerOptions { jvmTarget.set(JvmTarget.JVM_17) } }

// JVM の部品だが、動くのは端末の上。手元の JDK には、古い Android に無いものがある(例: ByteBuffer.get(位置, 配列) は Android 15 から)。
// lint は shell の中の版を見ないので、いちばん古い端末の部品(android.jar)だけに対して組み、無いものを使ったら組めないようにする。
val sdk = providers.environmentVariable("ANDROID_HOME").orElse(
  providers.fileContents(rootProject.layout.projectDirectory.file("local.properties")).asText
    .map { Properties().apply { load(it.reader()) }.getProperty("sdk.dir") },
).orElse("${System.getProperty("user.home")}/Library/Android/sdk")
val oldest = sdk.zip(providers.gradleProperty("yomirin.minSdk")) { dir, min -> "$dir/platforms/android-$min/android.jar" }
tasks.compileKotlin {
  compilerOptions.noJdk.set(true)
  doFirst { check(file(oldest.get()).exists()) { "${oldest.get()} が無い。sdkmanager \"platforms;android-…\" で入れる" } }
}
java {
  sourceCompatibility = JavaVersion.VERSION_17
  targetCompatibility = JavaVersion.VERSION_17
}

dependencies {
  // 核を動かす QuickJS(選んだ理由と数字は docs/design.md)
  implementation("io.github.dokar3:quickjs-kt:1.1.4")
  api("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.11.0")
  compileOnly("com.microsoft.onnxruntime:onnxruntime:1.28.0") // 本文の字を読む(NdlModel)。Android では onnxruntime-android(app の build.gradle.kts)
  testImplementation("com.microsoft.onnxruntime:onnxruntime:1.28.0")
  compileOnly(files(oldest)) // org.json も、端末に入っているものを使う
  testImplementation("org.json:json:20250517")
  testImplementation("junit:junit:4.13.2")
  testImplementation("org.xerial:sqlite-jdbc:3.50.3.0") // 記録の表を JVM でも本物の SQLite で通す
}

tasks.test {
  dependsOn(":copyWeb")
  inputs.dir(rootProject.layout.buildDirectory.dir("web-assets"))
  systemProperty("yomirin.web", rootProject.layout.buildDirectory.dir("web-assets/web").get().asFile.path)
  // Mac と同じ答えかを照らす表(Mac のテストも読む)
  rootProject.file("../tests/fixtures").let { inputs.dir(it); systemProperty("yomirin.fixtures", it.path) }
  rootProject.file("ocr-model/files").let { inputs.dir(it); systemProperty("yomirin.ocr", it.path) }
  maxHeapSize = "512m"
  testLogging { events("failed"); exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL }
}
