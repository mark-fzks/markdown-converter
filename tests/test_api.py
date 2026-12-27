from __future__ import annotations

import re
import io
import zipfile

import pytest
from fastapi.testclient import TestClient

from app.config import get_settings

from .conftest import pandoc_required, typst_required


# --- metadata --------------------------------------------------------------


def test_healthz_is_open(client):
    assert client.get("/healthz").json() == {"status": "ok"}


def test_formats_endpoint(client):
    body = client.get("/api/formats").json()
    keys = {f["key"] for f in body["formats"]}
    assert {"pdf", "docx", "html", "epub"} <= keys
    assert body["pdf_engines"] == ["typst", "weasyprint"]


def test_themes_endpoint_lists_default(client):
    body = client.get("/api/themes").json()
    assert body["default"] == "default"
    assert any(t["name"] == "default" and t["css"] for t in body["themes"])


def test_index_serves_the_ui(client):
    response = client.get("/")
    assert response.status_code == 200
    assert "Markdown Converter" in response.text


# --- auth ------------------------------------------------------------------


@pytest.fixture
def secured_client(env):
    env.setenv("AUTH_USERNAME", "mark")
    env.setenv("AUTH_PASSWORD", "hunter2-and-then-some")
    get_settings.cache_clear()
    from app.main import app

    with TestClient(app) as client:
        yield client


def test_auth_rejects_anonymous(secured_client):
    response = secured_client.get("/api/formats")
    assert response.status_code == 401
    assert response.headers["www-authenticate"].startswith("Basic")


def test_auth_rejects_wrong_password(secured_client):
    assert secured_client.get("/api/formats", auth=("mark", "nope")).status_code == 401


def test_auth_accepts_correct_credentials(secured_client):
    assert secured_client.get("/api/formats", auth=("mark", "hunter2-and-then-some")).status_code == 200


def test_healthz_stays_open_with_auth_on(secured_client):
    assert secured_client.get("/healthz").status_code == 200


# --- validation ------------------------------------------------------------


def test_convert_requires_input(client):
    assert client.post("/api/convert", data={"to": "html"}).status_code == 400


def test_convert_rejects_unknown_format(client):
    response = client.post("/api/convert", data={"text": "# hi", "to": "wingdings"})
    assert response.status_code == 400


def test_convert_rejects_unknown_paper_size(client):
    response = client.post("/api/convert", data={"text": "# hi", "to": "pdf", "papersize": "a3"})
    assert response.status_code == 400


def test_convert_rejects_unknown_pdf_engine(client):
    response = client.post(
        "/api/convert", data={"text": "# hi", "to": "pdf", "pdf_engine": "imagination"}
    )
    assert response.status_code == 422


# --- real conversions ------------------------------------------------------


@pandoc_required
def test_convert_text_to_html(client, sample_markdown):
    response = client.post("/api/convert", data={"text": sample_markdown, "to": "html"})
    assert response.status_code == 200
    assert response.headers["content-type"].startswith("text/html")
    body = response.text
    assert "<h1" in body and "Test Document" in body
    # The theme CSS should be inlined, not linked.
    assert "<style>" in body


@pandoc_required
def test_convert_text_to_rich_text(client, sample_markdown):
    response = client.post("/api/convert", data={"text": sample_markdown, "to": "rich-text"})
    assert response.status_code == 200
    assert response.headers["content-type"].startswith("text/html")
    assert response.headers["content-disposition"].endswith('.html"')
    body = response.text
    assert "<table" in body and "<style>" in body
    # Light themes must not end up on pandoc's dark-mode background.
    assert body.rindex("color-scheme: light;") > body.find("color-scheme: light dark")


@pandoc_required
def test_convert_file_to_docx(client, sample_markdown):
    files = {"file": ("notes.md", sample_markdown, "text/markdown")}
    response = client.post("/api/convert", files=files, data={"to": "docx"})

    assert response.status_code == 200
    assert response.headers["content-disposition"] == 'attachment; filename="notes.docx"'
    # A .docx is a zip with a known member.
    with zipfile.ZipFile(io.BytesIO(response.content)) as zf:
        assert "word/document.xml" in zf.namelist()


@pandoc_required
def test_convert_honours_toc_and_numbering(client, sample_markdown):
    response = client.post(
        "/api/convert",
        data={"text": sample_markdown, "to": "html", "toc": "true", "number_sections": "true"},
    )
    assert response.status_code == 200
    assert 'id="TOC"' in response.text
    assert "header-section-number" in response.text


@pandoc_required
def test_convert_to_plain_text(client, sample_markdown):
    response = client.post("/api/convert", data={"text": sample_markdown, "to": "plain"})
    assert response.status_code == 200
    assert "Heading" in response.text
    assert "<h1" not in response.text


@pandoc_required
@typst_required
def test_convert_to_pdf_with_typst(client, sample_markdown):
    response = client.post(
        "/api/convert", data={"text": sample_markdown, "to": "pdf", "pdf_engine": "typst"}
    )
    assert response.status_code == 200
    assert response.content.startswith(b"%PDF")


@pandoc_required
def test_convert_to_pdf_with_weasyprint(client, sample_markdown):
    pytest.importorskip("weasyprint")
    response = client.post(
        "/api/convert",
        data={"text": sample_markdown, "to": "pdf", "pdf_engine": "weasyprint", "toc": "true"},
    )
    assert response.status_code == 200
    assert response.content.startswith(b"%PDF")


@pandoc_required
def test_broken_document_returns_422(client):
    # An input format that cannot parse the text should surface as a 4xx, not a 500.
    response = client.post(
        "/api/convert", data={"text": "# hi", "to": "html", "from": "not-a-real-reader"}
    )
    assert response.status_code == 422
    assert "detail" in response.json()


# --- batch -----------------------------------------------------------------


@pandoc_required
def test_batch_of_loose_files_returns_zip(client):
    files = [
        ("files", ("one.md", "# One\n", "text/markdown")),
        ("files", ("two.md", "# Two\n", "text/markdown")),
    ]
    response = client.post("/api/convert/batch", files=files, data={"to": "html"})

    assert response.status_code == 200
    with zipfile.ZipFile(io.BytesIO(response.content)) as zf:
        assert sorted(zf.namelist()) == ["one.html", "two.html"]


@pandoc_required
def test_batch_from_zip_preserves_folders(client):
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as zf:
        zf.writestr("chapter1/intro.md", "# Intro\n")
        zf.writestr("chapter2/body.md", "# Body\n")
        zf.writestr("notes.txt", "ignored")
    buffer.seek(0)

    files = [("files", ("book.zip", buffer.read(), "application/zip"))]
    response = client.post("/api/convert/batch", files=files, data={"to": "html"})

    assert response.status_code == 200
    with zipfile.ZipFile(io.BytesIO(response.content)) as zf:
        assert sorted(zf.namelist()) == ["chapter1/intro.html", "chapter2/body.html"]


def test_batch_without_markdown_is_rejected(client):
    files = [("files", ("photo.png", b"\x89PNG\r\n", "image/png"))]
    response = client.post("/api/convert/batch", files=files, data={"to": "html"})
    assert response.status_code == 400


TABLES = """Intro line:
| Name | Notes |
|---|---|
| a | one<br>two |

Some points:
- first
- second

<table><tr><th>H1</th></tr><tr><td>cell</td></tr></table>
"""


@pandoc_required
def test_lists_and_tables_directly_under_text(client):
    body = client.post("/api/convert", data={"text": TABLES, "to": "html-fragment"}).text
    assert body.count("<table") == 2
    assert "<li>first</li>" in body


@pandoc_required
def test_docx_tables_are_real_and_have_gridlines(client):
    import io
    import zipfile

    response = client.post("/api/convert", data={"text": TABLES, "to": "docx"})
    archive = zipfile.ZipFile(io.BytesIO(response.content))
    document = archive.read("word/document.xml").decode()
    assert document.count("<w:tbl>") == 2
    assert "<w:br" in document
    assert "<w:tblBorders>" in archive.read("word/styles.xml").decode()


def test_from_only_accepts_markdown_flavours(client):
    response = client.post("/api/convert", data={"text": "x", "to": "plain", "from": "rst"})
    assert response.status_code == 422


@pandoc_required
def test_accented_filename_survives(client):
    from urllib.parse import quote

    response = client.post("/api/convert", data={"text": "x", "to": "plain", "filename": "jelentés"})
    assert quote("jelentés.txt") in response.headers["content-disposition"]


@typst_required
def test_long_table_continues_on_the_next_page(client):
    rows = "\n".join(f"| {i} | row |" for i in range(120))
    text = f"| n | t |\n|---|---|\n{rows}\n"
    response = client.post("/api/convert", data={"text": text, "to": "pdf", "pdf_engine": "typst"})
    assert response.status_code == 200
    assert int(re.search(rb"/Count (\d+)", response.content)[1]) >= 2


def test_docs_and_schema_need_a_login(env):
    from app.main import app

    env.setenv("AUTH_USERNAME", "mark")
    env.setenv("AUTH_PASSWORD", "secret")
    get_settings.cache_clear()
    with TestClient(app) as client:
        for path in ("/docs", "/openapi.json"):
            assert client.get(path).status_code == 401
            assert client.get(path, auth=("mark", "secret")).status_code == 200
        assert client.get("/static/index.html").status_code == 404


@typst_required
def test_rich_text_draws_equations_it_cannot_write_as_text(client):
    text = "Simple $E = mc^2$.\n\n$$\\frac{a}{b}$$\n\nUnknown $\\nosuchmacro{x}$\n"
    body = client.post("/api/convert", data={"text": text, "to": "rich-text"}).text
    assert body.count("data:image/png") == 1
    assert r'alt="\frac{a}{b}"' in body
    assert "<em>E</em>" in body
    assert "nosuchmacro" in body and "<math" not in body
