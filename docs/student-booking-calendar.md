# Student booking calendar

Students with **Student Self-Booking** enabled choose a new lesson time on an
anonymized view of their teacher's schedule instead of a date picker.

## Student workflow

1. *My Lessons → Book a Lesson* opens the booking calendar (Week view by
   default; Day and Month are available; Today returns to the current date).
2. Colors, each with a text label and screen-reader label:

   | Color | Meaning |
   | --- | --- |
   | Green | Available for booking |
   | Light red | Busy (any lesson, request or block of the teacher) |
   | Gray | Unavailable: outside working hours, inside the booking notice period, or too short for a full lesson |
   | Orange | The student's own pending request |
   | Blue | The student's own confirmed lesson |

3. Tapping a green time opens *Request a Lesson*: teacher, date, start, end,
   duration (the teacher's configured lesson duration), instrument, timezone
   and an optional message. *Send Booking Request* creates the request and
   posts it in the student–teacher conversation. The status is Pending; no
   lesson exists until the teacher approves it.
4. Times are the teacher's wall-clock time, and the timezone is shown.

Rescheduling and cancellation requests keep their existing flow.

## Teacher workflow

The request appears in *Booking Requests* and as a booking message in the
conversation with the student. Both offer **Approve** and **Reject** (with an
optional reason). Approval revalidates the time and creates the lesson
through the existing approval function; if the time is no longer free the
request becomes *Time no longer available* and no lesson is created. Each
decision is posted in the conversation, and the request status shown on the
booking message, in Booking Requests and in the student's calendar and history
is always read from the same request row.

## Backend (migration `20261209100000_student_booking_calendar.sql`)

| Object | Purpose |
| --- | --- |
| `maestro_student_booking_calendar(teacher, student, start, days)` | Anonymized schedule: `{date, start, end, state}` ranges plus bookable slots, at most 42 days, for an authorized self-booking student only |
| `maestro_request_lesson_booking(teacher, student, day, minute, message, client_key)` | Calls the existing `maestro_submit_booking_request` (all rules), then posts the booking message. The client key makes retries return the same request |
| `maestro_resolve_booking_request(request, approve, reason)` | Calls the existing `maestro_decide_booking_request`, records the reason, posts the decision; repeated decisions change nothing |
| `lesson_booking_requests.client_key / message_id / decision_reason` | Idempotency, link to the conversation message, rejection reason |
| `messages.kind = 'booking'` | Booking messages reference their request. `maestro_send_message` still refuses this kind, so clients cannot forge them |

Unchanged rules: permissions (`maestro_booking_student`), notice hours, the
180-day horizon, working hours, exceptions, time blocks, standing weekly
lessons and lesson overlap guards. A pending request still reserves its time:
other students see it as Busy, and teachers cannot schedule over it.
Concurrent submissions and decisions are serialized by the per-teacher
transaction lock; overlapping lessons are rejected by the lesson guards.

Privacy: the calendar response contains only time ranges and the five states.
It never contains other students' names, ids, emails, lesson titles, notes,
prices, request messages or time-block titles. Students still have no table
access to the teacher's calendar.

## Testing

```bash
npx --no-install supabase migration up            # local, keeps data
npx --no-install supabase test db                 # includes student_booking_calendar.sql
cd maestro-mobile && flutter test test/student_booking_calendar_test.dart
python3 scripts/manage_test_users.py seed         # student1 and student4 can self-book
python3 scripts/run_maestro.py local
```

Manual check: sign in as `student1@maestro.test` → *My Lessons → Book a
Lesson* → pick a green time → send. Sign in as `teacher1@maestro.test` →
*Messages* (or *Booking Requests*) → Approve/Reject. The student's calendar
shows the lesson in blue, or the time freed after a rejection.

## Deployment

```bash
npx --no-install supabase db push --remote --dry-run   # previews this one migration
npx --no-install supabase db push --remote             # after approval
```

No Edge Function changes are needed for this feature.
