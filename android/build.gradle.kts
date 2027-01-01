plugins {
  id("com.android.application") version "8.11.0" apply false
  id("org.jetbrains.kotlin.android") version "2.4.21" apply false
  id("org.jetbrains.kotlin.jvm") version "2.4.21" apply false
}

// 核を1つのスクリプトにまとめ、核と画面の JS を web/ に写す(Mac と同じ手順・mac/scripts/copy-web.sh)
val repo = rootDir.parentFile
tasks.register<Exec>("copyWeb") {
  val out = layout.buildDirectory.dir("web-assets")
  inputs.dir(repo.resolve("extension/src"))
  inputs.dir(repo.resolve("extension/assets"))
  inputs.dir(repo.resolve("apps/shared"))
  inputs.dir(repo.resolve("mac/scripts"))
  inputs.file(repo.resolve("tools/apps/bundle.mjs"))
  outputs.dir(out)
  commandLine("bash", repo.resolve("mac/scripts/copy-web.sh").path, out.get().dir("web").asFile.path)
}
