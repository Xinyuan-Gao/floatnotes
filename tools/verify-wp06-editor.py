import pathlib
import sys
from playwright.sync_api import sync_playwright


with sync_playwright() as playwright:
    browser = getattr(playwright, sys.argv[2]).launch(headless=True)
    page = browser.new_page()
    page.on("pageerror", lambda error: print("pageerror", error))
    page.add_init_script("""
      window.__messages = [];
      window.webkit = { messageHandlers: { floatnotes: { postMessage: msg => window.__messages.push(msg) } } };
    """)
    page.goto(pathlib.Path(sys.argv[1]).resolve().as_uri())
    page.wait_for_function("window.FloatNotes && document.querySelector('.bn-editor')")
    page.evaluate("FloatNotes.setAIEnabled(true)")
    fixture = "# Original\n\nSelect this sentence.\n\nKeep the tail.\n"
    for action in ("start", "end", "below", "replace"):
        page.evaluate("md => FloatNotes.load(md)", fixture)
        page.wait_for_function("document.querySelector('.bn-editor').innerText.includes('Keep the tail.')")
        page.evaluate("window.__messages = []")
        if action in ("below", "replace"):
            selected = page.evaluate("""() => {
              const paragraph = Array.from(document.querySelectorAll('.bn-inline-content'))
                .find(el => el.textContent === 'Select this sentence.');
              const selection = getSelection();
              const range = document.createRange();
              range.setStart(paragraph.firstChild, 0);
              range.setEnd(paragraph.firstChild, 6);
              selection.removeAllRanges();
              selection.addRange(range);
              if (!FloatNotes.askSelectedText()) return null;
              return window.__messages.find(el => el.type === 'askSelectionAI').token;
            }""")
            assert selected, action
        else:
            selected = None
        op = "wp06-" + action
        prepared = page.evaluate("""async ([action, selected, op]) => {
          const before = (await FloatNotes.readForAI()).markdown;
          const planned = await FloatNotes.planAIResult('A reversible reply', action, selected, op, Date.now() + 4000);
          return [before, planned, (await FloatNotes.readForAI()).markdown];
        }""", [action, selected, op])
        before, plan, while_open = prepared
        assert plan["status"] == "ok" and plan["before"] == before == while_open, (action, prepared)
        assert "A reversible reply" in plan["after"], (action, plan)
        if action == "start": assert plan["after"].startswith("A reversible reply")
        if action == "replace": assert "Select this sentence" not in plan["after"]
        missed = page.evaluate("FloatNotes.finishAIResult('different operation', true)")
        assert missed is False
        if action == "start":
            assert page.evaluate("id => FloatNotes.finishAIResult(id, false)", op)
            assert page.evaluate("async () => (await FloatNotes.readForAI()).markdown") == before
        else:
            assert page.evaluate("id => FloatNotes.finishAIResult(id, true)", op)
            now = page.evaluate("async () => (await FloatNotes.readForAI()).markdown")
            assert now == plan["after"], (action, now, plan["after"])
            assert page.evaluate("id => FloatNotes.finishAIResult(id, true)", op) is False
        assert not page.evaluate("window.__messages.some(x => x.type === 'change')")
        print(f"PASS {action}: read-only plan until approval, exact result, one operation owner")
    assert page.evaluate("typeof FloatNotes.applyAIResult") == "undefined"
    page.evaluate("FloatNotes.load('')")
    page.wait_for_function("!document.querySelector('.bn-editor').innerText.includes('Original')")
    print("PASS empty document reload and unavailable legacy write bridge")
    page.evaluate("FloatNotes.load('Manual before AI')")
    page.locator(".bn-editor").get_by_text("Manual before AI").click()
    page.keyboard.press("End")
    page.keyboard.type(" retained-by-history")
    edited = page.evaluate("async () => (await FloatNotes.readForAI()).markdown")
    assert "retained-by-history" in edited, edited
    plan = page.evaluate("""FloatNotes.planAIResult('Durable AI block', 'end', null, 'history-proof', Date.now() + 4000)""")
    assert plan["status"] == "ok", plan
    assert page.evaluate("FloatNotes.finishAIResult('history-proof', true)")
    page.keyboard.press("Meta+z")
    history = page.evaluate("async () => (await FloatNotes.readForAI()).markdown")
    assert "retained-by-history" not in history and "Durable AI block" in history, history
    print("PASS focused Command-Z removes manual typing while leaving the persistent AI block")
