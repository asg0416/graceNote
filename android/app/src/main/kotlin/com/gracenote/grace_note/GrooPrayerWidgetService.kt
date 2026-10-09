package com.gracenote.grace_note

import android.content.Context
import android.content.Intent
import android.widget.RemoteViews
import android.widget.RemoteViewsService
import es.antonborri.home_widget.HomeWidgetPlugin
import org.json.JSONObject

/** Supplies collection rows from the already-authorized Flutter widget cache. */
class GrooPrayerWidgetService : RemoteViewsService() {
  override fun onGetViewFactory(intent: Intent): RemoteViewsFactory =
      GrooPrayerRemoteViewsFactory(applicationContext)
}

private class GrooPrayerRemoteViewsFactory(
    private val context: Context,
) : RemoteViewsService.RemoteViewsFactory {
  private data class PrayerRow(val id: String, val name: String, val content: String)

  private var rows: List<PrayerRow> = emptyList()

  override fun onCreate() {
    loadRowsFromAuthorizedCache()
  }

  override fun onDataSetChanged() {
    loadRowsFromAuthorizedCache()
  }

  override fun onDestroy() {
    rows = emptyList()
  }

  override fun getCount(): Int = rows.size

  override fun getViewAt(position: Int): RemoteViews? {
    val row = rows.getOrNull(position) ?: return null
    return createPrayerCollectionItem(context, row.name, row.content)
  }

  override fun getLoadingView(): RemoteViews? = null

  override fun getViewTypeCount(): Int = 1

  override fun getItemId(position: Int): Long = position.toLong()

  override fun hasStableIds(): Boolean = false

  private fun loadRowsFromAuthorizedCache() {
    rows = emptyList()
    val data = HomeWidgetPlugin.getData(context)
    if (!data.getBoolean(ENABLED_KEY, false) ||
        data.getString(DISPLAY_MODE_KEY, DISPLAY_MODE_SINGLE) != DISPLAY_MODE_ALL
    ) {
      return
    }

    val rawPayload = data.getString(PAYLOAD_KEY, null) ?: return
    val payload = runCatching { JSONObject(rawPayload) }.getOrNull() ?: return
    if (payload.optString("profile_id").isBlank()) return

    val currentEntries = payload.optJSONArray("entries")
    val latestPreview = payload.optJSONObject("latest_preview")
    val latestEntries = latestPreview?.optJSONArray("entries")
    val showingLatest = (currentEntries == null || currentEntries.length() == 0) &&
        latestEntries != null && latestEntries.length() > 0 &&
        data.getBoolean(SHOW_LATEST_KEY, false)
    val entries = (if (showingLatest) latestEntries else currentEntries) ?: return

    rows = (0 until entries.length()).mapNotNull { index ->
      val item = entries.optJSONObject(index) ?: return@mapNotNull null
      val content = item.optString("content").trim()
      if (content.isEmpty()) return@mapNotNull null
      PrayerRow(
          id = item.optString("id"),
          name = item.optString("name", "조원").trim().ifEmpty { "조원" },
          content = content,
      )
    }
  }

  private companion object {
    const val ENABLED_KEY = "prayer_widget_enabled"
    const val PAYLOAD_KEY = "prayer_widget_payload"
    const val DISPLAY_MODE_KEY = "prayer_widget_display_mode"
    const val DISPLAY_MODE_SINGLE = "single"
    const val DISPLAY_MODE_ALL = "all"
    const val SHOW_LATEST_KEY = "prayer_widget_show_latest"
  }
}
