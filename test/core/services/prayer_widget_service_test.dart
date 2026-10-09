import 'package:flutter_test/flutter_test.dart';
import 'package:grace_note/core/services/prayer_widget_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('widget display mode defaults safely and remembers full list choice',
      () async {
    for (final mode in [null, 'invalid', 'single', 'all']) {
      SharedPreferences.setMockInitialValues({
        if (mode != null) PrayerWidgetService.displayModeKey: mode,
      });
      final prefs = await SharedPreferences.getInstance();
      expect(PrayerWidgetService.displayMode(prefs),
          mode == 'all' ? 'all' : 'single');
    }
  });

  test('widget rotation defaults safely and accepts supported intervals',
      () async {
    for (final value in [null, 1, -30, 30, 60, 120]) {
      SharedPreferences.setMockInitialValues({
        if (value != null) PrayerWidgetService.rotationMinutesKey: value,
      });
      final prefs = await SharedPreferences.getInstance();
      expect(PrayerWidgetService.rotationMinutes(prefs),
          [30, 60, 120].contains(value) ? value : 30);
    }
  });
  group('PrayerWidgetService widget destination', () {
    test('opens settings directly from a disabled widget', () {
      expect(
        PrayerWidgetService.parseWidgetDestination(Uri.parse(
          'groo://widget/more/notifications?homeWidget=1',
        )),
        '/more/notifications',
      );
    });

    test('opens prayer news and keeps old widget links working', () {
      for (final path in ['/prayer', '/open', '/pray']) {
        expect(
          PrayerWidgetService.parseWidgetDestination(
            Uri.parse('groo://widget$path?homeWidget=1'),
          ),
          '/prayer',
        );
      }
    });

    test('opens the latest published week or the record screen', () {
      expect(
        PrayerWidgetService.parseWidgetDestination(Uri.parse(
          'groo://widget/latest?week=2026-09-13&homeWidget=1',
        )),
        '/prayer?week=2026-09-13',
      );
      expect(
        PrayerWidgetService.parseWidgetDestination(Uri.parse(
          'groo://widget/record?homeWidget=1',
        )),
        '/record',
      );
      expect(
        PrayerWidgetService.parseWidgetDestination(Uri.parse(
          'groo://widget/latest?week=../../other&homeWidget=1',
        )),
        isNull,
      );
    });

    test('rejects external or unmarked widget links', () {
      expect(
        PrayerWidgetService.parseWidgetDestination(
          Uri.parse('https://example.com/prayer?homeWidget=1'),
        ),
        isNull,
      );
      expect(
        PrayerWidgetService.parseWidgetDestination(
          Uri.parse('groo://widget/more/notifications'),
        ),
        isNull,
      );
    });
  });

  group('PrayerWidgetService widget action URI', () {
    test('accepts only the app generated prayer action shape', () {
      final uri = Uri.parse(
        'groo://widget/pray?prayer_id=123e4567-e89b-12d3-a456-426614174000&homeWidget=1',
      );

      expect(
        PrayerWidgetService.parsePrayerActionPrayerId(uri),
        '123e4567-e89b-12d3-a456-426614174000',
      );
      expect(
        PrayerWidgetService.parsePrayerActionPrayerId(Uri.parse(
          'groo://widget/prayer?prayer_id=123e4567-e89b-12d3-a456-426614174000&homeWidget=1',
        )),
        '123e4567-e89b-12d3-a456-426614174000',
      );
    });

    test('rejects missing marker, wrong route, and malformed identifiers', () {
      expect(
        PrayerWidgetService.parsePrayerActionPrayerId(
          Uri.parse(
            'groo://widget/pray?prayer_id=123e4567-e89b-12d3-a456-426614174000',
          ),
        ),
        isNull,
      );
      expect(
        PrayerWidgetService.parsePrayerActionPrayerId(
          Uri.parse(
            'groo://widget/pray?prayer_id=123e4567-e89b-12d3-a456-426614174000&homeWidget=0',
          ),
        ),
        isNull,
      );
      expect(
        PrayerWidgetService.parsePrayerActionPrayerId(
          Uri.parse(
            'groo://widget/open?prayer_id=123e4567-e89b-12d3-a456-426614174000&homeWidget=1',
          ),
        ),
        isNull,
      );
      expect(
        PrayerWidgetService.parsePrayerActionPrayerId(
          Uri.parse('groo://widget/pray?prayer_id=../../secret&homeWidget=1'),
        ),
        isNull,
      );
    });
  });

  group('PrayerWidgetService home-screen prayer projection', () {
    const prayerId = '123e4567-e89b-12d3-a456-426614174000';
    final rosterByDirectory = <String, Map<String, dynamic>>{
      'directory-member': {
        'id': 'directory-member',
        'person_id': 'my-group-person',
        'full_name': '내 조원',
      },
    };
    final rosterByPerson = <String, Map<String, dynamic>>{
      'my-group-person': rosterByDirectory['directory-member']!,
    };

    test('shows a published prayer by a member of my group', () {
      expect(
        PrayerWidgetService.publicWidgetPrayerForRoster(
          {
            'id': prayerId,
            'status': 'published',
            'person_id': 'my-group-person',
            'content': '함께 기도해 주세요',
          },
          rosterByDirectory,
          rosterByPerson,
        ),
        containsPair('name', '내 조원'),
      );
    });

    test('never caches another group member or a draft', () {
      for (final prayer in [
        {
          'id': prayerId,
          'status': 'published',
          'person_id': 'another-group-person',
          'content': '다른 조 기도',
        },
        {
          'id': prayerId,
          'status': 'draft',
          'person_id': 'my-group-person',
          'content': '공개 전 기도',
        },
      ]) {
        expect(
          PrayerWidgetService.publicWidgetPrayerForRoster(
            prayer,
            rosterByDirectory,
            rosterByPerson,
          ),
          isNull,
        );
      }
    });
  });
}
