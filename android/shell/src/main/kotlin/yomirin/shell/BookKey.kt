// 本の鍵の元「site:正規化した書名」(核が SHA-256 して page_id にする)。Mac の BookWindow.key・ReadingApps.normalize
// (#74)と同じ字になるようにする。違う字になると、同じ本が別の本として記録される。
//
// ここは渡された書名(いまは本人が選んだもの・BookChoice)を鍵にするだけで、書名が無ければ鍵を作らない
// (仮の書名や「不明な本」でまとめると、別の本の記録が混ざり、後から分けられない)。

package yomirin.shell

import java.text.Normalizer
import java.util.Locale

object BookKey {
  /** 鍵の元。書名が無い・空白だけなら null(呼ぶ側は、核に本として渡さない)。 */
  fun of(app: ReadingApp, title: String?): String? {
    val t = if (app.site == KINDLE) readLetters(title ?: return null) else normalize(title ?: return null)
    return if (t.isEmpty()) null else "${app.site}:$t"
  }

  /**
   * 書名の正規化: NFKC → 前後の空白を落とす → 続く空白を1つに → 小文字。
   * 空白の範囲と小文字の直し方は、実行する所(JVM・Android)の正規表現や lowercase() に任せず、Swift の結果に合わせて
   * ここに書く: JVM の \s は全角空白を含まず、lowercase() は語の終わりの Σ を ς にする(Swift は σ)。
   */
  fun normalize(title: String): String {
    val s = Normalizer.normalize(title, Normalizer.Form.NFKC)
    var from = 0
    var to = s.length
    while (from < to && isTrimmed(s[from])) from++
    while (to > from && isTrimmed(s[to - 1])) to--

    val out = StringBuilder(to - from)
    var i = from
    while (i < to) {
      if (isSpace(s[i])) {
        while (i < to && isSpace(s[i])) i++
        out.append(' ')
        continue
      }
      val cp = s.codePointAt(i)
      val n = Character.charCount(cp)
      out.append(s.substring(i, i + n).lowercase(Locale.ROOT))
      i += n
    }
    return out.toString()
  }

  /**
   * Kindle の書名の正規化(Mac の ReadingApps.readLetters)。Mac の Kindle は画面の字を読み取った書名なので、読むたびに揺れる2つ
   * (空白の有無・形が同じ「一」と「ー」)を無視する。ここも同じにしないと、同じ本が Mac と別の鍵になる。
   */
  fun readLetters(title: String): String = normalize(title).replace(" ", "").replace('一', 'ー')

  private const val KINDLE = "kindle"

  /** Swift の正規表現の \s にあたる字(Mac の normalize に通して確かめた表が book-keys.tsv)。 */
  private fun isSpace(c: Char): Boolean = when (c) {
    in '\u0009'..'\u000D', '\u0020', '\u0085', '\u00A0', '\u1680', in '\u2000'..'\u200A',
    '\u2028', '\u2029', '\u202F', '\u205F', '\u3000',
    -> true
    else -> false
  }

  /** Swift の whitespacesAndNewlines にあたる字。幅の無い空白(U+200B)は、端では落ちるが、中では残る。 */
  private fun isTrimmed(c: Char): Boolean = isSpace(c) || c == '\u200B'
}
