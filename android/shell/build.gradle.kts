import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
  id("org.jetbrains.kotlin.jvm")
}

kotlin { compilerOptions { jvmTarget.set(JvmTarget.JVM_17) } }
java {
  sourceCompatibility = JavaVersion.VERSION_17
  targetCompatibility = JavaVersion.VERSION_17
}

dependencies {
  // 核を動かす QuickJS(選んだ理由と数字は docs/design.md)
  implementation("io.github.dokar3:quickjs-kt:1.1.4")
  api("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.11.0")
  compileOnly("org.json:json:20250517") // Android では端末に入っているものを使う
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
  maxHeapSize = "512m"
  testLogging { events("failed"); exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL }
}
