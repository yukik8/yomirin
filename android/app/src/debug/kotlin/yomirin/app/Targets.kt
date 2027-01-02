package yomirin.app

import yomirin.shell.ReadingApp

/**
 * 開発版だけの、読書アプリの代わり。Kindle と Play ブックスはエミュレータに入れられないので、Chrome を読書アプリとみなして通しで確かめる。
 * site の books は本棚に出すための借りもの(Mac では Apple Books の語。Android には無い)。
 */
internal val TEST_TARGETS = listOf(
  ReadingApp("books", setOf("com.android.chrome"), "Chrome(開発版の試し)"),
  ReadingApp("pages", setOf("io.github.yukik8.yomirin.debug.test"), "めくりの試し"), // 通しのテストの PagesActivity(#79)
)
