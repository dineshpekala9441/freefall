"""A push-to-talk recognizer can take time to close after cancellation."""

import asyncio
import json
from types import SimpleNamespace

import pytest

from freefall.config import Config
from freefall.providers.fake import FakeProvider
from freefall.server.session import HEADER, Session

from test_server import frame


def test_cancel_partial_audio_does_not_submit_a_task():
    async def run():
        async def send(raw):
            pass

        session = Session(Config(provider="fake", decider="fake", stt="fake"), ws=SimpleNamespace(send=send))
        try:
            await session.receive(HEADER.pack(2, 0.6, 1) + b"\x00\x20" * 2400)
            assert session.audio
            await session.receive(json.dumps({"type": "input.audio.cancel", "data": {}}))
            assert not session.audio and session.early is None and session.transcription is None
            assert session.job is None
        finally:
            await session.close()

    asyncio.run(run())


@pytest.mark.parametrize("scope", ["escape", "user-input"])
def test_stop_cancels_the_planner_before_waiting_for_speech_cleanup(monkeypatch, scope):
    async def run():
        planning = asyncio.Event()
        transcribing = asyncio.Event()
        cleaning_up = asyncio.Event()
        settled = asyncio.Event()
        commands = []

        class Planner(FakeProvider):
            async def stream(self, *args, **kwargs):
                planning.set()
                await cleaning_up.wait()
                yield "click 12 20\n"

        async def transcribe(pcm, rate):
            transcribing.set()
            try:
                await asyncio.Future()
            finally:
                # Hold cleanup until the planner exits or sends the late command.
                cleaning_up.set()
                await settled.wait()

        async def send(raw):
            event = json.loads(raw)
            if event["type"] == "computer.commands":
                commands.extend(c["line"] for c in event["data"]["cmds"])
                settled.set()

        monkeypatch.setattr("freefall.server.session.get_provider", lambda *_: Planner())
        monkeypatch.setattr("freefall.server.session.make_stt", lambda *_: SimpleNamespace(transcribe=transcribe))
        session = Session(Config(provider="fake", decider="fake", stt="fake"), ws=SimpleNamespace(send=send))
        try:
            await session.receive(frame())
            task = await session.start("find the calendar", user=True)
            session.job.add_done_callback(lambda _: settled.set())
            await planning.wait()
            await session.receive(HEADER.pack(2, 0.6, 1) + b"\x00\x20" * 2400)
            await session.receive(json.dumps({"type": "input.audio.end", "data": {}}))
            await transcribing.wait()
            nack = {"scope": scope, "cmd_ids": [], "released": ["shift"] if scope == "user-input" else []}
            await session.receive(json.dumps({"type": "computer.input.nack", "data": nack}))

            assert not commands
            assert session.job.done() and session.transcription.done()
            assert session.describe(session.tasks.get(task["task_id"]))["state"] == "stopped"
            assert not session.pending and not session.turn_busy()
        finally:
            settled.set()
            await session.close()

    asyncio.run(asyncio.wait_for(run(), 3))


@pytest.mark.parametrize("text", ["ఆపు", "ఆపండి", "stop", "కిందికి స్క్రోల్ చేయండి"])
def test_local_live_interrupts_active_planning_only_after_recognition(text):
    async def run():
        events = []

        async def send(raw):
            events.append(json.loads(raw))

        session = Session(Config(stt="indic:te", chatgpt_only=True), ws=SimpleNamespace(send=send))
        session.owner = True
        task = session.tasks.add("find the calendar", activate=True)
        session.user_tasks.add(task.id)
        session.current = task.id
        old_job = session.job = asyncio.create_task(asyncio.sleep(10))
        session.status = "Thinking"
        try:
            await session.listen(b"", transcript=text, local_live=True)
            assert old_job.cancelled()
            assert task.id in session.stopped
            if "స్క్రోల్" in text:
                assert session.current != task.id
                assert session.tasks.active().title == text
            else:
                assert session.current is None and session.status == "Paused"
            assert not any(e["type"] == "computer.commands" for e in events)
        finally:
            await session.close()

    asyncio.run(run())


def test_new_speech_never_answers_a_confirmation():
    async def run():
        session = Session(Config(stt="indic:te", chatgpt_only=True))
        session.owner = True
        task = session.tasks.add("write a message", activate=True)
        session.user_tasks.add(task.id)
        session.current = task.id
        session.job = asyncio.create_task(asyncio.sleep(10))
        session.pending["confirm"] = asyncio.get_running_loop().create_future()
        try:
            await session.listen(b"", transcript="yes", local_live=True)
            assert not session.pending["confirm"].done()
            assert session.current == task.id and not session.job.done()
        finally:
            await session.close()

    asyncio.run(run())


def test_playback_can_only_trigger_stop():
    async def run():
        events = []

        async def send(raw):
            events.append(json.loads(raw))

        session = Session(Config(stt="indic:te", chatgpt_only=True), ws=SimpleNamespace(send=send))
        session.owner = True
        try:
            for utterance in ("Open Calculator", "yes", "scroll down", "క్రోమ్ open చేయి"):
                await session.listen(b"", transcript=utterance, stop_only=True, local_live=True)
                assert session.current is None and not events
            await session.listen(b"", transcript="ఆపు", stop_only=True, local_live=True)
            assert session.status == "Paused"
            assert any(e["type"] == "live.activity" and e["data"]["interrupted"] for e in events)
        finally:
            await session.close()

    asyncio.run(run())


def test_spoken_clarification_is_scoped_short_lived_and_one_shot():
    async def run():
        s = Session(Config(stt="indic:te", chatgpt_only=True))
        s.owner = True
        t = s.tasks.add("show my calendar", activate=True)
        s.asked.add(t.id)
        try:
            s.await_answer(t, "which day?")
            assert "which day?" in s.take_question(True, s.mode)
            assert s.take_question(True, s.mode) is None
            assert s.history == []
            for spoken, mode in [(False, s.mode), (True, "drive")]:
                s.await_answer(t, "which day?")
                assert s.take_question(spoken, mode) is None
            s.await_answer(t, "which day?")
            s._voice_question = (s.clock.now() - 46, *s._voice_question[1:])
            assert s.take_question(True, s.mode) is None
            s.await_answer(t, "which day?")
            await s.stop()
            assert s.take_question(True, s.mode) is None
        finally:
            await s.close()

    asyncio.run(run())
