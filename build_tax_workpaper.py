"""
build_tax_workpaper.py
Generates a formatted Excel preparer workpaper from a tax_packages summary JSONB.
Tabs: Cover Sheet | Trial Balance | Profit & Loss | Balance Sheet | Partner Schedule
Run: python build_tax_workpaper.py  → writes tax_workpaper_sample.xlsx
"""
import json
from openpyxl import Workbook
from openpyxl.styles import (Font, PatternFill, Alignment, Border, Side,
                              numbers as xl_numbers)
from openpyxl.utils import get_column_letter

# ── Sample data (mirrors Supabase tax_packages rows) ─────────────────────────
PKG_V2 = {
    "package_code": "TP-2025-SOPX-001",
    "version": 2,
    "form_type": "Form 1065",
    "tax_year": 2025,
    "status": "reviewed",
    "generated_at": "2025-12-01T00:00:00Z",
    "summary": {
        "meta": {
            "entity_name": "Sunrise & Orchard Partners LP",
            "ein": "82-4751930",
            "period": "January 1, 2025 – December 31, 2025",
            "tb_total_dr": 813107.00,
            "tb_total_cr": 813107.00,
            "amendment_note": "Added HVAC service call $650 (JE SOPX-2025-025, 2025-11-14) omitted from original close."
        },
        "tb": [
            {"code": "1010", "name": "Operating Checking",         "dr": 46350.00,  "cr": 0},
            {"code": "1510", "name": "Land",                       "dr": 125000.00, "cr": 0},
            {"code": "1520", "name": "Buildings",                  "dr": 480000.00, "cr": 0},
            {"code": "1521", "name": "Accum Depreciation",         "dr": 0,         "cr": 24000.00},
            {"code": "2110", "name": "Mortgage Payable",           "dr": 0,         "cr": 412000.00},
            {"code": "2300", "name": "Security Deposits (Liab)",   "dr": 0,         "cr": 4800.00},
            {"code": "3010", "name": "Partner A Capital – Sofia",  "dr": 0,         "cr": 108000.00},
            {"code": "3020", "name": "Partner B Capital – Rafael", "dr": 0,         "cr": 72000.00},
            {"code": "4010", "name": "Rental Income",              "dr": 0,         "cr": 86400.00},
            {"code": "4020", "name": "Late Fee Income",            "dr": 0,         "cr": 450.00},
            {"code": "5100", "name": "Property Mgmt Fees",         "dr": 8640.00,   "cr": 0},
            {"code": "5200", "name": "Repairs & Maintenance",      "dr": 3500.00,   "cr": 0},
            {"code": "5300", "name": "Insurance",                  "dr": 3600.00,   "cr": 0},
            {"code": "5400", "name": "Real Estate Taxes",          "dr": 6200.00,   "cr": 0},
            {"code": "5500", "name": "Mortgage Interest",          "dr": 20664.00,  "cr": 0},
            {"code": "5600", "name": "Depreciation",               "dr": 24000.00,  "cr": 0},
            {"code": "5700", "name": "Utilities",                  "dr": 2910.00,   "cr": 0},
            {"code": "5800", "name": "Professional Fees",          "dr": 2893.00,   "cr": 0},
        ],
        "pl": {
            "income": {"rental_income": 86400.00, "late_fee_income": 450.00},
            "total_revenue": 86850.00,
            "expenses": {
                "property_mgmt_fees": 8640.00,
                "repairs_maintenance": 3500.00,
                "insurance": 3600.00,
                "real_estate_taxes": 6200.00,
                "mortgage_interest": 20664.00,
                "depreciation": 24000.00,
                "utilities": 2910.00,
                "professional_fees": 2893.00,
            },
            "total_expenses": 72407.00,
            "net_income": 16443.00,
        },
        "bs": {
            "assets": {
                "operating_checking": 46350.00,
                "land": 125000.00,
                "buildings_net": 456000.00,   # 480000 - 24000
            },
            "total_assets": 627350.00,
            "liabilities": {
                "mortgage_payable": 412000.00,
                "security_deposits": 4800.00,
            },
            "equity": {
                "partner_a_capital_sofia": 108000.00,
                "partner_b_capital_rafael": 72000.00,
                "current_year_net_income": 16443.00,
                "distributions": -5893.00,
            },
            "total_liabilities_equity": 627350.00,
        },
        "partners": [
            {
                "name": "Sofia Medina",
                "role": "General Partner",
                "ownership_pct": 60,
                "opening_capital": 108000.00,
                "income_allocated": 9865.80,   # 60% of 16443
                "distributions": -3535.80,
                "closing_capital": 114330.00,
            },
            {
                "name": "Rafael Okonkwo",
                "role": "Limited Partner",
                "ownership_pct": 40,
                "opening_capital": 72000.00,
                "income_allocated": 6577.20,   # 40% of 16443
                "distributions": -2357.20,
                "closing_capital": 76220.00,
            },
        ],
    }
}

# ── Style helpers ─────────────────────────────────────────────────────────────
NAVY    = "0D2A4E"
GOLD    = "C99C3A"
WHITE   = "FFFFFF"
LIGHT   = "F0F4F8"
GREEN   = "1A7A4A"
RED_FG  = "C0392B"
GREY    = "6B7280"
BORDER_CLR = "CBD5E1"

def ft(bold=False, size=10, color="000000", italic=False, name="Arial"):
    return Font(name=name, bold=bold, size=size, color=color, italic=italic)

def fill(hex_color):
    return PatternFill("solid", fgColor=hex_color)

def border(all_sides=False, bottom_only=False, color=BORDER_CLR):
    s = Side(style="thin", color=color)
    n = Side(style=None)
    if all_sides:
        return Border(left=s, right=s, top=s, bottom=s)
    if bottom_only:
        return Border(bottom=s)
    return Border()

def money_fmt():
    return '$#,##0.00_);[Red]($#,##0.00)'

def pct_fmt():
    return '0.0%'

def set_col_width(ws, col_letter, width):
    ws.column_dimensions[col_letter].width = width

def header_row(ws, row, values, bg=NAVY, fg=WHITE, size=10, bold=True):
    for col, val in enumerate(values, 1):
        c = ws.cell(row=row, column=col, value=val)
        c.font = ft(bold=bold, size=size, color=fg)
        c.fill = fill(bg)
        c.alignment = Alignment(horizontal="center", vertical="center", wrap_text=True)
        c.border = border(all_sides=True)

def label_val(ws, row, label, value, indent=0, money=True, bold=False,
              label_col=1, val_col=2, red_neg=False):
    lc = ws.cell(row=row, column=label_col, value=("  " * indent) + label)
    lc.font = ft(bold=bold, size=10)
    lc.alignment = Alignment(indent=indent)

    vc = ws.cell(row=row, column=val_col, value=value)
    vc.font = ft(bold=bold, size=10,
                 color=RED_FG if (red_neg and isinstance(value, (int,float)) and value < 0) else "000000")
    if money and value is not None:
        vc.number_format = money_fmt()
    vc.alignment = Alignment(horizontal="right")
    return lc, vc

def section_header(ws, row, label, ncols=2, bg=LIGHT):
    for c in range(1, ncols + 1):
        cell = ws.cell(row=row, column=c)
        cell.fill = fill(bg)
        cell.border = border(bottom_only=True, color=NAVY)
    ws.cell(row=row, column=1, value=label).font = ft(bold=True, size=10, color=NAVY)

def thin_border_row(ws, row, ncols):
    for c in range(1, ncols + 1):
        ws.cell(row=row, column=c).border = border(bottom_only=True)

def double_border_row(ws, row, ncols):
    s = Side(style="double", color="000000")
    for c in range(1, ncols + 1):
        ws.cell(row=row, column=c).border = Border(top=s, bottom=s)

# ── Sheet builders ────────────────────────────────────────────────────────────

def build_cover(wb, pkg):
    ws = wb.create_sheet("Cover Sheet")
    meta = pkg["summary"]["meta"]

    ws.column_dimensions["A"].width = 30
    ws.column_dimensions["B"].width = 45

    # Title block
    ws.merge_cells("A1:B1")
    t = ws["A1"]
    t.value = "PREPARER WORKPAPERS"
    t.font = ft(bold=True, size=16, color=WHITE, name="Arial")
    t.fill = fill(NAVY)
    t.alignment = Alignment(horizontal="center", vertical="center")
    ws.row_dimensions[1].height = 36

    ws.merge_cells("A2:B2")
    s = ws["A2"]
    s.value = "Manrique & Associates LLC  —  Confidential"
    s.font = ft(bold=False, size=10, color=WHITE, italic=True)
    s.fill = fill(NAVY)
    s.alignment = Alignment(horizontal="center")

    ws.row_dimensions[3].height = 10  # spacer

    rows = [
        ("Entity Name",       meta["entity_name"]),
        ("EIN",               meta["ein"]),
        ("Form",              pkg["form_type"]),
        ("Tax Year",          str(pkg["tax_year"])),
        ("Reporting Period",  meta["period"]),
        ("Package Code",      pkg["package_code"]),
        ("Version",           f"v{pkg['version']}"),
        ("Status",            pkg["status"].upper()),
        ("Generated",         pkg["generated_at"][:10]),
        ("Preparer Firm",     "Manrique & Associates LLC"),
        ("Target Software",   "TaxSlayer Pro Desktop Premium"),
    ]

    for i, (lbl, val) in enumerate(rows, start=4):
        lc = ws.cell(row=i, column=1, value=lbl)
        lc.font = ft(bold=True, size=10, color=GREY)
        lc.fill = fill(LIGHT)
        lc.border = border(all_sides=True, color=BORDER_CLR)

        vc = ws.cell(row=i, column=2, value=val)
        vc.font = ft(bold=(lbl in ("Entity Name","Package Code","Version")), size=10)
        vc.border = border(all_sides=True, color=BORDER_CLR)
        ws.row_dimensions[i].height = 18

    # Amendment note
    if meta.get("amendment_note"):
        note_row = len(rows) + 5
        ws.merge_cells(f"A{note_row}:B{note_row}")
        hdr = ws.cell(row=note_row, column=1, value="⚠  AMENDMENT NOTE")
        hdr.font = ft(bold=True, size=10, color=WHITE)
        hdr.fill = fill(GOLD)
        hdr.alignment = Alignment(horizontal="center")

        ws.merge_cells(f"A{note_row+1}:B{note_row+1}")
        nc = ws.cell(row=note_row+1, column=1, value=meta["amendment_note"])
        nc.font = ft(size=10, color="7D5A00")
        nc.fill = PatternFill("solid", fgColor="FFF8DC")
        nc.alignment = Alignment(wrap_text=True)
        ws.row_dimensions[note_row+1].height = 40

    # Disclaimer
    disc_row = len(rows) + 9
    ws.merge_cells(f"A{disc_row}:B{disc_row}")
    dc = ws.cell(row=disc_row, column=1,
                 value="These are preparer workpapers only. Not a filed return. "
                       "LedgerFlow totals are tied to posted journal entries as of the generation date.")
    dc.font = ft(size=9, color=GREY, italic=True)
    dc.alignment = Alignment(wrap_text=True)
    ws.row_dimensions[disc_row].height = 32


def build_trial_balance(wb, pkg):
    ws = wb.create_sheet("Trial Balance")
    meta = pkg["summary"]["meta"]
    tb   = pkg["summary"]["tb"]

    set_col_width(ws, "A", 8)
    set_col_width(ws, "B", 36)
    set_col_width(ws, "C", 18)
    set_col_width(ws, "D", 18)

    # Title
    ws.merge_cells("A1:D1")
    t = ws["A1"]
    t.value = f"TRIAL BALANCE  —  {meta['entity_name']}  —  {pkg['tax_year']}"
    t.font = ft(bold=True, size=12, color=WHITE)
    t.fill = fill(NAVY)
    t.alignment = Alignment(horizontal="center", vertical="center")
    ws.row_dimensions[1].height = 28

    ws.merge_cells("A2:D2")
    p = ws["A2"]
    p.value = f"Period: {meta['period']}"
    p.font = ft(size=10, color=GREY, italic=True)
    p.alignment = Alignment(horizontal="center")

    header_row(ws, 4, ["Code", "Account", "Debit ($)", "Credit ($)"])

    data_start = 5
    for i, row in enumerate(tb, start=data_start):
        ws.cell(row=i, column=1, value=row["code"]).font = ft(size=9, color=GREY)
        ws.cell(row=i, column=2, value=row["name"]).font = ft(size=10)
        dr = ws.cell(row=i, column=3, value=row["dr"] if row["dr"] else None)
        cr = ws.cell(row=i, column=4, value=row["cr"] if row["cr"] else None)
        dr.number_format = money_fmt()
        cr.number_format = money_fmt()
        dr.alignment = Alignment(horizontal="right")
        cr.alignment = Alignment(horizontal="right")
        if i % 2 == 0:
            for c in range(1, 5):
                ws.cell(row=i, column=c).fill = fill(LIGHT)
        thin_border_row(ws, i, 4)

    # Totals row
    total_row = data_start + len(tb)
    double_border_row(ws, total_row, 4)
    ws.cell(row=total_row, column=2, value="TOTALS").font = ft(bold=True, size=10)
    dr_total = ws.cell(row=total_row, column=3,
                       value=f"=SUM(C{data_start}:C{total_row-1})")
    cr_total = ws.cell(row=total_row, column=4,
                       value=f"=SUM(D{data_start}:D{total_row-1})")
    dr_total.font = ft(bold=True, size=10)
    cr_total.font = ft(bold=True, size=10)
    dr_total.number_format = money_fmt()
    cr_total.number_format = money_fmt()
    dr_total.alignment = Alignment(horizontal="right")
    cr_total.alignment = Alignment(horizontal="right")
    dr_total.fill = fill(LIGHT)
    cr_total.fill = fill(LIGHT)

    # Balanced check
    check_row = total_row + 2
    ws.cell(row=check_row, column=2, value="Balanced?").font = ft(bold=True, size=10)
    chk = ws.cell(row=check_row, column=3,
                  value=f'=IF(ABS(C{total_row}-D{total_row})<0.01,"✓  YES","✗  OUT OF BALANCE")')
    chk.font = ft(bold=True, size=11, color=GREEN)


def build_pl(wb, pkg):
    ws = wb.create_sheet("Profit & Loss")
    pl   = pkg["summary"]["pl"]
    meta = pkg["summary"]["meta"]

    set_col_width(ws, "A", 36)
    set_col_width(ws, "B", 18)

    ws.merge_cells("A1:B1")
    t = ws["A1"]
    t.value = f"PROFIT & LOSS  —  {meta['entity_name']}"
    t.font = ft(bold=True, size=12, color=WHITE)
    t.fill = fill(NAVY)
    t.alignment = Alignment(horizontal="center", vertical="center")
    ws.row_dimensions[1].height = 28

    ws.merge_cells("A2:B2")
    p = ws["A2"]
    p.value = f"Year Ended December 31, {pkg['tax_year']}"
    p.font = ft(size=10, color=GREY, italic=True)
    p.alignment = Alignment(horizontal="center")

    r = 4
    # Income
    section_header(ws, r, "INCOME", 2); r += 1
    inc = pl.get("income", {})
    income_rows = {}
    for k, v in inc.items():
        label = k.replace("_", " ").title()
        ws.cell(row=r, column=1, value=label).font = ft(size=10)
        vc = ws.cell(row=r, column=2, value=v)
        vc.number_format = money_fmt()
        vc.alignment = Alignment(horizontal="right")
        income_rows[k] = r
        r += 1

    thin_border_row(ws, r, 2)
    rev_start = 4 + 1
    rev_end   = r - 1
    lc, vc = label_val(ws, r, "Total Revenue", f"=SUM(B{rev_start}:B{rev_end})",
                       bold=True, money=False)
    vc.number_format = money_fmt()
    total_rev_row = r
    r += 2

    # Expenses
    section_header(ws, r, "OPERATING EXPENSES", 2); r += 1
    exp = pl.get("expenses", {})
    exp_start = r
    for k, v in exp.items():
        label = k.replace("_", " ").title()
        ws.cell(row=r, column=1, value=label).font = ft(size=10)
        vc = ws.cell(row=r, column=2, value=v)
        vc.number_format = money_fmt()
        vc.alignment = Alignment(horizontal="right")
        r += 1

    thin_border_row(ws, r, 2)
    lc, vc = label_val(ws, r, "Total Expenses", f"=SUM(B{exp_start}:B{r-1})",
                       bold=True, money=False)
    vc.number_format = money_fmt()
    vc.font = ft(bold=True, size=10, color=RED_FG)
    total_exp_row = r
    r += 2

    # Net income
    double_border_row(ws, r, 2)
    ws.merge_cells(f"A{r}:A{r}")
    lc = ws.cell(row=r, column=1, value="NET INCOME / (LOSS)")
    lc.font = ft(bold=True, size=11, color=NAVY)
    lc.fill = fill(LIGHT)
    ni = ws.cell(row=r, column=2,
                 value=f"=B{total_rev_row}-B{total_exp_row}")
    ni.font = ft(bold=True, size=11, color=GREEN)
    ni.number_format = money_fmt()
    ni.fill = fill(LIGHT)
    ni.alignment = Alignment(horizontal="right")


def build_bs(wb, pkg):
    ws = wb.create_sheet("Balance Sheet")
    bs   = pkg["summary"]["bs"]
    meta = pkg["summary"]["meta"]

    set_col_width(ws, "A", 36)
    set_col_width(ws, "B", 18)

    ws.merge_cells("A1:B1")
    t = ws["A1"]
    t.value = f"BALANCE SHEET  —  {meta['entity_name']}"
    t.font = ft(bold=True, size=12, color=WHITE)
    t.fill = fill(NAVY)
    t.alignment = Alignment(horizontal="center", vertical="center")
    ws.row_dimensions[1].height = 28

    ws.merge_cells("A2:B2")
    p = ws["A2"]
    p.value = f"As of December 31, {pkg['tax_year']}"
    p.font = ft(size=10, color=GREY, italic=True)
    p.alignment = Alignment(horizontal="center")

    r = 4
    # Assets
    section_header(ws, r, "ASSETS", 2); r += 1
    ast_start = r
    for k, v in bs.get("assets", {}).items():
        label = k.replace("_", " ").title()
        ws.cell(row=r, column=1, value=label).font = ft(size=10)
        vc = ws.cell(row=r, column=2, value=v)
        vc.number_format = money_fmt()
        vc.alignment = Alignment(horizontal="right")
        r += 1

    thin_border_row(ws, r, 2)
    lc, vc = label_val(ws, r, "Total Assets", f"=SUM(B{ast_start}:B{r-1})",
                       bold=True, money=False)
    vc.number_format = money_fmt()
    vc.font = ft(bold=True, size=10)
    total_assets_row = r
    r += 2

    # Liabilities
    section_header(ws, r, "LIABILITIES", 2); r += 1
    liab_start = r
    for k, v in bs.get("liabilities", {}).items():
        label = k.replace("_", " ").title()
        ws.cell(row=r, column=1, value=label).font = ft(size=10)
        vc = ws.cell(row=r, column=2, value=v)
        vc.number_format = money_fmt()
        vc.alignment = Alignment(horizontal="right")
        r += 1

    thin_border_row(ws, r, 2)
    lc, vc = label_val(ws, r, "Total Liabilities", f"=SUM(B{liab_start}:B{r-1})",
                       bold=True, money=False)
    vc.number_format = money_fmt()
    total_liab_row = r
    r += 2

    # Equity
    section_header(ws, r, "PARTNERS' EQUITY", 2); r += 1
    eq_start = r
    for k, v in bs.get("equity", {}).items():
        label = k.replace("_", " ").title()
        ws.cell(row=r, column=1, value=label).font = ft(size=10)
        vc = ws.cell(row=r, column=2, value=v)
        vc.number_format = money_fmt()
        vc.alignment = Alignment(horizontal="right")
        r += 1

    thin_border_row(ws, r, 2)
    lc, vc = label_val(ws, r, "Total Equity", f"=SUM(B{eq_start}:B{r-1})",
                       bold=True, money=False)
    vc.number_format = money_fmt()
    total_eq_row = r
    r += 2

    # Total L + E
    double_border_row(ws, r, 2)
    lc = ws.cell(row=r, column=1, value="TOTAL LIABILITIES & EQUITY")
    lc.font = ft(bold=True, size=11, color=NAVY)
    lc.fill = fill(LIGHT)
    te = ws.cell(row=r, column=2,
                 value=f"=B{total_liab_row}+B{total_eq_row}")
    te.font = ft(bold=True, size=11, color=NAVY)
    te.number_format = money_fmt()
    te.fill = fill(LIGHT)
    te.alignment = Alignment(horizontal="right")
    r += 2

    # Balance check
    chk = ws.cell(row=r, column=1, value="Balance Check (Assets = L+E)?")
    chk.font = ft(bold=True, size=10)
    chkv = ws.cell(row=r, column=2,
                   value=f'=IF(ABS(B{total_assets_row}-B{r-2})<0.01,"✓  BALANCED","✗  OUT OF BALANCE")')
    chkv.font = ft(bold=True, size=10, color=GREEN)


def build_partner_schedule(wb, pkg):
    ws = wb.create_sheet("Partner Schedule")
    partners = pkg["summary"]["partners"]
    meta     = pkg["summary"]["meta"]
    pl       = pkg["summary"]["pl"]

    set_col_width(ws, "A", 24)
    set_col_width(ws, "B", 18)
    set_col_width(ws, "C", 12)
    set_col_width(ws, "D", 18)
    set_col_width(ws, "E", 18)
    set_col_width(ws, "F", 18)
    set_col_width(ws, "G", 18)

    ws.merge_cells("A1:G1")
    t = ws["A1"]
    t.value = f"PARTNER ACTIVITY WORKSHEET (Schedule K-1 Support)  —  {meta['entity_name']}"
    t.font = ft(bold=True, size=12, color=WHITE)
    t.fill = fill(NAVY)
    t.alignment = Alignment(horizontal="center", vertical="center")
    ws.row_dimensions[1].height = 28

    ws.merge_cells("A2:G2")
    p = ws["A2"]
    p.value = f"Tax Year {pkg['tax_year']}  |  EIN: {meta['ein']}  |  Form 1065"
    p.font = ft(size=10, color=GREY, italic=True)
    p.alignment = Alignment(horizontal="center")

    headers = ["Partner Name", "Role", "Ownership %",
               "Opening Capital ($)", "Income Allocated ($)",
               "Distributions ($)", "Closing Capital ($)"]
    header_row(ws, 4, headers, bg=NAVY)

    data_start = 5
    for i, p in enumerate(partners, start=data_start):
        ws.cell(row=i, column=1, value=p["name"]).font = ft(bold=True, size=10)
        ws.cell(row=i, column=2, value=p["role"]).font = ft(size=10, color=GREY)

        pct = ws.cell(row=i, column=3, value=p["ownership_pct"] / 100)
        pct.number_format = pct_fmt()
        pct.alignment = Alignment(horizontal="center")

        for col, key in [(4, "opening_capital"), (5, "income_allocated"),
                         (6, "distributions"),   (7, "closing_capital")]:
            vc = ws.cell(row=i, column=col, value=p[key])
            vc.number_format = money_fmt()
            vc.alignment = Alignment(horizontal="right")
            if key == "income_allocated":
                vc.font = ft(size=10, color=GREEN if p[key] >= 0 else RED_FG)
            elif key == "distributions":
                vc.font = ft(size=10, color=RED_FG)
            elif key == "closing_capital":
                vc.font = ft(bold=True, size=10)

        if i % 2 == 0:
            for c in range(1, 8):
                ws.cell(row=i, column=c).fill = fill(LIGHT)
        thin_border_row(ws, i, 7)

    # Totals row
    total_row = data_start + len(partners)
    double_border_row(ws, total_row, 7)
    ws.cell(row=total_row, column=1, value="TOTALS").font = ft(bold=True, size=10)
    ws.cell(row=total_row, column=2, value="").font = ft(bold=True)

    pct_tot = ws.cell(row=total_row, column=3,
                      value=f"=SUM(C{data_start}:C{total_row-1})")
    pct_tot.number_format = pct_fmt()
    pct_tot.font = ft(bold=True, size=10)
    pct_tot.alignment = Alignment(horizontal="center")

    for col in [4, 5, 6, 7]:
        col_letter = get_column_letter(col)
        tc = ws.cell(row=total_row, column=col,
                     value=f"=SUM({col_letter}{data_start}:{col_letter}{total_row-1})")
        tc.number_format = money_fmt()
        tc.font = ft(bold=True, size=10)
        tc.alignment = Alignment(horizontal="right")
        tc.fill = fill(LIGHT)

    # Note below
    note_row = total_row + 2
    ws.merge_cells(f"A{note_row}:G{note_row}")
    nc = ws.cell(row=note_row, column=1,
                 value=f"Net income for allocation: ${pl['net_income']:,.2f}  "
                       f"(v{pkg['version']}  |  {pkg['package_code']})")
    nc.font = ft(size=9, color=GREY, italic=True)

    if meta.get("amendment_note"):
        note_row2 = note_row + 1
        ws.merge_cells(f"A{note_row2}:G{note_row2}")
        an = ws.cell(row=note_row2, column=1,
                     value=f"Amendment: {meta['amendment_note']}")
        an.font = ft(size=9, color="7D5A00", italic=True)
        an.fill = PatternFill("solid", fgColor="FFF8DC")


# ── Main ──────────────────────────────────────────────────────────────────────
def build_workpaper(pkg, out_path):
    wb = Workbook()
    wb.remove(wb.active)   # remove default blank sheet

    build_cover(wb, pkg)
    build_trial_balance(wb, pkg)
    build_pl(wb, pkg)
    build_bs(wb, pkg)
    build_partner_schedule(wb, pkg)

    # Freeze panes on data sheets (row 4 = header)
    for sheet_name in ["Trial Balance", "Profit & Loss", "Balance Sheet", "Partner Schedule"]:
        ws = wb[sheet_name]
        ws.freeze_panes = "A5"

    wb.save(out_path)
    print(f"Saved → {out_path}")
    return out_path


if __name__ == "__main__":
    out = "/home/claude/ledgerflow/tax_workpaper_sample.xlsx"
    build_workpaper(PKG_V2, out)
