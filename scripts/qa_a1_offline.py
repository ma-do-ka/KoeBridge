"""Static linkage + generated route permutations, not Swift execution."""
import re
from pathlib import Path

root = Path(__file__).resolve().parents[1] / 'Sources'
source = (root/'KoeBridge/SettingsView.swift').read_text()
core = (root/'KoeBridgeCore/RecentlyOpenedSettings.swift').read_text()
catalog = (root/'KoeBridgeCore/SettingsNavigation.swift').read_text()
ids = dict(re.findall(r'\.init\(id: "([^"]+)", section: \.(\w+),', catalog))
assert ids.get("bench-recording") == "bench"
assert source.count("rememberSearchDestination(") == 4
assert "recentSettings.remember(entry.id)" in source
assert "recentSettings.clear()" in source
assert ".isAvailable(developerToolsUnlocked: false)" in core
assert ".prefix(4)" in core and "Self.lookup(id) != nil" in core
assert not any(term in core for term in ["searchText", "UserDefaults", "AppStorage", "DiagnosticLog", "FileManager"])
count = 0
for first in ids:
    for second in [*ids, "", " Engine", "マイク", "ｍｉｃ", "words/../general"]:
        entries = []
        for current in (first, second, first, "words", "engine", "general", "microphone", "words"):
            if current in ids and ids[current] != "bench":
                entries = ([current] + [x for x in entries if x != current])[:4]
            assert len(entries) == len(set(entries)) <= 4
            assert not any(ids[x] == "bench" for x in entries)
        assert entries == ["words", "microphone", "general", "engine"]
        count += 1
print("A1: generated MRU reference sequences", count, "catalog", len(ids), "Swift NOT_RUN")
