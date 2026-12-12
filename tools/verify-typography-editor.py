"""Synthetic-only checks against the real bundled BlockNote editor (no clipboard)."""
import json
import os
import tempfile
from pathlib import Path
from playwright.sync_api import sync_playwright, expect

ROOT = Path(__file__).resolve().parents[1]
# Keep synthetic fixtures self-contained; evidence never enters the source tree.
OUT = Path(os.environ.get('FLOATNOTES_TYPOGRAPHY_EVIDENCE') or tempfile.mkdtemp(prefix='floatnotes-typography-evidence.'))
OUT.mkdir(parents=True, exist_ok=True)
FONTS = [
    {
        "id": "system",
        "label": "系统默认",
        "css": "-apple-system, BlinkMacSystemFont, \"PingFang SC\", sans-serif"
    },
    {
        "css": "\"PingFang SC\", \"Hiragino Sans GB\", sans-serif",
        "id": "pingfang",
        "label": "苹方 · 黑体"
    },
    {
        "id": "heiti",
        "css": "\"Heiti SC\", \"PingFang SC\", sans-serif",
        "label": "黑体"
    },
    {
        "id": "songti",
        "css": "\"Songti SC\", \"STSong\", serif",
        "label": "宋体"
    },
    {
        "css": "\"Kaiti SC\", \"STKaiti\", serif",
        "id": "kaiti",
        "label": "楷体"
    },
    {
        "id": "yuanti",
        "label": "圆体",
        "css": "\"Yuanti SC\", \"PingFang SC\", sans-serif"
    },
    {
        "id": "hiragino",
        "css": "\"Hiragino Sans GB\", \"PingFang SC\", sans-serif",
        "label": "冬青黑体"
    },
    {
        "id": "mono",
        "css": "Menlo, \"PingFang SC\", monospace",
        "label": "等宽"
    },
    {
        "label": "手札体",
        "css": "\"Hannotate SC\", \"PingFang SC\", sans-serif",
        "id": "hannotate"
    },
    {
        "label": "翩翩体",
        "css": "\"HanziPen SC\", \"Kaiti SC\", serif",
        "id": "hanzipen"
    },
    {
        "label": "娃娃体",
        "css": "\"Wawati SC\", \"Yuanti SC\", sans-serif",
        "id": "wawati"
    },
    {
        "id": "xingkai",
        "css": "\"Xingkai SC\", \"Kaiti SC\", serif",
        "label": "行楷"
    },
    {
        "css": "\"Weibei SC\", \"Songti SC\", serif",
        "id": "weibei",
        "label": "魏碑"
    },
    {
        "label": "隶变",
        "css": "\"Libian SC\", \"Songti SC\", serif",
        "id": "libian"
    },
    {
        "label": "报隶",
        "id": "baoli",
        "css": "\"Baoli SC\", \"Songti SC\", serif"
    },
    {
        "css": "\"LingWai SC\", \"Kaiti SC\", serif",
        "id": "lingwai",
        "label": "凌慧体"
    },
    {
        "label": "雅痞体",
        "id": "yuppy",
        "css": "\"Yuppy SC\", \"PingFang SC\", sans-serif"
    }
]
PHRASE = '统一性与野生感'

def page_for(browser, width=620):
    page = browser.new_page(viewport={'width': width, 'height': 680})
    page.add_init_script('window.__floatNotesLanguage="zh-Hans"; window.__messages=[]; window.webkit={messageHandlers:{floatnotes:{postMessage:m=>__messages.push(m)}}}')
    page.goto((ROOT / 'editor-src/dist/index.html').as_uri())
    page.wait_for_function('window.FloatNotes')
    page.evaluate('fonts=>{FloatNotes.setTextStyles({styles:{body:{size:14},h1:{size:24},h2:{size:20},h3:{size:18},quote:{size:14}},fonts});FloatNotes.setAIEnabled(true);FloatNotes.setFormatBarVisible(true)}', FONTS)
    return page

def load(page, md):
    page.evaluate('md=>{FloatNotes.dismissFormatMenu();FloatNotes.load(md)}', md)
    page.wait_for_function('!document.querySelector(".fn-format-popover")')
    page.wait_for_timeout(120)

def select(page, start=3, end=10, end_block=0):
    page.locator('.bn-editor').evaluate('''(editor, args)=>{
      editor.focus();const blocks=editor.querySelectorAll('.bn-inline-content');
      const position=(root, offset)=>{const w=document.createTreeWalker(root,NodeFilter.SHOW_TEXT);let n;
        while(n=w.nextNode()){if(offset<=n.length)return [n,offset];offset-=n.length}throw Error('offset')};
      const [sn,so]=position(blocks[0],args[0]);const [en,eo]=position(blocks[args[2]],args[1]);
      const r=new Range();r.setStart(sn,so);r.setEnd(en,eo);getSelection().removeAllRanges();getSelection().addRange(r);
    }''', [start,end,end_block])
    page.wait_for_timeout(100)

def open_panel(page, floating=False):
    if floating:
        page.evaluate('FloatNotes.setFormatBarVisible(false)')
    toolbar = page.locator('.fn-toolbar' if floating else '.fn-dock')
    toolbar.get_by_role('button',name='字体与字号' if floating else '字体',exact=True).click()
    panel = page.locator('.fn-format-popover')
    expect(panel).to_be_visible()
    return panel

def sizes(page):
    return page.locator('.bn-inline-content').evaluate_all('''blocks=>blocks.map(block=>{
      const out=[];const w=document.createTreeWalker(block,NodeFilter.SHOW_TEXT);let n;
      while(n=w.nextNode())for(const c of n.textContent)out.push([c,parseFloat(getComputedStyle(n.parentElement).fontSize)]);return out;
    })''')

def markdown(page):
    return page.evaluate('async()=>(await FloatNotes.readForAI()).markdown')

def verify(browser, engine):
    page=page_for(browser)
    errors=[];page.on('pageerror',lambda e:errors.append(str(e)))
    load(page, '前缀 '+PHRASE+' 后缀\n\n是')
    page.locator('.bn-editor').evaluate("e=>e.style.paddingTop='120px'")
    select(page);panel=open_panel(page, floating=True)
    expect(panel.locator('.fn-style-scope')).to_have_text('仅选中文字')
    for _ in range(2):panel.get_by_role('button',name='增大字号',exact=True).click()
    expect(panel.locator('output')).to_have_text('16pt')
    actual=sizes(page)
    assert all(size==(16 if 3<=i<10 else 14) for i,(_,size) in enumerate(actual[0])),actual
    assert actual[1]==[['是',14]],actual
    assert page.evaluate('getSelection().toString()')==PHRASE
    assert not page.evaluate('__messages.some(m=>m.type==="textStyleChange")')
    panel.get_by_role('button',name='减小字号',exact=True).click()
    panel.get_by_role('button',name='增大字号',exact=True).click()
    expect(panel.locator('output')).to_have_text('16pt')
    panel.locator('[data-font=hannotate]').click()
    assert "Hannotate SC" in markdown(page),markdown(page)
    assert page.evaluate('getSelection().toString()')==PHRASE
    assert sizes(page)==actual
    saved=markdown(page)
    assert 'font-size:16px' in saved
    if engine=='webkit':page.screenshot(path=str(OUT/'after-selection.png'))
    # Same persistence path as saving/closing: clean bridge export, destroy editor, reload.
    page.close(); page=page_for(browser); load(page,saved)
    assert sizes(page)==actual,(sizes(page),actual)
    assert markdown(page)==saved,(markdown(page),saved)
    print(engine,'PASS phrase only 14→16, continuous ±, font, selection, no style/default messages, close/reopen roundtrip')

    page.evaluate('FloatNotes.setFormatBarVisible(true)')
    # Dock quick stepper must also honor the range, including cross-paragraph partial ranges.
    load(page,'前缀 '+PHRASE+' 后缀\n\n是与后文')
    select(page,3,1,1)
    dock=page.locator('.fn-dock')
    dock.get_by_role('button',name='增大字号',exact=True).click()
    dock.get_by_role('button',name='增大字号',exact=True).click()
    actual=sizes(page)
    assert all(n==(16 if i>=3 else 14) for i,(_,n) in enumerate(actual[0])),actual
    assert [n for _,n in actual[1]]==[16,14,14,14],actual
    print(engine,'PASS dock continuous changes and partial cross-paragraph selection')

    load(page,'前缀 **统一性**<span style="color:#e03131;text-decoration:underline">与野生感</span> 后缀\n\n是')
    select(page);panel=open_panel(page)
    panel.get_by_role('button',name='增大字号',exact=True).click()
    panel.get_by_role('button',name='增大字号',exact=True).click()
    assert page.locator('strong').inner_text()=='统一性'
    assert page.locator('[data-style-type=textColor]').inner_text()=='与野生感'
    mixed=markdown(page)
    assert '**' in mixed and 'color:#e03131' in mixed and 'text-decoration:underline' in mixed,mixed
    page.evaluate('FloatNotes.dismissFormatMenu()');page.keyboard.press('Meta+z')
    assert 'font-size:16px' not in markdown(page)
    page.keyboard.press('Meta+Shift+z');assert markdown(page)==mixed,(markdown(page),mixed)
    load(page,mixed);assert markdown(page)==mixed
    print(engine,'PASS mixed bold/color/underline, undo/redo, serialization')

    load(page,'# 前缀 '+PHRASE+' 后缀\n\n是');select(page);panel=open_panel(page)
    expect(panel.locator('output')).to_have_text('24pt')
    panel.get_by_role('button',name='增大字号',exact=True).click()
    actual=sizes(page)
    assert [n for _,n in actual[0]][:3]==[24]*3 and [n for _,n in actual[0]][3:10]==[25]*7,actual
    assert actual[1]==[['是',14]],actual
    print(engine,'PASS heading selection retains heading and other block styles')

    # Invalidate while the menu is open: keyboard edits cannot turn scope into whole note.
    load(page,'前缀 '+PHRASE+' 后缀\n\n是');select(page);panel=open_panel(page)
    page.keyboard.type('变更')
    expect(panel.locator('.fn-style-scope')).to_have_text('选区已失效，请重新选择')
    expect(panel.get_by_role('button',name='增大字号',exact=True)).to_be_disabled()
    assert not page.evaluate('__messages.some(m=>m.type==="textStyleChange")')
    print(engine,'PASS stale range disabled without broadening scope')

    load(page,'前缀 '+PHRASE+' 后缀\n\n是');select(page);panel=open_panel(page)
    panel.get_by_role('button',name='调整整篇同类样式…',exact=True).click()
    expect(panel.locator('.fn-style-scope')).to_have_text('同步修改本篇全部「正文」')
    panel.get_by_role('button',name='增大字号',exact=True).click()
    page.wait_for_timeout(350)  # Existing BlockNote font-size transition.
    assert all(n==15 for row in sizes(page) for _,n in row),sizes(page)
    assert page.evaluate('__messages.filter(m=>m.type==="textStyleChange").at(-1).style.size')==15
    panel.get_by_role('button',name='设为全部笔记默认',exact=True).click()
    assert page.evaluate('__messages.filter(m=>m.type==="textStyleChange").at(-1).promote')
    load(page,'无选区正文\n\n是');page.locator('.bn-inline-content').first.click()
    panel=open_panel(page);expect(panel.locator('.fn-style-scope')).to_have_text('同步修改本篇全部「正文」')
    print(engine,'PASS explicit whole style/default actions and no-selection behavior')

    # Each native-provided face must be selectable, render as a span, and survive Markdown.
    for font in FONTS[8:]:
        load(page,'前缀 '+PHRASE+' 后缀\n\n是');select(page);panel=open_panel(page)
        panel.locator('[data-font='+font['id']+']').click()
        selected=panel.locator('[data-font='+font['id']+']')
        expect(selected).to_have_attribute('aria-pressed','true')
        assert font['css'].split('"')[1] in markdown(page),(font,markdown(page))
        value=markdown(page);load(page,value);assert markdown(page)==value
    assert len(FONTS[8:])==9
    print(engine,'PASS 9 font choices, selection preview, clean Markdown roundtrip')

    load(page, "前缀 <span style=\"font-family:'Unavailable Fixture Font', 'PingFang SC', sans-serif;font-size:16px;text-decoration:underline;color:#e03131\">统一性与野生感</span> 后缀\n\n是")
    assert sizes(page)[1]==[['是',15]]
    assert 'Unavailable Fixture Font' in markdown(page)
    select(page);panel=open_panel(page)
    panel.get_by_role('button',name='还原选区字体与字号',exact=True).click()
    assert 'font-size:' not in markdown(page) and 'font-family:' not in markdown(page)
    assert 'color:#e03131' in markdown(page) and 'text-decoration:underline' in markdown(page)
    print(engine,'PASS unavailable family fallback and selection reset preserves other marks')

    # Small viewport at the right edge; popover and scrollable list stay reachable.
    page.set_viewport_size({'width':280,'height':300})
    load(page,'前缀 '+PHRASE+' 后缀');select(page);panel=open_panel(page)
    rect=panel.bounding_box();assert rect['x']>=0 and rect['x']+rect['width']<=281,rect
    panel.locator('[data-font=yuppy]').click()
    expect(panel.locator('[data-font=yuppy]')).to_be_visible()
    expect(panel.locator('.fn-style-scope')).to_be_visible()
    if engine=='webkit':page.screenshot(path=str(OUT/'narrow-fonts.png'))
    assert not errors,errors
    page.close()
    print(engine,'PASS 280×300 popover edges/scroll and no JavaScript errors')

if __name__=='__main__':
    with sync_playwright() as p:
        for engine in ['chromium','webkit']:
            browser=getattr(p,engine).launch();verify(browser,engine);browser.close()
