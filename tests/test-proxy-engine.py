#!/usr/bin/env python3
"""Tests for the zynu-claude translation proxy engine.

Run directly:

    python3 tests/test-proxy-engine.py

Two layers. Unit tests import the engine and check the translation tables and
each provider profile. Integration tests start a fake upstream that can be told
to answer 429s, reject optional fields, or stream, then drive the real proxy
over loopback the way Claude Code does.
"""

from __future__ import annotations

import importlib.util
import json
import os
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from importlib.machinery import SourceFileLoader

sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
ENGINE = os.path.join(REPO, "scripts", "zynu-claude-proxy")

loader = SourceFileLoader("zl_engine", ENGINE)
spec = importlib.util.spec_from_loader("zl_engine", loader)
engine = importlib.util.module_from_spec(spec)
loader.exec_module(engine)


def anthropic_body(stream=False, model="claude-sonnet-4-5", **over):
    body = {
        "model": model,
        "max_tokens": 4096,
        "system": [{"type": "text", "text": "You are a test."}],
        "messages": [
            {"role": "user", "content": "read a.txt"},
            {"role": "assistant", "content": [
                {"type": "text", "text": "Reading it."},
                {"type": "tool_use", "id": "call_0", "name": "read_file",
                 "input": {"path": "a.txt"}},
            ]},
            {"role": "user", "content": [
                {"type": "tool_result", "tool_use_id": "call_0",
                 "content": "hello"}]},
        ],
        "tools": [{"name": "read_file", "description": "read",
                   "input_schema": {"type": "object", "properties": {}}}],
        "stream": stream,
    }
    body.update(over)
    return body


# ---------------------------------------------------------------------------
# unit — translation
# ---------------------------------------------------------------------------

class TestTranslation(unittest.TestCase):
    def test_tool_roundtrip(self):
        payload = engine.build_payload(anthropic_body(), "m/x", profile=engine.PROFILES["numes"])
        roles = [m["role"] for m in payload["messages"]]
        self.assertEqual(roles, ["system", "user", "assistant", "tool"])
        self.assertEqual(payload["messages"][2]["tool_calls"][0]["function"]["name"],
                         "read_file")

    def test_tier_name_maps_to_session_model(self):
        payload = engine.build_payload(anthropic_body(model="claude-sonnet-4-5"),
                                       "provider/real-id", profile=engine.PROFILES["numes"])
        # A tier name has no "/", so it is replaced by the session model.
        self.assertEqual(payload["model"], "provider/real-id")

    def test_real_id_is_honoured(self):
        payload = engine.build_payload(anthropic_body(model="vendor/model-1"),
                                       "provider/real-id", profile=engine.PROFILES["numes"])
        self.assertEqual(payload["model"], "vendor/model-1")


# ---------------------------------------------------------------------------
# unit — profiles
# ---------------------------------------------------------------------------

class TestProfiles(unittest.TestCase):
    def test_every_provider_has_a_profile(self):
        for name in ("numes", "nvidia", "groq", "logfare", "coarena",
                     "tokenharbor", "openrouter", "kenari", "crowllm",
                     "cantrust", "unorouter", "tokenreply", "inferway",
                     "gemini", "wandb", "deepai", "tokenrouter",
                     "literouter", "beatapi", "aihubmix", "apinex",
                     "sandbase"):
            self.assertIn(name, engine.PROFILES)

    def test_every_profile_is_self_contained(self):
        # A per-provider proxy has no other provider's metadata to lean on:
        # each profile must carry its own upstream root, default model and
        # conventional key variable.
        for name, prof in engine.PROFILES.items():
            self.assertTrue(prof.get("upstream"), name)
            self.assertTrue(prof.get("default_model"), name)
            self.assertTrue(prof.get("env_key"), name)

    def test_catalog_urls_match_provider_routes(self):
        # The wrapper validates and refreshes these routes; the proxy's
        # /v1/models must hit the same ones, not a generic /v1/models.
        cases = {
            "deepai": "https://api.deepai.org/deepai_code/models",
            "cantrust": "https://api.cantrustai.xyz/api/models",
            "aihubmix": "https://aihubmix.com/api/v1/models",
            "beatapi": "https://api.beatapi.io/v1/text/models",
            "numes": "https://api.numes.ai/api/v1/models",
        }
        for name, expected in cases.items():
            prof = engine.PROFILES[name]
            self.assertEqual(
                engine.catalog_url(prof, prof["upstream"]), expected, name)

    def test_profile_hosts_normalise_trailing_dot(self):
        self.assertEqual(
            engine.provider_for_host("api.groq.com."), "groq")
        self.assertEqual(
            engine.profile_for("", "https://api.groq.com./openai/v1")["name"],
            "Groq")
        # A host on another provider cannot be borrowed by an explicit name.
        for provider in ("deepai", "groq", "future-proxy", "unknown"):
            self.assertEqual(
                engine.profile_for(provider,
                                   "https://api.inferway.ai/v1")["name"],
                engine.GENERIC_PROFILE["name"]
                if provider not in engine.PROFILES
                else engine.PROFILES[provider]["name"])

    def test_proxy_launchers_pin_their_provider(self):
        scripts = os.path.join(REPO, "scripts", "proxies")
        wrappers = os.path.join(REPO, "scripts", "wrappers")
        for name in engine.PROFILES:
            proxy = os.path.join(scripts, "zynu-%s-proxy" % name)
            wrapper = os.path.join(wrappers, "zynu-%s" % name)
            self.assertTrue(os.path.isfile(proxy), proxy)
            self.assertTrue(os.access(proxy, os.X_OK), proxy)
            self.assertTrue(os.path.isfile(wrapper), wrapper)
            self.assertTrue(os.access(wrapper, os.X_OK), wrapper)
            with open(proxy, encoding="utf-8") as handle:
                text = handle.read()
            self.assertIn('default_provider="%s"' % name, text, proxy)
            with open(wrapper, encoding="utf-8") as handle:
                wtext = handle.read()
            self.assertIn("ZYNU_CLAUDE_PROVIDER=%s" % name, wtext, wrapper)
            self.assertIn("zynu-%s-proxy" % name, wtext, wrapper)

    def test_groq_drops_top_k(self):
        body = anthropic_body(top_k=5)
        payload = engine.build_payload(body, "x", profile=engine.PROFILES["groq"])
        self.assertNotIn("top_k", payload)

    def test_groq_caps_max_tokens(self):
        payload = engine.build_payload(anthropic_body(max_tokens=999999),
                                       "x", profile=engine.PROFILES["groq"])
        self.assertLessEqual(payload["max_tokens"], 32768)

    def test_nvidia_no_parallel_flag(self):
        body = anthropic_body(tool_choice={"type": "auto",
                                           "disable_parallel_tool_use": True})
        payload = engine.build_payload(body, "x", profile=engine.PROFILES["nvidia"])
        self.assertNotIn("parallel_tool_calls", payload)

    def test_native_profiles_are_passthrough(self):
        for name in ("logfare", "coarena", "tokenharbor", "openrouter",
                     "kenari", "crowllm", "unorouter", "tokenreply",
                     "literouter", "beatapi", "aihubmix", "apinex",
                     "sandbase"):
            self.assertTrue(engine.PROFILES[name]["passthrough"], name)

    def test_openai_profiles_are_not_passthrough(self):
        for name in ("numes", "nvidia", "groq", "cantrust", "inferway",
                     "gemini", "wandb", "deepai", "tokenrouter"):
            self.assertFalse(engine.PROFILES[name]["passthrough"], name)

    def test_deepai_profile_quirks(self):
        prof = engine.PROFILES["deepai"]
        # api-key header, no Bearer prefix, absolute chat and catalogue paths.
        self.assertEqual(prof["auth_header"], "api-key")
        self.assertEqual(prof["auth_prefix"], "")
        self.assertEqual(prof["chat_path"], "/deepai_code/chat/completions")
        self.assertEqual(prof["models_path"], "/deepai_code/models")
        self.assertEqual(prof["strip_model_prefix"], "deepai/")
        self.assertTrue(prof["force_stream_flag"])
        self.assertEqual(prof["extra_headers"].get("X-DeepAI-Code-Theos"), "7")
        self.assertEqual(prof["extra_headers"].get("X-DeepAI-Code-Instance"),
                         "0" * 32)

    def test_deepai_strips_only_its_own_prefix(self):
        body = anthropic_body(model="claude-sonnet-4-5")
        payload = engine.build_payload(body, "deepai/glm-5.3-flash",
                                       profile=engine.PROFILES["deepai"])
        self.assertEqual(payload["model"], "glm-5.3-flash")
        payload = engine.build_payload(anthropic_body(model="deepai/glm-5.3-flash"),
                                       "deepai/glm-5.3-flash",
                                       profile=engine.PROFILES["deepai"])
        self.assertEqual(payload["model"], "glm-5.3-flash")
        payload = engine.build_payload(anthropic_body(model="other/vendor-model"),
                                       "deepai/glm-5.3-flash",
                                       profile=engine.PROFILES["deepai"])
        self.assertEqual(payload["model"], "other/vendor-model")

    def test_deepai_forces_stream_flag_and_drops_top_k(self):
        payload = engine.build_payload(anthropic_body(top_k=4, stream=False),
                                       "deepai/glm-5.3-flash",
                                       profile=engine.PROFILES["deepai"])
        self.assertIs(payload.get("stream"), False)
        self.assertNotIn("top_k", payload)

    def test_gemini_drops_unsupported_fields(self):
        body = anthropic_body(top_k=5, logit_bias={"1": 0.5},
                              frequency_penalty=0.1, presence_penalty=0.2)
        payload = engine.build_payload(body, "gemini-3.5-flash-lite",
                                       profile=engine.PROFILES["gemini"])
        for field in ("top_k", "logit_bias", "frequency_penalty",
                      "presence_penalty"):
            self.assertNotIn(field, payload)

    def test_wandb_drops_logit_bias(self):
        payload = engine.build_payload(anthropic_body(logit_bias={"1": 0.5}),
                                       "x", profile=engine.PROFILES["wandb"])
        self.assertNotIn("logit_bias", payload)

    def test_slashless_provider_model_is_preserved(self):
        # A slashless id that is not an Anthropic tier name must not be
        # replaced by the session model (Gemini, TokenReply, UnoRouter).
        for model in ("gemini-3.5-flash-lite", "nemotron-3.5-lightning-free"):
            payload = engine.build_payload(anthropic_body(model=model),
                                           "other/model",
                                           profile=engine.PROFILES["gemini"])
            self.assertEqual(payload["model"], model)

    def test_profile_for_does_not_cross_match(self):
        # An explicit unknown provider must not borrow another provider's host.
        for provider in ("future-proxy", "unknown"):
            prof = engine.profile_for(provider,
                                      "https://api.inferway.ai/v1")
            self.assertEqual(prof["name"], engine.GENERIC_PROFILE["name"])
        # With no provider named, host detection still works.
        prof = engine.profile_for("", "https://generativelanguage.googleapis.com/v1beta/openai")
        self.assertEqual(prof["name"], "Gemini")

    def test_deepai_urls(self):
        # Absolute chat_path and models_path attach to the upstream root, not
        # to the usual /v1/chat/completions shape.
        self.assertEqual(
            engine.upstream_url("https://api.deepai.org",
                                "chat/completions"),
            "https://api.deepai.org/v1/chat/completions")
        prof = engine.PROFILES["deepai"]
        self.assertEqual(
            "https://api.deepai.org" + prof["chat_path"],
            "https://api.deepai.org/deepai_code/chat/completions")
        self.assertEqual(
            "https://api.deepai.org" + prof["models_path"],
            "https://api.deepai.org/deepai_code/models")

    def test_upstream_url_normalises_roots(self):
        cases = [
            ("https://api.numes.ai/api/v1",
             "https://api.numes.ai/api/v1/chat/completions"),
            ("https://api.groq.com/openai/v1",
             "https://api.groq.com/openai/v1/chat/completions"),
            ("https://api.cantrustai.xyz",
             "https://api.cantrustai.xyz/v1/chat/completions"),
            ("https://api.inferway.ai/v1",
             "https://api.inferway.ai/v1/chat/completions"),
            ("https://generativelanguage.googleapis.com/v1beta/openai",
             "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"),
        ]
        for base, expected in cases:
            self.assertEqual(engine.upstream_url(base, "chat/completions"),
                             expected, base)
        self.assertEqual(
            engine.upstream_url("https://api.inferway.ai/v1", "models"),
            "https://api.inferway.ai/v1/models")

    def test_thought_signature_round_trip_is_rekeyed_by_call_id(self):
        # The signature is stored per tool-call id and reattached only to the
        # call that carried it, never to a call from another provider's id.
        engine._THOUGHT_SIGNATURES.clear()
        engine.remember_thought_signature("call_a",
                                          {"google": {"thought_signature": "sig-a"}})
        calls = engine._tool_calls([
            {"type": "tool_use", "id": "call_a", "name": "f", "input": {}},
            {"type": "tool_use", "id": "call_b", "name": "g", "input": {}},
        ])
        self.assertEqual(calls[0]["extra_content"]["google"]["thought_signature"],
                         "sig-a")
        self.assertNotIn("extra_content", calls[1])

    def test_retry_after_seconds(self):
        self.assertEqual(engine.retry_after_seconds({"Retry-After": "7"}), 7.0)
        self.assertIsNone(engine.retry_after_seconds({}))
        # An HTTP-date in the past is zero, not negative.
        self.assertEqual(
            engine.retry_after_seconds(
                {"Retry-After": "Wed, 21 Oct 2015 07:28:00 GMT"}), 0.0)
        # Sub-second millisecond spelling wins over the whole-second one.
        self.assertEqual(
            engine.retry_after_seconds(
                {"Retry-After": "5", "Retry-After-Ms": "250"}), 0.25)
        self.assertEqual(
            engine.retry_after_seconds({"x-retry-after-ms": "1500"}), 1.5)
        # Garbage and non-finite values are ignored, not turned into a wait.
        self.assertIsNone(engine.retry_after_seconds(
            {"Retry-After": "NaN", "Retry-After-Ms": "NaN"}))
        self.assertIsNone(engine.retry_after_seconds({"Retry-After": "inf"}))

    def test_hard_quota_is_distinguished_from_rate_limit(self):
        self.assertTrue(engine._hard_quota(402, ""))
        self.assertTrue(engine._hard_quota(
            429, '{"error":{"message":"insufficient_quota"}}'))
        self.assertTrue(engine._hard_quota(
            429, '{"error":{"message":"Limit: 0"}}'))
        # A plain burst throttle must remain retryable.
        self.assertFalse(engine._hard_quota(
            429, '{"error":{"message":"slow down"}}'))
        self.assertFalse(engine._hard_quota(503, ""))

    def test_tool_choice_none_maps_to_none(self):
        choice = engine.anthropic_tool_choice(
            {"type": "none"}, [{"name": "t"}])
        self.assertEqual(choice, "none")

    def test_explain_failure_surfaces_new_diagnoses(self):
        self.assertIn("quota", engine.explain_failure(429, '{"error":{"message":"Limit: 0"}}').lower())
        self.assertIn("WAF", engine.explain_failure(403, '{"error":{"message":"Cloudflare Just a moment"}}'))
        self.assertIn("API version", engine.explain_failure(426, ""))
        self.assertIn("fund", engine.explain_failure(402, "").lower())

    def test_relay_and_retry_headers_are_sanitized(self):
        relayed = engine.relay_response_headers({
            "request-id": "req_1", "x-secret": "no",
            "anthropic-ratelimit-requests-remaining": "9",
            "Retry-After": "3\r\nX-Injected: 1"})
        self.assertEqual(relayed.get("request-id"), "req_1")
        self.assertEqual(relayed.get("anthropic-ratelimit-requests-remaining"), "9")
        self.assertNotIn("x-secret", relayed)
        self.assertNotIn("\n", relayed["Retry-After"])
        forwarded = engine.retry_headers({"Retry-After": "2"})
        self.assertEqual(forwarded, {"Retry-After": "2"})

    def test_upstream_url_validation(self):
        engine.validate_upstream_url("https://api.example.com/v1")
        engine.validate_upstream_url("http://127.0.0.1:1234")
        for bad in ("file:///etc/passwd", "ftp://example.com",
                    "https://user:pass@example.com", "not-a-url", ""):
            with self.assertRaises(SystemExit):
                engine.validate_upstream_url(bad)


# ---------------------------------------------------------------------------
# integration — a fake upstream the proxy talks to
# ---------------------------------------------------------------------------

class FakeUpstream(BaseHTTPRequestHandler):
    """Configurable upstream. Class attrs are set by the test."""
    plan = []          # statuses to return, in order, then 200
    reject_fields = () # if the JSON body contains any, answer 400
    seen = []          # captured requests
    error_body = None  # override the 429/5xx JSON body when set
    reply_headers = None  # extra headers on native 200 replies
    seen_gets = []     # captured catalog GETs: (path, headers)

    def log_message(self, *a):
        pass

    def _send_json(self, status, obj, extra=None):
        data = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b""
        FakeUpstream.seen.append((self.path, raw, dict(self.headers)))
        if FakeUpstream.plan:
            status, extra = FakeUpstream.plan.pop(0)
        else:
            status, extra = 200, {}
        if status == 429:
            self._send_json(429, FakeUpstream.error_body
                            or {"error": {"message": "slow down"}}, extra)
            return
        if status >= 500:
            self._send_json(status, FakeUpstream.error_body
                            or {"error": {"message": "boom"}}, extra)
            return
        try:
            body = json.loads(raw) if raw else {}
        except ValueError:
            body = {}
        for field in FakeUpstream.reject_fields:
            if field in body:
                self._send_json(400, {"error": {"message": "unexpected field %s" % field}})
                return
        # Native (Anthropic) vs OpenAI reply is decided by the path.
        if self.path.endswith("/v1/messages"):
            if body.get("stream"):
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.end_headers()
                for frame in (
                    b'event: message_start\ndata: {"type":"message_start"}\n\n',
                    b'event: content_block_delta\ndata: {"type":"content_block_delta"}\n\n',
                    b'event: message_stop\ndata: {"type":"message_stop"}\n\n'):
                    self.wfile.write(frame)
                return
            self._send_json(200, {"type": "message", "role": "assistant",
                                  "content": [{"type": "text", "text": "native ok"}]},
                            FakeUpstream.reply_headers)
            return
        self._send_json(200, {
            "id": "chatcmpl-1", "object": "chat.completion",
            "choices": [{"index": 0, "message": {"role": "assistant",
                                                 "content": "ok"},
                         "finish_reason": "stop"}],
            "usage": {"prompt_tokens": 5, "completion_tokens": 2}})

    def do_GET(self):
        FakeUpstream.seen_gets.append((self.path, dict(self.headers)))
        self._send_json(200, {"data": [{"id": "vendor/model-1"}]})


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


class ProxyHarness:
    def __init__(self, provider, upstream_port, launcher=False,
                 extra_args=()):
        self.provider = provider
        self.port_file = tempfile.mktemp()
        with open(self.port_file, "w") as f:
            f.write("")
        if launcher:
            script = os.path.join(REPO, "scripts", "proxies",
                                  "zynu-%s-proxy" % provider)
            cmd = [sys.executable, script, "--port", "0", "--port-file",
                   self.port_file, "--upstream",
                   "http://127.0.0.1:%d" % upstream_port,
                   "--model", "vendor/model-1"]
            cmd.extend(extra_args)
        else:
            cmd = [sys.executable, ENGINE, "--provider", provider, "--port", "0",
                   "--port-file", self.port_file,
                   "--upstream", "http://127.0.0.1:%d" % upstream_port,
                   "--model", "vendor/model-1"]
            cmd.extend(extra_args)
        self.proc = subprocess.Popen(
            cmd, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        deadline = time.time() + 10
        while time.time() < deadline:
            if os.path.getsize(self.port_file):
                break
            if self.proc.poll() is not None:
                raise RuntimeError("proxy exited: %s" %
                                   self.proc.stderr.read().decode())
            time.sleep(0.05)
        with open(self.port_file) as f:
            self.port = int(f.read().strip())

    def post_raw(self, body, path="/v1/messages", timeout=30, headers=None):
        req = urllib.request.Request(
            "http://127.0.0.1:%d%s" % (self.port, path),
            data=json.dumps(body).encode(),
            headers=headers or {"Content-Type": "application/json",
                                "Authorization": "Bearer sk-test"},
            method="POST")
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return r.status, r.read(), dict(r.headers)
        except urllib.error.HTTPError as e:
            return e.code, e.read(), dict(e.headers)

    def post(self, body, path="/v1/messages", timeout=30):
        status, raw, _ = self.post_raw(body, path=path, timeout=timeout)
        return status, raw

    def get(self, path="/health", timeout=10, headers=None):
        req = urllib.request.Request(
            "http://127.0.0.1:%d%s" % (self.port, path), headers=headers or {},
            method="GET")
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return r.status, r.read()
        except urllib.error.HTTPError as e:
            return e.code, e.read()

    def stop(self):
        self.proc.terminate()
        try:
            self.proc.wait(5)
        except subprocess.TimeoutExpired:
            self.proc.kill()
        try:
            os.unlink(self.port_file)
        except OSError:
            pass


class TestIntegration(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.upstream = ThreadingHTTPServer(("127.0.0.1", 0), FakeUpstream)
        cls.thread = threading.Thread(target=cls.upstream.serve_forever, daemon=True)
        cls.thread.start()
        cls.upstream_port = cls.upstream.server_address[1]

    @classmethod
    def tearDownClass(cls):
        cls.upstream.shutdown()
        cls.upstream.server_close()

    def setUp(self):
        FakeUpstream.plan = []
        FakeUpstream.reject_fields = ()
        FakeUpstream.seen = []
        FakeUpstream.error_body = None
        FakeUpstream.reply_headers = None
        FakeUpstream.seen_gets = []

    def test_translation_round_trip(self):
        h = ProxyHarness("numes", self.upstream_port)
        try:
            status, raw = h.post(anthropic_body())
            self.assertEqual(status, 200)
            out = json.loads(raw)
            self.assertEqual(out["content"][0]["text"], "ok")
        finally:
            h.stop()

    def test_429_is_absorbed(self):
        FakeUpstream.plan = [(429, {}), (429, {}), (200, {})]
        h = ProxyHarness("numes", self.upstream_port)
        try:
            status, raw = h.post(anthropic_body(), timeout=60)
            self.assertEqual(status, 200, raw[:200])
            self.assertEqual(len(FakeUpstream.seen), 3)
        finally:
            h.stop()

    def test_retry_after_is_honoured(self):
        FakeUpstream.plan = [(429, {"Retry-After": "1"}), (200, {})]
        h = ProxyHarness("numes", self.upstream_port)
        try:
            t0 = time.monotonic()
            status, raw = h.post(anthropic_body(), timeout=60)
            elapsed = time.monotonic() - t0
            self.assertEqual(status, 200)
            self.assertGreaterEqual(elapsed, 0.9)
        finally:
            h.stop()

    def test_server_error_is_retried(self):
        FakeUpstream.plan = [(503, {}), (200, {})]
        h = ProxyHarness("numes", self.upstream_port)
        try:
            status, raw = h.post(anthropic_body(), timeout=60)
            self.assertEqual(status, 200)
        finally:
            h.stop()

    def test_dropped_fields_never_reach_upstream(self):
        # Groq profile drops top_k; a fake upstream that rejects top_k must
        # still see a clean 200.
        FakeUpstream.reject_fields = ("top_k",)
        h = ProxyHarness("groq", self.upstream_port)
        try:
            status, raw = h.post(anthropic_body(top_k=7), timeout=60)
            self.assertEqual(status, 200, raw[:200])
        finally:
            h.stop()

    def test_passthrough_streams_native_sse(self):
        h = ProxyHarness("logfare", self.upstream_port)
        try:
            status, raw = h.post(anthropic_body(stream=True), timeout=60)
            self.assertEqual(status, 200)
            self.assertIn(b"message_stop", raw)
            # Native path, so the upstream must have been called on /v1/messages.
            self.assertTrue(FakeUpstream.seen[-1][0].endswith("/v1/messages"))
        finally:
            h.stop()

    def test_passthrough_absorbs_429(self):
        FakeUpstream.plan = [(429, {}), (200, {})]
        h = ProxyHarness("logfare", self.upstream_port)
        try:
            status, raw = h.post(anthropic_body(), timeout=60)
            self.assertEqual(status, 200, raw[:200])
            self.assertEqual(len(FakeUpstream.seen), 2)
        finally:
            h.stop()

    def test_hard_quota_429_is_not_retried(self):
        FakeUpstream.plan = [(429, {})]
        FakeUpstream.error_body = {"error": {"message": "insufficient_quota"}}
        h = ProxyHarness("numes", self.upstream_port)
        try:
            status, raw = h.post(anthropic_body(), timeout=30)
            self.assertEqual(status, 429, raw[:200])
            self.assertEqual(len(FakeUpstream.seen), 1)
        finally:
            h.stop()

    def test_429_propagates_retry_after_headers(self):
        FakeUpstream.plan = [(429, {"Retry-After": "2", "Retry-After-Ms": "1500"})]
        FakeUpstream.error_body = {"error": {"message": "insufficient_quota"}}
        h = ProxyHarness("numes", self.upstream_port)
        try:
            status, raw, headers = h.post_raw(anthropic_body(), timeout=30)
            self.assertEqual(status, 429)
            self.assertEqual(headers.get("Retry-After"), "2")
            self.assertEqual(headers.get("Retry-After-Ms"), "1500")
        finally:
            h.stop()

    def test_passthrough_hard_quota_is_not_retried(self):
        FakeUpstream.plan = [(429, {})]
        FakeUpstream.error_body = {"error": {"message": "insufficient_user_quota"}}
        h = ProxyHarness("logfare", self.upstream_port)
        try:
            status, raw = h.post(anthropic_body(), timeout=30)
            self.assertEqual(status, 429, raw[:200])
            self.assertEqual(len(FakeUpstream.seen), 1)
        finally:
            h.stop()

    def test_health_readiness_and_metrics(self):
        h = ProxyHarness("numes", self.upstream_port)
        try:
            status, raw = h.get("/health/liveliness")
            self.assertEqual(status, 200)
            self.assertTrue(json.loads(raw).get("ok"))
            status, raw = h.get("/health/ready")
            self.assertEqual(status, 200)
            self.assertTrue(json.loads(raw).get("ok"))
            h.post(anthropic_body())
            status, raw = h.get("/metrics")
            self.assertEqual(status, 200)
            metrics = json.loads(raw)
            self.assertGreaterEqual(metrics.get("requests_total", 0), 1)
            self.assertIn("status_counts", metrics)
        finally:
            h.stop()

    def test_oversized_body_returns_413(self):
        engine_max = sys.maxsize
        h = ProxyHarness("numes", self.upstream_port)
        try:
            # Content-Length above MAX_BODY; no real payload is sent.
            conn = socket.create_connection(("127.0.0.1", h.port), timeout=10)
            conn.sendall(
                ("POST /v1/messages HTTP/1.1\r\nHost: 127.0.0.1\r\n"
                 "Authorization: Bearer sk-test\r\n"
                 "Content-Type: application/json\r\n"
                 "Content-Length: %d\r\n\r\n" % (engine.MAX_BODY + 1))
                .encode())
            data = conn.recv(4096)
            conn.close()
            self.assertIn(b"413", data.split(b"\r\n", 1)[0])
            self.assertEqual(FakeUpstream.seen, [])
        finally:
            h.stop()

    def test_per_provider_launcher_serves_its_own_profile(self):
        h = ProxyHarness("deepai", self.upstream_port, launcher=True)
        try:
            status, raw = h.get("/health")
            self.assertEqual(status, 200)
            health = json.loads(raw)
            self.assertEqual(health.get("provider"), "DeepAI")
            # No --provider on the command line: the launcher pinned it.
            status, raw = h.post(anthropic_body(top_k=3), timeout=60)
            self.assertEqual(status, 200, raw[:200])
            path, raw_body, headers = FakeUpstream.seen[-1]
            lowered = {k.lower(): v for k, v in headers.items()}
            self.assertEqual(path, "/deepai_code/chat/completions")
            self.assertEqual(lowered.get("api-key"), "sk-test")
            self.assertIsNone(lowered.get("authorization"))
            self.assertEqual(lowered.get("x-deepai-code-theos"), "7")
            self.assertEqual(lowered.get("x-deepai-code-instance"), "0" * 32)
            sent = json.loads(raw_body)
            self.assertNotIn("top_k", sent)
            self.assertIs(sent.get("stream"), False)
            self.assertEqual(sent.get("model"), "vendor/model-1")
        finally:
            h.stop()

    def test_per_provider_launcher_refuses_another_provider(self):
        script = os.path.join(REPO, "scripts", "proxies",
                              "zynu-deepai-proxy")
        proc = subprocess.run(
            [sys.executable, script, "--provider", "groq", "--port", "0"],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=15)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn(b"pinned to deepai", proc.stderr)

    def test_per_provider_launcher_refuses_empty_provider(self):
        script = os.path.join(REPO, "scripts", "proxies",
                              "zynu-deepai-proxy")
        for extra in (["--provider="], ["--provider", ""]):
            args = [sys.executable, script] + extra + ["--port", "0"]
            proc = subprocess.run(args, stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE, timeout=15)
            self.assertNotEqual(proc.returncode, 0, args)
            self.assertIn(b"pinned to deepai", proc.stderr, args)

    def test_unknown_provider_fails_fast(self):
        proc = subprocess.run(
            [sys.executable, ENGINE, "--provider", "bogus-unknown",
             "--port", "0"],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=15)
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn(b"unknown provider", proc.stderr)

    def test_mismatched_known_upstream_host_is_refused(self):
        cases = [
            (["--provider", "deepai",
              "--upstream", "https://api.groq.com/openai/v1"],
             b"belongs to Groq"),
            (["--provider", "groq",
              "--upstream", "https://api.numes.ai/api/v1"],
             b"belongs to Numes"),
            (["--provider", "deepai",
              "--upstream", "https://api.groq.com./openai/v1"],
             b"belongs to Groq"),
        ]
        for extra, needle in cases:
            proc = subprocess.run(
                [sys.executable, ENGINE, "--port", "0"] + extra,
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=15)
            self.assertNotEqual(proc.returncode, 0, extra)
            self.assertIn(needle, proc.stderr)

    def test_known_provider_own_and_local_upstream_allowed(self):
        # The isolation guard must not block a provider's own host or the
        # loopback fake upstream the tests use.
        self.assertEqual(
            engine.provider_for_host("api.deepai.org"), "deepai")
        for url in ("https://api.deepai.org", "http://127.0.0.1:1"):
            engine.validate_upstream_url(url)

    def test_native_catalog_routes_and_anthropic_version(self):
        # ProxyHarness points the proxy at the loopback fake, so routes without
        # an explicit models_path resolve to /v1/models there. Native
        # (passthrough) profiles must send anthropic-version, because several
        # choose their Anthropic-shaped catalog only when it is present.
        cases = {
            "openrouter": ("/v1/models", True),
            "aihubmix": ("/api/v1/models", True),
            "cantrust": ("/api/models", False),
        }
        for provider, (expected_path, native) in cases.items():
            FakeUpstream.seen_gets = []
            h = ProxyHarness(provider, self.upstream_port)
            try:
                status, raw = h.get(
                    "/v1/models", headers={"Authorization": "Bearer sk-test"})
                self.assertEqual(status, 200, raw[:200])
                self.assertTrue(FakeUpstream.seen_gets, provider)
                path, headers = FakeUpstream.seen_gets[-1]
                self.assertEqual(path, expected_path, provider)
                lowered = {k.lower(): v for k, v in headers.items()}
                if native:
                    self.assertEqual(lowered.get("anthropic-version"),
                                     "2023-06-01", provider)
                else:
                    self.assertIsNone(lowered.get("anthropic-version"), provider)
            finally:
                h.stop()

    def test_passthrough_forwards_beta_and_relays_response_headers(self):
        FakeUpstream.reply_headers = {"request-id": "req_abc",
                                      "anthropic-ratelimit-requests-remaining": "5",
                                      "x-private": "hide"}
        h = ProxyHarness("logfare", self.upstream_port)
        try:
            status, raw, headers = h.post_raw(
                anthropic_body(),
                timeout=30,
                headers={"Content-Type": "application/json",
                         "Authorization": "Bearer sk-test",
                         "x-api-key": "sk-other",
                         "anthropic-beta": "prompt-caching-2024-07-31"})
            self.assertEqual(status, 200, raw[:200])
            sent = FakeUpstream.seen[-1][2]
            self.assertEqual(sent.get("Anthropic-Beta"), "prompt-caching-2024-07-31")
            self.assertEqual(sent.get("Authorization"), "Bearer sk-test")
            self.assertEqual(headers.get("request-id"), "req_abc")
            self.assertEqual(
                headers.get("anthropic-ratelimit-requests-remaining"), "5")
            self.assertNotIn("x-private", headers)
        finally:
            h.stop()


if __name__ == "__main__":
    unittest.main(verbosity=2)
