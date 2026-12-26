package com.example.piliplus

import android.content.Context
import android.view.accessibility.AccessibilityManager
import android.view.accessibility.AccessibilityManager.TouchExplorationStateChangeListener
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel

/**
 * 触摸浏览（读屏）是否开启。引擎的 accessibleNavigation 在任意无障碍服务
 * 读取界面节点时即为 true，不能据此判断
 */
object TouchExploration : EventChannel.StreamHandler {
    private const val EVENT_CHANNEL = "com.example.piliplus/touch_exploration"

    private lateinit var manager: AccessibilityManager
    private var listener: TouchExplorationStateChangeListener? = null

    fun register(context: Context, engine: FlutterEngine) {
        manager = context.applicationContext
            .getSystemService(Context.ACCESSIBILITY_SERVICE) as AccessibilityManager
        EventChannel(engine.dartExecutor.binaryMessenger, EVENT_CHANNEL).setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        onCancel(null)
        events.success(manager.isTouchExplorationEnabled)
        listener = TouchExplorationStateChangeListener(events::success)
            .also(manager::addTouchExplorationStateChangeListener)
    }

    override fun onCancel(arguments: Any?) {
        listener?.let(manager::removeTouchExplorationStateChangeListener)
        listener = null
    }
}
