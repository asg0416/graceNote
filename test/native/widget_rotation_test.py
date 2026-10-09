"""Execute the shipped Swift rotation policy with deterministic clocks."""
from pathlib import Path
import subprocess
import tempfile

source = Path('ios/GrooPrayerWidget/GrooPrayerWidget.swift').read_text()
start = source.index('enum GrooWidgetWeek {')
end = source.index('\nstruct GrooPrayerWidgetView:', start)
harness = r'''
func expect(_ actual: Int, _ expected: Int, _ reason: String) {
  precondition(actual == expected, "\(reason): \(actual) != \(expected)")
}
expect(GrooWidgetRotation.index(at: 1000, anchor: 1000, minutes: 30, offset: 0, count: 5), 0, "initial")
expect(GrooWidgetRotation.index(at: 2799, anchor: 1000, minutes: 30, offset: 0, count: 5), 0, "before boundary")
expect(GrooWidgetRotation.index(at: 2800, anchor: 1000, minutes: 30, offset: 0, count: 5), 1, "automatic next")
expect(GrooWidgetRotation.index(at: 10000, anchor: 1000, minutes: 30, offset: 0, count: 5), 0, "wrap")
expect(GrooWidgetRotation.index(at: 1000, anchor: 1000, minutes: 60, offset: 1, count: 5), 1, "manual next")
expect(GrooWidgetRotation.index(at: 1000, anchor: 1000, minutes: 60, offset: -1, count: 5), 4, "manual previous")
expect(GrooWidgetRotation.index(at: 2800, anchor: 1000, minutes: 60, offset: 0, count: 5), 0, "hour setting")
expect(GrooWidgetRotation.index(at: 4600, anchor: 1000, minutes: 60, offset: 1, count: 5), 2, "auto after manual")
expect(GrooWidgetRotation.index(at: 0, anchor: 1000, minutes: 30, offset: 0, count: 5), 0, "clock moved backwards")
expect(GrooWidgetRotation.index(at: 99999, anchor: 1000, minutes: 30, offset: 10, count: 1), 0, "single member")
expect(GrooWidgetRotation.index(at: 99999, anchor: 1000, minutes: 30, offset: 10, count: 0), 0, "empty")
let saturday = ISO8601DateFormatter().date(from: "2026-09-26T14:59:59Z")!
let sunday = ISO8601DateFormatter().date(from: "2026-09-26T15:00:00Z")!
let original: [String: Any] = ["week_start": "2026-09-20", "week_label": "9월 3주차", "days": [true, true, false, false, false, false, true], "entries": [["id": "one", "name": "가상 조원", "content": "기도문"]]]
let before = GrooWidgetWeek.normalized(original, at: saturday)
precondition((before["entries"] as? [[String: Any]])?.count == 1)
let after = GrooWidgetWeek.normalized(original, at: sunday)
precondition(after["week_start"] as? String == "2026-09-27")
precondition((after["entries"] as? [[String: Any]])?.isEmpty == true)
precondition(after["days"] as? [Bool] == Array(repeating: false, count: 7))
precondition((after["latest_preview"] as? [String: Any])?["week_start"] as? String == "2026-09-20")
let again = GrooWidgetWeek.normalized(after, at: sunday)
precondition((again["latest_preview"] as? [String: Any])?["week_start"] as? String == "2026-09-20")
print("Widget rotation: 11 checks; week rollover: 6 checks passed")
'''
with tempfile.TemporaryDirectory(prefix='groo-widget-rotation-') as directory:
    path = Path(directory) / 'main.swift'
    path.write_text('import Foundation\nprivate let grooPayloadKey = \"test_payload\"\n' + source[start:end] + harness)
    subprocess.run(['xcrun', 'swift', str(path)], check=True)
