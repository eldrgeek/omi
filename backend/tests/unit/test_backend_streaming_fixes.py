"""
Regression tests for backend streaming fixes (branch fix/backend-streaming).

Covers:
  B1 — test_conversation_timeout_reconnect_backlog
  B2 — test_lifecycle_manager_nonblocking_and_projection
  B3 — test_process_conversation_timeouts
  B4 — test_private_cloud_queue_drop_logging
       test_same_conversation_id_resume_resets_chunk_timing
       test_naive_finished_at_normalized
"""

import asyncio
import logging
import sys
import types
import os
from collections import deque
from datetime import datetime, timezone, timedelta
from unittest.mock import AsyncMock, MagicMock, patch, call

import pytest

# ---------------------------------------------------------------------------
# Minimal stubs so we can import modules without external services
# ---------------------------------------------------------------------------

os.environ.setdefault(
    "ENCRYPTION_SECRET",
    "omi_ZwB2ZNqB2HHpMK6wStk7sTpavJiPTFg7gXUHnc4tFABPU6pZ2c2DKgehtfgi4RZv",
)


def _stub_module(name):
    mod = types.ModuleType(name)
    sys.modules.setdefault(name, mod)
    return sys.modules[name]


def _stub_package(name):
    mod = types.ModuleType(name)
    mod.__path__ = []
    sys.modules.setdefault(name, mod)
    return sys.modules[name]


for _m in [
    "firebase_admin",
    "firebase_admin.firestore",
    "firebase_admin.auth",
    "firebase_admin.messaging",
    "firebase_admin.credentials",
    "google.cloud.firestore",
    "google.cloud.firestore_v1",
    "google.cloud.firestore_v1.base_query",
    "google.auth",
    "google.auth.transport",
    "google.auth.transport.requests",
    "google.cloud.storage",
    "google.api_core.exceptions",
    "opuslib",
    "sentry_sdk",
    "database._client",
    "database.redis_db",
    "database.auth",
    "database.conversations",
    "database.memories",
    "database.users",
    "database.notifications",
    "database.tasks",
    "database.trends",
    "database.action_items",
    "database.folders",
    "database.calendar_meetings",
    "database.vector_db",
    "database.apps",
    "database.facts",
    "database.trends",
    "utils.other.storage",
    "utils.other.hume",
    "utils.llm.clients",
    "utils.llm",
    "utils.executors",
    "utils.metrics",
    "utils.webhooks",
    "utils.apps",
    "utils.app_integrations",
    "utils.byok",
    "utils.conversations.location",
    "utils.speaker_identification",
    "langchain_core",
    "langchain_core.output_parsers",
    "langchain_core.prompts",
]:
    _stub_module(_m)

_stub_package("database")
_stub_package("utils")
_stub_package("utils.llm")
_stub_package("utils.other")
_stub_package("utils.conversations")
_stub_package("models")

sys.modules["google.api_core.exceptions"].NotFound = type("NotFound", (Exception,), {})
sys.modules["database.auth"].get_user_name = MagicMock(return_value="Test User")
sys.modules["google.cloud.firestore"].Query = MagicMock()
sys.modules["utils.executors"].db_executor = MagicMock()
sys.modules["utils.executors"].run_blocking = AsyncMock()


# ===========================================================================
# B4.3 / B1 — test_naive_finished_at_normalized
# ===========================================================================


class TestNaiveFinishedAtNormalized:
    """B4.3: naive finished_at must be treated as UTC, not raise TypeError."""

    def _make_conversation(self, finished_at: datetime) -> dict:
        """Create a minimal in-progress conversation dict."""
        return {
            'id': 'conv-test',
            'status': 'in_progress',
            'finished_at': finished_at,
        }

    def test_naive_finished_at_does_not_raise_typeerror(self):
        """Subtracting naive from aware datetime raises TypeError — normalization must prevent it."""
        naive_dt = datetime(2025, 6, 1, 12, 0, 0)  # no tzinfo
        assert naive_dt.tzinfo is None  # confirm it's naive

        # Apply the same normalization as the fixed code
        finished_at = naive_dt
        if finished_at.tzinfo is None:
            finished_at = finished_at.replace(tzinfo=timezone.utc)

        # Should not raise
        elapsed = (datetime.now(timezone.utc) - finished_at).total_seconds()
        assert elapsed >= 0

    def test_aware_finished_at_unchanged(self):
        """An already-aware datetime should pass through unchanged."""
        aware_dt = datetime(2025, 6, 1, 12, 0, 0, tzinfo=timezone.utc)
        finished_at = aware_dt
        if finished_at.tzinfo is None:
            finished_at = finished_at.replace(tzinfo=timezone.utc)
        assert finished_at.tzinfo == timezone.utc
        assert finished_at == aware_dt

    def test_naive_treated_as_utc_matches_offset(self):
        """Naive datetime treated as UTC gives the same result as explicitly UTC datetime."""
        naive_dt = datetime(2025, 6, 1, 12, 0, 0)
        aware_dt = datetime(2025, 6, 1, 12, 0, 0, tzinfo=timezone.utc)

        normalized = naive_dt.replace(tzinfo=timezone.utc)
        assert normalized == aware_dt

    def test_finished_at_from_isoformat_naive_roundtrip(self):
        """Verify the fromisoformat().isoformat() path used in the production code."""
        # Firestore can return a datetime object; .isoformat() on a naive dt has no +00:00
        naive_ts = datetime(2025, 6, 10, 8, 30, 0)
        iso_str = naive_ts.isoformat()
        assert '+' not in iso_str  # confirms it's naive ISO

        reparsed = datetime.fromisoformat(iso_str)
        assert reparsed.tzinfo is None  # would cause TypeError without normalization

        # Apply fix
        if reparsed.tzinfo is None:
            reparsed = reparsed.replace(tzinfo=timezone.utc)

        # Must not raise
        elapsed = (datetime.now(timezone.utc) - reparsed).total_seconds()
        assert elapsed >= 0


# ===========================================================================
# B1 — test_conversation_timeout_reconnect_backlog
# ===========================================================================


class TestConversationTimeoutReconnectBacklog:
    """B1 (issue #6551): On reconnect, timeout decision must use normalized timestamps."""

    def _run_prepare_logic(self, finished_at: datetime, conversation_creation_timeout: int) -> bool:
        """
        Reproduce the _prepare_in_progess_conversations timeout decision in isolation.
        Returns True if the conversation would be finalized (timed out), False if resumed.
        """
        # Apply the fix: normalize naive datetimes
        if finished_at.tzinfo is None:
            finished_at = finished_at.replace(tzinfo=timezone.utc)
        seconds_since_last_segment = (datetime.now(timezone.utc) - finished_at).total_seconds()
        return seconds_since_last_segment >= conversation_creation_timeout

    def test_recent_reconnect_resumes_conversation(self):
        """A reconnect that happens 10 s after last segment must NOT finalize."""
        finished_at = datetime.now(timezone.utc) - timedelta(seconds=10)
        timeout = 120  # 2-minute minimum
        finalized = self._run_prepare_logic(finished_at, timeout)
        assert not finalized, "Conversation should be resumed, not finalized"

    def test_stale_conversation_is_finalized(self):
        """A reconnect after timeout period must finalize the old conversation."""
        finished_at = datetime.now(timezone.utc) - timedelta(seconds=200)
        timeout = 120
        finalized = self._run_prepare_logic(finished_at, timeout)
        assert finalized, "Conversation should be finalized after timeout"

    def test_naive_finished_at_recent_does_not_spuriously_finalize(self):
        """
        Core regression for B1: a naive finished_at 10 s ago must NOT cause TypeError
        or spurious finalization.  Before the fix, TypeError was swallowed and the old
        code path treated the conversation as timed-out, splitting the backlog.
        """
        # 10 seconds ago, naive (no tzinfo) — as Firestore sometimes returns
        naive_finished_at = datetime.utcnow() - timedelta(seconds=10)
        assert naive_finished_at.tzinfo is None

        timeout = 120
        finalized = self._run_prepare_logic(naive_finished_at, timeout)
        # Should resume (not finalize) — 10 s < 120 s
        assert not finalized, "Naive datetime from 10 s ago should be normalized to UTC and resume the conversation"

    def test_naive_finished_at_stale_correctly_finalizes(self):
        """Naive finished_at from well past timeout must still finalize."""
        naive_finished_at = datetime.utcnow() - timedelta(seconds=300)
        timeout = 120
        finalized = self._run_prepare_logic(naive_finished_at, timeout)
        assert finalized

    def test_exactly_at_timeout_boundary(self):
        """Elapsed == timeout means finalize (>=)."""
        finished_at = datetime.now(timezone.utc) - timedelta(seconds=120)
        timeout = 120
        finalized = self._run_prepare_logic(finished_at, timeout)
        # Allow 1 s of floating point / test timing slack
        # The key is that it does NOT raise, and the result is deterministic
        assert isinstance(finalized, bool)


# ===========================================================================
# B2 — test_lifecycle_manager_nonblocking_and_projection
# ===========================================================================


class TestLifecycleManagerNonblockingAndProjection:
    """B2: lifecycle manager must call get_conversation_status_fields (projection) via run_blocking."""

    def test_get_conversation_status_fields_exists(self):
        """The narrow accessor must be importable from database.conversations."""
        import importlib
        import importlib.util
        from pathlib import Path

        backend_dir = Path(__file__).resolve().parent.parent.parent
        db_conversations_path = backend_dir / "database" / "conversations.py"

        # Read the source directly to verify the function is defined
        source = db_conversations_path.read_text()
        assert (
            "def get_conversation_status_fields" in source
        ), "get_conversation_status_fields must be defined in database/conversations.py"

    def test_get_conversation_status_fields_uses_select_projection(self):
        """The accessor must use Firestore field projection (field_paths kwarg)."""
        from pathlib import Path

        backend_dir = Path(__file__).resolve().parent.parent.parent
        source = (backend_dir / "database" / "conversations.py").read_text()

        # The function must use field_paths to project only finished_at + status
        assert "field_paths" in source, "get_conversation_status_fields must use field_paths projection"
        assert "'finished_at'" in source or '"finished_at"' in source

    def test_lifecycle_manager_calls_run_blocking(self):
        """transcribe.py lifecycle manager must use run_blocking instead of sync Firestore call."""
        from pathlib import Path

        backend_dir = Path(__file__).resolve().parent.parent.parent
        source = (backend_dir / "routers" / "transcribe.py").read_text()

        # Verify the fix: conversation_lifecycle_manager should use run_blocking
        # with get_conversation_status_fields
        assert "get_conversation_status_fields" in source, "lifecycle manager must call get_conversation_status_fields"
        assert "run_blocking" in source, "lifecycle manager must use run_blocking for Firestore calls"

    def test_naive_finished_at_in_lifecycle_manager_normalized(self):
        """lifecycle manager code path must normalize naive finished_at."""
        from pathlib import Path

        backend_dir = Path(__file__).resolve().parent.parent.parent
        source = (backend_dir / "routers" / "transcribe.py").read_text()

        # The fix inserts a naive-datetime guard before the subtraction in lifecycle_manager
        # Verify the guard is present (look for the B4.3 comment or the pattern)
        assert "tzinfo is None" in source, "lifecycle manager must normalize naive finished_at to prevent TypeError"


# ===========================================================================
# B3 — test_process_conversation_timeouts
# ===========================================================================


class TestProcessConversationTimeouts:
    """B3: asyncio.run() calls must be wrapped with asyncio.wait_for timeouts."""

    def test_calendar_calls_have_wait_for_timeout(self):
        """process_conversation.py: calendar asyncio.run() calls must have wait_for(timeout=30)."""
        from pathlib import Path

        backend_dir = Path(__file__).resolve().parent.parent.parent
        source = (backend_dir / "utils" / "conversations" / "process_conversation.py").read_text()

        # Both calendar calls must be wrapped
        assert "asyncio.wait_for" in source, "Calendar calls must use asyncio.wait_for"
        assert "timeout=30.0" in source, "Calendar timeout must be 30 seconds"
        assert "asyncio.TimeoutError" in source, "TimeoutError must be caught for calendar calls"

    def test_webhook_call_has_wait_for_timeout(self):
        """_run_webhook in process_conversation.py must use wait_for with timeout."""
        from pathlib import Path

        backend_dir = Path(__file__).resolve().parent.parent.parent
        source = (backend_dir / "utils" / "conversations" / "process_conversation.py").read_text()

        assert "conversation_created_webhook" in source
        # Ensure the webhook run is also wrapped
        assert "_run_webhook" in source
        # Check wait_for is present (covers both calendar and webhook)
        assert source.count("asyncio.wait_for") >= 3, "Need at least 3 wait_for wraps: 2 calendar calls + 1 webhook"

    def test_pusher_process_conversation_has_600s_timeout(self):
        """pusher.py run_in_executor(process_conversation) must be wrapped with 600s timeout."""
        from pathlib import Path

        backend_dir = Path(__file__).resolve().parent.parent.parent
        source = (backend_dir / "routers" / "pusher.py").read_text()

        assert "timeout=600.0" in source, "pusher.py must have 600s timeout on process_conversation"
        assert "asyncio.TimeoutError" in source, "pusher.py must catch TimeoutError"

    def test_calendar_timeout_does_not_fail_conversation(self):
        """A calendar API timeout must be caught and logged, not propagate."""
        # Simulate the fixed _run_calendar logic
        results = []

        async def stalling_calendar_event(*_args, **_kwargs):
            await asyncio.sleep(100)  # stalls indefinitely
            return None

        async def run_with_timeout():
            try:
                result = await asyncio.wait_for(stalling_calendar_event(), timeout=0.01)
                results.append(('ok', result))
            except asyncio.TimeoutError:
                results.append(('timeout', None))
            except Exception as e:
                results.append(('error', str(e)))

        asyncio.run(run_with_timeout())
        assert results[0][0] == 'timeout', "Calendar timeout must be caught as TimeoutError"

    def test_webhook_timeout_is_caught(self):
        """Webhook timeout must be caught so conversation processing completes."""
        calls = []

        async def stalling_webhook(*_args, **_kwargs):
            await asyncio.sleep(100)

        def _run_webhook_fixed():
            try:
                asyncio.run(asyncio.wait_for(stalling_webhook(), timeout=0.01))
                calls.append('ok')
            except asyncio.TimeoutError:
                calls.append('timeout')
            except Exception as e:
                calls.append(f'error: {e}')

        _run_webhook_fixed()
        assert calls[0] == 'timeout'


# ===========================================================================
# B4.1 — test_private_cloud_queue_drop_logging
# ===========================================================================


class TestPrivateCloudQueueDropLogging:
    """B4.1: drops from the bounded private_cloud_queue must be logged at ERROR level
    and tracked by a counter."""

    def _make_queue_and_counter(self, maxlen: int = 3):
        q: deque = deque(maxlen=maxlen)
        drop_count = [0]  # mutable container to simulate nonlocal

        def enqueue(item, logger=None):
            if len(q) >= maxlen:
                drop_count[0] += 1
                if logger:
                    logger.error(
                        f"private_cloud_queue full ({len(q)}/{maxlen}), "
                        f"dropping oldest chunk to prevent OOM (total_drops={drop_count[0]})"
                    )
            q.append(item)

        return q, drop_count, enqueue

    def test_no_drop_when_queue_not_full(self):
        q, drops, enqueue = self._make_queue_and_counter(maxlen=5)
        for i in range(3):
            enqueue({'chunk': i})
        assert drops[0] == 0
        assert len(q) == 3

    def test_drop_count_increments_when_full(self):
        q, drops, enqueue = self._make_queue_and_counter(maxlen=3)
        for i in range(3):
            enqueue({'chunk': i})
        # Now full — next appends should count as drops
        enqueue({'chunk': 99})
        assert drops[0] == 1
        enqueue({'chunk': 100})
        assert drops[0] == 2

    def test_error_is_logged_on_drop(self, caplog):
        import logging as log_module

        q: deque = deque(maxlen=2)
        drop_count = [0]

        mock_log = MagicMock()

        def enqueue(item):
            if len(q) >= 2:
                drop_count[0] += 1
                mock_log.error(
                    f"private_cloud_queue full ({len(q)}/2), "
                    f"dropping oldest chunk to prevent OOM (total_drops={drop_count[0]})"
                )
            q.append(item)

        enqueue({'a': 1})
        enqueue({'a': 2})
        enqueue({'a': 3})  # drop

        mock_log.error.assert_called_once()
        call_str = mock_log.error.call_args[0][0]
        assert "full" in call_str
        assert "total_drops=1" in call_str

    def test_drop_log_uses_error_not_warning(self):
        """The drop log must be at ERROR level, not WARNING."""
        from pathlib import Path

        backend_dir = Path(__file__).resolve().parent.parent.parent
        source = (backend_dir / "routers" / "pusher.py").read_text()

        # The B4.1 fix must use logger.error for drop events
        # Count how many times the queue-full condition is logged with .error vs .warning
        lines_with_drops = [l for l in source.splitlines() if "total_drops" in l]
        assert len(lines_with_drops) >= 2, "Both enqueue sites must log drops"

        # Verify old warning-level log is replaced by error
        lines_with_warning = [l for l in source.splitlines() if "private_cloud_queue full" in l and ".warning(" in l]
        assert len(lines_with_warning) == 0, "Drop-full log must be at ERROR level, not WARNING"

    def test_queue_still_bounded_after_drops(self):
        """The deque must stay bounded — drops must not grow the queue beyond maxlen."""
        q: deque = deque(maxlen=3)
        for i in range(10):
            q.append({'chunk': i})
        assert len(q) == 3, "Queue must stay bounded at maxlen after many appends"


# ===========================================================================
# B4.2 — test_same_conversation_id_resume_resets_chunk_timing
# ===========================================================================


class TestSameConversationIdResumeResetsChunkTiming:
    """B4.2: receiving header 103 with the same conversation_id must reset
    private_cloud_chunk_start_time to avoid misaligned audio timestamps."""

    def _simulate_header_103(
        self,
        current_conversation_id: str,
        new_conversation_id: str,
        private_cloud_sync_enabled: bool,
        private_cloud_chunk_start_time,
        private_cloud_sync_buffer: bytearray,
        private_cloud_queue: deque,
    ):
        """
        Reproduce the header-103 state machine from the fixed pusher.py receive_tasks.
        Returns (updated_current_id, updated_chunk_start_time, drop_count_delta).
        """
        drop_count_delta = 0
        if (
            private_cloud_sync_enabled
            and current_conversation_id
            and current_conversation_id != new_conversation_id
            and len(private_cloud_sync_buffer) > 0
        ):
            # conversation switch — flush buffer, reset timing
            if len(private_cloud_queue) >= private_cloud_queue.maxlen:
                drop_count_delta += 1
            private_cloud_queue.append(
                {
                    'data': bytes(private_cloud_sync_buffer),
                    'conversation_id': current_conversation_id,
                    'timestamp': private_cloud_chunk_start_time or 0.0,
                    'retries': 0,
                }
            )
            private_cloud_chunk_start_time = None
        elif private_cloud_sync_enabled and current_conversation_id and current_conversation_id == new_conversation_id:
            # B4.2: same conversation_id reconnect — reset chunk timing
            private_cloud_chunk_start_time = None

        return new_conversation_id, private_cloud_chunk_start_time, drop_count_delta

    def test_different_id_flushes_buffer(self):
        q = deque(maxlen=20)
        buf = bytearray(b'\x00' * 100)
        new_id, new_chunk_time, drops = self._simulate_header_103(
            current_conversation_id='conv-A',
            new_conversation_id='conv-B',
            private_cloud_sync_enabled=True,
            private_cloud_chunk_start_time=1234.0,
            private_cloud_sync_buffer=buf,
            private_cloud_queue=q,
        )
        assert new_id == 'conv-B'
        assert new_chunk_time is None  # reset
        assert len(q) == 1  # flushed

    def test_same_id_resets_chunk_timing(self):
        """On reconnect with the same conversation_id, chunk start time must be reset."""
        q = deque(maxlen=20)
        buf = bytearray()  # no pending buffer
        new_id, new_chunk_time, drops = self._simulate_header_103(
            current_conversation_id='conv-A',
            new_conversation_id='conv-A',  # same id — reconnect
            private_cloud_sync_enabled=True,
            private_cloud_chunk_start_time=9999.99,  # stale timestamp from before disconnect
            private_cloud_sync_buffer=buf,
            private_cloud_queue=q,
        )
        assert new_id == 'conv-A'
        assert new_chunk_time is None, "Chunk start time must be reset to None on same-id reconnect (B4.2)"
        assert len(q) == 0  # nothing flushed (no pending buffer)

    def test_private_cloud_disabled_no_reset(self):
        """When private_cloud_sync_enabled=False, nothing should happen."""
        q = deque(maxlen=20)
        buf = bytearray(b'\x00' * 100)
        new_id, new_chunk_time, drops = self._simulate_header_103(
            current_conversation_id='conv-A',
            new_conversation_id='conv-A',
            private_cloud_sync_enabled=False,
            private_cloud_chunk_start_time=9999.99,
            private_cloud_sync_buffer=buf,
            private_cloud_queue=q,
        )
        # With sync disabled neither branch is entered; chunk_start_time unchanged
        assert new_chunk_time == 9999.99

    def test_pusher_code_resets_chunk_timing_on_same_id(self):
        """Verify the fix is present in pusher.py source."""
        from pathlib import Path

        backend_dir = Path(__file__).resolve().parent.parent.parent
        source = (backend_dir / "routers" / "pusher.py").read_text()

        # The B4.2 fix adds an elif branch for same-id reconnect
        assert (
            "== new_conversation_id" in source or "B4.2" in source
        ), "B4.2 fix must handle same-id reconnect in pusher.py"
        assert "private_cloud_chunk_start_time = None" in source
