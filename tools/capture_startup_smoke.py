"""Exercise the normal startup view on a fresh simulator with synthetic saved indexes."""
import json
import os
from pathlib import Path
import platform
import subprocess
import time
import uuid

from capture_professional_question_previews import select_device, sim, simulator_webkit_workaround

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "build/startup-smoke"
BUNDLE = "local.xkl.study"


def inject_receipts():
    source = ROOT / "App/StudyApp.swift"
    text = source.read_text(encoding="utf-8")
    helpers = """private func smokeReceipt(_ phase: String, _ value: [String: Bool] = [:]) {
    guard ProcessInfo.processInfo.environment["XKL_STARTUP_SMOKE"] == "1" else { return }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("startup-" + phase + ".json")
    guard !FileManager.default.fileExists(atPath: url.path) else { return }
    let envelope: [String: Any] = ["uptime": ProcessInfo.processInfo.systemUptime, "checks": value]
    if let data = try? JSONSerialization.data(withJSONObject: envelope) { try? data.write(to: url, options: .atomic) }
}

"""
    start = '@main\nstruct StudyApp: App'
    first = '.background(AfterFirstFrame { ready = true }.allowsHitTesting(false))'
    home = '.onAppear {\n            refreshCalendars()\n            trackStudyVisibility()'
    assert all(text.count(marker) == 1 for marker in (start, first, home))
    text = text.replace(start, helpers + start)
    text = text.replace(first, first + '\n            .onAppear { smokeReceipt("shell") }')
    text = text.replace(home, home + """
            smokeReceipt("home", [
                "examDeferred": !exams.isLoaded && exams.hasSavedBank,
                "novelDeferred": studyNovel.active?.progress.readingPositions[0] == 2
                    && studyNovel.novel == nil && studyNovel.error == nil,
                "todaySelected": selectedTab == 5
            ])
""")
    source.write_text(text, encoding="utf-8")


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    inject_receipts()
    name, runtime, kind, runtime_info = select_device()
    environment, _ = simulator_webkit_workaround(runtime_info)
    subprocess.run(["python3", "tools/generate_xcode_project.py", "--without-personal-resources"], check=True)
    derived = ROOT / "build/StartupSmokeDerivedData"
    subprocess.run(["xcodebuild", "-project", "XKLStudy.xcodeproj", "-scheme", "XKLStudy", "-configuration", "Debug",
                    "-sdk", "iphonesimulator", "-destination", "generic/platform=iOS Simulator",
                    "-derivedDataPath", str(derived), "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO",
                    "CODE_SIGN_IDENTITY=", "ARCHS=" + platform.machine(), "ONLY_ACTIVE_ARCH=YES", "build"], check=True)
    app = derived / "Build/Products/Debug-iphonesimulator/XKLStudy.app"
    device = sim("create", "StartupSmoke-" + uuid.uuid4().hex[:12], kind, runtime).strip()
    try:
        sim("boot", device)
        sim("bootstatus", device, "-b")
        sim("install", device, str(app))
        container = Path(sim("get_app_container", device, BUNDLE, "data").strip())
        support = container / "Library/Application Support"
        saved_index = support / "QuestionBank/active-bank.json"
        book_shelf = support / "StudyNovels/shelf.json"
        saved_index.parent.mkdir(parents=True)
        saved_index.write_bytes(b"deliberately unreadable synthetic index")
        book_shelf.parent.mkdir(parents=True)
        book = "a" * 64
        book_shelf.write_text(json.dumps({"activeID": book, "books": [
            {"id": book, "title": "Synthetic book", "chapterCount": 2,
             "progress": {"cursors": {}, "cardsInChapter": [], "countedToday": [], "unlocked": 1,
                          "readChapters": [], "lastOpened": 0, "readingPositions": {"0": 2}}}]}), encoding="utf-8")
        launch = subprocess.run(["xcrun", "simctl", "launch", device, BUNDLE],
                                env={**os.environ, **environment, "SIMCTL_CHILD_XKL_STARTUP_SMOKE": "1"}, check=True)
        markers = {phase: container / "tmp" / f"startup-{phase}.json" for phase in ("shell", "home")}
        deadline = time.monotonic() + 45
        while not all(path.exists() for path in markers.values()):
            if time.monotonic() > deadline:
                raise RuntimeError(f"Startup readiness timed out: {[k for k,v in markers.items() if v.exists()]}")
            time.sleep(0.2)
        observed = {phase: json.loads(path.read_text(encoding="utf-8")) for phase, path in markers.items()}
        assert observed["home"]["uptime"] > observed["shell"]["uptime"], observed
        assert observed["home"]["checks"] == {"examDeferred": True, "novelDeferred": True, "todaySelected": True}, observed
        assert saved_index.read_bytes() == b"deliberately unreadable synthetic index"
        assert not (saved_index.parent / "banks").exists()
        sim("io", device, "screenshot", "--type=png", str(OUT / "today.png"))
        (OUT / "verification.json").write_text(json.dumps({"device": name, **observed}, indent=2), encoding="utf-8")
        print("STARTUP SMOKE PASSED", observed, flush=True)
    finally:
        subprocess.run(["xcrun", "simctl", "shutdown", device], check=False)
        subprocess.run(["xcrun", "simctl", "delete", device], check=False)


if __name__ == "__main__":
    main()

