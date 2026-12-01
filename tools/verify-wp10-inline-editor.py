"""Exercise local calculation annotations in the built editor on Chromium and WebKit."""

import argparse
import json
from pathlib import Path

from playwright.sync_api import expect, sync_playwright


RESULT = '.fn-inline-calculation'
LOCALES = {
    'zh-Hans': '将结果 1,088 写入正文',
    'zh-Hant': '將結果 1,088 寫入正文',
    'en': 'Insert result 1,088 as text',
}


def editor_page(browser, html, locale='en'):
    page = browser.new_page(viewport={'width': 670, 'height': 720})
    page.add_init_script(f'window.__floatNotesLanguage = {json.dumps(locale)}')
    page.add_init_script('''
      window.__messages = [];
      window.webkit = { messageHandlers: { floatnotes: { postMessage: msg => window.__messages.push(msg) } } };
    ''')
    page.goto(html.as_uri())
    page.wait_for_function('window.FloatNotes && document.querySelector(".bn-editor")')
    page.evaluate('FloatNotes.setAIEnabled(true)')  # Read the live document through the existing bridge.
    return page


def read_markdown(page):
    return page.evaluate('async () => (await FloatNotes.readForAI()).markdown')


def load(page, markdown):
    page.evaluate('value => FloatNotes.load(value)', markdown)


def place_caret_after(editor, text):
    row = editor.get_by_text(text, exact=True)
    row.click()
    # WebKit headless maps End to document scrolling. Set the browser's native
    # caret explicitly so Shift-Enter exercises the same editor position.
    row.evaluate('node => getSelection().collapse(node.firstChild, node.firstChild.length)')


def verify(browser, html):
    page = editor_page(browser, html)
    errors, requests = [], []
    page.on('pageerror', lambda error: errors.append(str(error)))
    page.on('request', lambda request: requests.append(request.url))
    editor = page.locator('.bn-editor')
    badge = page.locator(RESULT)
    editor.locator('.bn-inline-content').first.click()
    page.keyboard.type('1280 * 0.85 ')
    expect(badge).to_have_count(0)
    page.keyboard.type('=')
    expect(badge).to_have_text('1,088', timeout=2_000)
    before = read_markdown(page)
    assert before.strip().replace(r'\*', '*') == '1280 * 0.85 =', before
    assert not badge.evaluate('''button => {
      const rect = button.getBoundingClientRect();
      return FloatNotes.isBlankAt(rect.x + rect.width / 2, rect.y + rect.height / 2);
    }'''), 'calculation must not be an editor blank-drag region'
    page.evaluate('FloatNotes.exportNow()')
    page.wait_for_function('value => window.__messages.some(x => x.type === "change" && x.markdown === value)', arg=before)
    page.get_by_role('button', name=LOCALES['en']).click()
    expect(badge).to_have_count(0)
    assert '= 1088' in read_markdown(page), read_markdown(page)
    page.keyboard.press('Meta+z')
    expect(badge).to_have_text('1,088')
    assert read_markdown(page) == before, read_markdown(page)
    print('PASS live annotation, clean native export, click materialization, isolated Command-Z')

    load(page, '交通 120\n\n- 咖啡 38\n- 膳食 100 + 98 =\n\n合计')
    expect(badge).to_have_text(['198', '356'])
    expect(page.get_by_role('button', name='Insert result 356 as text')).to_be_enabled()
    page.get_by_role('button', name='Insert result 356 as text').focus()
    page.keyboard.press('Enter')
    assert '合计 = 356' in read_markdown(page), read_markdown(page)
    page.keyboard.press('Meta+z')
    expect(badge).to_have_text(['198', '356'])
    print('PASS adjacent blocks and list rows, bare localized sum, accessible keyboard conversion')

    load(page, '8\n\n## 999\n\nsum\n\n1 / 0 =\n\n12 / =\n\n`3 + 4 =`\n\n[2 + 5 =](https://example.invalid/)\n\n```text\n2 + 2 =\n99\n```\n\nsum')
    expect(editor.get_by_text('1 / 0 =')).to_be_visible()
    expect(editor.locator('code', has_text='2 + 2 =')).to_be_visible()
    expect(badge).to_have_count(0)
    load(page, '42')
    place_caret_after(editor, '42')
    page.keyboard.press('Enter')
    page.keyboard.press('Enter')
    page.keyboard.type('sum')
    expect(editor.get_by_text('sum', exact=True)).to_be_visible()
    expect(badge).to_have_count(0)
    load(page, '12')
    place_caret_after(editor, '12')
    page.keyboard.press('Shift+Enter')
    page.keyboard.type('sum =')
    assert '12' in read_markdown(page), read_markdown(page)
    expect(badge).to_have_text('12')
    page.get_by_role('button', name='Insert result 12 as text').click()
    assert 'sum = 12' in read_markdown(page), read_markdown(page)
    print('PASS code/inline code/links/invalid expressions, structural breaks and a Shift-Enter line')

    load(page, '10 + 2 =')
    expect(badge).to_have_text('12')
    editor.evaluate('el => el.dispatchEvent(new CompositionEvent("compositionstart", {data: "拟", bubbles: true}))')
    expect(badge).to_be_hidden()
    assert '= 12' not in read_markdown(page)
    editor.evaluate('el => el.dispatchEvent(new CompositionEvent("compositionend", {data: "拟", bubbles: true}))')
    expect(badge).to_be_visible()
    page.evaluate('FloatNotes.setEditable(false)')
    expect(badge).to_be_hidden()
    page.evaluate('FloatNotes.setEditable(true)')
    expect(badge).to_be_visible()
    assert not errors and not requests, (errors, requests)
    print('PASS synthetic IME suppression/resume, read-only guard, zero network requests and page errors')
    page.close()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('html', type=Path)
    parser.add_argument('browser', choices=('chromium', 'webkit'))
    args = parser.parse_args()
    with sync_playwright() as playwright:
        browser = getattr(playwright, args.browser).launch(headless=True)
        verify(browser, args.html.resolve())
        for locale, aria_label in LOCALES.items():
            page = editor_page(browser, args.html.resolve(), locale)
            load(page, '1280 * 0.85 =')
            expect(page.get_by_role('button', name=aria_label)).to_have_text('1,088')
            page.close()
        browser.close()
    print('PASS exposed result label in Simplified Chinese, Traditional Chinese and English')


if __name__ == '__main__':
    main()
