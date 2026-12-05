package com.eazy.pos

import android.app.Activity
import android.app.AlertDialog
import android.app.Presentation
import android.content.Context
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.hardware.display.DisplayManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.TypedValue
import android.view.Display
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

internal class RearDisplayController(
    private val activity: Activity,
    messenger: BinaryMessenger,
) : DisplayManager.DisplayListener {
    private val displays = activity.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager
    private val channel = MethodChannel(messenger, "com.eazy.pos/customer_display")
    private var presentation: CustomerPresentation? = null
    private var preview: AlertDialog? = null
    private var order: RearOrder? = null
    private var owner: Int? = null
    private var started = false

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "update" -> {
                    owner = call.argument<Int>("owner")
                    val items = call.argument<List<Map<String, String>>>("items").orEmpty()
                    order = RearOrder(
                        call.argument<Boolean>("arabic") == true,
                        call.argument<String>("total").orEmpty(),
                        items,
                    )
                    refresh()
                    result.success(null)
                }
                "clear" -> {
                    if (owner == call.argument<Int>("owner")) {
                        owner = null
                        order = null
                        closePresentation()
                    }
                    result.success(null)
                }
                "isShowing" -> result.success(presentation?.isShowing == true)
                "preview" -> {
                    if (activity.isFinishing || activity.isDestroyed) {
                        result.success(false)
                    } else {
                        showPreview(call.argument<Boolean>("arabic") == true)
                        result.success(true)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    fun start() {
        if (started) return
        started = true
        displays.registerDisplayListener(this, Handler(Looper.getMainLooper()))
        refresh()
    }

    fun stop() {
        preview?.dismiss()
        preview = null
        if (!started) return
        started = false
        displays.unregisterDisplayListener(this)
        closePresentation()
    }

    fun dispose() {
        stop()
        channel.setMethodCallHandler(null)
        order = null
    }

    private fun closePresentation() {
        presentation?.dismiss()
        presentation = null
    }

    private fun showPreview(arabic: Boolean) {
        preview?.dismiss()
        val names = if (arabic) listOf("قهوة لاتيه", "كرواسون بالزبدة", "عصير برتقال")
            else listOf("Caffè latte", "Butter croissant", "Orange juice")
        val sample = RearOrder(
            arabic,
            "SAR 59.00",
            names.zip(listOf("2", "1", "1")).map { (name, quantity) ->
                mapOf("name" to name, "quantity" to quantity)
            },
        )
        val layout = CustomerDisplayLayout(activity)
        layout.render(sample)
        val metrics = activity.resources.displayMetrics
        val width = minOf((metrics.widthPixels * .94f).toInt(), (metrics.heightPixels * 1.20f).toInt())
        val content = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            addView(layout.view, LinearLayout.LayoutParams(-1, (width * .586f).toInt()))
        }
        preview = AlertDialog.Builder(activity)
            .setTitle(if (arabic) "معاينة شاشة العميل" else "Rear display preview")
            .setView(content)
            .setPositiveButton(android.R.string.ok, null)
            .create().apply {
                show()
                window?.setLayout(width, -2)
            }
    }

    private fun refresh() {
        val snapshot = order ?: return
        if (!started) return
        val rear = displays.getDisplays(DisplayManager.DISPLAY_CATEGORY_PRESENTATION)
            .firstOrNull { it.displayId != Display.DEFAULT_DISPLAY && it.isValid }
        if (rear == null) {
            closePresentation()
            return
        }
        val existing = presentation
        if (existing != null && existing.display.displayId == rear.displayId && existing.isShowing) {
            existing.render(snapshot)
            return
        }
        closePresentation()
        try {
            presentation = CustomerPresentation(activity, rear, snapshot).apply { show() }
        } catch (_: android.view.WindowManager.InvalidDisplayException) {
            // The display can disconnect between enumeration and opening.
        }
    }

    override fun onDisplayAdded(displayId: Int) = refresh()
    override fun onDisplayRemoved(displayId: Int) = refresh()
    override fun onDisplayChanged(displayId: Int) = refresh()
}

private data class RearOrder(
    val arabic: Boolean,
    val total: String,
    val items: List<Map<String, String>>,
)

private class CustomerPresentation(
    activity: Activity,
    display: Display,
    private val initialOrder: RearOrder,
) : Presentation(activity, display) {
    private lateinit var layout: CustomerDisplayLayout

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window?.apply {
            addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON or
                android.view.WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE)
            decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_FULLSCREEN or
                View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
        }
        layout = CustomerDisplayLayout(context)
        setContentView(layout.view)
        render(initialOrder)
    }

    fun render(order: RearOrder) = layout.render(order)
}

private class CustomerDisplayLayout(private val context: Context) {
    val view: LinearLayout
    private lateinit var heading: TextView
    private lateinit var rows: LinearLayout
    private lateinit var totalLabel: TextView
    private lateinit var total: TextView
    private val ink = Color.rgb(21, 35, 42)
    private val muted = Color.rgb(78, 99, 108)
    private val white = Color.WHITE

    init {
        view = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(dp(20), dp(20), dp(20), dp(20))
            setBackgroundColor(Color.rgb(240, 245, 246))
        }
        val cart = panel(white)
        heading = label(26f, ink, true)
        cart.addView(heading)
        rows = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        cart.addView(ScrollView(context).apply { addView(rows) },
            LinearLayout.LayoutParams(-1, 0, 1f))
        view.addView(cart, LinearLayout.LayoutParams(0, -1, 3f).apply {
            marginEnd = dp(14)
        })
        val summary = panel(Color.rgb(12, 87, 81)).apply { gravity = Gravity.CENTER }
        totalLabel = label(21f, white, false).apply { gravity = Gravity.CENTER }
        total = label(46f, white, true).apply {
            gravity = Gravity.CENTER
            textDirection = View.TEXT_DIRECTION_LTR
            maxLines = 1
            if (android.os.Build.VERSION.SDK_INT >= 26) {
                setAutoSizeTextTypeUniformWithConfiguration(14, 46, 1, TypedValue.COMPLEX_UNIT_SP)
            }
        }
        summary.addView(totalLabel, LinearLayout.LayoutParams(-1, -2))
        summary.addView(total, LinearLayout.LayoutParams(-1, -2))
        view.addView(summary, LinearLayout.LayoutParams(0, -1, 2f))
    }

    fun render(order: RearOrder) {
        view.layoutDirection = if (order.arabic) View.LAYOUT_DIRECTION_RTL else View.LAYOUT_DIRECTION_LTR
        heading.text = if (order.arabic) "طلبك" else "Your order"
        totalLabel.text = if (order.arabic) "الإجمالي" else "Total"
        total.text = order.total
        rows.removeAllViews()
        if (order.items.isEmpty()) {
            rows.addView(label(19f, muted, false).apply {
                text = if (order.arabic) "بانتظار الطلب" else "Waiting for your order"
                setPadding(0, dp(16), 0, 0)
            })
        }
        for (item in order.items) {
            val row = LinearLayout(context).apply {
                gravity = Gravity.CENTER_VERTICAL
                setPadding(0, dp(10), 0, dp(10))
            }
            row.addView(label(19f, ink, false).apply { text = item["name"] },
                LinearLayout.LayoutParams(0, -2, 1f))
            row.addView(label(18f, muted, true).apply {
                text = "×${item["quantity"]}"
                textDirection = View.TEXT_DIRECTION_LTR
            })
            rows.addView(row)
            rows.addView(View(context).apply { setBackgroundColor(Color.rgb(225, 233, 235)) },
                LinearLayout.LayoutParams(-1, dp(1)))
        }
    }

    private fun panel(color: Int) = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(18), dp(18), dp(18), dp(18))
        background = GradientDrawable().apply {
            setColor(color)
            cornerRadius = dp(16).toFloat()
        }
    }

    private fun label(size: Float, color: Int, bold: Boolean) = TextView(context).apply {
        setTextSize(TypedValue.COMPLEX_UNIT_SP, size)
        setTextColor(color)
        if (bold) setTypeface(typeface, Typeface.BOLD)
    }

    private fun dp(value: Int) = (value * context.resources.displayMetrics.density).toInt()
}
