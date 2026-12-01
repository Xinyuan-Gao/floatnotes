import pathlib
import sys
from playwright.sync_api import sync_playwright

with sync_playwright() as playwright:
    browser = getattr(playwright, sys.argv[2]).launch(headless=True)
    page = browser.new_page()
    page.add_init_script("""
      window.__messages = [];
      window.webkit = { messageHandlers: { floatnotes: { postMessage: x => window.__messages.push(x) } } };
    """)
    page.goto(pathlib.Path(sys.argv[1]).resolve().as_uri())
    page.wait_for_function("window.FloatNotes && document.querySelector('.bn-editor')")
    page.evaluate("""() => {
      FloatNotes.setAIEnabled(true);
      FloatNotes.load("Select this exact phrase.\\n\\nKeep the tail.");
    }""")
    page.wait_for_function("document.querySelector('.bn-editor').innerText.includes('Keep the tail.')")
    page.evaluate("""() => {
      const paragraph = Array.from(document.querySelectorAll('.bn-inline-content'))
        .find(node => node.textContent === 'Select this exact phrase.');
      document.querySelector('.bn-editor [contenteditable], .bn-editor[contenteditable]')?.focus();
      const selection = window.getSelection();
      const range = document.createRange();
      range.setStart(paragraph.firstChild, 0);
      range.setEnd(paragraph.firstChild, 6);
      selection.removeAllRanges();
      selection.addRange(range);
      document.dispatchEvent(new Event("selectionchange"));
    }""")
    page.wait_for_function("window.getSelection().toString() === 'Select'")
    token = page.evaluate("FloatNotes.recordMultimodalSelection()?.token")
    assert token, "selection must be captured locally without asking the model"
    assert page.evaluate("!window.__messages.some(m => m.type === 'askSelectionAI')")
    plan = page.evaluate("""token => FloatNotes.planAIResult(
        'Replacement\\n\\n![figure](attachments/proof.jpg)', 'replace', token, 'selected-valid',
        Date.now() + 4000, true)""", token)
    assert plan["status"] == "ok", plan
    assert "Replacement" in plan["after"] and "Keep the tail." in plan["after"], plan
    assert "this exact phrase." in plan["after"] and "attachments/proof.jpg" in plan["after"], plan
    assert page.evaluate("FloatNotes.finishAIResult('selected-valid', false)") is True
    assert "Replacement" not in page.locator(".bn-editor").inner_text()
    page.evaluate("""() => {
      const paragraph = Array.from(document.querySelectorAll('.bn-inline-content'))
        .find(node => node.textContent === 'Select this exact phrase.');
      window.getSelection().collapse(paragraph.firstChild, 10);
    }""")
    assert page.evaluate("window.getSelection().isCollapsed")
    stale = page.evaluate("""token => FloatNotes.planAIResult(
      'SHOULD NOT CHANGE', 'replace', token, 'selected-stale', Date.now() + 4000, true)""", token)
    assert stale["status"] == "stale", stale
    assert "SHOULD NOT CHANGE" not in page.locator(".bn-editor").inner_text()
    print("PASS current selection only, no network entry, cancelled plan unchanged, changed selection rejected")
