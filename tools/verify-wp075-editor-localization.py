"""Exercise the built editor's locale, commands, and format controls in real browsers."""

import argparse
import json
from pathlib import Path
import re

from playwright.sync_api import sync_playwright


LOCALES = {
    "zh-Hans": ("输入 '/' 以使用命令", "一级标题", "字样与格式", "段落字样", "标题 1", "跟随全局", "选字 AI"),
    "zh-Hant": ("輸入 '/' 以使用指令", "一級標題", "字樣與格式", "段落樣式", "標題 1", "跟隨全域", "選字 AI"),
    "en": ("Type '/' for commands", "Heading 1", "Text and formatting", "Paragraph style", "Heading 1",
           "Use global default", "Ask AI about selection"),
}


def verify_catalog():
    source = Path(__file__).resolve().parents[1] / "editor-src" / "src"
    catalog = (source / "localization.js").read_text()
    editor = (source / "main.jsx").read_text()
    entries = re.findall(r"^\s*(\w+): (\[.*\]),$", catalog, re.MULTILINE)
    assert entries and len({name for name, _ in entries}) == len(entries), "duplicate or empty copy catalog"
    keys = set(re.findall(r'\bt\("(\w+)"', editor + catalog))
    for array in ("FORMAT_COLORS", "AI_ACTIONS"):
        items = re.search(rf"const {array} = (\[.*\]);", editor)
        keys.update(json.loads(items[1]))
    keys.update({"textSwatch", "highlightSwatch", "styleSwatch"})
    assert keys == {name for name, _ in entries}, "missing or unused editor translation key"
    for name, source_values in entries:
        values = json.loads(source_values)
        assert len(values) == len(LOCALES) and all(values), (name, "missing translation")
        fields = [set(re.findall(r"\{(\w+)\}", value)) for value in values]
        assert all(field_set == fields[0] for field_set in fields), (name, "inconsistent format arguments")
    print(f"PASS {len(entries)} custom editor keys (three values each and matching format arguments)")


def verify(browser, url, requested, expected):
    placeholder, slash_heading, toolbar, paragraph, heading, inherit, ai = LOCALES[expected]
    page = browser.new_page(locale="fr-FR", viewport={"width": 280, "height": 300})
    errors = []
    page.on("pageerror", lambda error: errors.append(str(error)))
    if requested is not None:
        page.add_init_script(script=f"window.__floatNotesLanguage = {json.dumps(requested)}")
    page.goto(url)
    page.wait_for_function("window.FloatNotes && document.querySelector('.bn-editor')")
    assert page.locator("html").get_attribute("lang") == expected, (requested, "document language")
    inline = page.locator(".bn-editor .bn-inline-content").first
    inline.click()
    inline.evaluate(
        "(node, text) => { if (getComputedStyle(node, '::before').content !== JSON.stringify(text)) throw Error("
        "'Unexpected placeholder: ' + getComputedStyle(node, '::before').content) }", placeholder
    )

    page.keyboard.type("/")
    page.get_by_text(slash_heading, exact=True).first.wait_for()
    page.keyboard.press("Escape")
    page.evaluate("FloatNotes.load('Locale fixture')")
    page.get_by_text("Locale fixture", exact=True).wait_for()
    page.evaluate("FloatNotes.setFormatBarVisible(true); FloatNotes.setAIEnabled(true)")
    dock = page.get_by_role("toolbar", name=toolbar)
    dock.get_by_role("button", name=ai, exact=True).wait_for()
    dock.get_by_role("button", name=paragraph, exact=True).click()
    page.locator(".fn-format-popover").get_by_role("button", name=heading, exact=True).wait_for()
    page.keyboard.press("Escape")
    dock.locator(".fn-format-trigger").nth(1).click()
    style_panel = page.locator(".fn-format-popover")
    style_panel.get_by_role("button", name=inherit, exact=False).wait_for()
    clipped = style_panel.locator(".fn-format-options button, .fn-style-actions button").evaluate_all(
        "items => items.filter(item => item.scrollWidth > item.clientWidth + 1).map(item => item.textContent.trim())"
    )
    assert not clipped, (requested, "clipped labels at minimum note width", clipped)
    assert not errors, errors
    page.close()
    print(f"PASS {requested or 'unspecified'} -> {expected}: empty hint, slash menu, custom format/AI controls")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("html", type=Path)
    parser.add_argument("browser", choices=("chromium", "webkit"))
    args = parser.parse_args()
    url = args.html.resolve().as_uri()
    verify_catalog()
    with sync_playwright() as playwright:
        browser = getattr(playwright, args.browser).launch(headless=True)
        for tag in LOCALES:
            verify(browser, url, tag, tag)
        verify(browser, url, None, "zh-Hans")
        verify(browser, url, "fr-FR", "zh-Hans")
        browser.close()


if __name__ == "__main__":
    main()
