// アプリの最初の画面(#78): 許可・見張りの入り切り・いま読む本・ダッシュボードへ。言葉と色は docs/style.md の「静」。

package yomirin.app

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.content.Context
import android.content.Intent
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Bundle
import android.provider.Settings
import android.util.Log
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.view.WindowInsets
import android.view.inputmethod.InputMethodManager
import android.widget.ArrayAdapter
import android.widget.AutoCompleteTextView
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.Switch
import android.widget.TextView
import android.widget.Toast
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.takeWhile
import kotlinx.coroutines.launch
import yomirin.shell.ReadingApp

class MainActivity : Activity() {
  private val ui = CoroutineScope(SupervisorJob() + Dispatchers.Main + CoroutineExceptionHandler { _, e -> Log.e("yomirin", "画面の頼みを果たせない: ${e.javaClass.simpleName}") })
  private lateinit var column: LinearLayout
  private var watching: Job? = null

  override fun onCreate(saved: Bundle?) {
    super.onCreate(saved)
    column = LinearLayout(this).apply {
      orientation = LinearLayout.VERTICAL
      setPadding(dp(20), dp(20), dp(20), dp(28))
    }
    setContentView(
      ScrollView(this).apply {
        addView(column)
        setOnApplyWindowInsetsListener { v, insets ->
          val i = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout() or WindowInsets.Type.ime())
          v.setPadding(i.left, i.top, i.right, i.bottom)
          WindowInsets.CONSUMED
        }
      },
    )
  }

  // 許可は設定の画面で替わるので、戻るたびに作り直す
  override fun onResume() {
    super.onResume()
    watching = ui.launch { build() }
  }

  override fun onPause() {
    watching?.cancel()
    super.onPause()
  }

  override fun onDestroy() {
    ui.cancel()
    super.onDestroy()
  }

  override fun onRequestPermissionsResult(code: Int, names: Array<out String>, results: IntArray) {
    watching?.cancel()
    watching = ui.launch { build() }
  }

  private suspend fun build() {
    val (onboarded, books) = try {
      shell.run { it.onboarded() } to shell.apps.all.map { Triple(it, shell.chosen(it), shell.known(it)) }
    } catch (e: CancellationException) {
      throw e
    } catch (e: Exception) {
      return failed()
    }
    if (shell.state.value.failed != null) return failed() // 起動はできたが、記録の一部が読めない
    val d = shell.device
    column.removeAllViews()
    column.addView(text("よみりん", 24f, bold = true))
    val status = text("", 14f, color = R.color.muted).also { column.addView(it, below(4)) }

    if (!onboarded) card("はじめに") {
      addView(text("4つの質問に答えて、目標を選びます。計測はそのあとから。", 14f))
      addView(button("はじめる", main = true) { startActivity(PageActivity.intent(this@MainActivity, PageActivity.ONBOARDING)) }, below(12))
    }

    if (!d.canSeeUsage() || !d.canNotify() || !d.canOverlay()) card("許可") {
      if (!d.canSeeUsage()) permission("使用状況へのアクセス", "読書アプリが前にあるかを見る。ほかのアプリの名前は残さない") {
        startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS))
      }
      if (!d.canNotify()) permission("通知", "「計測しますか?」と、「読む」「終える」を出す") {
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
      }
      if (!d.canOverlay()) permission("他のアプリの上に重ねて表示", "計測中に、読書アプリの画面に触れたかを見る(どこに触れたかは分からない)。無いと、計測を始められない") {
        startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName")))
      }
    }

    card("いま読む本") {
      addView(text("読書アプリで開く本の書名。ここで選んだ本として記録する。", 14f, color = R.color.muted))
      for ((app, title, known) in books) {
        if (!d.installed(app.packages)) continue
        chooser(app, title, known)
      }
      if (books.none { d.installed(it.first.packages) }) addView(text("読書アプリ(Kindle・Google Play ブックス)が入っていません", 14f), below(12))
    }

    card("見張り") {
      @Suppress("UseSwitchCompatOrMaterialCode") // androidx.appcompat を足さない
      addView(
        Switch(this@MainActivity).apply {
          text = "読書アプリを開いたら、計測するかをたずねる"
          textSize = 15f
          setTextColor(getColor(R.color.ink))
          isChecked = shell.state.value.watching
          isEnabled = isChecked || (d.canSeeUsage() && d.canNotify() && d.canOverlay()) // 許可を切ったあとでも、止めることはできる
          setOnCheckedChangeListener { _, on -> WatchService.set(this@MainActivity, on) }
        },
        LinearLayout.LayoutParams(MATCH_PARENT, dp(48)),
      )
    }

    val end = button("終える") { ui.launch { shell.end()?.let(::say) } }
    column.addView(end, below(16))
    column.addView(button("ダッシュボード") { startActivity(PageActivity.intent(this, PageActivity.DASHBOARD)) }, below(10))

    shell.state.takeWhile { it.failed == null }.collect { s ->
      end.visibility = if (s.measuring != null) View.VISIBLE else View.GONE
      status.text = when {
        s.measuring != null -> "「${s.measuring}」を計測中"
        s.watching -> "読書アプリを待っています"
        else -> "見張りは止まっています"
      }
    }
    failed()
  }

  /** 起動できなかった・記録を読めなかった。やり直しの口だけを出す。 */
  private fun failed() {
    val broken = shell.state.value.failed == Shell.Failure.BROKEN
    column.removeAllViews()
    column.addView(text("よみりん", 24f, bold = true))
    card(if (broken) "記録のファイルが壊れています" else if (shell.state.value.failed != null) "起動できませんでした" else "記録を読めませんでした") {
      if (broken) addView(text("記録を開けないか、一部を読めません。ファイルは消さずに、そのまま残してあります。", 14f), below(4))
      addView(button("もう一度", main = true) { again { shell.retry() } }, below(12))
      if (broken) addView(
        button("空の記録で始める") {
          AlertDialog.Builder(this@MainActivity).setTitle("空の記録で始めますか?")
            .setMessage("壊れたファイルは、別の名前でこの端末に残します。これまでの記録は、画面に出なくなります。")
            .setPositiveButton("始める") { _, _ -> again { shell.startOver() } }.setNegativeButton("やめる", null).show()
        },
        below(8),
      )
    }
  }

  private fun again(body: suspend () -> Unit) {
    watching?.cancel()
    watching = ui.launch {
      try {
        body()
      } catch (e: CancellationException) {
        throw e
      } catch (e: Exception) {
        say("できませんでした。もう一度押してください")
      }
      build()
    }
  }

  private fun say(message: String) = Toast.makeText(this, message, Toast.LENGTH_SHORT).show()

  private fun LinearLayout.chooser(app: ReadingApp, title: String?, known: List<String>) {
    addView(text(app.name, 13f, color = R.color.caramel_deep, bold = true), below(14))
    val field = AutoCompleteTextView(this@MainActivity).apply {
      hint = "書名"
      setText(title.orEmpty())
      setSingleLine()
      threshold = 0
      contentDescription = "${app.name} で読む本の書名"
      setAdapter(ArrayAdapter(this@MainActivity, android.R.layout.simple_dropdown_item_1line, known))
      setOnClickListener { if (known.isNotEmpty()) showDropDown() }
    }
    addView(field, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT))
    addView(
      button("この本にする") {
        val name = field.text.toString().trim()
        ui.launch {
          try {
            shell.choose(app, name)
          } catch (e: CancellationException) {
            throw e
          } catch (e: Exception) {
            return@launch say("選べませんでした。もう一度押してください")
          }
          getSystemService(InputMethodManager::class.java).hideSoftInputFromWindow(field.windowToken, 0)
          field.clearFocus()
          say(if (name.isEmpty()) "選んでいない状態に戻しました" else "「$name」にしました")
        }
      },
      below(4),
    )
  }

  private fun LinearLayout.permission(name: String, why: String, ask: () -> Unit) {
    addView(text(name, 15f, bold = true), below(12))
    addView(text(why, 13f, color = R.color.muted), below(2))
    addView(button("許可する", main = true, onClick = ask), below(6))
  }

  // MARK: 部品

  private fun card(title: String, body: LinearLayout.() -> Unit) {
    val c = LinearLayout(this).apply {
      orientation = LinearLayout.VERTICAL
      setPadding(dp(16), dp(14), dp(16), dp(16))
      background = GradientDrawable().apply {
        setColor(getColor(R.color.paper))
        cornerRadius = dp(16).toFloat()
        setStroke(1, getColor(R.color.faint))
      }
      addView(text(title, 16f, bold = true))
      body()
    }
    column.addView(c, below(16))
  }

  private fun text(s: String, size: Float, color: Int = R.color.ink, bold: Boolean = false) = TextView(this).apply {
    text = s
    textSize = size
    setTextColor(getColor(color))
    if (bold) typeface = Typeface.DEFAULT_BOLD
  }

  private fun button(label: String, main: Boolean = false, onClick: () -> Unit) = Button(this).apply {
    text = label
    isAllCaps = false
    textSize = 15f
    stateListAnimator = null
    setTextColor(getColor(if (main) R.color.paper else R.color.caramel_deep))
    background = GradientDrawable().apply {
      setColor(getColor(if (main) R.color.caramel_deep else R.color.paper))
      cornerRadius = dp(24).toFloat()
      if (!main) setStroke(dp(1), getColor(R.color.caramel_pale))
    }
    setOnClickListener { onClick() }
  }

  private fun below(top: Int) = LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply { topMargin = dp(top) }

  private fun Context.dp(n: Int) = (n * resources.displayMetrics.density).toInt()
}
