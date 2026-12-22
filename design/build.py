"""Assemble design/agent-usage-ds.html from the shell, tokens and sections."""

import base64
import re
from pathlib import Path

DESIGN = Path(__file__).parent
SECTIONS = [
    ("overview", "Overview"),
    ("popover", "Popover"),
    ("menubar", "Menu bar"),
    ("settings", "Settings"),
    ("cli", "CLI"),
    ("claude-md", "CLAUDE.md"),
    ("packaging", "One app"),
]


def embed_image(match: re.Match) -> str:
    data = (DESIGN / "assets" / f"{match[1]}.png").read_bytes()
    return "data:image/png;base64," + base64.b64encode(data).decode()


def render_section(section_id: str, title: str) -> str:
    body = (DESIGN / "sections" / f"{section_id}.html").read_text()
    heading = "" if section_id == "overview" else f"<h2>{title}</h2>\n"
    return f'<section id="sec-{section_id}">\n{heading}{body}\n</section>'


def main() -> None:
    nav = "\n".join(f'<a href="#sec-{sid}">{title}</a>' for sid, title in SECTIONS)
    sections = "\n".join(render_section(sid, title) for sid, title in SECTIONS)
    page = (DESIGN / "shell.html").read_text()
    page = page.replace("/* TOKENS */", (DESIGN / "tokens.css").read_text())
    page = page.replace("<!-- NAV -->", nav)
    page = page.replace("<!-- SECTIONS -->", sections)
    page = re.sub(r"\{\{image:([a-z-]+)\}\}", embed_image, page)
    output = DESIGN / "agent-usage-ds.html"
    output.write_text(page)
    print(f"{output} ({len(page) // 1024} KB)")


if __name__ == "__main__":
    main()
