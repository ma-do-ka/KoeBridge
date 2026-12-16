"""Static UI/wire isolation and independent replay of synthetic JSON, not Swift execution."""
import re
import json
from pathlib import Path

root = Path(__file__).resolve().parents[1] / "Sources"
core = (root/"KoeBridgeCore/LiveComparisonLab.swift").read_text()
page = (root/"KoeBridge/SettingsGeminiPage.swift").read_text()
wire = (root/"KoeBridgeCore/GeminiWire.swift").read_text()
panel = page.split("private struct LiveLabPanel: View {", 1)[1]
assert page.count("LiveLabPanel()") == 1 and "liveOne = false" in panel
assert "LiveComparisonLab.run(liveOne: liveOne, style: style)" in panel
assert ".disabled(style == .readable)" in panel
assert 'let modelID = "gemini-3.5-transcribe-live"' in wire
assert 'guard !liveOne || style == .verbatim || style == .agent' in core
assert 'GeminiWire.setup(vocabulary: [],' in core and 'GeminiWire.decode(raw)' in core
assert 'models/gemini-transcribe-live-1' in core
for forbidden in ["GeminiLiveConnection", "URLSession", "Keychain", "UserDefaults", "AppStorage",
                  "AVCapture", "DiagnosticLog", "VoiceController", "TextInsertion", "FileManager"]:
    assert forbidden not in core + panel, forbidden

frames = {k: json.loads(v) for k, v in re.findall(r'static let (\w+) = #"(.*?)"#', core)}
assert set(frames) == {"first", "interim", "later", "silence"}
assert frames["silence"] == {"serverContent": {"turnComplete": True}}
seen, interim, count, replay, last, gap = {}, None, 0, 0, None, 0
events = re.findall(r'try voice.receive\((\w+), at: (\d+)\)', core)
for key, offset in events:
    second = int(offset)
    if last is not None:
        assert second >= last
        gap = max(gap, second - last)
    last = second
    content = frames[key]["serverContent"]
    if "interimInputTranscription" in content:
        interim = content["interimInputTranscription"]["text"]
    if "inputTranscription" in content:
        item = content["inputTranscription"]
        identity = item["startOffset"], item["endOffset"]
        if identity in seen:
            assert seen[identity] == item["text"] and interim == "B"
            replay += 1
        else:
            seen[identity] = item["text"]
            count += 1
            interim = None
assert (count, replay, gap, interim) == (2, 1, 60, None)
print("A2: synthetic JSON replay; segments=2 replay=1 gap=60s quiet=0; UI isolated; no wire sent")
