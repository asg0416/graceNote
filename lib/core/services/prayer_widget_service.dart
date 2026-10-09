import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:home_widget/home_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../repositories/account_memberships.dart';
import '../repositories/grace_note_repository.dart';
import '../constants/app_constants.dart';
import '../utils/prayer_entry_public_projection.dart';

/// Bridges the authenticated Flutter app and the native prayer widget.
///
/// The widget is deliberately a one-way cache. Native code only renders the
/// public, published projection written here; it never receives a Supabase
/// token and never writes to Supabase. Native prayer actions update the local
/// tracker without opening the app; pending days are validated against the
/// authenticated account when the app next synchronizes them.
class PrayerWidgetService {
  PrayerWidgetService._();

  static final PrayerWidgetService instance = PrayerWidgetService._();

  static String get appGroupId =>
      (kDebugMode || AppConstants.appEnvironment == 'development')
          ? 'group.com.gracenote.graceNote.dev.widgets'
          : 'group.com.gracenote.graceNote.widgets';
  static const widgetKind = 'GrooPrayerWidget';
  static const androidProvider =
      'com.gracenote.grace_note.GrooPrayerWidgetProvider';
  static const payloadKey = 'prayer_widget_payload';
  static const nativeEnabledKey = 'prayer_widget_enabled';
  static const nativePendingDaysKey = 'prayer_widget_pending_days';
  static const rotationMinutesKey = 'prayer_widget_rotation_minutes';
  static const rotationOptions = [30, 60, 120];

  static const displayModeKey = 'prayer_widget_display_mode';

  static String displayMode(SharedPreferences prefs) =>
      prefs.getString(displayModeKey) == 'all' ? 'all' : 'single';

  Future<void> setDisplayMode(String mode) async {
    if (!['single', 'all'].contains(mode) || !isSupported) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(displayModeKey, mode);
    await HomeWidget.saveWidgetData<String>(displayModeKey, mode);
    await HomeWidget.saveWidgetData<int>('prayer_widget_rotation_offset', 0);
    await _updateNativeWidget();
  }

  static int rotationMinutes(SharedPreferences prefs) {
    final value = prefs.getInt(rotationMinutesKey);
    return rotationOptions.contains(value) ? value! : 30;
  }

  Future<void> setRotationMinutes(int minutes) async {
    if (!rotationOptions.contains(minutes) || !isSupported) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(rotationMinutesKey, minutes);
    await HomeWidget.saveWidgetData<int>(rotationMinutesKey, minutes);
    await _updateNativeWidget();
  }

  static const _enabledPrefix = 'prayer_widget_enabled_';
  static const _trackerPrefix = 'prayer_widget_tracker_';
  static const _pendingActionKey = 'prayer_widget_pending_action';

  StreamSubscription<AuthState>? _authSubscription;
  StreamSubscription<Uri?>? _widgetClickSubscription;
  final Map<String, Future<void>> _refreshing = <String, Future<void>>{};
  bool _initialized = false;
  String? _lastProfileId;
  GoRouter? _router;
  String? _pendingWidgetDestination;

  void attachRouter(GoRouter router) {
    _router = router;
    flushWidgetNavigation();
  }

  void flushWidgetNavigation() {
    final destination = _pendingWidgetDestination;
    final router = _router;
    if (destination == null ||
        router == null ||
        router.routerDelegate.navigatorKey.currentContext == null) {
      return;
    }
    _pendingWidgetDestination = null;
    router.go(destination);
  }

  static bool get isSupported {
    if (kIsWeb) return false;
    return defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
  }

  static String enabledKey(String profileId) =>
      '$_enabledPrefix${profileId.trim()}';

  /// Registers native click/auth listeners once during app startup.
  Future<void> initialize() async {
    if (!isSupported || _initialized) return;
    _initialized = true;

    try {
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        await HomeWidget.setAppGroupId(appGroupId);
      }

      _widgetClickSubscription = HomeWidget.widgetClicked.listen((uri) {
        unawaited(_handleWidgetUri(uri));
      });
      _authSubscription =
          Supabase.instance.client.auth.onAuthStateChange.listen((authState) {
        unawaited(_handleAuthState(authState));
      });

      final initialUri = await HomeWidget.initiallyLaunchedFromHomeWidget();
      if (initialUri != null) {
        await _handleWidgetUri(initialUri);
      }

      final user = Supabase.instance.client.auth.currentUser;
      if (user != null) {
        _lastProfileId = user.id;
        await _processPendingAction(user.id);
        await refresh(profileId: user.id);
      } else {
        // Covers a cold start after another process or an interrupted sign
        // out, where no auth event is delivered to this Flutter instance.
        await clearNativeWidgetData();
      }
    } catch (error) {
      // A missing widget extension must never prevent the main app from
      // starting. The next authenticated resume retries the refresh.
      debugPrint('PrayerWidgetService initialization skipped: $error');
    }
  }

  Future<void> dispose() async {
    await _authSubscription?.cancel();
    await _widgetClickSubscription?.cancel();
    _authSubscription = null;
    _widgetClickSubscription = null;
    _initialized = false;
    _router = null;
    _pendingWidgetDestination = null;
  }

  Future<bool> isEnabled(String profileId, {SharedPreferences? prefs}) async {
    if (!isSupported || profileId.trim().isEmpty) return false;
    final storage = prefs ?? await SharedPreferences.getInstance();
    return storage.getBool(enabledKey(profileId)) ?? false;
  }

  Future<void> setEnabled(String profileId, bool enabled) async {
    final normalizedProfileId = profileId.trim();
    if (normalizedProfileId.isEmpty || !isSupported) return;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(enabledKey(normalizedProfileId), enabled);
    if (!enabled) {
      await _clearUserCache(normalizedProfileId);
      await clearNativeWidgetData();
      return;
    }

    _lastProfileId = normalizedProfileId;
    await refresh(profileId: normalizedProfileId);
  }

  /// Removes the opt-in flag, local tracker, pending action, and native cache
  /// for a profile after an explicit account erasure completes.
  Future<void> clearForProfile(String profileId) async {
    final normalizedProfileId = profileId.trim();
    if (normalizedProfileId.isEmpty) return;
    try {
      await _clearUserCache(normalizedProfileId);
      if (_lastProfileId == normalizedProfileId) _lastProfileId = null;
      await clearNativeWidgetData();
    } catch (error) {
      debugPrint('PrayerWidgetService profile clear failed: $error');
    }
  }

  /// Refreshes the cache after app resume or after a prayer action.
  Future<void> refreshCurrent() async {
    if (!isSupported) return;
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) {
      await clearNativeWidgetData();
      return;
    }
    await refresh(profileId: user.id);
  }

  Future<void> refresh({required String profileId}) async {
    if (!isSupported || profileId.trim().isEmpty) return;
    final normalizedProfileId = profileId.trim();
    final active = _refreshing[normalizedProfileId];
    if (active != null) return active;

    final future = _refreshInternal(normalizedProfileId);
    _refreshing[normalizedProfileId] = future;
    try {
      await future;
    } finally {
      if (identical(_refreshing[normalizedProfileId], future)) {
        _refreshing.remove(normalizedProfileId);
      }
    }
  }

  Future<void> _refreshInternal(String profileId) async {
    final client = Supabase.instance.client;
    final user = client.auth.currentUser;
    if (user == null || user.id != profileId) return;

    final prefs = await SharedPreferences.getInstance();
    final enabled = prefs.getBool(enabledKey(profileId)) ?? false;
    if (!enabled) {
      await clearNativeWidgetData();
      return;
    }
    await HomeWidget.saveWidgetData<int>(
        rotationMinutesKey, rotationMinutes(prefs));
    await HomeWidget.saveWidgetData<String>(displayModeKey, displayMode(prefs));

    // Native taps update the day tracker without launching Flutter. Merge
    // those local dates before regenerating the widget projection.
    await _processNativePendingDays(profileId);

    try {
      final profileAndMemberships = await Future.wait<dynamic>([
        client
            .from('profiles')
            .select('person_id, church_id')
            .eq('id', profileId)
            .maybeSingle(),
        fetchAccountMembershipRows(client, profileId),
      ]);
      final profile = profileAndMemberships[0] as Map<String, dynamic>?;
      final churchId = profile?['church_id']?.toString().trim() ?? '';
      if (churchId.isEmpty) {
        await _showEnabledEmptyWidget();
        return;
      }

      final weekStart = _serviceWeekStart(DateTime.now());
      final weekText = _dateText(weekStart);
      final memberships = List<Map<String, dynamic>>.from(
        profileAndMemberships[1] as List,
      );
      final membership = _membershipForWeek(memberships, weekStart);
      final groupId = membership?['group_id']?.toString().trim() ?? '';
      if (groupId.isEmpty) {
        await _showEnabledEmptyWidget();
        return;
      }
      final groupName = membership?['groups'] is Map
          ? (membership!['groups'] as Map)['name']?.toString() ?? ''
          : '';

      // Reading a missing week must not create a row. Leaders can create a
      // week from the record screen, but a passive home widget is read-only.
      final week = await client
          .from('weeks')
          .select('id')
          .eq('church_id', churchId)
          .eq('week_date', weekText)
          .eq('is_active', true)
          .maybeSingle();
      final weekId = week?['id']?.toString().trim() ?? '';
      if (weekId.isEmpty) {
        final latestPreview = await _latestPublishedGroupPreview(
          client,
          churchId: churchId,
          groupId: groupId,
          beforeWeek: weekText,
        );
        await _showEnabledEmptyWidget(
          profileId: profileId,
          groupName: groupName,
          latestPreview: latestPreview,
        );
        return;
      }

      final repository = GraceNoteRepository(client: client);
      final rosterAndPrayers = await Future.wait<dynamic>([
        repository.getGroupMembers(groupId, weekDate: weekStart),
        client
            .from('prayer_entries')
            .select(prayerEntryPublicSelectColumns)
            .eq('week_id', weekId)
            .eq('status', 'published')
            .or('group_id.eq.$groupId,recorded_group_id.eq.$groupId')
            .order('created_at', ascending: true),
      ]);
      final members =
          List<Map<String, dynamic>>.from(rosterAndPrayers[0] as List);
      final memberByDirectoryId = <String, Map<String, dynamic>>{
        for (final member in members)
          if (member['id']?.toString().trim().isNotEmpty == true)
            member['id'].toString().trim(): member,
      };
      final memberByPersonId = <String, Map<String, dynamic>>{
        for (final member in members)
          if (member['person_id']?.toString().trim().isNotEmpty == true)
            member['person_id'].toString().trim(): member,
      };

      final prayerRows = rosterAndPrayers[1] as List;
      final publicPrayerCandidates = List<Map<String, dynamic>>.from(prayerRows)
          .where((row) => row['status']?.toString() == 'published')
          .map((row) => publicWidgetPrayerForRoster(
                row,
                memberByDirectoryId,
                memberByPersonId,
              ))
          .whereType<Map<String, dynamic>>()
          .toList(growable: false);
      final hasMorePrayers = false;
      final publicPrayers = publicPrayerCandidates;
      final latestPreview = publicPrayers.isEmpty
          ? await _latestPublishedGroupPreview(
              client,
              churchId: churchId,
              groupId: groupId,
              beforeWeek: weekText,
            )
          : null;

      final tracker = _readTracker(prefs, profileId, weekText);
      final days = List<bool>.generate(7, (index) {
        final date = weekStart.add(Duration(days: index));
        return tracker[_dateText(date)] == true;
      });
      final payload = <String, dynamic>{
        'version': 1,
        'profile_id': profileId,
        'week_start': weekText,
        'week_label': _weekLabel(weekStart),
        'group_name': groupName,
        'group_id': groupId,
        'days': days,
        'entries': publicPrayers,
        'has_more': hasMorePrayers,
        'latest_preview': latestPreview,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      };

      await HomeWidget.saveWidgetData<String>(
        payloadKey,
        jsonEncode(payload),
      );
      await HomeWidget.saveWidgetData<bool>(nativeEnabledKey, true);
      await _updateNativeWidget();
      _lastProfileId = profileId;
    } on PostgrestException catch (error) {
      // A revoked membership or a not-yet-deployed optional view must fail
      // closed. Keep no stale prayer text in a native cache on read failure.
      debugPrint('PrayerWidgetService refresh failed (${error.code})');
      await clearNativeWidgetData();
    } on PlatformException catch (error) {
      debugPrint('PrayerWidgetService native refresh failed: $error');
    } catch (error) {
      debugPrint('PrayerWidgetService refresh failed: $error');
      await clearNativeWidgetData();
    }
  }

  Future<Map<String, dynamic>?> _latestPublishedGroupPreview(
    SupabaseClient client, {
    required String churchId,
    required String groupId,
    required String beforeWeek,
  }) async {
    try {
      final rows = await client
          .from('weeks')
          .select('id, week_date, prayer_entries!inner(id)')
          .eq('church_id', churchId)
          .lt('week_date', beforeWeek)
          .eq('prayer_entries.status', 'published')
          .or(
            'group_id.eq.$groupId,recorded_group_id.eq.$groupId',
            referencedTable: 'prayer_entries',
          )
          .order('week_date', ascending: false)
          .limit(1, referencedTable: 'prayer_entries')
          .limit(1);
      if (rows.isEmpty) return null;
      final latestWeekId = rows.first['id']?.toString() ?? '';
      final latestDateText = rows.first['week_date']?.toString() ?? '';
      final latestDate = DateTime.tryParse(latestDateText);
      if (latestWeekId.isEmpty || latestDate == null) return null;

      final rosterAndPrayers = await Future.wait<dynamic>([
        GraceNoteRepository(client: client).getGroupMembers(
          groupId,
          weekDate: latestDate,
        ),
        client
            .from('prayer_entries')
            .select(prayerEntryPublicSelectColumns)
            .eq('week_id', latestWeekId)
            .eq('status', 'published')
            .or('group_id.eq.$groupId,recorded_group_id.eq.$groupId')
            .order('created_at', ascending: true),
      ]);
      final members =
          List<Map<String, dynamic>>.from(rosterAndPrayers[0] as List);
      final byDirectoryId = <String, Map<String, dynamic>>{
        for (final member in members)
          if (member['id']?.toString().trim().isNotEmpty == true)
            member['id'].toString().trim(): member,
      };
      final byPersonId = <String, Map<String, dynamic>>{
        for (final member in members)
          if (member['person_id']?.toString().trim().isNotEmpty == true)
            member['person_id'].toString().trim(): member,
      };
      final candidates = List<Map<String, dynamic>>.from(
        rosterAndPrayers[1] as List,
      )
          .map((row) => publicWidgetPrayerForRoster(
                row,
                byDirectoryId,
                byPersonId,
              ))
          .whereType<Map<String, dynamic>>()
          .toList(growable: false);
      if (candidates.isEmpty) return null;
      final entries = candidates;
      return {
        'week_start': latestDateText,
        'week_label': _weekLabel(latestDate),
        'entries': entries,
        'has_more': false,
      };
    } catch (error) {
      debugPrint('PrayerWidgetService latest week lookup skipped: $error');
      return null;
    }
  }

  Future<void> _handleAuthState(AuthState authState) async {
    final user = authState.session?.user;
    if (authState.event == AuthChangeEvent.signedOut || user == null) {
      final previousProfileId = _lastProfileId;
      _lastProfileId = null;
      if (previousProfileId != null) {
        await _clearUserCache(previousProfileId);
      }
      await clearNativeWidgetData();
      return;
    }

    final userChanged = _lastProfileId != user.id;
    final shouldRefresh = authState.event == AuthChangeEvent.signedIn ||
        authState.event == AuthChangeEvent.userUpdated ||
        userChanged;
    if (!shouldRefresh) return;

    _lastProfileId = user.id;
    await _processPendingAction(user.id);
    await refresh(profileId: user.id);
  }

  Future<void> _handleWidgetUri(Uri? uri) async {
    final destination = parseWidgetDestination(uri);
    if (destination == null) return;
    _pendingWidgetDestination = destination;
    flushWidgetNavigation();

    final prayerId = parsePrayerActionPrayerId(uri);
    if (prayerId == null) return;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _pendingActionKey,
      jsonEncode({
        'prayer_id': prayerId,
        'received_at': DateTime.now().toUtc().toIso8601String(),
      }),
    );
    final user = Supabase.instance.client.auth.currentUser;
    if (user != null) await _processPendingAction(user.id);
  }

  Future<void> _processNativePendingDays(String profileId) async {
    String? raw;
    try {
      raw = await HomeWidget.getWidgetData<String>(nativePendingDaysKey);
    } on PlatformException {
      return;
    }
    if (raw == null || raw.isEmpty) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      await HomeWidget.saveWidgetData<String>(nativePendingDaysKey, null);
      return;
    }
    if (decoded is! List) {
      await HomeWidget.saveWidgetData<String>(nativePendingDaysKey, null);
      return;
    }

    for (final item in decoded) {
      if (item is! Map) continue;
      final action = Map<String, dynamic>.from(item);
      final parsedDay = DateTime.tryParse(action['day_date']?.toString() ?? '');
      final dayDate = parsedDay == null
          ? null
          : DateTime.utc(parsedDay.year, parsedDay.month, parsedDay.day, 12);
      final weekStart = action['week_start']?.toString() ?? '';
      if (action['profile_id'] != profileId ||
          dayDate == null ||
          _dateText(_serviceWeekStart(dayDate)) != weekStart) {
        continue;
      }
      if (weekStart == _dateText(_serviceWeekStart(DateTime.now()))) {
        await _setDay(profileId, dayDate, action['checked'] == true);
      }
    }
    await HomeWidget.saveWidgetData<String>(nativePendingDaysKey, null);
  }

  Future<void> _processPendingAction(String profileId) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_pendingActionKey);
    if (raw == null || raw.isEmpty) return;
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      await prefs.remove(_pendingActionKey);
      return;
    }
    final prayerId = decoded['prayer_id']?.toString().trim() ?? '';
    if (!isValidPrayerWidgetId(prayerId)) {
      await prefs.remove(_pendingActionKey);
      return;
    }
    if (!await isEnabled(profileId, prefs: prefs)) {
      await prefs.remove(_pendingActionKey);
      return;
    }

    final user = Supabase.instance.client.auth.currentUser;
    if (user == null || user.id != profileId) return;

    try {
      // Re-entry validation happens inside the authenticated app. This makes
      // a stale/deep-linked widget unable to create an interaction for a
      // hidden draft, a different account, an unrelated old week, or another
      // group that an elevated account might otherwise be able to read.
      if (!await _isDisplayedGroupPrayer(
        Supabase.instance.client,
        profileId,
        prayerId,
      )) {
        await prefs.remove(_pendingActionKey);
        return;
      }

      final existing = await Supabase.instance.client
          .from('prayer_interactions')
          .select('id')
          .eq('prayer_id', prayerId)
          .eq('profile_id', profileId)
          .eq('interaction_type', 'pray')
          .maybeSingle();
      if (existing == null) {
        await Supabase.instance.client.from('prayer_interactions').insert({
          'prayer_id': prayerId,
          'profile_id': profileId,
          'interaction_type': 'pray',
        });
      }
      await _markToday(profileId);
      await prefs.remove(_pendingActionKey);
      await refresh(profileId: profileId);
    } on PostgrestException catch (error) {
      debugPrint('PrayerWidgetService action failed (${error.code})');
      // Keep the action only for an auth/session failure. Invalid or revoked
      // rows should not be retried forever from a lock-screen tap.
      if (error.code != '401' && error.code != '403') {
        await prefs.remove(_pendingActionKey);
      }
    } catch (error) {
      debugPrint('PrayerWidgetService action failed: $error');
      await prefs.remove(_pendingActionKey);
    }
  }

  Future<bool> _isDisplayedGroupPrayer(
    SupabaseClient client,
    String profileId,
    String prayerId,
  ) async {
    final profileAndMemberships = await Future.wait<dynamic>([
      client
          .from('profiles')
          .select('church_id')
          .eq('id', profileId)
          .maybeSingle(),
      fetchAccountMembershipRows(client, profileId),
    ]);
    final profile = profileAndMemberships[0] as Map<String, dynamic>?;
    final churchId = profile?['church_id']?.toString().trim() ?? '';
    if (churchId.isEmpty) return false;

    final weekStart = _serviceWeekStart(DateTime.now());
    final membership = _membershipForWeek(
      List<Map<String, dynamic>>.from(profileAndMemberships[1] as List),
      weekStart,
    );
    final groupId = membership?['group_id']?.toString().trim() ?? '';
    if (groupId.isEmpty) return false;

    final targetPrayer = await client
        .from('prayer_entries')
        .select('id,week_id,person_id,directory_member_id')
        .eq('id', prayerId)
        .eq('status', 'published')
        .or('group_id.eq.$groupId,recorded_group_id.eq.$groupId')
        .maybeSingle();
    final targetWeekId = targetPrayer?['week_id']?.toString() ?? '';
    if (targetWeekId.isEmpty) return false;

    final week = await client
        .from('weeks')
        .select('id')
        .eq('church_id', churchId)
        .eq('week_date', _dateText(weekStart))
        .eq('is_active', true)
        .maybeSingle();
    final weekId = week?['id']?.toString().trim() ?? '';
    var allowedWeek = weekId == targetWeekId;

    if (!allowedWeek) {
      final latestWeeks = await client
          .from('weeks')
          .select('id,prayer_entries!inner(id)')
          .eq('church_id', churchId)
          .lt('week_date', _dateText(weekStart))
          .eq('prayer_entries.status', 'published')
          .or(
            'group_id.eq.$groupId,recorded_group_id.eq.$groupId',
            referencedTable: 'prayer_entries',
          )
          .order('week_date', ascending: false)
          .limit(1, referencedTable: 'prayer_entries')
          .limit(1);
      allowedWeek = latestWeeks.isNotEmpty &&
          latestWeeks.first['id']?.toString() == targetWeekId;
    }
    if (!allowedWeek) return false;

    final targetWeek = await client
        .from('weeks')
        .select('week_date')
        .eq('id', targetWeekId)
        .eq('church_id', churchId)
        .maybeSingle();
    final targetDate = DateTime.tryParse(
      targetWeek?['week_date']?.toString() ?? '',
    );
    if (targetDate == null) return false;
    final members = await GraceNoteRepository(client: client).getGroupMembers(
      groupId,
      weekDate: targetDate,
    );
    final targetPersonId = targetPrayer?['person_id']?.toString() ?? '';
    final targetDirectoryId =
        targetPrayer?['directory_member_id']?.toString() ?? '';
    return members.any((member) =>
        (targetPersonId.isNotEmpty &&
            member['person_id']?.toString() == targetPersonId) ||
        (targetDirectoryId.isNotEmpty &&
            member['id']?.toString() == targetDirectoryId));
  }

  Future<void> _markToday(String profileId) async {
    await _markDay(profileId, DateTime.now());
  }

  Future<void> _markDay(String profileId, DateTime day) async {
    await _setDay(profileId, day, true);
  }

  Future<void> _setDay(String profileId, DateTime day, bool checked) async {
    final prefs = await SharedPreferences.getInstance();
    final weekStart = _serviceWeekStart(day);
    final weekText = _dateText(weekStart);
    final tracker = _readTracker(prefs, profileId, weekText);
    if (checked) {
      tracker[_dateText(day)] = true;
    } else {
      tracker.remove(_dateText(day));
    }
    await prefs.setString(
      _trackerKey(profileId, weekText),
      jsonEncode(tracker),
    );
    // Keep only the current week's local tracker for this profile. The native
    // cache itself is also replaced on every refresh, so old prayer text is
    // never retained for display.
    for (final key in prefs.getKeys().where(
          (key) =>
              key.startsWith(_trackerPrefix) &&
              key.contains('${profileId}_') &&
              key != _trackerKey(profileId, weekText),
        )) {
      await prefs.remove(key);
    }
  }

  Map<String, dynamic> _readTracker(
    SharedPreferences prefs,
    String profileId,
    String weekText,
  ) {
    final raw = prefs.getString(_trackerKey(profileId, weekText));
    if (raw == null || raw.isEmpty) return <String, dynamic>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return <String, dynamic>{};
  }

  Future<void> _clearUserCache(String profileId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(enabledKey(profileId));
    for (final key in prefs.getKeys().where(
          (key) =>
              key.startsWith(_trackerPrefix) && key.contains('${profileId}_'),
        )) {
      await prefs.remove(key);
    }
    await prefs.remove(_pendingActionKey);
  }

  Future<void> clearNativeWidgetData() async {
    if (!isSupported) return;
    try {
      await HomeWidget.saveWidgetData<String>(payloadKey, null);
      await HomeWidget.saveWidgetData<bool>(nativeEnabledKey, false);
      await HomeWidget.saveWidgetData<bool>('prayer_widget_show_latest', false);
      await HomeWidget.saveWidgetData<String>(
          'prayer_widget_rotation_scope', null);
      await HomeWidget.saveWidgetData<int>('prayer_widget_rotation_offset', 0);
      await HomeWidget.saveWidgetData<String>(nativePendingDaysKey, null);
      await _updateNativeWidget();
    } catch (error) {
      debugPrint('PrayerWidgetService clear failed: $error');
    }
  }

  Future<void> _showEnabledEmptyWidget({
    String groupName = '',
    String profileId = '',
    Map<String, dynamic>? latestPreview,
  }) async {
    final weekStart = _serviceWeekStart(DateTime.now());
    final prefs = await SharedPreferences.getInstance();
    final tracker = _readTracker(prefs, profileId, _dateText(weekStart));
    await HomeWidget.saveWidgetData<String>(
      payloadKey,
      jsonEncode({
        'version': 1,
        'profile_id': profileId,
        'week_start': _dateText(_serviceWeekStart(DateTime.now())),
        'week_label': '이번 주 기도',
        'group_name': groupName,
        'days': List<bool>.generate(
            7,
            (index) =>
                tracker[_dateText(weekStart.add(Duration(days: index)))] ==
                true),
        'entries': <Object>[],
        'has_more': false,
        'latest_preview': latestPreview,
      }),
    );
    await HomeWidget.saveWidgetData<bool>(nativeEnabledKey, true);
    await _updateNativeWidget();
  }

  Future<void> _updateNativeWidget() async {
    try {
      await HomeWidget.updateWidget(
        name: widgetKind,
        androidName: 'GrooPrayerWidgetProvider',
        qualifiedAndroidName: androidProvider,
        iOSName: widgetKind,
      );
    } on PlatformException catch (error) {
      // No installed widget is a normal state. Keep app behavior unaffected.
      debugPrint('PrayerWidgetService update skipped: $error');
    }
  }

  @visibleForTesting
  static Map<String, dynamic>? publicWidgetPrayerForRoster(
    Map<String, dynamic> row,
    Map<String, Map<String, dynamic>> memberByDirectoryId,
    Map<String, Map<String, dynamic>> memberByPersonId,
  ) {
    final id = row['id']?.toString().trim() ?? '';
    final content = row['content']?.toString().trim() ?? '';
    if (row['status'] != 'published' ||
        !isValidPrayerWidgetId(id) ||
        content.isEmpty) {
      return null;
    }
    final directoryId = row['directory_member_id']?.toString().trim() ?? '';
    final personId = row['person_id']?.toString().trim() ?? '';
    final member =
        memberByDirectoryId[directoryId] ?? memberByPersonId[personId];
    // A group-level read can include a transferred or jointly recorded row.
    // Native caches are visible on the home screen, so only a person in this
    // group's roster for the displayed week may enter the widget payload.
    if (member == null) return null;
    final fullName = member['full_name']?.toString().trim() ?? '';
    return <String, dynamic>{
      'id': id,
      'name': fullName.isEmpty ? '조원' : fullName,
      // Native widgets should stay compact and must never receive draft or
      // private fields. The source row was selected from the public columns.
      'content':
          content.length > 180 ? '${content.substring(0, 177)}…' : content,
    };
  }

  static Map<String, dynamic>? _membershipForWeek(
    List<Map<String, dynamic>> rows,
    DateTime weekStart,
  ) {
    final candidates = rows.where((row) {
      final group = row['groups'];
      if (group is! Map || group['is_active'] == false) return false;
      final starts = _parseDateOnly(row['starts_at']);
      final ends = _parseDateOnly(row['ends_at']);
      final activeFrom = _parseDateOnly(group['active_from']);
      final endedAt = _parseDateOnly(group['ended_at']);
      return _contains(starts, ends, weekStart) &&
          _contains(activeFrom, endedAt, weekStart);
    }).toList(growable: false);
    if (candidates.isEmpty) return null;
    candidates.sort((a, b) {
      final aDate = _parseDateOnly(a['starts_at']) ?? DateTime(1900);
      final bDate = _parseDateOnly(b['starts_at']) ?? DateTime(1900);
      return bDate.compareTo(aDate);
    });
    return candidates.first;
  }

  static bool _contains(DateTime? start, DateTime? end, DateTime value) {
    return (start == null || !value.isBefore(start)) &&
        (end == null || !value.isAfter(end));
  }

  static DateTime _serviceWeekStart(DateTime date) {
    final seoul = date.toUtc().add(const Duration(hours: 9));
    final day = DateTime(seoul.year, seoul.month, seoul.day);
    return day.subtract(Duration(days: day.weekday % 7));
  }

  static DateTime? _parseDateOnly(Object? value) {
    final parsed = DateTime.tryParse(value?.toString() ?? '');
    if (parsed == null) return null;
    return DateTime(parsed.year, parsed.month, parsed.day);
  }

  static String _dateText(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  static String _weekLabel(DateTime weekStart) =>
      '${weekStart.month}월 ${((weekStart.day - 1) ~/ 7) + 1}주차';

  static String _trackerKey(String profileId, String weekText) =>
      '$_trackerPrefix${profileId}_$weekText';

  /// Validates IDs before they can reach an authenticated database query.
  static bool isValidPrayerWidgetId(String value) {
    return RegExp(r'^[0-9a-fA-F-]{20,80}$').hasMatch(value.trim());
  }

  /// Accepts only the URI shape emitted by our native widget links.
  static String? parseWidgetDestination(Uri? uri) {
    if (uri == null ||
        uri.scheme != 'groo' ||
        uri.host != 'widget' ||
        uri.queryParameters['homeWidget'] != '1') {
      return null;
    }
    if (uri.path == '/more/notifications') {
      return '/more/notifications';
    }
    if (uri.path == '/record') return '/record';
    if (uri.path == '/latest') {
      final week = uri.queryParameters['week'];
      if (week == null || !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(week)) {
        return null;
      }
      return '/prayer?week=$week';
    }
    if (uri.path == '/prayer' || uri.path == '/pray' || uri.path == '/open') {
      return '/prayer';
    }
    return null;
  }

  /// Accepts only the URI shape emitted by our native widget links.
  static String? parsePrayerActionPrayerId(Uri? uri) {
    if (uri == null || uri.scheme != 'groo' || uri.host != 'widget') {
      return null;
    }
    if ((uri.path != '/pray' && uri.path != '/prayer') ||
        uri.queryParameters['homeWidget'] != '1') {
      return null;
    }
    final prayerId = uri.queryParameters['prayer_id']?.trim();
    return prayerId != null && isValidPrayerWidgetId(prayerId)
        ? prayerId
        : null;
  }
}
