// 前のアプリが読書アプリかを、パッケージ名だけで見分ける(#78)。Mac の ReadingApps.swift(#74)にあたる。
// Mac と違い、Android では窓の題が取れない。分かるのは「読書アプリが前か」までで、本を開いているか・どの本かは
// ここでは分からない(本棚の画面かもしれない)。だから「本」とは呼ばない。

package yomirin.shell

/**
 * 読書アプリ。[site] は核の session.site と記録に入る決まった語(extension/src/core/library.js の APP_BOOK が、本の鍵として
 * 見分ける語でもある)。[name] は本人に見せる名前。
 */
class ReadingApp(val site: String, packages: Set<String>, val name: String = site) {
  val packages: Set<String> = packages.toSet()

  init {
    require(SITE.matches(site)) { "site は小文字の英字と _ だけ" }
    require(this.packages.isNotEmpty() && this.packages.none { it.isBlank() }) { "パッケージ名が無い" }
  }

  override fun toString(): String = "ReadingApp($site)"

  private companion object {
    val SITE = Regex("[a-z]+(_[a-z]+)*")
  }
}

/** 読書アプリの表。 */
class ReadingApps(val all: List<ReadingApp>) {
  private val byPackage: Map<String, ReadingApp> = buildMap {
    for (app in all) for (p in app.packages) require(put(p, app) == null) { "同じパッケージ名が2回ある" }
  }

  init {
    require(all.map { it.site }.toSet().size == all.size) { "同じ site が2回ある" }
  }

  /** 読書アプリでなければ null。完全に同じ名前だけ(前方一致・大文字小文字の違いは、別のアプリとみなす)。 */
  fun find(packageName: String?): ReadingApp? = packageName?.let(byPackage::get)

  fun bySite(site: String): ReadingApp? = all.firstOrNull { it.site == site }

  /** 核に渡す窓の番号。Android に窓の番号は無いので、読書アプリ1つを1つの窓とみなす。 */
  fun windowId(app: ReadingApp): Int = all.indexOf(app) + 1

  companion object {
    /** 本物の読書アプリ。名前はどちらもストアの ID(端末に入れて前に出るところは、まだ確かめていない)。 */
    val REAL = listOf(
      ReadingApp("kindle", setOf("com.amazon.kindle"), "Kindle"),
      ReadingApp("play_books", setOf("com.google.android.apps.books"), "Google Play ブックス"),
    )
  }
}
