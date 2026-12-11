"""Build the application form as a Word document.

  python tools/make_submission.py <out.docx>

Content mirrors docs/SUBMISSION.md; the two bracketed fields are the only things
the applicant has to replace before pasting it into the submission form.
"""

import sys
from pathlib import Path

from docx import Document
from docx.enum.table import WD_TABLE_ALIGNMENT
from docx.enum.text import WD_ALIGN_PARAGRAPH
from docx.oxml.ns import qn
from docx.shared import Cm, Pt, RGBColor

BODY_FONT = "微软雅黑"
MONO_FONT = "Consolas"
ACCENT = RGBColor(0x4F, 0x46, 0xE5)

BASIC = [
    ("项目名称", "MoonWeave：MoonBit 协同文本引擎（CRDT + 增量同步）"),
    ("参赛者", "[参赛者姓名]"),
    ("联系方式", "[手机号 / 邮箱]"),
    ("GitHub 仓库链接", "https://github.com/HanserWeek/moonweave"),
    ("在线演示", "https://hanserweek.github.io/moonweave/"),
    ("项目方向", "MoonBit 数据同步基础库 / 协同编辑内核"),
    ("是否为移植项目", "否（原创实现；Yjs、Automerge 仅作行为参照，未做逐行移植）"),
]

INTRO = (
    "MoonWeave 是一个用 MoonBit 写的协同文本引擎：多个副本可以在断网状态下各自编辑，"
    "重新连接后自动合并成同一份文本，不需要服务器裁决，也不会出现“最后写入者获胜”导致别人"
    "输入被吞掉的情况。它面向需要多端同时编辑的库作者与应用开发者，提供 YATA 序列 CRDT 内核、"
    "状态向量增量同步、紧凑二进制线格式、格式（粗体/斜体/代码）合并、撤销/重做、在线成员与光标"
    "同步、快照压缩，并自带命令行工具、浏览器双副本演示和一套跨实现线格式校验。全部代码编译到 "
    "MoonBit 原生、WASM、WASM-GC 与 JavaScript 四个后端。"
)

SCOPE = [
    "提供 YATA 序列 CRDT 文档模型：条目级左右锚点、确定性集成、待定队列、墓碑；",
    "提供状态向量增量同步：只传对端缺失的操作，不传整篇文档；",
    "提供紧凑二进制线格式（版本 2）：LEB128 + ZigZag + 码点编码、插入/删除游程压缩、自带校验与 8 类错误码；",
    "提供格式合并：粗体/斜体/代码等属性按操作合并，支持重叠格式的区间消除与“部分加粗”；",
    "提供撤销/重做：包括撤销已被其他副本合并过的操作（不产生复活幽灵）；",
    "提供在线成员与光标同步（awareness），带心跳超时；",
    "提供快照压缩（compaction）：底座折叠后仍可继续编辑，且快照可反复保存/加载不衰减；",
    "提供多副本房间与命令行工具：demo / wire / chaos / bench / trace / collab / persist / format / verify / frames / dump；",
    "提供浏览器演示：双副本并排、断网/重连、跨标签页真实双连接（BroadcastChannel）、"
    "localStorage 离线恢复、中文输入法组合期保护；",
    "提供跨实现校验：tools/wire_peek.mjs 是只依据 docs/WIRE.md 写成的独立 JavaScript 解码器，"
    "CI 中与 MoonBit 侧逐字节比对；",
    "提供随机模糊测试与收敛性测试：乱序投递、分区重建、24 组种子 × 多副本、失败用例自动最小化；",
    "提供 132 个 MoonBit 测试，四后端（wasm / wasm-gc / js / native）全绿，CI 覆盖 ubuntu / macos / windows；",
    "附带 README、算法说明（docs/ALGORITHM.md）、线格式（docs/WIRE.md）、设计取舍（docs/DESIGN.md）、"
    "测试策略（docs/TESTING.md）、项目定位（docs/POSITIONING.md）与逐版发布说明。",
]

HIGHLIGHTS = [
    (
        "顺序无关的合并",
        "同一批操作无论以什么顺序到达，所有副本收敛到同一结果；用 24 组种子的乱序投递测试守住，"
        "不收敛就让 CI 变红。",
    ),
    (
        "线格式可被第三方重写",
        "线格式有一份独立 JS 解码器，只依据文档实现，CI 里与参考实现逐字节 diff —— 说明格式是被文档定义的，"
        "不是被代码定义的。",
    ),
    (
        "格式也是 CRDT",
        "富文本不是“位置区间”补丁，而是挂在条目上的操作，重叠格式做区间消除，撤销/合并都不会撕裂。",
    ),
    (
        "真实的多端演示",
        "浏览器里两个副本真的通过 BroadcastChannel 交换帧，断网、乱序、中文输入法都能点。",
    ),
    (
        "性能有数字",
        "5,000 字符 / 3 副本 / 300 次离线插入，本地插入 25 µs，重连合并 0.66 ms；"
        "一次同步 135 B，整份快照 39,066 B。",
    ),
]

EVIDENCE = (
    "下图上半部分是浏览器里两个副本（网络已断开、指纹一致、两边正文完全相同），下半部分是 "
    "moon run cmd/main -- bench 的实测输出。仓库内 docs/demo.jpg 与 docs/screens/*.png 是同一批流程"
    "的逐步截图。"
)

PORTING = [
    ("原项目名称", "无（本项目为原创实现）"),
    ("参考实现（仅作行为对照，未移植代码）", "Yjs — https://github.com/yjs/yjs（MIT）：YATA 合并语义、增量同步思路\n"
                        "Automerge — https://github.com/automerge/automerge（MIT）：快照压缩与撤销的思路"),
    ("原项目许可证", "不适用"),
    ("本项目许可证", "Apache-2.0"),
]


def set_font(run, name=BODY_FONT, size=None, bold=None, color=None):
    run.font.name = name
    run._element.rPr.rFonts.set(qn("w:eastAsia"), name)
    if size is not None:
        run.font.size = Pt(size)
    if bold is not None:
        run.font.bold = bold
    if color is not None:
        run.font.color.rgb = color


def style_document(document):
    normal = document.styles["Normal"]
    normal.font.name = BODY_FONT
    normal.font.size = Pt(10.5)
    normal.element.rPr.rFonts.set(qn("w:eastAsia"), BODY_FONT)
    normal.paragraph_format.space_after = Pt(4)
    normal.paragraph_format.line_spacing = 1.35
    for name, size in (("Title", 22), ("Heading 1", 14), ("Heading 2", 12)):
        style = document.styles[name]
        style.font.name = BODY_FONT
        style.font.size = Pt(size)
        style.font.bold = True
        style.font.color.rgb = RGBColor(0x11, 0x18, 0x27)
        style.element.rPr.rFonts.set(qn("w:eastAsia"), BODY_FONT)
    for section in document.sections:
        section.top_margin = Cm(2.2)
        section.bottom_margin = Cm(2.2)
        section.left_margin = Cm(2.4)
        section.right_margin = Cm(2.4)


def add_heading(document, text, level=1):
    paragraph = document.add_heading(level=level)
    set_font(paragraph.add_run(text), size=14 if level == 1 else 12, bold=True)
    return paragraph


def add_bullet(document, text):
    paragraph = document.add_paragraph(style="List Bullet")
    set_font(paragraph.add_run(text))
    return paragraph


def add_meta_table(document, rows):
    table = document.add_table(rows=0, cols=2)
    table.style = "Table Grid"
    table.alignment = WD_TABLE_ALIGNMENT.CENTER
    for label, value in rows:
        cells = table.add_row().cells
        cells[0].width = Cm(4.2)
        cells[1].width = Cm(11.4)
        head = cells[0].paragraphs[0]
        set_font(head.add_run(label), size=10, bold=True)
        body = cells[1].paragraphs[0]
        for i, line in enumerate(value.split("\n")):
            if i:
                body = cells[1].add_paragraph()
            placeholder = line.strip().startswith("[")
            set_font(body.add_run(line), size=10, bold=placeholder, color=ACCENT if placeholder else None)
    return table


def main() -> int:
    out = Path(sys.argv[1])
    document = Document()
    style_document(document)

    title = document.add_paragraph(style="Title")
    title.alignment = WD_ALIGN_PARAGRAPH.CENTER
    set_font(title.add_run("项目申报书"), size=22, bold=True)

    sub = document.add_paragraph()
    sub.alignment = WD_ALIGN_PARAGRAPH.CENTER
    set_font(sub.add_run("MoonWeave：MoonBit 协同文本引擎（CRDT + 增量同步）"), size=11, color=ACCENT)

    note = document.add_paragraph()
    note.alignment = WD_ALIGN_PARAGRAPH.CENTER
    set_font(
        note.add_run("紫色方括号内为待填个人信息；其余内容可直接粘贴到提交表单。"),
        size=9,
        color=RGBColor(0x64, 0x74, 0x8B),
    )

    add_heading(document, "一、基本信息")
    add_meta_table(document, BASIC)

    add_heading(document, "二、项目简介")
    set_font(document.add_paragraph().add_run(INTRO))

    add_heading(document, "三、核心功能范围")
    for item in SCOPE:
        add_bullet(document, item)

    add_heading(document, "四、技术亮点（评审关注点）")
    for index, (name, detail) in enumerate(HIGHLIGHTS, start=1):
        paragraph = document.add_paragraph()
        set_font(paragraph.add_run(f"{index}. {name}："), bold=True)
        set_font(paragraph.add_run(detail))

    add_heading(document, "五、移植或参考说明")
    add_meta_table(document, PORTING)

    add_heading(document, "六、证据")
    set_font(document.add_paragraph().add_run(EVIDENCE))
    shot = Path(__file__).resolve().parent.parent / "docs" / "evidence.png"
    if shot.exists():
        paragraph = document.add_paragraph()
        paragraph.alignment = WD_ALIGN_PARAGRAPH.CENTER
        paragraph.add_run().add_picture(str(shot), width=Cm(15.2))

    out.parent.mkdir(parents=True, exist_ok=True)
    document.save(out)
    print(f"wrote {out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
