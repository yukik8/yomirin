// よみりんの Android アプリ(#78)。:shell は端末に触らない判定と核の動かし方(JVM でテストする)、:app は端末の口と画面。
pluginManagement {
  repositories {
    google()
    mavenCentral()
    gradlePluginPortal()
  }
}
dependencyResolutionManagement {
  repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
  repositories {
    google()
    mavenCentral()
  }
}
rootProject.name = "yomirin"
include(":shell", ":app")
