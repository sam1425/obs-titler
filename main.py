import json
import os
import re
import sys
import threading
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

# Suppress harmless internal QtSvg buffer warnings when loading Linux system icons
os.environ.setdefault("QT_LOGGING_RULES", "qt.svg.draw.warning=false;qt.svg.warning=false")

try:
    from PySide6.QtCore import QLoggingCategory, QObject, Property, QSettings, Signal, Slot
    from PySide6.QtQml import QQmlApplicationEngine
    from PySide6.QtWidgets import QApplication, QFileDialog

    QLoggingCategory.setFilterRules("qt.svg.*=false\nqt.svg.draw.*=false")
except ImportError:
    raise SystemExit("Error: PySide6 required. Run: uv add pyside6-essentials")

try:
    import obsws_python as obs
except ImportError:
    raise SystemExit("Error: obsws-python required. Run: uv add obsws-python")

from hymn_search import HymnSearch
from title_spellcheck import TitleSpellchecker
from translations import TRANSLATIONS


def get_bundle_dir() -> Path:
    if getattr(sys, "frozen", False):
        return Path(getattr(sys, "_MEIPASS", Path(sys.executable).parent))
    return Path(__file__).resolve().parent


def get_app_dir() -> Path:
    if getattr(sys, "frozen", False):
        return Path(sys.executable).resolve().parent
    return Path(__file__).resolve().parent


# Defaults for the OBS connection; values saved in Settings take priority.
OBS_HOST = os.environ.get("OBS_WS_HOST", "127.0.0.1")
OBS_PORT = int(os.environ.get("OBS_WS_PORT", "4455"))
OBS_PASSWORD = os.environ.get("OBS_WS_PASSWORD", "")

# Default OBS media source for each of the five hymn slots; Settings can remap them.
HYMN_SOURCES = {
    "hymn_1": "Media",
    "hymn_2": "Media 2",
    "hymn_3": "Media 3",
    "hymn_4": "Media 4",
    "hymn_5": "Media 5",
}

DEFAULT_HYMN_DIR = Path(
    os.environ.get("OBS_HYMNS_DIR", str(Path.home() / "Videos" / "hymns"))
)
VIDEO_EXTENSIONS = {".mp4", ".mkv", ".mov", ".m4v", ".webm", ".avi"}

# Where service text goes: text files, OBS text sources over the websocket, or both.
TEXT_MODES = ("files", "obs", "both")

# Every text output as (key, section, field). The key is also its file name
# ("sermon_title" -> sermon_title.txt) and the key of its OBS source mapping.
TEXT_OUTPUTS = (
    ("hymns_speaker", "tab_hymns", "field_speaker"),
    ("announcements_speaker", "tab_announcements", "field_speaker"),
    ("special_music_title", "tab_special_music", "field_title"),
    ("special_music_performer", "tab_special_music", "field_performer"),
    ("sermonette_title", "tab_sermonette", "field_title"),
    ("sermonette_speaker", "tab_sermonette", "field_speaker"),
    ("sermon_title", "tab_sermon", "field_title"),
    ("sermon_speaker", "tab_sermon", "field_speaker"),
    ("current_title", "section_current", "field_title"),
    ("current_speaker", "section_current", "field_speaker"),
)


class AppController(QObject):
    languageChanged = Signal(str)
    directoryChanged = Signal(str)
    hymnsDirectoryChanged = Signal()
    stringsChanged = Signal()
    hymnsChanged = Signal()
    obsConfigChanged = Signal()
    obsTestFinished = Signal(bool, str)
    textModeChanged = Signal()
    sourcesChanged = Signal()
    obsSourcesLoaded = Signal("QVariantList", "QVariantList")  # text sources, media sources
    sermonTitleSpellcheckFinished = Signal(int, str, str, "QVariantList")

    def __init__(self):
        super().__init__()
        self._settings = QSettings("ChurchMedia", "ObsTitler")

        # Spanish is default
        self._language = self._settings.value("language", "es")
        if self._language not in TRANSLATIONS:
            self._language = "es"

        self._default_dir = str(get_app_dir() / "obs_output")
        saved_dir = self._settings.value("output_dir", "")
        if saved_dir and Path(saved_dir).exists():
            self._target_dir = saved_dir
        else:
            self._target_dir = self._default_dir

        Path(self._target_dir).mkdir(parents=True, exist_ok=True)

        # OBS connection (the password is stored unencrypted)
        self._obs_host = str(self._settings.value("obs_host", OBS_HOST))
        self._obs_port = self._parse_port(self._settings.value("obs_port", OBS_PORT)) or 4455
        self._obs_password = str(self._settings.value("obs_password", OBS_PASSWORD))

        # Text output: mode and the OBS source chosen for each output
        mode = self._settings.value("text_mode", "files")
        self._text_mode = mode if mode in TEXT_MODES else "files"
        self._text_sources = self._load_text_sources()
        self._hymn_sources = self._load_hymn_sources()

        # Hymn selection (1–191), persisted between services.
        saved_hymn_dir = self._settings.value("hymns_dir", "")
        self._hymn_dir = Path(saved_hymn_dir) if saved_hymn_dir else DEFAULT_HYMN_DIR
        self._hymns = self._load_saved_hymns()
        self._hymn_index_cache = None
        self._hymn_index_mtime = None
        self._search = None
        self._search_source = None
        self._title_spellcheckers = {}
        self._spellcheck_executor = ThreadPoolExecutor(max_workers=1, thread_name_prefix="spellcheck")
        self._hymn_index()  # warm the cache so the first keystroke is instant
        self._search_engine()
        self._warm_spellchecker()

    def _warm_spellchecker(self):
        """Load the dictionary in the background so the first check is fast."""
        language = self._language
        self._spellcheck_executor.submit(
            self._get_title_spellchecker, language, self._load_title_spellcheck_words(language)
        )

    def _load_title_spellcheck_words(self, language):
        settings_key = f"title_spellcheck_words/{language}"
        raw_words = self._settings.value(settings_key, None)
        # Preserve words learned before dictionaries were separated by language.
        if raw_words is None and language == "es":
            raw_words = self._settings.value("title_spellcheck_words", "[]")
        try:
            words = raw_words if isinstance(raw_words, list) else json.loads(raw_words)
        except (TypeError, ValueError):
            words = []
        return [word for word in words if isinstance(word, str)] if isinstance(words, list) else []

    def _get_title_spellchecker(self, language, custom_words):
        if language not in self._title_spellcheckers:
            self._title_spellcheckers[language] = TitleSpellchecker(
                language,
                custom_words,
                # A "dictionaries" folder next to the .exe overrides the bundled one.
                (get_app_dir() / "dictionaries", get_bundle_dir() / "dictionaries"),
            )
        return self._title_spellcheckers[language]

    def _check_title_in_background(self, title, language, custom_words):
        return self._get_title_spellchecker(language, custom_words).check(title)

    def _emit_spellcheck_result(self, request_id, title, language, future):
        try:
            issues = future.result()
        except Exception as err:
            print(f"Sermon title spellcheck failed: {err}")
            issues = []
        self.sermonTitleSpellcheckFinished.emit(request_id, title, language, issues)

    @Slot(str, int)
    def checkSermonTitle(self, title, request_id):
        language = self._language if self._language in ("es", "en") else "es"
        custom_words = self._load_title_spellcheck_words(language)
        future = self._spellcheck_executor.submit(
            self._check_title_in_background, title, language, custom_words
        )
        future.add_done_callback(
            lambda completed: self._emit_spellcheck_result(request_id, title, language, completed)
        )

    @Slot(str, result=str)
    def rememberTitleWord(self, word):
        language = self._language if self._language in ("es", "en") else "es"
        cleaned = word.strip()
        if cleaned:
            settings_key = f"title_spellcheck_words/{language}"
            raw_words = self._settings.value(settings_key, "[]")
            try:
                words = raw_words if isinstance(raw_words, list) else json.loads(raw_words)
            except (TypeError, ValueError):
                words = []
            if not isinstance(words, list):
                words = []
            normalized = {item.casefold() for item in words if isinstance(item, str)}
            if cleaned.casefold() not in normalized:
                words.append(cleaned)
                self._settings.setValue(settings_key, json.dumps(words, ensure_ascii=False))
            def remember_in_worker(future):
                try:
                    future.result().add_word(cleaned)
                except Exception as err:
                    print(f"Could not remember sermon title word: {err}")

            self._spellcheck_executor.submit(
                self._get_title_spellchecker, language, words
            ).add_done_callback(remember_in_worker)
        return cleaned

    def _load_saved_hymns(self):
        raw = self._settings.value("hymns", "")
        try:
            values = raw if isinstance(raw, list) else (json.loads(raw) if raw else [])
        except (TypeError, ValueError):
            values = []
        if not isinstance(values, list) or len(values) != 5:
            values = [0, 0, 0, 0, 0]
        cleaned = []
        for value in values:
            try:
                number = int(value)
            except (TypeError, ValueError):
                number = 0
            cleaned.append(number if 1 <= number <= 191 else 0)
        return cleaned

    # --- Language Properties ---
    @Property(str, notify=languageChanged)
    def language(self):
        return self._language

    @Slot(str)
    def setLanguage(self, lang):
        if lang in TRANSLATIONS and lang != self._language:
            self._language = lang
            self._settings.setValue("language", lang)
            self.languageChanged.emit(self._language)
            self.stringsChanged.emit()
            self._warm_spellchecker()

    @Property("QVariantMap", notify=stringsChanged)
    def strings(self):
        return TRANSLATIONS.get(self._language, TRANSLATIONS["es"])

    # --- OBS Connection ---
    @staticmethod
    def _parse_port(value) -> int:
        """Return a valid port number, or 0."""
        try:
            port = int(str(value).strip())
        except ValueError:
            return 0
        return port if 1 <= port <= 65535 else 0

    @Property(str, notify=obsConfigChanged)
    def obsHost(self):
        return self._obs_host

    @Property(str, notify=obsConfigChanged)
    def obsPort(self):
        return str(self._obs_port)

    @Property(str, notify=obsConfigChanged)
    def obsPassword(self):
        return self._obs_password

    @Slot(str, str, str, result=bool)
    def setObsConfig(self, host, port, password):
        number = self._parse_port(port)
        if not number:
            return False
        self._obs_host = host.strip() or "127.0.0.1"
        self._obs_port = number
        self._obs_password = password
        self._settings.setValue("obs_host", self._obs_host)
        self._settings.setValue("obs_port", number)
        self._settings.setValue("obs_password", password)
        self.obsConfigChanged.emit()
        return True

    def _connect_obs(self):
        return obs.ReqClient(
            host=self._obs_host,
            port=self._obs_port,
            password=self._obs_password,
            timeout=3,
        )

    @Slot(str, str, str)
    def testObsConnection(self, host, port, password):
        """Save the fields and test them in the background."""
        if not self.setObsConfig(host, port, password):
            self.obsTestFinished.emit(False, self._tr("obs_bad_port"))
            return
        threading.Thread(target=self._run_obs_test, daemon=True).start()

    def _run_obs_test(self):
        try:
            client = self._connect_obs()
            try:
                version = client.get_version().obs_version
            finally:
                client.disconnect()
        except Exception as err:
            message = str(err) or type(err).__name__
            self.obsTestFinished.emit(False, self._tr("obs_not_connected").replace("{err}", message))
        else:
            self.obsTestFinished.emit(True, self._tr("obs_connected").replace("{v}", version))

    # --- Text Output (files / OBS websocket) ---
    def _load_text_sources(self):
        raw = self._settings.value("text_sources", "{}")
        try:
            data = raw if isinstance(raw, dict) else json.loads(raw)
        except (TypeError, ValueError):
            return {}
        keys = {key for key, _section, _field in TEXT_OUTPUTS}
        if not isinstance(data, dict):
            return {}
        return {k: v for k, v in data.items() if k in keys and isinstance(v, str) and v}

    @Property(str, notify=textModeChanged)
    def textMode(self):
        return self._text_mode

    @Slot(str)
    def setTextMode(self, mode):
        if mode in TEXT_MODES and mode != self._text_mode:
            self._text_mode = mode
            self._settings.setValue("text_mode", mode)
            self.textModeChanged.emit()

    @Property("QVariantList", constant=True)
    def textOutputs(self):
        return [{"key": k, "section": s, "field": f} for k, s, f in TEXT_OUTPUTS]

    def _load_hymn_sources(self):
        raw = self._settings.value("hymn_sources", "{}")
        try:
            saved = raw if isinstance(raw, dict) else json.loads(raw)
        except (TypeError, ValueError):
            saved = {}
        if not isinstance(saved, dict):
            saved = {}
        # An empty name is kept: it means "don't send this slot to OBS"
        return {
            key: saved[key] if isinstance(saved.get(key), str) else default
            for key, default in HYMN_SOURCES.items()
        }

    @Property("QVariantMap", notify=sourcesChanged)
    def sources(self):
        """The OBS source chosen for every text output and hymn slot, by key."""
        return {**self._text_sources, **self._hymn_sources}

    @Property("QVariantList", constant=True)
    def hymnOutputs(self):
        return [{"key": key, "label": f"hymn_slot_{i}"} for i, key in enumerate(HYMN_SOURCES, 1)]

    @Slot(str, str)
    def setSource(self, key, name):
        if key in HYMN_SOURCES:
            self._hymn_sources[key] = name
            self._settings.setValue("hymn_sources", json.dumps(self._hymn_sources, ensure_ascii=False))
        else:
            if name:
                self._text_sources[key] = name
            else:
                self._text_sources.pop(key, None)
            self._settings.setValue("text_sources", json.dumps(self._text_sources, ensure_ascii=False))
        self.sourcesChanged.emit()

    @Slot()
    def refreshObsSources(self):
        """Ask OBS for its text and media sources in the background."""
        threading.Thread(target=self._run_source_refresh, daemon=True).start()

    def _run_source_refresh(self):
        text, media = [], []
        try:
            client = self._connect_obs()
            try:
                for item in client.get_input_list().inputs:
                    kind = item["inputKind"]
                    # Text kinds: text_gdiplus_v2 (Windows), text_ft2_source_v2 (Linux/macOS)
                    if kind.startswith("text_"):
                        text.append(item["inputName"])
                    # Hymns are set through "local_file", which only Media Source has
                    elif kind == "ffmpeg_source":
                        media.append(item["inputName"])
            finally:
                client.disconnect()
        except Exception as err:
            print(f"Could not list OBS sources: {err}")
        self.obsSourcesLoaded.emit(sorted(text), sorted(media))

    # --- Hymn Properties ---
    @Property(int, notify=hymnsChanged)
    def hymn1(self):
        return self._hymns[0]

    @Property(int, notify=hymnsChanged)
    def hymn2(self):
        return self._hymns[1]

    @Property(int, notify=hymnsChanged)
    def hymn3(self):
        return self._hymns[2]

    @Property(int, notify=hymnsChanged)
    def hymn4(self):
        return self._hymns[3]

    @Property(int, notify=hymnsChanged)
    def hymn5(self):
        return self._hymns[4]

    # --- Directory Properties ---
    @Property(str, notify=directoryChanged)
    def targetDirectory(self):
        return self._target_dir

    @Property(bool, notify=directoryChanged)
    def isCustomDirectory(self):
        return self._target_dir != self._default_dir

    @Slot()
    def selectDirectory(self):
        title = "Seleccionar carpeta de salida" if self._language == "es" else "Select Output Folder"
        selected = QFileDialog.getExistingDirectory(None, title, self._target_dir)
        if selected:
            clean = str(Path(selected).resolve())
            self._target_dir = clean
            self._settings.setValue("output_dir", clean)
            self.directoryChanged.emit(self._target_dir)

    @Slot()
    def resetDirectory(self):
        self._target_dir = self._default_dir
        self._settings.setValue("output_dir", "")
        Path(self._target_dir).mkdir(parents=True, exist_ok=True)
        self.directoryChanged.emit(self._target_dir)

    # --- Hymns Folder ---
    @Property(str, notify=hymnsDirectoryChanged)
    def hymnsDirectory(self):
        return str(self._hymn_dir)

    @Slot(result=int)
    def hymnCount(self):
        """How many hymns (1–191) the hymns folder holds."""
        return len(self._search_engine().titles)

    @Slot()
    def selectHymnsDirectory(self):
        title = "Seleccionar carpeta de himnos" if self._language == "es" else "Select Hymns Folder"
        selected = QFileDialog.getExistingDirectory(None, title, str(self._hymn_dir))
        if selected:
            self._hymn_dir = Path(selected).resolve()
            self._settings.setValue("hymns_dir", str(self._hymn_dir))
            self._hymn_index_cache = None  # force a fresh scan of the new folder
            self._hymn_index_mtime = None
            self.hymnsDirectoryChanged.emit()

    # --- Hymn Selection ---
    def _tr(self, key: str) -> str:
        return TRANSLATIONS.get(self._language, TRANSLATIONS["es"]).get(key, key)

    def _hymn_index(self):
        """Scan the hymns folder once and map number -> filename.

        The result is cached and rebuilt only when the folder changes.
        """
        try:
            mtime = self._hymn_dir.stat().st_mtime_ns
        except OSError:
            return {}
        if self._hymn_index_cache is not None and self._hymn_index_mtime == mtime:
            return self._hymn_index_cache

        index = {}
        try:
            with os.scandir(self._hymn_dir) as entries:
                for entry in entries:
                    if not entry.is_file():
                        continue
                    name = entry.name
                    if os.path.splitext(name)[1].lower() not in VIDEO_EXTENSIONS:
                        continue
                    match = re.match(r"^(\d+)", name)
                    if not match:
                        continue
                    number = int(match.group(1))
                    previous = index.get(number)
                    if previous is None or name < previous:
                        index[number] = name
        except OSError as err:
            print(f"Cannot scan hymn folder: {err}")
            return {}

        self._hymn_index_cache = index
        self._hymn_index_mtime = mtime
        return index

    def _search_engine(self):
        """Rebuild the search index only when the folder scan changes."""
        files = self._hymn_index()
        if self._search is None or files != self._search_source:
            self._search = HymnSearch(files)
            self._search_source = files
        return self._search

    @Slot(result="QVariantList")
    def allHymns(self):
        titles = self._search_engine().titles
        return [{"number": n, "title": t} for n, t in titles.items()]

    @Slot(str, result="QVariantList")
    def searchHymns(self, query):
        return self._search_engine().search(query)

    @Slot(str, str, str, str, str, result=str)
    def saveHymns(self, first, second, third, middle, final):
        """Resolve five hymn numbers and push them to the OBS media sources.

        Returns an empty string on success, or a human-readable error message.
        """
        numbers = []
        for raw in (first, second, third, middle, final):
            text = (raw or "").strip()
            if not text:
                numbers.append(0)
                continue
            try:
                number = int(text)
            except ValueError:
                return self._tr("hymn_invalid").replace("{n}", text)
            if not 1 <= number <= 191:
                return self._tr("hymn_invalid").replace("{n}", text)
            numbers.append(number)

        index = self._hymn_index()
        updates = []  # (OBS source, video path) for every filled slot
        for key, number in zip(HYMN_SOURCES, numbers):
            if number == 0:
                continue
            name = index.get(number)
            if name is None:
                return self._tr("hymn_not_found").replace("{n}", str(number))
            source = self._hymn_sources[key]
            if source:  # a slot with no OBS source is skipped
                updates.append((source, str(self._hymn_dir / name)))

        self._hymns = numbers
        self._settings.setValue("hymns", json.dumps(numbers))
        self.hymnsChanged.emit()

        if not updates:
            return ""

        try:
            client = self._connect_obs()
            try:
                for source, path in updates:
                    client.send("SetInputSettings", {
                        "inputName": source,
                        "inputSettings": {"local_file": path},
                        "overlay": True,
                    })
            finally:
                client.disconnect()
        except Exception as err:
            print(f"OBS hymn update failed: {err}")
            return self._tr("obs_not_connected").replace("{err}", str(err))
        return ""

    # --- DRY File Writing ---
    @staticmethod
    def _write_text(path: Path, content: str):
        """Skip unchanged files; replace atomically so OBS never reads a half-written one."""
        try:
            if path.read_text(encoding="utf-8") == content:
                return
        except (OSError, UnicodeError):
            pass
        temp = path.with_name(path.name + ".tmp")
        temp.write_text(content, encoding="utf-8")
        try:
            os.replace(temp, path)
        except PermissionError:  # Windows: target is open in another program
            path.write_text(content, encoding="utf-8")
            temp.unlink(missing_ok=True)

    @staticmethod
    def _combine(title: str, speaker: str) -> str:
        parts = [p.strip() for p in (title, speaker) if p.strip()]
        return "\n".join(parts)

    def _push_texts(self, texts):
        """Send text to the mapped OBS text sources. Empty text leaves the source untouched."""
        updates = [
            (self._text_sources[key], text)
            for key, text in texts.items()
            if text and self._text_sources.get(key)
        ]
        if not updates:
            return ""
        try:
            client = self._connect_obs()
            try:
                for source, text in updates:
                    client.send("SetInputSettings", {
                        "inputName": source,
                        "inputSettings": {"text": text},
                        "overlay": True,
                    })
            finally:
                client.disconnect()
        except Exception as err:
            print(f"OBS text update failed: {err}")
            return self._tr("obs_not_connected").replace("{err}", str(err))
        return ""

    @Slot(str, str, str, str, str, str, str, str, str, result=str)
    def saveAll(self, hymns_speaker, ann_speaker, special_music_title, special_music_performer,
                srm_title, srm_speaker, main_title, main_speaker, active_tab="sermon"):
        """
        Saves all service sections to text files and/or OBS, depending on the text mode.
        Returns an empty string on success, or a human-readable error message.
        """
        try:
            folder = Path(self._target_dir)
            folder.mkdir(parents=True, exist_ok=True)

            hymns_spk = hymns_speaker.strip()
            ann_spk = ann_speaker.strip()
            special_ttl = special_music_title.strip()
            special_performer = special_music_performer.strip()
            srm_ttl = srm_title.strip()
            srm_spk = srm_speaker.strip()
            main_ttl = main_title.strip()
            main_spk = main_speaker.strip()

            files = {
                # Hymn Direction
                "hymns_speaker.txt": hymns_spk,
                # Announcements
                "announcements_speaker.txt": ann_spk,
                # Special Music
                "special_music_title.txt": special_ttl,
                "special_music_performer.txt": special_performer,
                "special_music_combined.txt": self._combine(special_ttl, special_performer),
                # Sermoncillo / Short Message
                "sermonette_title.txt": srm_ttl,
                "sermonette_speaker.txt": srm_spk,
                "sermonette_combined.txt": self._combine(srm_ttl, srm_spk),
                # Main Sermon
                "sermon_title.txt": main_ttl,
                "sermon_speaker.txt": main_spk,
                "sermon_combined.txt": self._combine(main_ttl, main_spk),
            }

            # Dynamic "current" overlay files based on active tab
            current = {
                "hymns": ("", hymns_spk),
                "special_music": (special_ttl, special_performer),
                "announcements": ("", ann_spk),
                "sermonette": (srm_ttl, srm_spk),
            }
            title, speaker = current.get(active_tab, (main_ttl, main_spk))
            files["current_title.txt"] = title
            files["current_speaker.txt"] = speaker
            files["current_combined.txt"] = self._combine(title, speaker)

            if self._text_mode in ("files", "both"):
                for filename, content in files.items():
                    self._write_text(folder / filename, content)

            if self._text_mode in ("obs", "both"):
                # File names double as output keys: "sermon_title.txt" -> "sermon_title"
                return self._push_texts({name[:-4]: text for name, text in files.items()})
            return ""
        except Exception as err:
            print(f"Error saving service files: {err}")
            return self._tr("error_toast")


def main():
    app = QApplication(sys.argv)
    app.setOrganizationName("ChurchMedia")
    app.setApplicationName("ObsTitler")
    # Settings go in a plain, readable .ini file instead of the Windows registry
    QSettings.setDefaultFormat(QSettings.IniFormat)

    engine = QQmlApplicationEngine()
    controller = AppController()
    engine.rootContext().setContextProperty("appCtrl", controller)

    qml_file = get_bundle_dir() / "main.qml"
    engine.load(str(qml_file))

    if not engine.rootObjects():
        sys.exit(-1)

    sys.exit(app.exec())


if __name__ == "__main__":
    main()
