"""python3 -m pytest test_captcha.py (needs pytest and the server's packages)"""

import asyncio
import os
import tempfile
from pathlib import Path

os.environ.update(
    WEB_CDP="http://cdp.invalid",
    WEB_BROWSER_PAGE="https://browser.invalid",
    WEB_NOTIFY="true",
    WEB_MODEL="m",
    WEB_MODEL_URL="http://model.invalid",
    GATEWAY_TOKEN_FILE="/dev/null",
)

import pytest
import server


class Chrome:
    """The tabs a browser would hold, and a search page that is always a captcha."""

    def __init__(self):
        self.tabs = {}
        self.opened = 0
        self.looks = 0
        self.solved_at = 0
        self.patience = 0
        self.walled = set(server.ENGINES)

    def tab(self):
        chrome = self

        class Tab(server.Tab):
            async def __aenter__(self):
                chrome.opened += 1
                self.target = {"id": str(chrome.opened)}
                return self

            async def __aexit__(self, *_):
                if not self.keep:
                    chrome.tabs.pop(self.target["id"], None)

            async def open(self, url, *_, **__):
                host = url.split("/")[2]
                chrome.tabs[self.target["id"]] = f"https://{host}/showcaptcha"

            async def walled(self):
                return any(
                    server.ENGINE_HOSTS[name].search(chrome.tabs[self.target["id"]].split("/")[2])
                    for name in chrome.walled
                )

            async def eval(self, expression, *_, **__):
                if expression == server.RESULTS:
                    return []
                return chrome.tabs[self.target["id"]]

            async def call(self, *_, **__):
                return {}

        return Tab


def searched_twice(monkeypatch, chrome):
    notices = []

    async def nothing():
        pass

    async def on_screen(engine):
        chrome.looks += 1
        if chrome.looks == chrome.solved_at:
            chrome.tabs.clear()
            chrome.walled = set()
        for url in chrome.tabs.values():
            if server.ENGINE_HOSTS[engine].search(url.split("/")[2]):
                return url

    async def notice(engines):
        notices.append(engines)
        return "told"

    async def plan(*_, **__):
        return {"queries": [], "urls": []}

    class Progress:
        async def report(self, message):
            pass

    monkeypatch.setattr(server, "Tab", chrome.tab())
    monkeypatch.setattr(server, "captcha_on_screen", on_screen)
    monkeypatch.setattr(server, "close_solved_tabs", nothing)
    monkeypatch.setattr(server, "HELD", set())
    monkeypatch.setattr(server, "captcha_notice", notice)
    monkeypatch.setattr(server, "chat_json", plan)
    monkeypatch.setattr(server, "ENGINE_GAP", (0.0, 0.0))
    monkeypatch.setattr(server, "STATE", Path(tempfile.mkdtemp()) / "state.json")
    monkeypatch.setattr(server, "CAPTCHA_WAIT", chrome.patience)
    monkeypatch.setattr(server, "CAPTCHA_POLL", 0.01)

    async def twice():
        first = await server.research("q", "", "quick", Progress())
        second = await server.research("q", "", "quick", Progress())
        return first, second

    first, second = asyncio.run(twice())
    return first, second, notices


def test_a_captcha_stays_on_screen_and_is_not_searched_again(monkeypatch):
    chrome = Chrome()
    first, second, notices = searched_twice(monkeypatch, chrome)
    assert len(chrome.tabs) == len(server.ENGINES)
    assert chrome.opened == len(server.ENGINES)
    assert len(notices) == 1
    assert "told" in first and server.WAIT in first
    assert "still waiting" in second


def test_one_captcha_stays_open_and_is_told_while_the_other_engine_answers(monkeypatch):
    chrome = Chrome()
    chrome.walled = {"google"}
    first, second, notices = searched_twice(monkeypatch, chrome)
    assert list(chrome.tabs.values()) == ["https://www.google.com/showcaptcha"]
    assert notices == [["google"]]
    assert "told" in first and server.WAIT not in first
    assert "told" not in second


def test_only_a_solved_captcha_tab_is_closed(monkeypatch):
    tabs = [
        {"id": "solved", "url": "https://ya.ru/search/?text=q"},
        {"id": "waiting", "url": "https://ya.ru/showcaptcha"},
        {"id": "theirs", "url": "https://example.org/"},
    ]
    closed = []

    class Client:
        def __init__(self, **_):
            pass

        async def __aenter__(self):
            return self

        async def __aexit__(self, *_):
            pass

        async def get(self, url):
            if "/json/close/" in url:
                closed.append(url.rsplit("/", 1)[1])
            return server.httpx.Response(200, json=tabs, request=server.httpx.Request("GET", url))

    monkeypatch.setattr(server.httpx, "AsyncClient", Client)
    monkeypatch.setattr(server, "HELD", {"solved", "waiting", "gone"})
    asyncio.run(server.close_solved_tabs())
    assert closed == ["solved"]
    assert server.HELD == {"waiting"}


def test_a_blocked_search_waits_and_goes_on_once_the_captcha_is_solved(monkeypatch):
    chrome = Chrome()
    chrome.patience, chrome.solved_at = 5, 12
    first, _, notices = searched_twice(monkeypatch, chrome)
    assert len(notices) == 1
    assert server.WAIT not in first and "still waiting" not in first
    assert chrome.opened > len(server.ENGINES)


def test_every_session_takes_its_turn_from_one_record(monkeypatch, tmp_path):
    monkeypatch.setattr(server, "STATE", tmp_path / "state.json")
    monkeypatch.setattr(server, "ENGINE_GAP", (30.0, 30.0))
    assert server.turn("google", 100) == 0
    assert 29 < server.turn("google", 100) <= 30
    with pytest.raises(TimeoutError):
        server.turn("google", 10)
    assert server.turn("yandex", 100) == 0


def test_a_blocked_engine_rests_while_another_is_free(monkeypatch, tmp_path):
    monkeypatch.setattr(server, "STATE", tmp_path / "state.json")
    server.rest("google")
    assert server.rested("google") == "yandex"
    server.rest("yandex")
    assert server.rested("google") == "google"


def test_a_sign_in_page_rests_the_engine_and_asks_nobody(monkeypatch, tmp_path):
    chrome = Chrome()
    chrome.walled = set()
    base = chrome.tab()

    class SignIn(base):
        async def eval(self, expression, *_, **__):
            return "https://accounts.google.com/signin"

    monkeypatch.setattr(server, "Tab", SignIn)
    monkeypatch.setattr(server, "STATE", tmp_path / "state.json")
    monkeypatch.setattr(server, "ENGINE_GAP", (0.0, 0.0))

    async def nothing(*_):
        return None

    monkeypatch.setattr(server, "captcha_on_screen", nothing)
    monkeypatch.setattr(server, "close_solved_tabs", nothing)
    with pytest.raises(RuntimeError, match="sign in"):
        asyncio.run(server.engine_results("google", "q", 10))
    assert server.rested("google") == "yandex"
    assert not chrome.tabs
