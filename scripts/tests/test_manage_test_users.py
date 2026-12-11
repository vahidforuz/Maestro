"""Tests for scripts/manage_test_users.py.

Unit tests (always run) cover the production safeguards. Integration tests run
only when MAESTRO_LOCAL_INTEGRATION=1 and the local stack is up:

    MAESTRO_LOCAL_INTEGRATION=1 python3 -m unittest scripts/tests/test_manage_test_users.py -v

The integration tests create, delete and re-create the managed test accounts.
"""

from __future__ import annotations

import base64
import json
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import manage_test_users as m  # noqa: E402

LOCAL_STATUS = {
    "API_URL": "http://127.0.0.1:54321",
    "DB_URL": "postgresql://postgres:postgres@127.0.0.1:54322/postgres",
    "PUBLISHABLE_KEY": "sb_publishable_local",
    "SECRET_KEY": "sb_secret_local",
    "MAILPIT_URL": "http://127.0.0.1:54324",
    "LINKED_PROJECT_REF": "jplmrmxibajrvrlhmvkp",
}


def fake_jwt(claims: dict) -> str:
    part = lambda value: base64.urlsafe_b64encode(json.dumps(value).encode()).decode().rstrip("=")
    return f"{part({'alg': 'HS256'})}.{part(claims)}.sig"


class Safeguards(unittest.TestCase):
    def test_accepts_local_stack(self):
        env = m.load_local_env(dict(LOCAL_STATUS))
        self.assertEqual(env.api_url, "http://127.0.0.1:54321")
        self.assertEqual(env.db_container, "supabase_db_Maestro")

    def test_rejects_hosted_and_non_local_urls(self):
        for url in ["https://jplmrmxibajrvrlhmvkp.supabase.co",
                    "https://example.com", "http://10.0.0.5:54321",
                    "http://127.0.0.1:8000", "https://127.0.0.1:54321",
                    "http://user@127.0.0.1:54321", "http://127.0.0.1:54321/x?ref=jplmrmxibajrvrlhmvkp"]:
            with self.subTest(url=url), self.assertRaises(m.SafetyError):
                m.load_local_env({**LOCAL_STATUS, "API_URL": url})

    def test_rejects_production_ref_anywhere_in_url(self):
        with self.assertRaises(m.SafetyError):
            m.check_local_api_url("http://127.0.0.1:54321", {"127.0.0.1"})

    def test_rejects_remote_database(self):
        with self.assertRaises(m.SafetyError):
            m.load_local_env({**LOCAL_STATUS,
                              "DB_URL": "postgresql://postgres:x@db.jplmrmxibajrvrlhmvkp.supabase.co:5432/postgres"})

    def test_rejects_hosted_service_role_key(self):
        hosted = fake_jwt({"role": "service_role", "ref": "jplmrmxibajrvrlhmvkp"})
        with self.assertRaises(m.SafetyError):
            m.load_local_env({**LOCAL_STATUS, "SECRET_KEY": "", "SERVICE_ROLE_KEY": hosted})
        local = fake_jwt({"role": "service_role", "iss": "supabase-demo"})
        m.load_local_env({**LOCAL_STATUS, "SECRET_KEY": "", "SERVICE_ROLE_KEY": local})

    def test_environment_variables_cannot_redirect_the_target(self):
        with mock.patch.dict(os.environ, {"SUPABASE_URL": "https://jplmrmxibajrvrlhmvkp.supabase.co",
                                          "SUPABASE_SERVICE_ROLE_KEY": "x"}):
            env = m.load_local_env(dict(LOCAL_STATUS))
        self.assertEqual(env.api_url, "http://127.0.0.1:54321")

    def test_missing_local_stack_changes_nothing(self):
        failed = mock.Mock(returncode=1, stdout="", stderr="no docker")
        with mock.patch.object(m.subprocess, "run", return_value=failed):
            with self.assertRaises(m.SafetyError):
                m.run_cli_status()

    def test_http_rechecks_target_on_every_call(self):
        env = m.load_local_env(dict(LOCAL_STATUS))
        env.api_url = "https://jplmrmxibajrvrlhmvkp.supabase.co"
        with self.assertRaises(m.SafetyError):
            m.http(env, "GET", "/auth/v1/admin/users", key=env.admin_key)

    def test_sql_refuses_without_the_local_container(self):
        env = m.load_local_env(dict(LOCAL_STATUS))
        env.db_container = "not_a_local_container"
        with mock.patch.object(m, "docker_inspect_port", return_value=None):
            with self.assertRaises(m.SafetyError):
                m.sql(env, "select 1")


class ManagedAccounts(unittest.TestCase):
    registry = {"accounts": {"student1": {"id": "u1", "email": "student1@maestro.test"}}}

    def user(self, **changes):
        user = {"id": "u1", "email": "student1@maestro.test",
                "app_metadata": {m.MARKER_KEY: m.marker_for("student1")}}
        user.update(changes)
        return user

    def test_requires_registry_marker_and_email(self):
        self.assertTrue(m.is_managed(self.user(), "student1", self.registry))

    def test_same_domain_without_marker_is_not_managed(self):
        self.assertFalse(m.is_managed(self.user(app_metadata={}), "student1", self.registry))

    def test_marker_without_registry_entry_is_not_managed(self):
        self.assertFalse(m.is_managed(self.user(), "student1", {"accounts": {}}))

    def test_registry_id_mismatch_is_not_managed(self):
        self.assertFalse(m.is_managed(self.user(id="other"), "student1", self.registry))

    def test_marker_for_another_key_is_not_managed(self):
        user = self.user(app_metadata={m.MARKER_KEY: m.marker_for("student2")})
        self.assertFalse(m.is_managed(user, "student1", self.registry))

    def test_confirmation_is_required(self):
        with mock.patch("builtins.input", return_value="yes"):
            with self.assertRaises(SystemExit):
                m.confirm("delete", assume_yes=False)
        with mock.patch("builtins.input", return_value="delete test accounts"):
            m.confirm("delete", assume_yes=False)


@unittest.skipUnless(os.environ.get("MAESTRO_LOCAL_INTEGRATION") == "1",
                     "set MAESTRO_LOCAL_INTEGRATION=1 with the local stack running")
class LocalIntegration(unittest.TestCase):
    """Runs against the local stack; leaves the accounts created and seeded."""

    @classmethod
    def setUpClass(cls):
        cls.env = m.load_local_env()
        m.cmd_create(cls.env, None)
        cls.registry = m.load_registry()
        cls.pw = cls.registry["password"]

    def session(self, key):
        return m.Session(self.env, m.email_of(key), self.pw)

    def test_all_roles_sign_in(self):
        for key in m.ALL_KEYS:
            with self.subTest(key=key):
                self.assertTrue(self.session(key).token)

    def test_teacher_isolation(self):
        names1 = {s["email"] for s in self.session("teacher1").select("students", "select=email")}
        names2 = {s["email"] for s in self.session("teacher2").select("students", "select=email")}
        self.assertTrue({"student1@maestro.test", "student2@maestro.test",
                         "student3@maestro.test"} <= names1)
        self.assertNotIn("student4@maestro.test", names1)
        self.assertEqual(names2 & {"student1@maestro.test", "student2@maestro.test",
                                   "student3@maestro.test"}, set())
        self.assertIn("student4@maestro.test", names2)
        other = self.session("teacher2").select("students", "select=app_id&email=eq.student1%40maestro.test")
        self.assertEqual(other, [])

    def test_teacher_cannot_invite_another_teachers_student(self):
        s1 = self.session("teacher1").select("students", "select=app_id&email=eq.student1%40maestro.test")[0]
        with self.assertRaises(m.ApiError):
            self.session("teacher2").rpc("maestro_invite_student",
                                         {"p_student_app_id": s1["app_id"], "p_email": "x@maestro.test"})

    def test_students_and_parents_cannot_create_invitations(self):
        s1 = self.session("teacher1").select("students", "select=app_id&email=eq.student1%40maestro.test")[0]
        for key in ("student1", "parent1"):
            with self.subTest(key=key), self.assertRaises(m.ApiError):
                self.session(key).rpc("maestro_invite_student",
                                      {"p_student_app_id": s1["app_id"], "p_email": "x@maestro.test"})

    def test_parent_isolation(self):
        def children(key):
            data = self.session(key).rpc("maestro_parent_portal_data")
            rows = data if isinstance(data, list) else data.get("children", data.get("students", []))
            return json.dumps(rows)
        p1, p2, p3 = children("parent1"), children("parent2"), children("parent3")
        self.assertIn("Lena", p1)
        self.assertIn("Max", p1)
        self.assertNotIn("Yuki", p1)
        self.assertIn("Yuki", p2)
        self.assertNotIn("Lena", p2)
        self.assertIn("Omar", p3)
        self.assertNotIn("Yuki", p3)

    def test_student_sees_only_own_portal(self):
        portals = json.dumps(self.session("student1").rpc("maestro_student_portal_data"))
        self.assertIn("Lena", portals)
        self.assertNotIn("Yuki", portals)
        self.assertNotIn("Omar", portals)

    def test_create_twice_is_a_no_op(self):
        before = {u["id"] for u in m.Admin(self.env).users()}
        m.cmd_create(self.env, None)
        self.assertEqual(before, {u["id"] for u in m.Admin(self.env).users()})

    def test_zz_delete_preserves_unrelated_accounts_then_recreates(self):
        admin = m.Admin(self.env)
        # An unrelated account in the same domain, without the managed marker.
        decoy = admin.create("decoy-unmanaged@maestro.test", "Decoy12345!",
                             {"maestro_signup_kind": "teacher"}, {})
        http_body = {"app_metadata": {}}
        admin.update(decoy["id"], http_body)
        try:
            others_before = {u["id"] for u in admin.users()} - {
                e["id"] for e in m.load_registry()["accounts"].values()}
            m.cmd_delete(self.env, mock.Mock(yes=True))
            remaining = {u["id"] for u in admin.users()}
            self.assertTrue(others_before <= remaining, "an unrelated account was deleted")
            self.assertIn(decoy["id"], remaining)
            self.assertEqual(m.managed_users(self.env, m.load_registry()), {})
        finally:
            admin.delete(decoy["id"])
            m.cmd_seed(self.env, None)
        self.assertEqual(len(m.managed_users(self.env, m.load_registry())), len(m.ALL_KEYS))

    def test_zz_reset_restores_initial_state(self):
        m.cmd_reset(self.env, mock.Mock(yes=True, seed=False))
        t1 = self.session("teacher1")
        self.assertEqual(t1.select("payments", "select=id"), [])
        self.assertEqual(len(t1.select("students", "select=id")), 3)
        m.cmd_seed(self.env, None)


if __name__ == "__main__":
    unittest.main()
