"""python3 -m pytest test_captcha.py (needs pytest and the server's packages)"""

import asyncio
import os

os.environ.update(
    WEB_CDP="http://cdp.invalid",
    WEB_BROWSER_PAGE="https://browser.invalid",
    WEB_NOTIFY="true",
    WEB_MODEL="m",
    WEB_MODEL_URL="http://model.invalid",
    GATEWAY_TOKEN_FILE="/dev/null",
)

import server


class Chrome:
    """The tabs a browser would hold, and a search page that is always a captcha."""

    def __init__(self):
        self.tabs = {}
        self.opened = 0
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

    async def on_screen(engine):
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
    monkeypatch.setattr(server, "captcha_notice", notice)
    monkeypatch.setattr(server, "chat_json", plan)
    monkeypatch.setattr(server, "ENGINE_GAP", (0.0, 0.0))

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
