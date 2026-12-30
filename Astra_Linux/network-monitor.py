#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Astra Network Monitor — пользовательский монитор доступности сети.

Запуск: python3 network-monitor.py
Самопроверка: python3 network-monitor.py --self-test
Зависимости GUI: python3-pyqt5; проверки: curl, ping (необязательно), nmcli.
Приложение не изменяет настройки сети и не запрашивает административные права.
"""
import logging
from logging.handlers import RotatingFileHandler
import os
from pathlib import Path
import queue
import re
import subprocess
import sys
import threading
from urllib.parse import urlsplit

INTERVAL_MS = 30000
FAILURE_THRESHOLD = 3
HOST_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9.:-]{0,252}$")


def validate_target(url, host):
    url, host = url.strip(), host.strip()
    try:
        parsed = urlsplit(url)
        port = parsed.port
    except ValueError:
        raise ValueError("Некорректный адрес HTTPS.")
    if (parsed.scheme != "https" or not parsed.hostname or
            parsed.username is not None or parsed.password is not None or
            parsed.query or parsed.fragment or
            any(c.isspace() or ord(c) < 32 for c in url) or
            not HOST_RE.fullmatch(parsed.hostname) or
            (port is not None and not 1 <= port <= 65535)):
        raise ValueError("Введите HTTPS-адрес без логина, пароля и параметров запроса.")
    if host and not HOST_RE.fullmatch(host):
        raise ValueError("Введите корректное имя узла или IP для ping.")
    return url, host


def command(args, timeout):
    try:
        result = subprocess.run(args, stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, timeout=timeout,
                                encoding="utf-8", errors="replace", check=False)
        return result.returncode, result.stdout.strip()
    except FileNotFoundError:
        return None, "missing"
    except subprocess.TimeoutExpired:
        return None, "timeout"
    except (OSError, ValueError):
        return None, "error"


def check_network(url, host):
    url, host = validate_target(url, host)
    code, output = command(["nmcli", "-t", "-f", "NAME", "connection", "show", "--active"], 4)
    profiles = (output.replace("\n", ", ") or "Нет активных профилей") if code == 0 else "Нет данных NetworkManager"
    if host:
        ping_code, ping_output = command(["ping", "-n", "-c", "1", "-W", "2", host], 4)
        ping_status = ("Есть ответ" if ping_code == 0 else
                       "Нет ответа" if ping_code is not None else
                       "Утилита недоступна" if ping_output == "missing" else "Проверка не завершена")
    else:
        ping_status = "Не настроен"
    http_code, output = command(["curl", "-q", "--silent", "--output", "/dev/null",
                                 "--write-out", "%{http_code}", "--connect-timeout", "4",
                                 "--max-time", "8", "--proto", "=https", "--url", url], 10)
    if http_code == 0 and re.fullmatch(r"[1-5][0-9]{2}", output):
        status = "up" if output[0] in "23" else "down"
        detail = "HTTP " + output
    elif http_code is None and output == "missing":
        status, detail = "unknown", "Утилита curl не установлена"
    else:
        status, detail = "down", "HTTPS-проверка не завершена"
    return {"profiles": profiles, "ping": ping_status, "status": status, "detail": detail}


class AlertState:
    def __init__(self):
        self.failures = 0
        self.outage = False

    def observe(self, status):
        if status == "unknown":
            self.failures = 0
            return None
        if status == "up":
            self.failures = 0
            if self.outage:
                self.outage = False
                return "Восстановлена доступность сервиса"
            return None
        self.failures += 1
        if not self.outage and self.failures >= FAILURE_THRESHOLD:
            self.outage = True
            return "Сервис недоступен: несколько неудачных проверок подряд"
        return None


def main():
    try:
        from PyQt5 import QtCore, QtWidgets
    except ImportError:
        print("Не найден PyQt5. Для запуска нужен пакет python3-pyqt5.", file=sys.stderr)
        return 2

    class Window(QtWidgets.QWidget):
        def __init__(self):
            super().__init__()
            self.setWindowTitle("Astra Network Monitor")
            self.setMinimumWidth(440)
            self.resize(490, 460)
            self.settings = QtCore.QSettings("AstraNetworkMonitor", "Monitor")
            self.events = queue.Queue()
            self.worker = None
            self.generation = 0
            self.running = False
            self.alerts = AlertState()
            self.last_event = None
            self.allow_close = False
            self.log_error = False
            self.logger = self.make_logger()

            layout = QtWidgets.QVBoxLayout(self)
            layout.setContentsMargins(18, 18, 18, 18)
            layout.setSpacing(12)
            title = QtWidgets.QLabel("Монитор сети")
            title.setStyleSheet("font-size: 22px; font-weight: bold;")
            layout.addWidget(title)
            self.state = QtWidgets.QLabel("Мониторинг не запущен")
            self.state.setWordWrap(True)
            layout.addWidget(self.state)
            form = QtWidgets.QFormLayout()
            self.profiles = QtWidgets.QLabel("—")
            self.profiles.setWordWrap(True)
            self.profiles.setTextFormat(QtCore.Qt.PlainText)
            self.ping_status = QtWidgets.QLabel("—")
            self.https_status = QtWidgets.QLabel("—")
            form.addRow("Активные профили", self.profiles)
            form.addRow("Ping", self.ping_status)
            form.addRow("HTTPS", self.https_status)
            layout.addLayout(form)

            options = QtWidgets.QGroupBox("Параметры проверки")
            inputs = QtWidgets.QFormLayout(options)
            self.url = QtWidgets.QLineEdit(str(self.settings.value("url", "")))
            self.url.setPlaceholderText("https://example.org")
            self.host = QtWidgets.QLineEdit(str(self.settings.value("host", "")))
            self.host.setPlaceholderText("Необязательно")
            inputs.addRow("HTTPS-адрес", self.url)
            inputs.addRow("Узел для ping", self.host)
            layout.addWidget(options)

            buttons = QtWidgets.QHBoxLayout()
            self.start_button = QtWidgets.QPushButton("Начать мониторинг")
            self.start_button.clicked.connect(self.toggle)
            self.once_button = QtWidgets.QPushButton("Проверить сейчас")
            self.once_button.clicked.connect(self.check_once)
            buttons.addWidget(self.start_button)
            buttons.addWidget(self.once_button)
            layout.addLayout(buttons)
            self.log_view = QtWidgets.QPlainTextEdit()
            self.log_view.setReadOnly(True)
            self.log_view.setMaximumBlockCount(200)
            self.log_view.setPlaceholderText("Здесь появятся события мониторинга")
            layout.addWidget(self.log_view, 1)
            if self.log_error:
                layout.addWidget(QtWidgets.QLabel("Журнал на диске недоступен; события видны в окне."))

            icon = self.style().standardIcon(QtWidgets.QStyle.SP_ComputerIcon)
            self.setWindowIcon(icon)
            self.tray = None
            if QtWidgets.QSystemTrayIcon.isSystemTrayAvailable():
                self.tray = QtWidgets.QSystemTrayIcon(icon, self)
                self.tray.setToolTip("Astra Network Monitor")
                menu = QtWidgets.QMenu(self)
                menu.addAction("Открыть", self.show_window)
                menu.addAction("Проверить сейчас", self.check_once)
                menu.addSeparator()
                menu.addAction("Выход", self.quit_app)
                self.tray.setContextMenu(menu)
                self.tray.activated.connect(self.tray_activated)
                self.tray.show()
            QtWidgets.QApplication.instance().setQuitOnLastWindowClosed(self.tray is None)
            self.timer = QtCore.QTimer(self)
            self.timer.setInterval(INTERVAL_MS)
            self.timer.timeout.connect(self.start_check)
            self.poller = QtCore.QTimer(self)
            self.poller.timeout.connect(self.process_results)
            self.poller.start(250)

        def make_logger(self):
            log = logging.getLogger("astra_network_monitor")
            log.setLevel(logging.INFO)
            log.propagate = False
            try:
                folder = Path(QtCore.QStandardPaths.writableLocation(QtCore.QStandardPaths.AppLocalDataLocation))
                folder.mkdir(parents=True, exist_ok=True, mode=0o700)
                handler = RotatingFileHandler(str(folder / "monitor.log"), maxBytes=256*1024,
                                              backupCount=2, encoding="utf-8")
                handler.setFormatter(logging.Formatter("%(asctime)s %(message)s"))
                log.addHandler(handler)
            except OSError:
                log.addHandler(logging.NullHandler())
                self.log_error = True
            return log

        def record(self, message):
            stamp = QtCore.QDateTime.currentDateTime().toString("HH:mm:ss")
            self.log_view.appendPlainText(stamp + "  " + message)
            self.logger.info(message)

        def target(self):
            try:
                url, host = validate_target(self.url.text(), self.host.text())
            except ValueError as exc:
                self.state.setText(str(exc))
                return None
            self.settings.setValue("url", url)
            self.settings.setValue("host", host)
            return url, host

        def toggle(self):
            if self.running:
                self.running = False
                self.timer.stop()
                self.generation += 1
                self.start_button.setText("Начать мониторинг")
                self.url.setEnabled(True)
                self.host.setEnabled(True)
                self.state.setStyleSheet("")
                self.state.setText("Мониторинг остановлен")
                self.record("Мониторинг остановлен")
                return
            if not self.target():
                return
            self.generation += 1
            self.running = True
            self.alerts = AlertState()
            self.last_event = None
            self.start_button.setText("Остановить мониторинг")
            self.url.setEnabled(False)
            self.host.setEnabled(False)
            self.record("Мониторинг запущен")
            self.timer.start()
            self.start_check()

        def check_once(self):
            self.start_check()

        def start_check(self):
            if self.worker and self.worker.is_alive():
                self.state.setText("Проверка уже выполняется")
                return
            target = self.target()
            if not target:
                return
            generation = self.generation
            self.state.setStyleSheet("")
            self.state.setText("Проверка доступности…")
            self.once_button.setEnabled(False)
            def run():
                try:
                    result = check_network(*target)
                except Exception:
                    result = {"profiles": "Нет данных", "ping": "Нет данных", "status": "unknown",
                              "detail": "Ошибка диагностики"}
                self.events.put((generation, result))
            self.worker = threading.Thread(target=run, daemon=True)
            self.worker.start()

        def process_results(self):
            while True:
                try:
                    generation, result = self.events.get_nowait()
                except queue.Empty:
                    break
                self.once_button.setEnabled(True)
                if generation != self.generation:
                    continue
                self.profiles.setText(result["profiles"])
                self.ping_status.setText(result["ping"])
                self.https_status.setText(result["detail"])
                status = result["status"]
                titles = {"up": "Сервис доступен", "down": "Сбой доступности", "unknown": "Нет данных о доступности"}
                self.state.setText(titles[status])
                self.state.setStyleSheet("font-weight: bold; color: " + {"up": "#25834b", "down": "#bb4242", "unknown": "#b07819"}[status])
                event = (status, result["detail"])
                if event != self.last_event:
                    self.last_event = event
                    self.record(titles[status] + " — " + result["detail"])
                if self.running:
                    alert = self.alerts.observe(status)
                    if alert:
                        self.record(alert)
                        if self.tray:
                            kind = (QtWidgets.QSystemTrayIcon.Information if status == "up" else QtWidgets.QSystemTrayIcon.Warning)
                            self.tray.showMessage("Astra Network Monitor", alert, kind, 5000)

        def tray_activated(self, reason):
            if reason == QtWidgets.QSystemTrayIcon.Trigger:
                self.show_window()

        def show_window(self):
            self.showNormal()
            self.raise_()
            self.activateWindow()

        def closeEvent(self, event):
            if self.tray is not None and not self.allow_close:
                self.hide()
                event.ignore()
            else:
                event.accept()

        def quit_app(self):
            self.allow_close = True
            self.timer.stop()
            if self.tray:
                self.tray.hide()
            QtWidgets.QApplication.instance().quit()

    app = QtWidgets.QApplication(sys.argv)
    app.setApplicationName("AstraNetworkMonitor")
    app.setOrganizationName("AstraNetworkMonitor")
    window = Window()
    window.show()
    return app.exec_()


def self_test():
    import unittest
    from unittest.mock import patch

    class Tests(unittest.TestCase):
        def test_valid(self):
            self.assertEqual(validate_target("https://example.org/path", "192.0.2.1"),
                             ("https://example.org/path", "192.0.2.1"))

        def test_invalid(self):
            for url in ("http://example.org", "https://someone:password@example.org", "https://example.org/?token=x", "https://"):
                with self.assertRaises(ValueError):
                    validate_target(url, "")
            with self.assertRaises(ValueError):
                validate_target("https://example.org", "-c5")

        def test_monitor_healthy_despite_ping(self):
            with patch(__name__ + ".command", side_effect=[(0, "Wired"), (1, ""), (0, "200")]):
                result = check_network("https://example.org", "192.0.2.1")
                self.assertEqual(result["status"], "up")
                self.assertEqual(result["ping"], "Нет ответа")

        def test_service_unavailable(self):
            with patch(__name__ + ".command", side_effect=[(0, ""), (0, "503")]):
                result = check_network("https://example.org", "")
                self.assertEqual(result["status"], "down")

        def test_missing_curl(self):
            with patch(__name__ + ".command", side_effect=[(0, ""), (None, "missing")]):
                self.assertEqual(check_network("https://example.org", "")["status"], "unknown")

        def test_outage_and_recovery(self):
            state = AlertState()
            self.assertIsNone(state.observe("down"))
            self.assertIsNone(state.observe("down"))
            self.assertIsNotNone(state.observe("down"))
            self.assertIsNone(state.observe("down"))
            self.assertIsNotNone(state.observe("up"))
            self.assertIsNone(state.observe("up"))

        def test_unknown_resets_pending(self):
            state = AlertState()
            state.observe("down")
            state.observe("down")
            state.observe("unknown")
            self.assertIsNone(state.observe("down"))

    result = unittest.TextTestRunner(verbosity=2).run(unittest.defaultTestLoader.loadTestsFromTestCase(Tests))
    return 0 if result.wasSuccessful() else 1


if __name__ == "__main__":
    sys.exit(self_test() if "--self-test" in sys.argv else main())
