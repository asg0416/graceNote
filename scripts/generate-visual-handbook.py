"""Build the Korean reader-facing handbook from explicit, reviewed service facts."""
from pathlib import Path
from reportlab.pdfgen import canvas
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.lib.colors import HexColor
ROOT=Path(__file__).resolve().parents[1]
pdfmetrics.registerFont(TTFont('Groo',str(ROOT/'assets/fonts/PretendardVariable.ttf')))
out=ROOT/'output/pdf/GROO_VISUAL_GUIDE.pdf'
out.parent.mkdir(parents=True,exist_ok=True)
c=canvas.Canvas(str(out),pagesize=(960,680)); c.setTitle('그루 한눈에 보기 · DB 구조 / 화면 설계 / 사용자 안내')
ink='#243531'; orange='#CD5629'; teal='#317B70'; gray='#63736D'
def text(x,y,s,size=15,color=ink):
 c.setFillColor(HexColor(color));c.setFont('Groo',size);c.drawString(x,y,s)
def page(n,title,sub):
 c.setFillColor(HexColor('#FBFAF6'));c.rect(0,0,960,680,fill=1,stroke=0)
 text(44,636,'그루  /  서비스 이해 안내서',13,orange);text(44,584,title,29);text(44,553,sub,13,gray)
 text(44,27,'2026.10.08 · 개발 환경 기준 · 운영 배포 전 · 예시에는 실제 개인정보를 사용하지 않음',10,gray)
 text(880,27,f'{n} / 6',11,gray)
def box(x,y,w,h,title,lines=(),accent=teal):
 c.setFillColor(HexColor('#FFFFFF'));c.setStrokeColor(HexColor('#DBE3DE'));c.roundRect(x,y,w,h,12,fill=1,stroke=1)
 c.setFillColor(HexColor(accent));c.roundRect(x,y+h-7,w,7,3,fill=1,stroke=0)
 text(x+17,y+h-35,title,18,accent)
 for i,line in enumerate(lines):text(x+17,y+h-61-i*23,line,13)
def arrow(x,y,x2,y2,label=''):
 c.setStrokeColor(HexColor(gray));c.setLineWidth(1.6);c.line(x,y,x2,y2)
 import math
 a=math.atan2(y2-y,x2-x)
 for d in [-.5,.5]:c.line(x2,y2,x2-9*math.cos(a+d),y2-9*math.sin(a+d))
 if label:text((x+x2)/2-30,(y+y2)/2+10,label,11,gray)
def finish():c.showPage()
page(1,'사람은 한 명, 소속과 기록은 계속 쌓입니다','그루의 핵심 흐름 · 아래 내용은 서비스가 지향하는 확정 규칙입니다.')
box(44,333,255,153,'① 조장이 매주 기록', ['이번 주 조원 명단 확인','출석과 기도제목 작성','내용을 확인하고 공개'],orange)
box(352,333,255,153,'② 공동체가 함께 기도',['허용된 부서의 조장·관리자','일반 성도는 현재 조의 기도','공개된 내용만 함께 확인'])
box(660,333,255,153,'③ 본인은 이력을 확인',['내 계정과 내 사람 정보 연결','이전 조·부서의 내 기도도 유지','졸업하거나 이동해도 이어짐'])
arrow(302,406,348,406);arrow(610,406,656,406)
box(44,105,871,176,'달라지는 것은 소속, 이어지는 것은 본인의 기록', ['사람 정보: 누구인가  /  소속 이력: 언제 어느 부서·조에 있었나  /  주간 기록: 그때 무엇을 기록했나','가입 전 성도도 사람으로 관리하고, 가입하면 확인된 같은 사람에 계정을 연결합니다.','이름이나 전화번호가 같다는 이유만으로 다른 사람의 기록을 합치지 않습니다.'],orange)
finish()
page(2,'핵심 DB 관계도 (ERD)','현행 표를 쉬운 말로 묶은 핵심 관계도입니다. 모든 외래키·보조 표를 나열한 물리 ERD는 아닙니다.')
box(44,372,250,130,'로그인 계정',['profiles','로그인한 사용자가 누구인지'])
box(355,372,250,130,'사람',['people','계정 가입 여부와 별개인 인물'],orange)
box(666,372,250,130,'교회 · 부서 · 조',['churches / departments / groups','현재 조직과 조의 정보'])
arrow(296,434,352,434,'연결')
box(355,173,250,135,'소속 이력',['memberships','사람 + 부서·조 + 역할','시작일과 종료일'],orange)
arrow(480,370,480,310,'여러 기간');arrow(791,370,610,270,'어디에')
box(44,173,250,135,'기도제목',['prayer_entries','사람·소속·주차와 연결','작성 당시 부서·조를 보관'])
box(666,173,250,135,'출석',['attendance','사람·소속·주차와 연결','당시 명단은 별도 보관'])
arrow(353,236,298,236);arrow(607,236,663,236)
text(44,108,'주차 기준: weeks  |  시즌 계획: regrouping_seasons  |  졸업·복구 사건: person_department_lifecycle_events',12)
text(44,77,'정리 완료: 옛 명부·조원·중복 인물 표 4개 제거. 일부 감사·호환 ID는 남아 있습니다.',12,orange)
finish()
page(3,'DB 정리, 어디까지 왔나','표 개수를 줄이는 것과 화면을 보기 좋게 배치하는 것은 서로 다른 작업입니다.')
box(44,329,419,183,'완료 · 개발 DB에 실제 반영',['옛 명부·조원·중복 인물 표 4개 제거','121단계 전환 재현 / 핵심 DB 시험 11건 통과','전체 백업 복원: 91개 표 데이터·권한 일치','10월 8일 개발 DB의 44개 public 표 재확인'],teal)
box(495,329,420,183,'남음 · 실제 공개 전 확인',['최종 앱의 역할별 사용 흐름 확인','네 종류 네이티브 알림 실제 수신','운영자·문의 이메일과 배포 서명','배포 직전 최신 백업·복원 계획'],orange)
box(44,120,871,158,'Supabase에서 읽는 순서',['Find table → people: 사람 정보부터 봅니다. 다음은 memberships(소속 이력)입니다.','기도는 prayer_entries, 출석은 attendance에서 관계를 확인합니다.','44개 표에는 알림·문의·약관·감사 기록도 포함됩니다. 기능별 DB 지도에서 나눠 볼 수 있습니다.'])
text(44,84,'DATABASE_MAP.html을 열면 기능별 표·설명·실제 연결을 검색할 수 있습니다.',12,orange)
finish()
page(4,'앱 화면 설계 · 어디에서 무엇을 하나','현행 메뉴를 단순화한 안내 도식입니다. 실제 화면 캡처나 새 UI 변경안은 아닙니다.')
for x,title,ls in [(44,'기록',['나의 공간: 개인 기록','개인 기도 / 예배 기록','조장 공간: 주간 기록']),(266,'기도',['우리 조 공개 기도 확인','주차를 선택해 조회','함께 기도·보관하기']),(488,'출석',['주차별 현황 확인','조장: 출석·기도 작성','선택한 조와 주차 확인']),(710,'더보기',['프로필·알림·공지·문의','조장: 조원 관리','약관·개인정보·탈퇴 안내'])]:
 box(x,263,204,247,title,ls,orange if title=='기록' else teal)
 text(x+18,286,'기록   기도   출석   더보기',10,gray)
box(44,103,870,113,'화면을 이어주는 규칙',['로그인 → 내 계정과 소속 확인 → 역할에 맞는 화면 → 주차 선택 → 저장 결과 확인','더보기에서 공간을 바꿉니다. 무소속이어도 본인 기도 이력과 개인 기록은 이용할 수 있습니다.'])
finish()
page(5,'사용자 매뉴얼 · 매주 사용하는 순서','화면의 저장 완료를 확인한 뒤 다음 단계로 넘어갑니다.')
box(44,291,420,220,'조장 · 매주 기록하기',['1  현재 조와 주차가 맞는지 확인','2  당시 명단을 보고 출석 체크','3  성도별 기도제목 작성·검토','4  공개 전 이름·내용·대상 확인','5  저장 후 다시 열어 반영 결과 확인'],orange)
box(495,291,420,220,'일반 성도 · 기도 이어 보기',['1  본인 계정으로 로그인','2  나의 기도 타임라인에서 과거 기록 확인','3  기도 화면에서 현재 조 공개 기도 확인','4  보이지 않으면 주차와 소속부터 확인','5  잘못 연결된 기록은 관리자에게 문의'])
box(44,111,871,133,'실패하거나 기록이 보이지 않을 때',['저장 오류는 완료가 아닙니다. 다시 조회해 확인하고 오류 시각·화면·문구를 알려 주세요.','다른 사람의 기록이 연결되었다면 임의로 수정하지 말고 관리자에게 연결 확인을 요청하세요.','소속 비활성은 계정 탈퇴가 아닙니다. 탈퇴는 더보기의 계정 설정에서 안내를 확인합니다.'])
finish()
page(6,'관리자 화면과 졸업 처리','졸업자는 출발 부서에서 종료하고, 대기 묶음으로 보관한 뒤 새 부서에서 인수합니다.')
box(44,325,265,183,'성도 관리',['기존 인물인지 먼저 확인','다른 사람은 별도로 등록','연락처 일치만으로 합치지 않기','명부 비활성 ≠ 계정 삭제'])
box(347,325,265,183,'조편성',['시즌·기간 선택 → 초안 구성','조와 각 사람의 활성 기간 확인','초안 저장과 실제 적용 구분','적용 뒤 해당 주차 명단 확인'],orange)
box(650,325,265,183,'보관·복구',['종료된 소속과 이력 확인','복구할 소속만 선택','과거 기록을 삭제하지 않기','일괄 재활성화하지 않기'])
text(44,275,'졸업·부서 인수 · 구현과 DB 시험 완료, 최종 기기 흐름 확인은 남아 있습니다.',16,orange)
box(44,115,251,121,'출발 부서 종료',['졸업 연도와 출발 부서 기록','현재 명단에서 제외'])
box(353,115,251,121,'졸업자 대기 묶음',['같은 교회 안에서 보관','본인의 기도 이력은 유지'])
box(662,115,251,121,'새 부서가 인수',['전체 또는 일부 인수','같은 사람에 새 소속 시작'])
arrow(298,175,349,175);arrow(607,175,658,175)
text(44,77,'새 부서 인수는 과거 기도 원문의 자동 열람 허용을 뜻하지 않습니다. master 전체 열람 정책은 유지합니다.',12)
finish();c.save();print(out)
