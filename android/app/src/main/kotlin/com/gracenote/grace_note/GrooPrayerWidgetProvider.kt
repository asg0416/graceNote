package com.gracenote.grace_note

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.os.Build
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.graphics.Color
import android.net.Uri
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetPlugin
import es.antonborri.home_widget.HomeWidgetProvider
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Locale
import java.util.TimeZone

/**
 * Renders the public, authenticated Flutter cache. This provider never has a
 * Supabase token and never writes an interaction directly.
 */
class GrooPrayerWidgetProvider : HomeWidgetProvider() {
  override fun onReceive(context: Context, intent: Intent) {
    if (intent.action == ACTION_NEXT || intent.action == ACTION_PREVIOUS) {
      val data = HomeWidgetPlugin.getData(context)
      if (!data.getBoolean("prayer_widget_enabled", false)) return
      val offset = (data.all[ROTATION_OFFSET] as? Number)?.toInt() ?: 0
      data.edit().putInt(ROTATION_OFFSET, offset + if (intent.action == ACTION_NEXT) 1 else -1).apply()
      val manager = AppWidgetManager.getInstance(context)
      onUpdate(context, manager, manager.getAppWidgetIds(ComponentName(context, javaClass)), data)
      return
    }
    if (intent.action == ACTION_PRAY_TODAY) {
      val widgetData = HomeWidgetPlugin.getData(context)
      normalizeWeek(widgetData)
      markTodayLocally(widgetData)
      run {
        val manager = AppWidgetManager.getInstance(context)
        val ids = manager.getAppWidgetIds(
            ComponentName(context, GrooPrayerWidgetProvider::class.java),
        )
        onUpdate(context, manager, ids, widgetData)
      }
      return
    }
    if (intent.action == ACTION_SHOW_LATEST || intent.action == ACTION_SHOW_CURRENT) {
      val widgetData = HomeWidgetPlugin.getData(context)
      normalizeWeek(widgetData)
      widgetData.edit()
          .putBoolean(SHOW_LATEST_KEY, intent.action == ACTION_SHOW_LATEST)
          .apply()
      val manager = AppWidgetManager.getInstance(context)
      val ids = manager.getAppWidgetIds(
          ComponentName(context, GrooPrayerWidgetProvider::class.java),
      )
      onUpdate(context, manager, ids, widgetData)
      return
    }
    super.onReceive(context, intent)
  }

  private fun normalizeWeek(data: SharedPreferences) {
    val payload = runCatching { JSONObject(data.getString("prayer_widget_payload", null) ?: return) }.getOrNull() ?: return
    val calendar = Calendar.getInstance(TimeZone.getTimeZone("Asia/Seoul"))
    calendar.add(Calendar.DAY_OF_MONTH, -(calendar.get(Calendar.DAY_OF_WEEK) - 1))
    val format = SimpleDateFormat("yyyy-MM-dd", Locale.US).apply { timeZone = calendar.timeZone }
    val current = format.format(calendar.time)
    val stored = payload.optString("week_start")
    if (stored.isBlank() || stored >= current) return
    val entries = payload.optJSONArray("entries")
    if (entries != null && entries.length() > 0) {
      payload.put("latest_preview", JSONObject().put("week_start", stored)
          .put("week_label", payload.optString("week_label"))
          .put("entries", entries).put("has_more", false))
    }
    payload.put("week_start", current).put("week_label", "이번 주")
        .put("entries", JSONArray()).put("days", JSONArray(List(7) { false }))
    data.edit().putString("prayer_widget_payload", payload.toString())
        .putBoolean(SHOW_LATEST_KEY, false).apply()
  }

  private fun markTodayLocally(widgetData: SharedPreferences): Boolean {
    if (!widgetData.getBoolean("prayer_widget_enabled", false)) {
      return false
    }
    val json = runCatching {
      JSONObject(widgetData.getString("prayer_widget_payload", null) ?: return false)
    }.getOrNull() ?: return false
    val profileId = json.optString("profile_id", "")
    if (profileId.isBlank()) return false

    val seoul = Calendar.getInstance(TimeZone.getTimeZone("Asia/Seoul"))
    val todayIndex = seoul.get(Calendar.DAY_OF_WEEK) - 1
    val dateFormat = SimpleDateFormat("yyyy-MM-dd", Locale.US).apply {
      timeZone = TimeZone.getTimeZone("Asia/Seoul")
    }
    val todayText = dateFormat.format(seoul.time)
    seoul.add(Calendar.DAY_OF_MONTH, -todayIndex)
    val weekStart = dateFormat.format(seoul.time)
    if (json.optString("week_start") != weekStart) return false

    val currentEntries = json.optJSONArray("entries")
    val hasCurrent = currentEntries != null && currentEntries.length() > 0
    val entries = if (!hasCurrent && widgetData.getBoolean(SHOW_LATEST_KEY, false)) {
      json.optJSONObject("latest_preview")?.optJSONArray("entries")
    } else {
      currentEntries
    } ?: return false
    if (entries.length() == 0) return false

    val pending = runCatching {
      JSONArray(widgetData.getString(PENDING_DAYS_KEY, "[]"))
    }.getOrDefault(JSONArray())
    val days = json.optJSONArray("days") ?: JSONArray().also { json.put("days", it) }
    while (days.length() < 7) days.put(false)
    val checked = !days.optBoolean(todayIndex, false)
    val updatedPending = JSONArray()
    for (index in 0 until pending.length()) {
      val item = pending.optJSONObject(index) ?: continue
      if (item.optString("day_date") != todayText) updatedPending.put(item)
    }
    if (updatedPending.length() >= 14) return false
    updatedPending.put(JSONObject()
        .put("profile_id", profileId)
        .put("week_start", weekStart)
        .put("day_date", todayText)
        .put("checked", checked))
    days.put(todayIndex, checked)
    widgetData.edit()
        .putString("prayer_widget_payload", json.toString())
        .putString(PENDING_DAYS_KEY, updatedPending.toString())
        .apply()
    return true
  }

  override fun onUpdate(
      context: Context,
      appWidgetManager: AppWidgetManager,
      appWidgetIds: IntArray,
      widgetData: SharedPreferences,
  ) {
    normalizeWeek(widgetData)
    appWidgetIds.forEach { widgetId ->
      val views = RemoteViews(context.packageName, R.layout.groo_prayer_widget)
      val openPrayer = HomeWidgetLaunchIntent.getActivity(
          context,
          MainActivity::class.java,
          Uri.parse("groo://widget/prayer?homeWidget=1"),
      )
      val openSettings = HomeWidgetLaunchIntent.getActivity(
          context,
          MainActivity::class.java,
          Uri.parse("groo://widget/more/notifications?homeWidget=1"),
      )
      val openRecord = HomeWidgetLaunchIntent.getActivity(
          context,
          MainActivity::class.java,
          Uri.parse("groo://widget/record?homeWidget=1"),
      )

      val enabled = widgetData.getBoolean("prayer_widget_enabled", false)
      val displayMode = widgetData.getString(DISPLAY_MODE_KEY, DISPLAY_MODE_SINGLE)
          ?.takeIf { it == DISPLAY_MODE_ALL } ?: DISPLAY_MODE_SINGLE
      val payload = widgetData.getString("prayer_widget_payload", null)
      val json = if (enabled && !payload.isNullOrBlank()) {
        runCatching { JSONObject(payload) }.getOrNull()
      } else {
        null
      }

      if (json == null) {
        views.setOnClickPendingIntent(
            R.id.widget_container,
            if (enabled) openPrayer else openSettings,
        )
        views.setTextViewText(R.id.widget_title, "우리 조 기도")
        views.setTextViewText(
            R.id.widget_status,
            if (enabled) "이번 주 공개된 기도제목이 없어요."
            else "눌러서 이번 주 기도 위젯 켜기",
        )
        views.setTextColor(R.id.widget_status, Color.parseColor("#16877A"))
        views.setViewVisibility(R.id.widget_status, View.VISIBLE)
        views.setViewVisibility(R.id.widget_week, View.GONE)
        views.setViewVisibility(R.id.widget_group, View.GONE)
        views.setViewVisibility(R.id.widget_tracker_label, View.GONE)
        views.setViewVisibility(R.id.widget_days, View.GONE)
        views.setViewVisibility(R.id.widget_more, View.GONE)
        views.setViewVisibility(R.id.widget_prayer_list, View.GONE)
        views.setViewVisibility(R.id.widget_prayer_list_empty, View.GONE)
        views.setViewVisibility(R.id.widget_single_content, View.VISIBLE)
        bindPrayerCollection(views, context, widgetId, JSONArray(), showEmpty = false)
        views.setViewVisibility(
            R.id.widget_empty_actions,
            if (enabled) View.VISIBLE else View.GONE,
        )
        views.setViewVisibility(R.id.widget_latest_action, View.GONE)
        views.setViewVisibility(R.id.widget_pray_action, View.GONE)
        views.setViewVisibility(R.id.widget_pray_cancel_action, View.GONE)
        views.setViewVisibility(R.id.widget_record_action, View.VISIBLE)
        if (enabled) views.setOnClickPendingIntent(R.id.widget_record_action, openRecord)
        hidePrayerRows(views)
        views.setViewVisibility(R.id.widget_navigation, View.GONE)
      } else {
        // Keep the card background inert: a parent PendingIntent can steal
        // taps from action buttons on some launchers.
        views.setOnClickPendingIntent(R.id.widget_title, openPrayer)
        views.setTextViewText(R.id.widget_title, "우리 조 기도")
        val groupName = json.optString("group_name", "내 조원").trim()
        val weekLabel = json.optString("week_label", "이번 주").trim()
        views.setTextViewText(
            R.id.widget_group,
            listOf(groupName, weekLabel).filter { it.isNotEmpty() }
                .joinToString(" · "),
        )
        views.setViewVisibility(R.id.widget_status, View.GONE)
        views.setViewVisibility(R.id.widget_week, View.GONE)
        views.setViewVisibility(R.id.widget_group, View.VISIBLE)
        views.setViewVisibility(R.id.widget_tracker_label, View.VISIBLE)
        views.setViewVisibility(R.id.widget_days, View.VISIBLE)
        renderDays(
            views,
            json.optJSONArray("days"),
            json.optString("week_start"),
        )
        val entries = json.optJSONArray("entries")
        val latestPreview = json.optJSONObject("latest_preview")
        val latestEntries = latestPreview?.optJSONArray("entries")
        val hasCurrent = entries != null && entries.length() > 0
        val hasLatest = latestEntries != null && latestEntries.length() > 0
        val showingLatest = !hasCurrent && hasLatest &&
            widgetData.getBoolean(SHOW_LATEST_KEY, false)
        val hasMorePrayers = if (showingLatest) {
          latestPreview?.optBoolean("has_more", false) == true
        } else {
          json.optBoolean("has_more", false)
        }
        views.setViewVisibility(
            R.id.widget_more,
            if (hasMorePrayers) View.VISIBLE else View.GONE,
        )
        if (hasMorePrayers) views.setOnClickPendingIntent(R.id.widget_more, openPrayer)
        if (!hasCurrent && !showingLatest) {
          views.setTextViewText(
              R.id.widget_status,
              "이번 주 공개된 기도제목이 없어요.",
          )
          views.setTextColor(R.id.widget_status, Color.parseColor("#16877A"))
          views.setViewVisibility(R.id.widget_status, View.VISIBLE)
          views.setViewVisibility(R.id.widget_empty_actions, View.VISIBLE)
          views.setViewVisibility(
              R.id.widget_latest_action,
              if (hasLatest) View.VISIBLE else View.GONE,
          )
          if (hasLatest) {
            views.setTextViewText(R.id.widget_latest_action, "최근 기도제목 보기")
            views.setOnClickPendingIntent(
                R.id.widget_latest_action,
                togglePreviewIntent(context, true),
            )
          }
          views.setOnClickPendingIntent(R.id.widget_record_action, openRecord)
          views.setTextViewText(R.id.widget_record_action, "기도제목 기록하기")
          views.setViewVisibility(R.id.widget_record_action, View.VISIBLE)
          views.setViewVisibility(R.id.widget_pray_action, View.GONE)
          views.setViewVisibility(R.id.widget_pray_cancel_action, View.GONE)
          hidePrayerRows(views)
          views.setViewVisibility(R.id.widget_navigation, View.GONE)
          views.setViewVisibility(R.id.widget_prayer_list, View.GONE)
          views.setViewVisibility(R.id.widget_prayer_list_empty, View.GONE)
          views.setViewVisibility(R.id.widget_single_content, View.VISIBLE)
          bindPrayerCollection(views, context, widgetId, JSONArray(), showEmpty = false)
        } else {
          views.setViewVisibility(R.id.widget_empty_actions, View.VISIBLE)
          views.setViewVisibility(R.id.widget_record_action, View.GONE)
          if (showingLatest) {
            val latestLabel = latestPreview?.optString("week_label", "최근 주차")
            views.setTextViewText(R.id.widget_week, "$latestLabel 기도제목")
            views.setTextViewText(R.id.widget_status, "조원들과 함께 기도해요")
            views.setTextColor(R.id.widget_status, Color.parseColor("#16877A"))
            views.setViewVisibility(R.id.widget_status, View.VISIBLE)
            views.setViewVisibility(R.id.widget_latest_action, View.VISIBLE)
            views.setTextViewText(R.id.widget_latest_action, "이번 주 보기")
            views.setOnClickPendingIntent(
                R.id.widget_latest_action,
                togglePreviewIntent(context, false),
            )
            views.setTextViewText(
                R.id.widget_group,
                listOf(groupName, latestLabel ?: "최근 주차")
                    .filter { it.isNotEmpty() }
                    .joinToString(" · "),
            )
          } else {
            views.setViewVisibility(R.id.widget_status, View.GONE)
            views.setViewVisibility(R.id.widget_latest_action, View.GONE)
          }
          val displayEntries = if (showingLatest) latestEntries else entries
          if (displayMode == DISPLAY_MODE_ALL) {
            views.setViewVisibility(R.id.widget_single_content, View.GONE)
            views.setViewVisibility(R.id.widget_prayer_list, View.VISIBLE)
            views.setViewVisibility(R.id.widget_prayer_list_empty, View.VISIBLE)
            bindPrayerCollection(
                views,
                context,
                widgetId,
                displayEntries ?: JSONArray(),
                showEmpty = true,
            )
          } else {
            views.setViewVisibility(R.id.widget_single_content, View.VISIBLE)
            views.setViewVisibility(R.id.widget_prayer_list, View.GONE)
            views.setViewVisibility(R.id.widget_prayer_list_empty, View.GONE)
            bindPrayerCollection(views, context, widgetId, JSONArray(), showEmpty = false)
            renderPrayer(
                views,
                displayEntries,
                context,
                widgetData,
                json,
                if (showingLatest) latestPreview?.optString("week_start", "") ?: ""
                else json.optString("week_start"),
            )
          }
          val seoul = Calendar.getInstance(TimeZone.getTimeZone("Asia/Seoul"))
          val todayIndex = seoul.get(Calendar.DAY_OF_WEEK) - 1
          val checked = json.optJSONArray("days")?.optBoolean(todayIndex, false) == true
          val prayIntent = prayTodayIntent(context)
          views.setViewVisibility(R.id.widget_pray_action, if (checked) View.GONE else View.VISIBLE)
          views.setViewVisibility(R.id.widget_pray_cancel_action, if (checked) View.VISIBLE else View.GONE)
          views.setOnClickPendingIntent(R.id.widget_pray_action, prayIntent)
          views.setOnClickPendingIntent(R.id.widget_pray_cancel_action, prayIntent)
        }
      }

      appWidgetManager.updateAppWidget(widgetId, views)
      if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
        appWidgetManager.notifyAppWidgetViewDataChanged(
            widgetId,
            R.id.widget_prayer_list,
        )
      }
    }
  }

  private fun togglePreviewIntent(context: Context, showLatest: Boolean): PendingIntent {
    val action = if (showLatest) ACTION_SHOW_LATEST else ACTION_SHOW_CURRENT
    val intent = Intent(context, GrooPrayerWidgetProvider::class.java).setAction(action)
    return PendingIntent.getBroadcast(
        context,
        if (showLatest) 401 else 402,
        intent,
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )
  }

  private fun prayTodayIntent(context: Context): PendingIntent {
    return PendingIntent.getBroadcast(
        context,
        403,
        Intent(context, GrooPrayerWidgetProvider::class.java).setAction(ACTION_PRAY_TODAY),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )
  }

  private fun renderDays(
      views: RemoteViews,
      days: JSONArray?,
      weekStartText: String,
  ) {
    val labels = arrayOf("일", "월", "화", "수", "목", "금", "토")
    val zone = TimeZone.getTimeZone("Asia/Seoul")
    val dateFormat = SimpleDateFormat("yyyy-MM-dd", Locale.US).apply {
      timeZone = zone
      isLenient = false
    }
    val weekStart = runCatching { dateFormat.parse(weekStartText) }.getOrNull()
        ?: Calendar.getInstance(zone).run {
          add(Calendar.DAY_OF_MONTH, -(get(Calendar.DAY_OF_WEEK) - 1))
          time
        }
    val today = Calendar.getInstance(zone)
    val todayText = dateFormat.format(today.time)

    for (index in labels.indices) {
      val dayId = DAY_IDS[index]
      val weekdayId = WEEKDAY_IDS[index]
      val day = Calendar.getInstance(zone).apply {
        time = weekStart
        add(Calendar.DAY_OF_MONTH, index)
      }
      val dayText = dateFormat.format(day.time)
      val completed = days?.optBoolean(index, false) == true
      val isToday = dayText == todayText
      val background = when {
        completed && isToday -> R.drawable.groo_widget_day_checked_today
        completed -> R.drawable.groo_widget_day_checked
        isToday -> R.drawable.groo_widget_day_today
        else -> R.drawable.groo_widget_day_unchecked
      }
      val month = day.get(Calendar.MONTH) + 1
      val dayOfMonth = day.get(Calendar.DAY_OF_MONTH)
      val dayLabel = "${month}월 ${dayOfMonth}일 ${labels[index]}요일"

      views.setTextViewText(dayId, if (completed) "✓" else dayOfMonth.toString())
      views.setTextColor(
          dayId,
          Color.parseColor(if (completed) "#FFFFFF" else if (isToday) "#16877A" else "#475569"),
      )
      views.setInt(dayId, "setBackgroundResource", background)
      views.setContentDescription(
          dayId,
          "$dayLabel, ${if (completed) "기도 완료" else "기도 전"}${if (isToday) ", 오늘" else ""}",
      )
      views.setTextViewText(weekdayId, labels[index])
    }
  }

  private fun bindPrayerCollection(
      views: RemoteViews,
      context: Context,
      widgetId: Int,
      entries: JSONArray,
      showEmpty: Boolean,
  ) {
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
      val items = RemoteViews.RemoteCollectionItems.Builder()
          .setHasStableIds(false)
          .setViewTypeCount(1)
      for (index in 0 until entries.length()) {
        val prayer = entries.optJSONObject(index) ?: continue
        items.addItem(
            index.toLong(),
            createPrayerCollectionItem(
                context,
                prayer.optString("name", "조원"),
                prayer.optString("content", ""),
            ),
        )
      }
      views.setRemoteAdapter(R.id.widget_prayer_list, items.build())
    } else {
      val adapterIntent = Intent(context, GrooPrayerWidgetService::class.java).apply {
        putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, widgetId)
        data = Uri.parse(toUri(Intent.URI_INTENT_SCHEME))
      }
      views.setRemoteAdapter(R.id.widget_prayer_list, adapterIntent)
    }
    if (showEmpty) {
      views.setEmptyView(R.id.widget_prayer_list, R.id.widget_prayer_list_empty)
    }
  }

  private fun clearPrayerCollection(
      views: RemoteViews,
      context: Context,
      widgetId: Int,
  ) {
    bindPrayerCollection(views, context, widgetId, JSONArray(), showEmpty = false)
  }

  private fun renderPrayer(
      views: RemoteViews, entries: JSONArray?, context: Context,
      data: SharedPreferences, payload: JSONObject, week: String,
  ) {
    hidePrayerRows(views)
    val count = entries?.length() ?: 0
    if (count == 0) return
    val scope = listOf(payload.optString("profile_id"), payload.optString("group_id", payload.optString("group_name")), week,
        (0 until count).joinToString(",") { entries!!.optJSONObject(it)?.optString("id") ?: "" }).joinToString(":")
    val now = System.currentTimeMillis()
    if (data.getString(ROTATION_SCOPE, null) != scope) {
      data.edit().putString(ROTATION_SCOPE, scope).putLong(ROTATION_ANCHOR, now)
          .putInt(ROTATION_OFFSET, 0).apply()
    }
    val minutes = ((data.all[ROTATION_MINUTES] as? Number)?.toInt() ?: 30)
        .takeIf { it in listOf(30, 60, 120) } ?: 30
    val anchor = (data.all[ROTATION_ANCHOR] as? Number)?.toLong() ?: now
    val offset = (data.all[ROTATION_OFFSET] as? Number)?.toInt() ?: 0
    val index = Math.floorMod(((now - anchor).coerceAtLeast(0) / (minutes * 60000L)) + offset, count.toLong()).toInt()
    val prayer = entries!!.optJSONObject(index) ?: return
    views.setViewVisibility(R.id.widget_empty_spacer, View.GONE)
    views.setViewVisibility(R.id.widget_prayer_row_0, View.VISIBLE)
    views.setTextViewText(R.id.widget_prayer_name_0, prayer.optString("name", "조원"))
    views.setTextViewText(R.id.widget_prayer_content_0, prayer.optString("content", ""))
    views.setViewVisibility(R.id.widget_navigation, if (count > 1) View.VISIBLE else View.GONE)
    views.setTextViewText(R.id.widget_position, "${index + 1} / $count 명 · ${minutes}분마다")
    views.setOnClickPendingIntent(R.id.widget_previous, changePersonIntent(context, false))
    views.setOnClickPendingIntent(R.id.widget_next, changePersonIntent(context, true))
  }

  private fun changePersonIntent(context: Context, next: Boolean): PendingIntent =
      PendingIntent.getBroadcast(context, if (next) 404 else 405,
          Intent(context, GrooPrayerWidgetProvider::class.java).setAction(if (next) ACTION_NEXT else ACTION_PREVIOUS),
          PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

  private fun hidePrayerRows(views: RemoteViews) {
    views.setViewVisibility(R.id.widget_empty_spacer, View.VISIBLE)
    PRAYER_ROW_IDS.forEach { views.setViewVisibility(it, View.GONE) }
  }

  companion object {
    private const val ROTATION_SCOPE = "prayer_widget_rotation_scope"
    private const val ROTATION_ANCHOR = "prayer_widget_rotation_anchor"
    private const val ROTATION_OFFSET = "prayer_widget_rotation_offset"
    private const val ROTATION_MINUTES = "prayer_widget_rotation_minutes"
    private const val ACTION_NEXT = "com.gracenote.grace_note.widget.NEXT_PERSON"
    private const val ACTION_PREVIOUS = "com.gracenote.grace_note.widget.PREVIOUS_PERSON"
    private const val SHOW_LATEST_KEY = "prayer_widget_show_latest"
    private const val DISPLAY_MODE_KEY = "prayer_widget_display_mode"
    private const val DISPLAY_MODE_SINGLE = "single"
    private const val DISPLAY_MODE_ALL = "all"
    private const val PENDING_DAYS_KEY = "prayer_widget_pending_days"
    private const val ACTION_PRAY_TODAY = "com.gracenote.grace_note.widget.PRAY_TODAY"
    private const val ACTION_SHOW_LATEST = "com.gracenote.grace_note.widget.SHOW_LATEST"
    private const val ACTION_SHOW_CURRENT = "com.gracenote.grace_note.widget.SHOW_CURRENT"
    private val DAY_IDS = intArrayOf(
        R.id.widget_day_0,
        R.id.widget_day_1,
        R.id.widget_day_2,
        R.id.widget_day_3,
        R.id.widget_day_4,
        R.id.widget_day_5,
      R.id.widget_day_6,
    )
    private val WEEKDAY_IDS = intArrayOf(
      R.id.widget_weekday_0,
      R.id.widget_weekday_1,
      R.id.widget_weekday_2,
      R.id.widget_weekday_3,
      R.id.widget_weekday_4,
      R.id.widget_weekday_5,
      R.id.widget_weekday_6,
    )
    private val PRAYER_ROW_IDS = intArrayOf(
        R.id.widget_prayer_row_0,
        R.id.widget_prayer_row_1,
        R.id.widget_prayer_row_2,
    )
  }
}

internal fun createPrayerCollectionItem(
    context: Context,
    name: String,
    content: String,
): RemoteViews = RemoteViews(
    context.packageName,
    R.layout.groo_widget_prayer_collection_item,
).apply {
  setTextViewText(R.id.widget_collection_prayer_name, name.ifBlank { "조원" })
  setTextViewText(R.id.widget_collection_prayer_content, content)
}
