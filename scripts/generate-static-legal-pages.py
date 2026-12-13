#!/usr/bin/env python3
"""assets/legal/service-policy.json 에서 Google Play / App Store 심사용 순수 정적 HTML 페이지를 생성한다."""
import html
import json
import pathlib

ROOT = pathlib.Path(__file__).resolve().parents[1]
POLICY_PATH = ROOT / "assets" / "legal" / "service-policy.json"
OUT_DIR = ROOT / "output" / "legal-site"


def render_page(policy: dict, doc_key: str, extra_deletion_box: bool = False) -> str:
    doc = policy["documents"][doc_key]
    title = html.escape(doc["title"])
    summary = html.escape(doc["summary"])
    operator = html.escape(policy.get("operatorName", "Make Groo"))
    officer = html.escape(policy.get("privacyOfficer", operator))
    email = html.escape(policy.get("supportEmail", "makegroo@gmail.com"))
    version = html.escape(str(policy.get("version", "")))
    effective = html.escape(str(policy.get("effectiveDate") or version))

    sections_html = []
    for sec in doc["sections"]:
        sec_title = html.escape(sec["title"])
        paras = "\n".join(f"<p>{html.escape(p)}</p>" for p in sec["paragraphs"])
        sections_html.append(f"<section><h2>{sec_title}</h2>{paras}</section>")

    deletion_box = ""
    if extra_deletion_box:
        deletion_box = f"""
        <div class="callout">
          <h3>계정 삭제 바로 요청하기</h3>
          <p><strong>1) 그루 앱 내에서 삭제:</strong> 그루 앱 로그인 → <strong>더보기</strong> → <strong>프로필 및 계정 관리</strong> → <strong>계정 탈퇴(삭제)</strong>에서 즉시 요청할 수 있습니다.</p>
          <p><strong>2) 이메일로 삭제 요청 (앱 접속 불가 시):</strong> 가입한 이메일 주소와 성함을 적어 <a href="mailto:{email}?subject=%5B%EA%B7%B8%EB%A3%A8%5D%20%EA%B3%84%EC%A0%95%20%EC%82%AD%EC%A0%9C%20%EC%9A%94%EC%B2%AD">{email}</a>으로 보내주시면 본인 확인 후 지체 없이 처리해 드립니다.</p>
        </div>
        """

    return f"""<!DOCTYPE html>
<html lang="ko">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>{title} | 그루 (Groo)</title>
  <style>
    :root {{
      --bg: #f8faf8;
      --card: #ffffff;
      --text: #1f2937;
      --muted: #6b7280;
      --accent: #d94e1f;
      --teal: #1b6b5b;
      --border: #e5e7eb;
    }}
    * {{ box-sizing: border-box; }}
    body {{
      margin: 0;
      font-family: -apple-system, BlinkMacSystemFont, "Apple SD Gothic Neo", "Pretendard", "Noto Sans KR", sans-serif;
      background: var(--bg);
      color: var(--text);
      line-height: 1.7;
    }}
    header {{
      background: var(--card);
      border-bottom: 1px solid var(--border);
      padding: 18px 20px;
    }}
    .wrap {{
      max-width: 760px;
      margin: 0 auto;
    }}
    .brand {{
      display: flex;
      align-items: center;
      justify-content: space-between;
      gap: 12px;
      flex-wrap: wrap;
    }}
    .brand-title {{
      font-size: 18px;
      font-weight: 700;
      color: var(--teal);
      text-decoration: none;
    }}
    nav a {{
      color: var(--muted);
      text-decoration: none;
      font-size: 14px;
      margin-left: 14px;
    }}
    nav a:hover {{ color: var(--accent); }}
    main {{
      padding: 28px 20px 64px;
    }}
    .card {{
      background: var(--card);
      border: 1px solid var(--border);
      border-radius: 16px;
      padding: 28px 24px;
      box-shadow: 0 2px 8px rgba(0, 0, 0, 0.03);
    }}
    h1 {{
      margin: 0 0 8px;
      font-size: 26px;
    }}
    .summary {{
      color: var(--muted);
      margin: 0 0 20px;
      font-size: 15px;
    }}
    .meta {{
      display: grid;
      grid-template-columns: repeat(auto-fit, minmax(180px, 1fr));
      gap: 10px;
      background: #f9fafb;
      border: 1px solid var(--border);
      border-radius: 12px;
      padding: 14px 16px;
      margin-bottom: 24px;
      font-size: 13px;
    }}
    .meta strong {{ display: block; color: var(--muted); font-weight: 600; }}
    .callout {{
      background: #fff7ed;
      border: 1px solid #fed7aa;
      border-radius: 12px;
      padding: 16px 18px;
      margin: 0 0 24px;
    }}
    .callout h3 {{
      margin: 0 0 8px;
      font-size: 16px;
      color: #9a3412;
    }}
    .callout p {{ margin: 6px 0; font-size: 14px; }}
    section {{
      margin-top: 24px;
      padding-top: 20px;
      border-top: 1px solid #f1f5f9;
    }}
    section:first-of-type {{ border-top: none; padding-top: 0; }}
    h2 {{
      font-size: 18px;
      margin: 0 0 10px;
      color: #111827;
    }}
    p {{ margin: 0 0 10px; font-size: 15px; }}
    a {{ color: var(--teal); }}
    footer {{
      text-align: center;
      color: var(--muted);
      font-size: 13px;
      margin-top: 28px;
    }}
  </style>
</head>
<body>
  <header>
    <div class="wrap brand">
      <a class="brand-title" href="/legal/privacy">그루 (Groo)</a>
      <nav>
        <a href="/legal/privacy">개인정보처리방침</a>
        <a href="/legal/terms">이용약관</a>
        <a href="/account-deletion">계정 삭제 안내</a>
      </nav>
    </div>
  </header>
  <main>
    <div class="wrap">
      <article class="card">
        <h1>{title}</h1>
        <p class="summary">{summary}</p>
        <div class="meta">
          <div><strong>서비스명</strong>그루 (Groo)</div>
          <div><strong>운영자 / 개인정보 담당자</strong>{operator} ({officer})</div>
          <div><strong>문의 이메일</strong><a href="mailto:{email}">{email}</a></div>
          <div><strong>버전 / 시행일</strong>{version} ({effective})</div>
        </div>
        {deletion_box}
        {"".join(sections_html)}
      </article>
      <footer>© {operator} · 그루(Groo) 교회 공동체 서비스</footer>
    </div>
  </main>
</body>
</html>
"""


def main():
    policy = json.loads(POLICY_PATH.read_text(encoding="utf-8"))
    pages = {
        OUT_DIR / "index.html": render_page(policy, "privacy"),
        OUT_DIR / "legal" / "privacy" / "index.html": render_page(policy, "privacy"),
        OUT_DIR / "legal" / "terms" / "index.html": render_page(policy, "terms"),
        OUT_DIR / "legal" / "deletion" / "index.html": render_page(policy, "deletion", extra_deletion_box=True),
        OUT_DIR / "account-deletion" / "index.html": render_page(policy, "deletion", extra_deletion_box=True),
    }
    for path, content in pages.items():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        print(f"Generated: {path}")


if __name__ == "__main__":
    main()
