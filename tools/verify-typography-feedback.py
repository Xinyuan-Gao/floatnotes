"""Verify dock font feedback against live text, with synthetic-only fixtures."""
import runpy
from pathlib import Path
from playwright.sync_api import sync_playwright, expect

helpers = runpy.run_path(str(Path(__file__).with_name('verify-typography-editor.py')))
page_for, load, select, open_panel, markdown, sizes = [helpers[key] for key in ['page_for','load','select','open_panel','markdown','sizes']]
OUT = helpers['OUT']

def label(page):
    return page.locator('.fn-dock [data-group=typography] .fn-format-trigger-label')

def close_panel(page):
    page.evaluate('FloatNotes.dismissFormatMenu()')
    expect(page.locator('.fn-format-popover')).to_have_count(0)

def verify(browser, engine):
    page = page_for(browser)
    errors=[];page.on('pageerror',lambda error: errors.append(str(error)))
    load(page,'前缀 统一性与野生感 后缀\n\n是')
    page.locator('.bn-editor').evaluate("e=>e.style.paddingTop='120px'")
    select(page)
    initial_sizes=sizes(page)
    for font, name in [('hannotate','手札体'),('yuppy','雅痞体')]:
        panel=open_panel(page)
        panel.locator('[data-font='+font+']').click()
        # Pass the existing history delay and any React/paint update; this is stable feedback.
        page.wait_for_timeout(650)
        expect(label(page)).to_have_text(name)
        expect(panel.locator('[data-font='+font+']')).to_have_attribute('aria-pressed','true')
        assert page.evaluate('getSelection().toString()')=='统一性与野生感'
        assert sizes(page)==initial_sizes
        close_panel(page)
        expect(label(page)).to_have_text(name)
        panel=open_panel(page)
        expect(panel.locator('[data-font='+font+']')).to_have_attribute('aria-pressed','true')
        expect(label(page)).to_have_text(name)
        if engine=='webkit' and font=='yuppy':
            page.screenshot(path=str(OUT/'font-feedback-after.png'))
        close_panel(page)
    page.keyboard.press('Meta+z')
    expect(label(page)).to_have_text('手札体')
    panel=open_panel(page)
    expect(panel.locator('[data-font=hannotate]')).to_have_attribute('aria-pressed','true')
    if engine=='webkit':page.screenshot(path=str(OUT/'font-feedback-undo.png'))
    close_panel(page)
    assert 'Hannotate SC' in markdown(page) and 'Yuppy SC' not in markdown(page)
    print(engine,'PASS two font switches, stable label/checkmark, close/reopen, undo, exact range and unchanged sizes')

    # Prefix is inherited system text; combining it with the handwritten phrase is mixed.
    select(page,0,10)
    expect(label(page)).to_have_text('混合字体')
    panel=open_panel(page)
    expect(panel.locator('.fn-font-list [aria-pressed=true]')).to_have_count(0)
    if engine=='webkit':page.screenshot(path=str(OUT/'font-feedback-mixed.png'))
    close_panel(page)
    # A caret within an inline face describes that face, then moves back to the inherited prefix.
    select(page,5,5)
    expect(label(page)).to_have_text('手札体')
    select(page,1,1)
    expect(label(page)).to_have_text('系统默认')
    panel=open_panel(page)
    expect(panel.locator('[data-font=hannotate]')).to_have_attribute('aria-pressed','false')
    expect(panel.locator('[data-font=yuppy]')).to_have_attribute('aria-pressed','false')
    expect(panel.locator('.fn-style-scope')).to_have_text('同步修改本篇全部「正文」')
    if engine=='webkit':page.screenshot(path=str(OUT/'font-feedback-prefix.png'))
    assert not page.evaluate('__messages.some(m=>m.type==="textStyleChange")')
    print(engine,'PASS mixed range neutral label/no false check, inline caret, inherited prefix, zero note/global changes')

    # Unknown imported families must not be mislabeled as the note default.
    load(page,"前缀 <span style=\"font-family:'Unavailable Fixture Font', 'PingFang SC', sans-serif\">统一性与野生感</span> 后缀")
    select(page)
    expect(label(page)).to_have_text('字体')
    assert not errors,errors
    page.close()
    print(engine,'PASS unknown family uses neutral label and no JavaScript errors')

if __name__=='__main__':
    with sync_playwright() as p:
        for engine in ['chromium','webkit']:
            browser=getattr(p,engine).launch();verify(browser,engine);browser.close()
