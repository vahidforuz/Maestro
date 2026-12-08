"""Read-only local Auth/REST/Edge invoice isolation check.

Set MAESTRO_TEST_INVOICE_ID to an issued Aria/Ada invoice. Aria's student
portal finance permission and Pat's parent finance grant must be active.
"""

from __future__ import annotations

import os
import sys

from local_access_smoke import PASSWORD, expect_denied, local_configuration, request


def main() -> int:
    invoice_id = os.environ.get("MAESTRO_TEST_INVOICE_ID", "")
    if not invoice_id:
        raise RuntimeError("Set MAESTRO_TEST_INVOICE_ID to a local issued Aria invoice")
    url, key = local_configuration()
    tokens = {}
    for name, email in {
        "teacher_a": "ada.teacher@maestro.example",
        "teacher_b": "ben.teacher@maestro.example",
        "student_a": "aria.student@maestro.example",
        "student_b": "nora.student@maestro.example",
        "parent_a": "pat.parent@maestro.example",
        "parent_b": "ren.parent@maestro.example",
    }.items():
        tokens[name] = request(url, key, "/auth/v1/token?grant_type=password",
                               body={"email": email, "password": PASSWORD})["access_token"]

    row_path = f"/rest/v1/invoices?select=id,status&id=eq.{invoice_id}"
    item_path = f"/rest/v1/invoice_items?select=id&invoice_id=eq.{invoice_id}"
    pdf_path = f"/functions/v1/invoice-pdf?id={invoice_id}"
    for name in ("teacher_a", "student_a", "parent_a"):
        rows = request(url, key, row_path, tokens[name])
        assert len(rows) == 1 and rows[0]["id"] == invoice_id, (name, rows)
        assert request(url, key, item_path, tokens[name]), name
        pdf = request(url, key, pdf_path, tokens[name], method="GET")
        assert isinstance(pdf, bytes) and pdf.startswith(b"%PDF-"), name
    for name in ("teacher_b", "student_b", "parent_b"):
        assert request(url, key, row_path, tokens[name]) == [], name
        assert request(url, key, item_path, tokens[name]) == [], name
        expect_denied(url, key, pdf_path, tokens[name],
                      allowed_statuses=(401, 403, 404))
        expect_denied(url, key, "/rest/v1/rpc/maestro_finalize_invoice",
                      tokens[name], body={"p_invoice": invoice_id})

    # Direct REST mutation must be rejected even if a client crafts its own
    # request. The existing payment table remains RPC-only.
    expect_denied(url, key, "/rest/v1/invoices?id=eq." + invoice_id,
                  tokens["student_a"], body={"total_cents": 1})
    expect_denied(url, key, "/rest/v1/invoice_items",
                  tokens["teacher_a"], body={"invoice_id": invoice_id,
                                               "description": "forged",
                                               "kind": "service",
                                               "unit_cents": 1})
    for actor in ("teacher_a", "student_a", "parent_a"):
        try:
            request(url, key, f"/rest/v1/invoices?id=eq.{invoice_id}",
                    tokens[actor], body={"total_cents": 1}, method="PATCH")
        except RuntimeError as error:
            if "HTTP 403:" not in str(error) and "HTTP 401:" not in str(error):
                raise
        else:
            raise AssertionError(f"{actor} modified invoice amount directly")
    print("PASS local invoice REST, RPC and PDF isolation")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as error:
        print(f"FAIL invoice API smoke: {error}", file=sys.stderr)
        raise
