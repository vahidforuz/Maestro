#!/usr/bin/env python3
"""Manage Maestro test accounts on the LOCAL Supabase stack only.

Commands: create, list, status, seed, reset, delete, fresh-email, mail.

Safety model (see docs/LOCAL_TESTING.md):
- Connection details come only from `npx --no-install supabase status`, which
  describes the local Docker stack. Environment variables are never used for
  URLs or keys, and nothing falls back to a hosted project.
- The API must be http://127.0.0.1:54321 (or localhost) and must not mention
  the linked cloud project; database work runs only inside the local
  `supabase_db_<project_id>` container.
- Accounts are created with the Auth Admin API, then linked through Maestro's
  own invitation RPCs while signed in as the teacher, student and parent.
- An account is "managed" only if it is in the git-ignored registry AND carries
  the app_metadata marker (settable only with the admin key) AND the email
  matches. Email domains are never used to decide what to delete.
- reset and delete ask for confirmation (or --yes).
"""

from __future__ import annotations

import argparse
import base64
import datetime as dt
import json
import os
import re
import secrets
import string
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
import uuid
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REGISTRY = ROOT / ".local" / "maestro-test-users.json"
MARKER_KEY = "maestro_test_account"
MARKER_OWNER = "scripts/manage_test_users.py"
LOCAL_HOSTS = {"127.0.0.1", "localhost"}
LOCAL_API_PORT = 54321
LOCAL_DB_PORT = 54322
SEED_NAMESPACE = uuid.UUID("6f1f3c0e-4f7a-4c39-9a51-6d2f0c7e5a11")

TEACHERS = {
    "teacher1": dict(email="teacher1@maestro.test", first="Clara", last="Moreau",
                     phone="555-0101"),
    "teacher2": dict(email="teacher2@maestro.test", first="David", last="Okafor",
                     phone="555-0102"),
}
STUDENTS = {
    "student1": dict(email="student1@maestro.test", teacher="teacher1", first="Lena",
                     last="Fischer", instrument="Piano", level="Beginner",
                     day="MONDAY", hour="16:00", price=40),
    "student2": dict(email="student2@maestro.test", teacher="teacher1", first="Max",
                     last="Fischer", instrument="Piano", level="Intermediate",
                     day="MONDAY", hour="17:30", price=40),
    "student3": dict(email="student3@maestro.test", teacher="teacher1", first="Yuki",
                     last="Tanaka", instrument="Violin", level="Beginner",
                     day="WEDNESDAY", hour="16:00", price=45),
    "student4": dict(email="student4@maestro.test", teacher="teacher2", first="Omar",
                     last="Haddad", instrument="Guitar", level="Advanced",
                     day="TUESDAY", hour="18:00", price=50),
}
PARENTS = {
    "parent1": dict(email="parent1@maestro.test", name="Anna Fischer",
                    relationship="Mother", children=["student1", "student2"]),
    "parent2": dict(email="parent2@maestro.test", name="Hiro Tanaka",
                    relationship="Father", children=["student3"]),
    "parent3": dict(email="parent3@maestro.test", name="Samira Haddad",
                    relationship="Mother", children=["student4"]),
}


def role_of(key: str) -> str:
    return "teacher" if key in TEACHERS else "student" if key in STUDENTS else "parent"


def email_of(key: str) -> str:
    return {**TEACHERS, **STUDENTS, **PARENTS}[key]["email"]


ALL_KEYS = [*TEACHERS, *STUDENTS, *PARENTS]


class SafetyError(SystemExit):
    """Raised when the target is not provably the local stack."""


class ApiError(RuntimeError):
    def __init__(self, status: int, message: str):
        super().__init__(f"HTTP {status}: {message}")
        self.status = status
        self.message = message


# --------------------------------------------------------------------------
# Environment and safeguards
# --------------------------------------------------------------------------

def known_remote_refs(status_values: dict[str, str]) -> set[str]:
    refs = set()
    linked = status_values.get("LINKED_PROJECT_REF", "").strip('"')
    if linked:
        refs.add(linked)
    ref_file = ROOT / "supabase" / ".temp" / "project-ref"
    if ref_file.is_file():
        refs.add(ref_file.read_text().strip())
    return {r for r in refs if r}


def check_local_api_url(url: str, remote_refs: set[str]) -> str:
    parsed = urllib.parse.urlparse(url)
    if any(ref and ref in url for ref in remote_refs):
        raise SafetyError(f"Refusing: API URL refers to a hosted project ({url}).")
    if (parsed.scheme != "http" or parsed.hostname not in LOCAL_HOSTS
            or parsed.port != LOCAL_API_PORT or parsed.path not in ("", "/")
            or parsed.username or parsed.query):
        raise SafetyError(
            f"Refusing: {url!r} is not the local Supabase API "
            f"(expected http://127.0.0.1:{LOCAL_API_PORT}).")
    if "supabase.co" in url or "supabase.in" in url:
        raise SafetyError("Refusing: hosted Supabase URL.")
    return f"http://{parsed.hostname}:{parsed.port}"


def check_local_db_url(url: str) -> None:
    parsed = urllib.parse.urlparse(url)
    if parsed.hostname not in LOCAL_HOSTS or parsed.port != LOCAL_DB_PORT:
        raise SafetyError("Refusing: database URL is not the local stack.")


def jwt_claims(token: str) -> dict:
    try:
        payload = token.split(".")[1]
        payload += "=" * (-len(payload) % 4)
        return json.loads(base64.urlsafe_b64decode(payload))
    except Exception:
        return {}


def check_admin_key(key: str, remote_refs: set[str]) -> None:
    if key.startswith("sb_secret_"):
        return
    claims = jwt_claims(key)
    if not claims or claims.get("role") != "service_role":
        raise SafetyError("Refusing: local admin key is missing or malformed.")
    if claims.get("ref") in remote_refs or (claims.get("iss") or "").startswith("https://"):
        raise SafetyError("Refusing: admin key belongs to a hosted project.")


def project_id() -> str:
    text = (ROOT / "supabase" / "config.toml").read_text()
    match = re.search(r'^project_id\s*=\s*"([^"]+)"', text, re.M)
    if not match:
        raise SafetyError("Cannot read project_id from supabase/config.toml.")
    return match.group(1)


@dataclass
class LocalEnv:
    api_url: str
    publishable_key: str
    admin_key: str
    mailpit_url: str
    db_container: str
    remote_refs: set[str] = field(default_factory=set)


def run_cli_status() -> dict[str, str]:
    env = {k: v for k, v in os.environ.items()
           if not k.startswith(("SUPABASE_", "PG"))}
    env.update(SUPABASE_TELEMETRY_DISABLED="1", SUPABASE_NO_UPDATE_NOTIFIER="1")
    try:
        result = subprocess.run(
            ["npx", "--no-install", "supabase", "status", "-o", "env"],
            cwd=ROOT, capture_output=True, text=True, env=env, timeout=120)
    except (OSError, subprocess.TimeoutExpired) as error:
        raise SafetyError(f"Cannot run the local Supabase CLI: {error}")
    if result.returncode:
        raise SafetyError(
            "Local Supabase is not running or Docker is unavailable. Start it with "
            "`npx --no-install supabase start` (Docker Desktop WSL integration "
            "must be on). Nothing was changed.")
    return {k: v.strip().strip('"') for k, v in (
        line.split("=", 1) for line in result.stdout.splitlines()
        if "=" in line and not line.startswith("#"))}


def docker_inspect_port(container: str) -> str | None:
    try:
        out = subprocess.run(
            ["docker", "inspect", "-f", "{{json .NetworkSettings.Ports}}", container],
            capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.TimeoutExpired):
        return None
    if out.returncode:
        return None
    try:
        bindings = json.loads(out.stdout).get("5432/tcp") or []
    except ValueError:
        return None
    ports = {b.get("HostPort") for b in bindings}
    return ports.pop() if len(ports) == 1 else None


def load_local_env(status_values: dict[str, str] | None = None) -> LocalEnv:
    values = status_values if status_values is not None else run_cli_status()
    refs = known_remote_refs(values)
    api = check_local_api_url(values.get("API_URL", ""), refs)
    check_local_db_url(values.get("DB_URL", ""))
    admin = values.get("SECRET_KEY") or values.get("SERVICE_ROLE_KEY") or ""
    check_admin_key(admin, refs)
    publishable = values.get("PUBLISHABLE_KEY") or values.get("ANON_KEY") or ""
    if not publishable:
        raise SafetyError("Local publishable key not found.")
    mailpit = values.get("MAILPIT_URL") or values.get("INBUCKET_URL") or ""
    if mailpit:
        mp = urllib.parse.urlparse(mailpit)
        if mp.hostname not in LOCAL_HOSTS:
            mailpit = ""
    return LocalEnv(api, publishable, admin, mailpit,
                    f"supabase_db_{project_id()}", refs)


def verify_db_container(env: LocalEnv) -> None:
    port = docker_inspect_port(env.db_container)
    if port != str(LOCAL_DB_PORT):
        raise SafetyError(
            f"Refusing: local database container {env.db_container} not found "
            f"on port {LOCAL_DB_PORT}.")


# --------------------------------------------------------------------------
# HTTP and SQL helpers
# --------------------------------------------------------------------------

def http(env: LocalEnv, method: str, path: str, *, key: str, token: str | None = None,
         body=None, headers: dict | None = None):
    url = env.api_url + path
    check_local_api_url(env.api_url, env.remote_refs)  # re-checked on every call
    data = None if body is None else json.dumps(body).encode()
    request = urllib.request.Request(url, data=data, method=method)
    request.add_header("apikey", key)
    request.add_header("Authorization", f"Bearer {token or key}")
    request.add_header("Content-Type", "application/json")
    for name, value in (headers or {}).items():
        request.add_header(name, value)
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            raw = response.read()
            return json.loads(raw) if raw else None
    except urllib.error.HTTPError as error:
        raw = error.read().decode(errors="replace")
        try:
            detail = json.loads(raw)
            message = (detail.get("msg") or detail.get("message")
                       or detail.get("error_description") or detail.get("error") or raw)
        except (ValueError, AttributeError):
            message = raw
        raise ApiError(error.code, str(message)[:300]) from None
    except urllib.error.URLError as error:
        raise ApiError(0, f"local Supabase unreachable: {error.reason}") from None


def sql(env: LocalEnv, query: str) -> str:
    """Runs SQL inside the local database container only."""
    verify_db_container(env)
    result = subprocess.run(
        ["docker", "exec", "-i", env.db_container, "psql", "-U", "postgres",
         "-d", "postgres", "-v", "ON_ERROR_STOP=1", "-At", "-q"],
        input=query, capture_output=True, text=True, timeout=120)
    if result.returncode:
        raise RuntimeError(f"Local SQL failed: {result.stderr.strip()[:500]}")
    return result.stdout.strip()


def sql_literal(value: str) -> str:
    return "'" + str(value).replace("'", "''") + "'"


class Admin:
    def __init__(self, env: LocalEnv):
        self.env = env

    def users(self) -> list[dict]:
        found, page = [], 1
        while True:
            data = http(self.env, "GET", f"/auth/v1/admin/users?page={page}&per_page=200",
                        key=self.env.admin_key)
            batch = data.get("users", []) if isinstance(data, dict) else data
            found.extend(batch)
            if len(batch) < 200:
                return found
            page += 1

    def by_email(self, email: str) -> dict | None:
        return next((u for u in self.users()
                     if (u.get("email") or "").lower() == email.lower()), None)

    def create(self, email: str, password: str, user_metadata: dict, marker: dict) -> dict:
        return http(self.env, "POST", "/auth/v1/admin/users", key=self.env.admin_key, body={
            "email": email, "password": password, "email_confirm": True,
            "user_metadata": user_metadata, "app_metadata": {MARKER_KEY: marker}})

    def update(self, user_id: str, body: dict) -> dict:
        return http(self.env, "PUT", f"/auth/v1/admin/users/{user_id}",
                    key=self.env.admin_key, body=body)

    def delete(self, user_id: str) -> None:
        http(self.env, "DELETE", f"/auth/v1/admin/users/{user_id}", key=self.env.admin_key)


class Session:
    """A signed-in user calling Maestro's RPCs under RLS, like the app."""

    def __init__(self, env: LocalEnv, email: str, password: str):
        self.env = env
        data = http(env, "POST", "/auth/v1/token?grant_type=password",
                    key=env.publishable_key, body={"email": email, "password": password})
        self.token = data["access_token"]
        self.user_id = data["user"]["id"]

    def rpc(self, name: str, params: dict | None = None):
        return http(self.env, "POST", f"/rest/v1/rpc/{name}", key=self.env.publishable_key,
                    token=self.token, body=params or {})

    def select(self, table: str, query: str):
        return http(self.env, "GET", f"/rest/v1/{table}?{query}",
                    key=self.env.publishable_key, token=self.token)

    def insert(self, table: str, row: dict):
        return http(self.env, "POST", f"/rest/v1/{table}", key=self.env.publishable_key,
                    token=self.token, body=row, headers={"Prefer": "return=representation"})


# --------------------------------------------------------------------------
# Registry and passwords
# --------------------------------------------------------------------------

def load_registry() -> dict:
    if REGISTRY.is_file():
        return json.loads(REGISTRY.read_text())
    return {"version": 1, "accounts": {}}


def save_registry(registry: dict) -> None:
    REGISTRY.parent.mkdir(mode=0o700, exist_ok=True)
    REGISTRY.write_text(json.dumps(registry, indent=2) + "\n")
    REGISTRY.chmod(0o600)


def generate_password() -> str:
    alphabet = string.ascii_letters + string.digits
    core = "".join(secrets.choice(alphabet) for _ in range(14))
    return f"Mt{core}7!"


def valid_password(value: str) -> bool:
    return (len(value) >= 8 and re.search(r"[a-z]", value) and re.search(r"[A-Z]", value)
            and re.search(r"\d", value)) is not None


def test_password(registry: dict) -> str:
    configured = os.environ.get("MAESTRO_TEST_PASSWORD")
    if configured:
        if not valid_password(configured):
            raise SystemExit("MAESTRO_TEST_PASSWORD needs 8+ characters with upper, "
                             "lower case letters and a digit.")
        registry["password"] = configured
    if not registry.get("password"):
        registry["password"] = generate_password()
    return registry["password"]


def marker_for(key: str) -> dict:
    return {"key": key, "managed_by": MARKER_OWNER, "environment": "local"}


def is_managed(user: dict | None, key: str, registry: dict) -> bool:
    """Managed = in the registry with this id AND marked AND same email."""
    if not user:
        return False
    entry = registry.get("accounts", {}).get(key)
    marker = (user.get("app_metadata") or {}).get(MARKER_KEY) or {}
    return (entry is not None and entry.get("id") == user.get("id")
            and marker.get("key") == key and marker.get("managed_by") == MARKER_OWNER
            and (user.get("email") or "").lower() == entry.get("email", "").lower()
            and entry.get("email", "").lower() == email_of(key))


# --------------------------------------------------------------------------
# create
# --------------------------------------------------------------------------

class Builder:
    def __init__(self, env: LocalEnv, registry: dict, verbose: bool = True):
        self.env, self.registry, self.verbose = env, registry, verbose
        self.admin = Admin(env)
        self.password = test_password(registry)
        self.sessions: dict[str, Session] = {}
        self._users = {(u.get("email") or "").lower(): u for u in self.admin.users()}

    def log(self, message: str) -> None:
        if self.verbose:
            print(message)

    def user(self, key: str) -> dict | None:
        return self._users.get(email_of(key))

    def ensure_account(self, key: str, user_metadata: dict) -> tuple[str, bool]:
        """Returns (user id, created). Never adopts an unmarked account."""
        existing = self.user(key)
        if existing:
            marker = (existing.get("app_metadata") or {}).get(MARKER_KEY) or {}
            if marker.get("key") != key or marker.get("managed_by") != MARKER_OWNER:
                raise SystemExit(
                    f"{email_of(key)} already exists but is not a managed test account. "
                    "It was left untouched; remove or rename it first.")
            self.record(key, existing["id"])
            return existing["id"], False
        created = self.admin.create(email_of(key), self.password, user_metadata,
                                    marker_for(key))
        self._users[email_of(key)] = created
        self.record(key, created["id"])
        self.log(f"  created auth user {email_of(key)}")
        return created["id"], True

    def record(self, key: str, user_id: str) -> None:
        self.registry.setdefault("accounts", {})[key] = {
            "id": user_id, "email": email_of(key), "role": role_of(key)}
        self.registry["api_url"] = self.env.api_url
        save_registry(self.registry)

    def session(self, key: str) -> Session:
        if key not in self.sessions:
            try:
                self.sessions[key] = Session(self.env, email_of(key), self.password)
            except ApiError as error:
                if error.status == 400:
                    # Partially created earlier with another password: restore it.
                    self.admin.update(self.registry["accounts"][key]["id"],
                                      {"password": self.password})
                    self.sessions[key] = Session(self.env, email_of(key), self.password)
                else:
                    raise
        return self.sessions[key]

    def teacher_row(self, key: str) -> dict:
        session = self.session(key)
        rows = session.select("teachers", f"select=id,app_id,currency,name&user_id=eq.{session.user_id}")
        if rows:
            return rows[0]
        spec = TEACHERS[key]
        params = {"p_first_name": spec["first"], "p_last_name": spec["last"],
                  "p_telephone": spec["phone"], "p_contact_email": spec["email"]}
        try:
            session.rpc("register_teacher_with_contact", params)
        except ApiError as error:
            # A partially created/reset managed account can keep a stale role
            # without a teacher row; return it to a fresh sign-up and retry.
            user = self.user(key)
            if error.status != 403 or not is_managed(user, key, self.registry):
                raise
            sql(self.env, "update public.profiles set role = 'user', updated_at = now() "
                f"where id = {sql_literal(user['id'])} and not exists "
                f"(select 1 from public.teachers where user_id = {sql_literal(user['id'])});")
            session.rpc("register_teacher_with_contact", params)
        self.log(f"  created teacher profile for {spec['email']}")
        return session.select("teachers", f"select=id,app_id,currency,name&user_id=eq.{session.user_id}")[0]

    def student_row(self, key: str) -> dict:
        spec = STUDENTS[key]
        teacher = self.session(spec["teacher"])
        query = ("select=id,app_id,name,email&email=eq."
                 + urllib.parse.quote(spec["email"]) + "&order=app_id")
        rows = teacher.select("students", query)
        if rows:
            return rows[0]
        teacher.rpc("maestro_create_student", {"p_data": {
            "firstName": spec["first"], "familyName": spec["last"], "email": spec["email"],
            "instrument": spec["instrument"], "level": spec["level"],
            "courseDay": spec["day"], "courseHour": spec["hour"],
            "coursePrice": spec["price"]}})
        self.log(f"  created student profile {spec['first']} {spec['last']}")
        return teacher.select("students", query)[0]

    def ensure_student(self, key: str) -> None:
        spec = STUDENTS[key]
        student = self.student_row(key)
        teacher = self.session(spec["teacher"])
        user = self.user(key)
        if user:
            link = teacher.select("student_portal_access",
                                  f"select=user_id,enabled&student_id=eq.{student['id']}")
            if link and link[0].get("user_id") == user["id"]:
                self.record(key, user["id"])
                return
        invitation = teacher.rpc("maestro_invite_student", {
            "p_student_app_id": student["app_id"], "p_email": spec["email"]})
        self.ensure_account(key, {
            "maestro_signup_kind": "student", "maestro_invitation_token": invitation["token"],
            "display_name": f"{spec['first']} {spec['last']}"})
        self.session(key).rpc("maestro_accept_student_invitation",
                              {"p_token": invitation["token"]})
        self.log(f"  linked {spec['email']} to its student profile")

    def ensure_parent(self, key: str) -> None:
        spec = PARENTS[key]
        for child in spec["children"]:
            student = self.student_row(child)
            teacher = self.session(STUDENTS[child]["teacher"])
            user = self.user(key)
            management = teacher.rpc("maestro_parent_management",
                                     {"p_student_app_id": student["app_id"]})
            linked = {p.get("userId") for p in management.get("parents", [])} if isinstance(
                management, dict) else set()
            if user and user["id"] in linked:
                self.record(key, user["id"])
                continue
            invitation = teacher.rpc("maestro_invite_parent", {
                "p_student_app_id": student["app_id"], "p_email": spec["email"],
                "p_name": spec["name"], "p_relationship": spec["relationship"]})
            self.ensure_account(key, {
                "maestro_signup_kind": "parent", "maestro_invitation_token": invitation["token"],
                "display_name": spec["name"]})
            self.session(key).rpc("maestro_accept_parent_invitation",
                                  {"p_token": invitation["token"]})
            self.log(f"  linked {spec['email']} to {STUDENTS[child]['first']}")

    def create_all(self) -> None:
        for key in TEACHERS:
            self.log(f"{key}: {email_of(key)}")
            self.ensure_account(key, {"maestro_signup_kind": "teacher",
                                      "display_name": f"{TEACHERS[key]['first']} {TEACHERS[key]['last']}"})
            self.teacher_row(key)
        for key in STUDENTS:
            self.log(f"{key}: {email_of(key)}")
            self.ensure_student(key)
        for key in PARENTS:
            self.log(f"{key}: {email_of(key)}")
            self.ensure_parent(key)


# --------------------------------------------------------------------------
# seed
# --------------------------------------------------------------------------

def seed_uuid(*parts: str) -> str:
    return str(uuid.uuid5(SEED_NAMESPACE, "/".join(parts)))


def last_weekday(day: str, weeks_ago: int) -> dt.date:
    target = ["MONDAY", "TUESDAY", "WEDNESDAY", "THURSDAY", "FRIDAY", "SATURDAY",
              "SUNDAY"].index(day)
    today = dt.date.today()
    delta = (today.weekday() - target) % 7 or 7
    return today - dt.timedelta(days=delta + 7 * weeks_ago)


def seed_all(builder: Builder) -> None:
    log = builder.log
    pieces = {"Piano": ["Clair de Lune", "Minuet in G"], "Violin": ["Gavotte", "Twinkle Variations"],
              "Guitar": ["Romanza", "Lagrima"]}
    for tkey in TEACHERS:
        teacher = builder.session(tkey)
        row = builder.teacher_row(tkey)
        log(f"{tkey}: settings, availability, booking")
        teacher.rpc("maestro_save_invoice_settings", {"p_settings": {
            "enabled": True, "currency": row["currency"], "frequency": "manual",
            "deliveryMode": "manual", "dueDays": 14, "numberPrefix": "TEST",
            "studioName": f"{TEACHERS[tkey]['first']}'s Studio (test)",
            "contactEmail": TEACHERS[tkey]["email"], "includeCompleted": True,
            "includeMissed": True, "includeCancelled": False,
            "paymentInstructions": "Fictional test data. Do not pay."}})
        teacher.rpc("maestro_set_teacher_booking_settings", {"p_settings": {
            "enabled": True, "allowBooking": True, "allowRescheduling": True,
            "allowCancellation": True, "bookingNoticeHours": 24,
            "reschedulingNoticeHours": 24, "cancellationNoticeHours": 24}})
        rules = teacher.select("teacher_availability_rules",
                               f"select=id&teacher_id=eq.{row['id']}")
        if not rules:
            for weekday in (1, 2, 3, 4):
                teacher.insert("teacher_availability_rules", {
                    "teacher_id": row["id"], "weekday": weekday, "start_minute": 15 * 60,
                    "end_minute": 20 * 60, "kind": "available",
                    "effective_from": dt.date.today().isoformat()})
        blocks = teacher.select("teacher_time_blocks",
                                f"select=id&teacher_id=eq.{row['id']}&title=eq.Recital%20prep%20(test)")
        if not blocks:
            start = dt.datetime.combine(dt.date.today() + dt.timedelta(days=10), dt.time(10))
            teacher.insert("teacher_time_blocks", {
                "teacher_id": row["id"], "title": "Recital prep (test)", "category": "personal",
                "start_at": start.isoformat(), "end_at": (start + dt.timedelta(hours=2)).isoformat(),
                "notes": "Fictional calendar event"})

    for skey, spec in STUDENTS.items():
        teacher = builder.session(spec["teacher"])
        student = builder.student_row(skey)
        app_id = student["app_id"]
        log(f"{skey}: lessons, attendance, homework, pieces, notes, payments")
        teacher.rpc("maestro_set_student_access", {"p_student_app_id": app_id, "p_settings": {
            "enabled": True, "viewCourses": True, "viewNotes": True, "viewPieces": True,
            "viewReviews": True, "viewBalance": True, "viewPayments": True,
            "requestChanges": True, "selfBooking": skey in ("student1", "student4")}})
        projects = teacher.select("projects", f"select=id,app_id,name&student_id=eq.{student['id']}&order=sort_order")
        project = projects[0]
        lessons = teacher.select("lessons", f"select=id,app_id,lesson_date,status&project_id=eq.{project['id']}&order=sort_order,app_id")
        while len(lessons) < 5:
            teacher.rpc("maestro_student_command", {
                "p_operation": "add_lesson", "p_student_app_id": app_id,
                "p_project_app_id": project["app_id"], "p_entity_app_id": None, "p_payload": {}})
            lessons = teacher.select("lessons", f"select=id,app_id,lesson_date,status&project_id=eq.{project['id']}&order=sort_order,app_id")
        # The first three become past lessons with attendance and homework.
        history = [("PRESENT", "Scales in C and G, hands separately"),
                   ("ABSENT", "Review last week's piece"),
                   ("PRESENT", "Learn bars 1-16 of the new piece")]
        for index, (status, homework) in enumerate(history):
            lesson = lessons[index]
            # Lessons that already have attendance were seeded (and may be
            # invoiced, which locks their charge), so they are left alone.
            if lesson["status"] in ("PRESENT", "ABSENT"):
                continue
            teacher.rpc("maestro_update_lesson_with_duration", {
                "p_student_app_id": app_id, "p_project_app_id": project["app_id"],
                "p_lesson_app_id": lesson["app_id"], "p_payload": {
                    "day": spec["day"], "hour": spec["hour"], "price": spec["price"],
                    "date": last_weekday(spec["day"], 2 - index).isoformat(),
                    "status": status, "assignment": homework,
                    "comment": "Good focus today." if status == "PRESENT" else "Missed lesson.",
                    "homeworkNextLesson": homework}})
        existing_pieces = teacher.select("pieces", f"select=app_id,title&student_id=eq.{student['id']}")
        titles = {p["title"] for p in existing_pieces}
        for title in pieces[spec["instrument"]]:
            if title not in titles:
                teacher.rpc("maestro_student_command", {
                    "p_operation": "add_piece", "p_student_app_id": app_id,
                    "p_project_app_id": project["app_id"], "p_entity_app_id": None,
                    "p_payload": {"title": title}})
        for piece in teacher.select("pieces", f"select=app_id,title&student_id=eq.{student['id']}"):
            teacher.rpc("maestro_set_piece_progress", {
                "p_piece_app_id": piece["app_id"], "p_status": "IN_PROGRESS",
                "p_instructions": f"Practise {piece['title']} slowly, 10 minutes a day.",
                "p_instructions_shared": True})
        first = lessons[0]
        notes = teacher.select("lesson_notes", f"select=app_id&lesson_id=eq.{first['id']}")
        if not notes:
            teacher.rpc("maestro_student_command", {
                "p_operation": "add_note", "p_student_app_id": app_id,
                "p_project_app_id": project["app_id"], "p_entity_app_id": first["app_id"],
                "p_payload": {"piece": pieces[spec["instrument"]][0],
                              "comment": "Watch the left-hand dynamics.", "reviewWeeks": 2}})
            for note in teacher.select("lesson_notes", f"select=app_id&lesson_id=eq.{first['id']}"):
                teacher.rpc("maestro_set_note_shared", {"p_note_app_id": note["app_id"],
                                                        "p_shared": True})
        # Payments: stable request keys make reruns no-ops. student2 and
        # student3 keep an outstanding balance.
        payments = {"student1": [2], "student2": [], "student3": [1], "student4": [3]}[skey]
        for number, lessons_paid in enumerate(payments):
            teacher.rpc("maestro_record_payment", {
                "p_student_app_id": app_id,
                "p_data": {"amount": lessons_paid * spec["price"], "method": "e-Transfer",
                           "paymentDate": last_weekday(spec["day"], 1).isoformat(),
                           "note": "Fictional test payment"},
                "p_request_key": seed_uuid("payment", skey, str(number))})
        # Invoice the past lessons once; already-claimed lessons are skipped by
        # the invoicing rules, so a rerun creates nothing.
        start = last_weekday(spec["day"], 3).isoformat()
        end = (dt.date.today() - dt.timedelta(days=1)).isoformat()
        try:
            invoice = teacher.rpc("maestro_create_invoice", {
                "p_student_app_id": app_id, "p_start": start, "p_end": end})
        except ApiError as error:
            invoice = None
            log(f"  invoice skipped: {error.message}")
        if invoice:
            teacher.rpc("maestro_finalize_invoice", {"p_invoice": invoice})
            log("  issued one test invoice")

    log("messages")
    for skey, spec in STUDENTS.items():
        teacher = builder.session(spec["teacher"])
        student = builder.student_row(skey)
        trow = builder.teacher_row(spec["teacher"])
        conversation = teacher.rpc("maestro_open_conversation", {
            "p_teacher_id": trow["id"], "p_student_id": student["id"]})
        teacher.rpc("maestro_send_message", {
            "p_conversation_id": conversation, "p_client_id": seed_uuid("msg", skey, "t1"),
            "p_kind": "text", "p_body": f"Hi {spec['first']}, remember your scales this week!",
            "p_reference_id": None})
        builder.session(skey).rpc("maestro_send_message", {
            "p_conversation_id": conversation, "p_client_id": seed_uuid("msg", skey, "s1"),
            "p_kind": "text", "p_body": "Thanks! I practised every day.", "p_reference_id": None})
    for pkey, spec in PARENTS.items():
        child = spec["children"][0]
        teacher = builder.session(STUDENTS[child]["teacher"])
        conversation = teacher.rpc("maestro_open_parent_conversation", {
            "p_student_app_id": builder.student_row(child)["app_id"],
            "p_parent_user_ids": [builder.registry["accounts"][pkey]["id"]], "p_group": False})
        teacher.rpc("maestro_send_message", {
            "p_conversation_id": conversation, "p_client_id": seed_uuid("msg", pkey, "t1"),
            "p_kind": "text", "p_body": "Hello! Lessons are going well this month.",
            "p_reference_id": None})


# --------------------------------------------------------------------------
# delete / reset
# --------------------------------------------------------------------------

def managed_users(env: LocalEnv, registry: dict) -> dict[str, dict]:
    users = {u["id"]: u for u in Admin(env).users()}
    managed = {}
    for key, entry in registry.get("accounts", {}).items():
        user = users.get(entry.get("id"))
        if key in ALL_KEYS and is_managed(user, key, registry):
            managed[key] = user
    return managed


def delete_test_data(env: LocalEnv, registry: dict, managed: dict[str, dict]) -> None:
    """Deletes data owned by managed test teachers, and the links of managed
    students and parents. Students shared with any non-test teacher are kept."""
    teacher_users = [managed[k]["id"] for k in TEACHERS if k in managed]
    other_users = [managed[k]["id"] for k in managed if k not in TEACHERS]
    if not teacher_users and not other_users:
        return
    tu = ",".join(sql_literal(u) for u in teacher_users) or "NULL"
    ou = ",".join(sql_literal(u) for u in other_users) or "NULL"
    script = f"""
begin;
create temp table t_teachers on commit drop as
  select id from public.teachers where user_id in ({tu});
create temp table t_students on commit drop as
  select ts.student_id as id from public.teacher_students ts
  where ts.teacher_id in (select id from t_teachers)
    and not exists (select 1 from public.teacher_students o where o.student_id = ts.student_id
                    and o.teacher_id not in (select id from t_teachers));
delete from public.invoice_payment_allocations where invoice_id in
  (select id from public.invoices where teacher_id in (select id from t_teachers));
delete from public.invoice_lesson_claims where invoice_id in
  (select id from public.invoices where teacher_id in (select id from t_teachers));
delete from public.invoice_items where invoice_id in
  (select id from public.invoices where teacher_id in (select id from t_teachers));
delete from public.invoice_notifications where invoice_id in
  (select id from public.invoices where teacher_id in (select id from t_teachers));
delete from public.invoice_delivery_logs where invoice_id in
  (select id from public.invoices where teacher_id in (select id from t_teachers));
delete from public.invoice_events where teacher_id in (select id from t_teachers);
delete from public.invoices where teacher_id in (select id from t_teachers);
delete from public.invoice_settings where teacher_id in (select id from t_teachers);
delete from public.message_attachments where message_id in (select m.id from public.messages m
  join public.conversations c on c.id = m.conversation_id where c.teacher_id in (select id from t_teachers));
delete from public.message_notification_outbox where message_id in (select m.id from public.messages m
  join public.conversations c on c.id = m.conversation_id where c.teacher_id in (select id from t_teachers));
delete from public.messages where conversation_id in
  (select id from public.conversations where teacher_id in (select id from t_teachers));
delete from public.conversation_reads where conversation_id in
  (select id from public.conversations where teacher_id in (select id from t_teachers));
delete from public.conversation_parents where conversation_id in
  (select id from public.conversations where teacher_id in (select id from t_teachers));
delete from public.conversations where teacher_id in (select id from t_teachers);
delete from public.lesson_booking_requests where teacher_id in (select id from t_teachers);
delete from public.practice_video_reviews where teacher_id in (select id from t_teachers);
delete from public.practice_video_charges where teacher_id in (select id from t_teachers);
delete from public.practice_video_submissions where student_id in (select id from t_students);
delete from public.practice_video_settings where teacher_id in (select id from t_teachers);
delete from public.payments where teacher_id in (select id from t_teachers);
delete from public.lesson_notes where teacher_id in (select id from t_teachers);
delete from public.teacher_piece_progress where teacher_id in (select id from t_teachers);
delete from public.lessons where teacher_id in (select id from t_teachers);
delete from public.pieces where student_id in (select id from t_students);
delete from public.projects where student_id in (select id from t_students);
delete from public.parent_access where teacher_id in (select id from t_teachers);
delete from public.parent_students where student_id in (select id from t_students);
delete from public.parent_invitations where teacher_id in (select id from t_teachers);
delete from public.student_invitations where teacher_id in (select id from t_teachers);
delete from public.student_portal_access where teacher_id in (select id from t_teachers);
delete from public.teacher_students where teacher_id in (select id from t_teachers);
delete from public.students where id in (select id from t_students);
delete from public.teachers where id in (select id from t_teachers);
-- Links held by managed student/parent accounts elsewhere are removed too.
delete from public.parent_access where parent_user_id in ({ou});
delete from public.parent_students where parent_user_id in ({ou});
update public.student_portal_access set user_id = null, enabled = false where user_id in ({ou});
delete from public.conversation_reads where user_id in ({ou});
-- Kept accounts (reset) return to the state of a fresh sign-up.
update public.profiles set role = 'user', updated_at = now() where id in ({tu}) or id in ({ou});
commit;
"""
    sql(env, script)


def confirm(action: str, assume_yes: bool) -> None:
    if assume_yes:
        return
    phrase = f"{action} test accounts"
    answer = input(f"Type '{phrase}' to {action} the managed LOCAL test accounts: ")
    if answer.strip() != phrase:
        raise SystemExit("Cancelled. Nothing was changed.")


# --------------------------------------------------------------------------
# Commands
# --------------------------------------------------------------------------

def cmd_create(env: LocalEnv, args) -> None:
    registry = load_registry()
    builder = Builder(env, registry)
    builder.create_all()
    print(f"\nDone. Accounts and passwords: python3 scripts/manage_test_users.py list --show-password")


def cmd_seed(env: LocalEnv, args) -> None:
    registry = load_registry()
    builder = Builder(env, registry)
    builder.create_all()
    seed_all(builder)
    print("\nSeed complete (fictional data; reruns add nothing twice).")


def cmd_list(env: LocalEnv, args) -> None:
    registry = load_registry()
    users = {u["id"]: u for u in Admin(env).users()}
    print(f"{'key':10} {'role':8} {'email':26} {'state':12} id")
    for key in ALL_KEYS:
        entry = registry.get("accounts", {}).get(key)
        user = users.get(entry["id"]) if entry else None
        state = ("managed" if is_managed(user, key, registry)
                 else "missing" if not user else "UNMANAGED")
        print(f"{key:10} {role_of(key):8} {email_of(key):26} {state:12} "
              f"{entry['id'] if entry else '-'}")
    print("\nRelationships: teacher1 -> student1, student2, student3; teacher2 -> student4;")
    print("parent1 -> student1, student2; parent2 -> student3; parent3 -> student4.")
    if args.show_password:
        print(f"\nPassword for all test accounts: {registry.get('password', '(not created yet)')}")
    else:
        print(f"\nPassword: run with --show-password (stored in {REGISTRY.relative_to(ROOT)}, mode 600).")


def cmd_status(env: LocalEnv, args) -> None:
    print(f"API          {env.api_url}  (local: OK)")
    verify_db_container(env)
    print(f"Database     {env.db_container} on 127.0.0.1:{LOCAL_DB_PORT}  (local: OK)")
    print(f"Mailpit      {env.mailpit_url or 'not reported'}")
    try:
        http(env, "GET", "/auth/v1/health", key=env.publishable_key)
        print("Auth         reachable")
    except ApiError as error:
        print(f"Auth         NOT reachable ({error.message})")
    registry = load_registry()
    # Probe as teacher1 with an empty body: the function rejects it as an
    # invalid request (400) before doing anything. The gateway answers 401
    # without a user token, so that would not show whether the function exists.
    try:
        token = Session(env, email_of("teacher1"), registry.get("password", "")).token
        http(env, "POST", "/functions/v1/send-invitation", key=env.publishable_key,
             token=token, body={})
        print("Functions    send-invitation reachable")
    except ApiError as error:
        if error.status == 400 and "invitation" in error.message.lower():
            print("Functions    send-invitation reachable")
        elif error.status in (400, 401) and not registry.get("password"):
            print("Functions    send-invitation not checked (run `create` first)")
        else:
            print(f"Functions    send-invitation unavailable (HTTP {error.status}: "
                  f"{error.message[:60]}). Restart the stack (supabase stop && supabase "
                  "start); invitations fall back to manual links meanwhile")
    managed = managed_users(env, registry)
    print(f"Accounts     {len(managed)}/{len(ALL_KEYS)} managed test accounts present")
    problems = [k for k in ALL_KEYS if k not in managed]
    if problems:
        print(f"             missing or unmanaged: {', '.join(problems)} "
              "(run `create`)")
    if managed and len(managed) == len(ALL_KEYS):
        try:
            builder = Builder(env, registry, verbose=False)
            for key in STUDENTS:
                student = builder.student_row(key)
                link = builder.session(STUDENTS[key]["teacher"]).select(
                    "student_portal_access", f"select=user_id&student_id=eq.{student['id']}")
                ok = bool(link) and link[0].get("user_id") == registry["accounts"][key]["id"]
                print(f"Link         {STUDENTS[key]['teacher']} -> {key}: {'OK' if ok else 'MISSING'}")
            for key, spec in PARENTS.items():
                for child in spec["children"]:
                    management = builder.session(STUDENTS[child]["teacher"]).rpc(
                        "maestro_parent_management",
                        {"p_student_app_id": builder.student_row(child)["app_id"]})
                    ids = {p.get("userId") for p in management.get("parents", [])}
                    ok = registry["accounts"][key]["id"] in ids
                    print(f"Link         {key} -> {child}: {'OK' if ok else 'MISSING'}")
        except (ApiError, KeyError) as error:
            print(f"Links        could not verify: {error}")


def cmd_delete(env: LocalEnv, args) -> None:
    registry = load_registry()
    managed = managed_users(env, registry)
    if not managed:
        print("No managed test accounts found. Nothing to delete.")
        return
    print("Managed LOCAL test accounts to delete:")
    for key, user in managed.items():
        print(f"  {key:10} {user['email']}")
    confirm("delete", args.yes)
    delete_test_data(env, registry, managed)
    admin = Admin(env)
    for key, user in managed.items():
        admin.delete(user["id"])
        registry["accounts"].pop(key, None)
    save_registry(registry)
    print(f"Deleted {len(managed)} accounts and their test data. Other accounts were not touched.")


def cmd_reset(env: LocalEnv, args) -> None:
    registry = load_registry()
    managed = managed_users(env, registry)
    print("Resetting managed LOCAL test accounts to their initial state "
          "(test data removed, relationships re-created, passwords restored).")
    confirm("reset", args.yes)
    delete_test_data(env, registry, managed)
    builder = Builder(env, registry)
    for key, user in managed.items():
        builder.admin.update(user["id"], {"password": builder.password, "email_confirm": True})
    builder.create_all()
    if args.seed:
        seed_all(builder)
    print("Reset complete.")


def cmd_fresh_email(env: LocalEnv, args) -> None:
    """Prints an unused address for end-to-end sign-up/invitation tests.
    Local Auth emails to any address are captured by Mailpit."""
    existing = {(u.get("email") or "").lower() for u in Admin(env).users()}
    stamp = dt.datetime.now().strftime("%Y%m%d%H%M%S")
    for n in range(1000):
        email = f"{args.prefix}-{stamp}{'' if n == 0 else f'-{n}'}@maestro.test"
        if email not in existing:
            print(email)
            print(f"Emails for it appear in Mailpit: {env.mailpit_url or 'http://127.0.0.1:54324'}")
            return


def cmd_mail(env: LocalEnv, args) -> None:
    if not env.mailpit_url:
        raise SystemExit("Mailpit URL not reported by the local stack.")
    query = urllib.parse.quote(f"to:{args.to}") if args.to else ""
    url = (f"{env.mailpit_url}/api/v1/search?query={query}&limit={args.limit}" if query
           else f"{env.mailpit_url}/api/v1/messages?limit={args.limit}")
    with urllib.request.urlopen(url, timeout=15) as response:
        data = json.loads(response.read())
    for message in data.get("messages", []):
        to = ", ".join(t.get("Address", "") for t in message.get("To", []))
        print(f"{message.get('Created', '')[:19]}  {to:32} {message.get('Subject', '')}")
    print(f"Open {env.mailpit_url} to read them and click links.")


def main(argv: list[str] | None = None) -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("create", help="create the managed test accounts and relationships")
    p_list = sub.add_parser("list", help="show test accounts and roles")
    p_list.add_argument("--show-password", action="store_true")
    sub.add_parser("status", help="check the local stack and test accounts")
    sub.add_parser("seed", help="create accounts if needed and add fictional data")
    p_reset = sub.add_parser("reset", help="restore test accounts to their initial state")
    p_reset.add_argument("--yes", action="store_true", help="skip the typed confirmation")
    p_reset.add_argument("--seed", action="store_true", help="re-seed after resetting")
    p_delete = sub.add_parser("delete", help="delete managed test accounts and their data")
    p_delete.add_argument("--yes", action="store_true", help="skip the typed confirmation")
    p_fresh = sub.add_parser("fresh-email", help="print an unused address for sign-up tests")
    p_fresh.add_argument("--prefix", default="signup")
    p_mail = sub.add_parser("mail", help="list recent local emails captured by Mailpit")
    p_mail.add_argument("--to")
    p_mail.add_argument("--limit", type=int, default=10)
    args = parser.parse_args(argv)
    env = load_local_env()
    commands = {"create": cmd_create, "list": cmd_list, "status": cmd_status,
                "seed": cmd_seed, "reset": cmd_reset, "delete": cmd_delete,
                "fresh-email": cmd_fresh_email, "mail": cmd_mail}
    try:
        commands[args.command](env, args)
    except ApiError as error:
        raise SystemExit(f"Local Supabase request failed: {error}") from None


if __name__ == "__main__":
    main()
