"""Hide archify's reader extras so roombook-architecture.html shows only the diagrams.

archify requires a short answer box and adds Ask buttons, a follow-up list and a
footer to every page. Run this after `finalize explainer`:

    python3 hide-page-extras.py roombook-architecture.html

Inline styles are used because the page's own styles sit in cascade layers,
which a plain stylesheet cannot override.
"""
import sys

HIDE = ' style="display:none!important"'
TAGS = [
    '<section id="answer" class="panel answer-panel',
    '<button type="button" class="ask-button interactive" aria-haspopup="dialog"',
    '<button type="button" class="ask-floating" hidden aria-haspopup="dialog"',
    '<button type="button" class="tool-button" aria-controls="explainer-follow-up-list" aria-expanded="false" hidden',
    '<div class="colophon"',
]

path = sys.argv[1]
page = open(path, encoding="utf-8").read()
for tag in TAGS:
    if tag not in page:
        sys.exit(f"not found, the page layout changed: {tag}")
    if tag.startswith('<section'):
        page = page.replace(tag, '<section' + HIDE + tag[len('<section'):])
    else:
        page = page.replace(tag + '>', tag + HIDE + '>')
open(path, "w", encoding="utf-8").write(page)
