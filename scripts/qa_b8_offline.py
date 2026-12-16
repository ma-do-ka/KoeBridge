"""Validate actual settings destinations and English documentation, without GUI."""
from pathlib import Path
import re

base = Path(__file__).resolve().parents[1]
core = base / "Sources/KoeBridgeCore"
app = base / "Sources/KoeBridge"
guide = (core / "EnglishFirstRun.swift").read_text()
pages = (app / "SettingsSupportPages.swift").read_text().split("struct SettingsAboutPage:", 1)[1]
assert 'DisclosureGroup("English setup & recovery")' in pages
assert ".settingsDestinationRequested, object: destination.id" in pages
assert "SettingsAboutPage(" in (app / "SettingsView.swift").read_text()
assert "isAvailable(developerToolsUnlocked: false)" in guide
entries = re.findall(r'Item\(id: "([^"]+)", title: "([^"]+)"', guide)
catalog = dict(re.findall(r'\.init\(id: "([^"]+)", section: \.(\w+),', (core/"SettingsNavigation.swift").read_text()))
assert len(entries) == len(set(key for key, _ in entries)) == 8
own = {"voice":"Voice","permissions":"Permissions","gemini":"Gemini","amivoice":"AmiVoice",
       "shortcuts":"Shortcuts","history":"Privacy"}
doc = (base/"README_EN.md").read_text()
for key, title in entries:
    file = app / ("Settings" + own[catalog[key]] + "Page.swift")
    assert f'.settingsTarget("{key}")' in file.read_text(), key
    assert "| " + title + " |" in doc, title
print("B8: 8 English tasks matched to catalog, page anchors and guide text")
