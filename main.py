import json
import os
import re
import sys
import threading
from datetime import datetime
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


TRANSLATIONS = {
    "es": {
        "obs_section": "Conexión con OBS",
        "obs_host": "Servidor",
        "obs_port": "Puerto",
        "obs_password": "Contraseña",
        "obs_test": "Probar conexión",
        "obs_testing": "Conectando...",
        "obs_connected": "Conectado (OBS {v})",
        "obs_bad_port": "Puerto inválido",
        "title": "Detalles del Servicio",
        "subtitle": "Actualiza fuentes de texto en vivo en OBS Studio",
        "tab_hymns": "Dir. de Himnos",
        "tab_sermonette": "Sermoncillo",
        "tab_announcements": "Anuncios",
        "tab_sermon": "Sermón",
        "hymns_speaker_label": "Director de himnos",
        "hymns_speaker_placeholder": "Ingresa el nombre...",
        "hymns_numbers_label": "Himnos del servicio (1–191)",
        "hymn_slot_1": "Himno 1",
        "hymn_slot_2": "Himno 2",
        "hymn_slot_3": "Himno 3",
        "hymn_slot_4": "Medio",
        "hymn_slot_5": "Final",
        "hymns_saved_toast": "Himnos actualizados en OBS",
        "hymn_not_found": "No se encontró el himno {n}",
        "hymn_invalid": "Número de himno inválido: {n}",
        "obs_not_connected": "No se pudo conectar a OBS: {err}",
        "announcements_speaker_label": "Persona encargada de Anuncios",
        "announcements_speaker_placeholder": "Ingresa el nombre...",
        "sermonette_title_label": "Título del sermoncillo / mensaje",
        "sermonette_title_placeholder": "Tema del sermoncillo...",
        "sermonette_speaker_label": "Orador del sermoncillo",
        "sermonette_speaker_placeholder": "Nombre del orador...",
        "sermon_title_label": "Título del sermón principal",
        "sermon_title_placeholder": "Tema del sermón...",
        "sermon_speaker_label": "Predicador / Orador",
        "sermon_speaker_placeholder": "Nombre del predicador...",
        "clear_btn": "Limpiar",
        "save_btn": "Guardar en OBS",
        "saved_toast": "Archivos guardados en OBS",
        "error_toast": "Error al guardar archivos",
        "settings_btn": "Ajustes",
        "settings_title": "Configuración",
        "language_label": "Idioma",
        "output_folder_label": "Carpeta de salida OBS",
        "browse_btn": "Examinar...",
        "reset_btn": "Restablecer",
        "close_btn": "Listo",
    },
    "en": {
        "obs_section": "OBS connection",
        "obs_host": "Host",
        "obs_port": "Port",
        "obs_password": "Password",
        "obs_test": "Test connection",
        "obs_testing": "Connecting...",
        "obs_connected": "Connected (OBS {v})",
        "obs_bad_port": "Invalid port",
        "title": "Service Details",
        "subtitle": "Updates text sources live in OBS Studio",
        "tab_hymns": "Hymn Direction",
        "tab_sermonette": "Sermonette",
        "tab_announcements": "Announcements",
        "tab_sermon": "Main Sermon",
        "hymns_speaker_label": "Hymn director",
        "hymns_speaker_placeholder": "Enter name...",
        "hymns_numbers_label": "Service hymns (1–191)",
        "hymn_slot_1": "Hymn 1",
        "hymn_slot_2": "Hymn 2",
        "hymn_slot_3": "Hymn 3",
        "hymn_slot_4": "Middle",
        "hymn_slot_5": "Final",
        "hymns_saved_toast": "Hymns updated in OBS",
        "hymn_not_found": "Hymn {n} not found",
        "hymn_invalid": "Invalid hymn number: {n}",
        "obs_not_connected": "Could not reach OBS: {err}",
        "announcements_speaker_label": "Announcements speaker",
        "announcements_speaker_placeholder": "Enter speaker name...",
        "sermonette_title_label": "Sermonette / message title",
        "sermonette_title_placeholder": "Topic of short message...",
        "sermonette_speaker_label": "Sermonette speaker",
        "sermonette_speaker_placeholder": "Enter speaker name...",
        "sermon_title_label": "Main sermon title",
        "sermon_title_placeholder": "Topic of main sermon...",
        "sermon_speaker_label": "Preacher / main speaker",
        "sermon_speaker_placeholder": "Enter preacher name...",
        "clear_btn": "Clear",
        "save_btn": "Save to OBS",
        "saved_toast": "Files saved to OBS",
        "error_toast": "Failed to save files",
        "settings_btn": "Settings",
        "settings_title": "Settings",
        "language_label": "Language",
        "output_folder_label": "OBS Output Folder",
        "browse_btn": "Browse...",
        "reset_btn": "Reset",
        "close_btn": "Done",
    },
}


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

# Scene ↔ OBS media-source mapping from the "Main" scene collection.
HYMN_SLOTS = (
    ("Hymn1", "Media"),
    ("Hymn2", "Media 2"),
    ("Hymn3", "Media 3"),
    ("HymnMiddle", "Media 4"),
    ("HymnEnd", "Media 5"),
)

DEFAULT_HYMN_DIR = Path(
    os.environ.get("OBS_HYMNS_DIR", str(Path.home() / "Videos" / "hymns"))
)
VIDEO_EXTENSIONS = {".mp4", ".mkv", ".mov", ".m4v", ".webm", ".avi"}


class AppController(QObject):
    languageChanged = Signal(str)
    directoryChanged = Signal(str)
    stringsChanged = Signal()
    hymnsChanged = Signal()
    obsConfigChanged = Signal()
    obsTestFinished = Signal(bool, str)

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

        # Hymn selection (1–191), persisted between services.
        saved_hymn_dir = self._settings.value("hymns_dir", "")
        self._hymn_dir = Path(saved_hymn_dir) if saved_hymn_dir else DEFAULT_HYMN_DIR
        self._hymns = self._load_saved_hymns()
        self._hymn_index_cache = None
        self._hymn_index_mtime = None
        self._search = None
        self._search_source = None
        self._hymn_index()  # warm the cache so the first keystroke is instant
        self._search_engine()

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

    def _write_hymns_json(self, resolved):
        try:
            folder = Path(self._target_dir)
            folder.mkdir(parents=True, exist_ok=True)
            payload = {
                "updated": datetime.now().isoformat(timespec="seconds"),
                "hymns": [
                    {
                        "slot": index + 1,
                        "scene": scene,
                        "source": source,
                        "file": str(path) if path is not None else "",
                    }
                    for index, (scene, source, path) in enumerate(resolved)
                ],
            }
            self._write_text(folder / "hymns.json", json.dumps(payload, ensure_ascii=False, indent=2))
        except OSError as err:
            print(f"Error saving hymns.json: {err}")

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
        resolved = []
        for (scene, source), number in zip(HYMN_SLOTS, numbers):
            if number == 0:
                resolved.append((scene, source, None))
                continue
            name = index.get(number)
            if name is None:
                return self._tr("hymn_not_found").replace("{n}", str(number))
            resolved.append((scene, source, self._hymn_dir / name))

        self._hymns = numbers
        self._settings.setValue("hymns", json.dumps(numbers))
        self.hymnsChanged.emit()
        self._write_hymns_json(resolved)

        updates = [
            (source, str(path))
            for (_scene, source, path) in resolved
            if path is not None
        ]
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

    @Slot(str, str, str, str, str, str, str, result=bool)
    def saveAll(self, hymns_speaker, ann_speaker, srm_title, srm_speaker, main_title, main_speaker, active_tab="sermon"):
        """
        Saves all service sections to dedicated files, plus dynamic current files.
        """
        try:
            folder = Path(self._target_dir)
            folder.mkdir(parents=True, exist_ok=True)

            hymns_spk = hymns_speaker.strip()
            ann_spk = ann_speaker.strip()
            srm_ttl = srm_title.strip()
            srm_spk = srm_speaker.strip()
            main_ttl = main_title.strip()
            main_spk = main_speaker.strip()

            files = {
                # Hymn Direction
                "hymns_speaker.txt": hymns_spk,
                # Announcements
                "announcements_speaker.txt": ann_spk,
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
                "announcements": ("", ann_spk),
                "sermonette": (srm_ttl, srm_spk),
            }
            title, speaker = current.get(active_tab, (main_ttl, main_spk))
            files["current_title.txt"] = title
            files["current_speaker.txt"] = speaker
            files["current_combined.txt"] = self._combine(title, speaker)

            for filename, content in files.items():
                self._write_text(folder / filename, content)

            return True
        except Exception as err:
            print(f"Error saving service files: {err}")
            return False


def main():
    app = QApplication(sys.argv)
    app.setOrganizationName("ChurchMedia")
    app.setApplicationName("ObsTitler")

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
