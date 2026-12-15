#!/usr/bin/env python3
"""Compile and exercise the real hook helper with an isolated home directory."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import zipfile

REPO = Path(__file__).resolve().parents[1]

with tempfile.TemporaryDirectory(prefix="cat-light-hooks-") as temporary:
    home = Path(temporary)
    # Redirect Foundation's home lookup in the test copy only. Never touch live hooks.
    source = (REPO / "AgentHook.swift").read_text().replace(
        "FileManager.default.homeDirectoryForCurrentUser",
        'URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOOK_TEST_HOME"]!)',
    )
    (home / "AgentHook.swift").write_text(source)
    executable = home / "agent-lamp-hook"
    subprocess.run([
        "swiftc", "-module-cache-path", str(home / "module-cache"),
        "-o", str(executable), str(REPO / "HookMain.swift"),
        str(home / "AgentHook.swift"),
    ], check=True)
    root = home / "Library/Application Support/Agent Lamp"
    for agent in ("traeCN", "codex", "claude", "doubao"):
        (root / agent).mkdir(parents=True)
    environment = dict(os.environ, HOOK_TEST_HOME=str(home))
    environment.pop("ORCA_PANE_KEY", None)

    def send(agent, event, **fields):
        payload = dict(session_id="test-session", hook_event_name=event)
        payload.update(fields)
        subprocess.run([str(executable), agent], input=json.dumps(payload).encode(),
                       env=environment, check=True)

    def sessions(agent):
        return [json.loads(p.read_text()) for p in (root / agent).glob("*.json")]

    send("traeCN", "UserPromptSubmit", agent_id="solo_agent")
    assert sessions("traeCN") == [{"waitingOn": []}], "Trae primary agent must not be ignored"
    send("traeCN", "Notification", agent_id="solo_agent", notification_type="permission_prompt")
    assert sessions("traeCN") == [{"waitingOn": ["permission_prompt"]}]
    send("traeCN", "PreToolUse", agent_id="solo_agent", tool_name="RunCommand")
    assert sessions("traeCN") == [{"waitingOn": []}]
    send("traeCN", "PreToolUse", agent_id="solo_agent", tool_name="AskUserQuestion", tool_use_id="question-1")
    assert sessions("traeCN") == [{"waitingOn": ["question-1"]}]
    send("traeCN", "PostToolUse", agent_id="solo_agent", tool_name="AskUserQuestion", tool_use_id="question-1")
    assert sessions("traeCN") == [{"waitingOn": []}]
    send("traeCN", "Stop", agent_id="solo_agent")
    assert sessions("traeCN") == []
    send("traeCN", "Notification", agent_id="solo_agent", notification_type="idle_prompt")
    assert sessions("traeCN") == [], "Completion notification must not resurrect the session"

    for agent in ("codex", "claude"):
        send(agent, "UserPromptSubmit", agent_id="subagent")
        assert sessions(agent) == [], "Keep filtering Codex/Claude subagents"
        send(agent, "UserPromptSubmit")
        assert sessions(agent) == [{"waitingOn": []}]
        send(agent, "Stop")
        assert sessions(agent) == []

    # Official Doubao fields: even the main agent carries agent_id.
    doubao = dict(agent_id="main-agent-id", agent_type="main_agent",
                  turn_id="turn-1", runtime_type="cloud", permission_mode="auto")
    send("doubao", "UserPromptSubmit", **doubao)
    assert sessions("doubao") == [{"waitingOn": []}]
    send("doubao", "PreToolUse", tool_name="AskUserQuestion", tool_use_id="question-1", **doubao)
    assert sessions("doubao") == [{"waitingOn": ["question-1"]}]
    send("doubao", "PostToolUse", tool_name="AskUserQuestion", tool_use_id="question-1", **doubao)
    assert sessions("doubao") == [{"waitingOn": []}]
    send("doubao", "UserPromptSubmit", session_extra="ignored", **dict(doubao, agent_type="sub_agent"))
    assert len(sessions("doubao")) == 1
    send("doubao", "Stop", **dict(doubao, agent_type="sub_agent"))
    assert len(sessions("doubao")) == 1, "Subagent Stop must not finish the main turn"
    send("doubao", "UserPromptSubmit", **dict(doubao, session_id="second-session"))
    assert len(sessions("doubao")) == 2
    send("doubao", "Stop", last_assistant_message=None, **doubao)
    assert len(sessions("doubao")) == 1, "Stop removes only its own session"
    send("doubao", "Stop", **dict(doubao, session_id="second-session"))
    assert sessions("doubao") == []
    send("doubao", "Notification", notification_type="permission_prompt", **doubao)
    assert sessions("doubao") == [], "Do not accept unsupported Doubao events"
    send("doubao", "UserPromptSubmit", agent_id="main-without-type")
    assert sessions("doubao") == [{"waitingOn": []}], "Optional agent_type may be omitted"
    send("doubao", "Stop", agent_id="main-without-type")
    subprocess.run([str(executable), "doubao"], input=b'{"session_id":""}', env=environment, check=True)
    assert sessions("doubao") == []

    orca_environment = dict(environment, ORCA_PANE_KEY="test-pane")
    subprocess.run([str(executable), "traeCN"], input=json.dumps(dict(
        session_id="orca-session", hook_event_name="UserPromptSubmit", agent_id="solo_agent",
    )).encode(), env=orca_environment, check=True)
    assert sessions("traeCN") == [], "Orca sessions must remain excluded"

    # Exercise the production installer, substituting only the helper resource lookup.
    configuration = (REPO / "HookConfiguration.swift").read_text().replace(
        'Bundle.main.url(forResource: "agent-lamp-hook", withExtension: nil)',
        'Optional(URL(fileURLWithPath: ProcessInfo.processInfo.environment["HOOK_TEST_HELPER"]!))',
    )
    (home / "HookConfiguration.swift").write_text(configuration)
    (home / "ConfigMain.swift").write_text('''
import Foundation
@main struct ConfigMain {
    static func main() throws {
        let configuration = HookConfiguration()
        switch CommandLine.arguments[1] {
        case "install": try configuration.setInstalled(true, for: .doubao)
        case "remove": try configuration.setInstalled(false, for: .doubao)
        default: break
        }
        print(configuration.state(of: .doubao))
    }
}
''')
    driver = home / "config-test"
    subprocess.run(["swiftc", "-module-cache-path", str(home / "module-cache"),
                    "-o", str(driver), str(home / "ConfigMain.swift"),
                    str(home / "HookConfiguration.swift"), str(home / "AgentHook.swift")], check=True)
    config_environment = dict(environment, HOOK_TEST_HELPER=str(executable))

    def configure(action):
        return subprocess.check_output([str(driver), action], env=config_environment, text=True).strip()

    plugin = root / "doubao-plugin"
    config_path = plugin / "com.doubao/hooks/hooks.json"
    archive = root / "cat-light-doubao.zip"
    assert configure("state") == "absent"
    config_path.parent.mkdir(parents=True)
    other = {"type": "command", "command": "echo user-hook", "timeout": 10}
    config_path.write_text(json.dumps({"description": "keep me", "hooks": {
        "PreToolUse": [{"matcher": "^Bash$", "hooks": [other]}]}}))
    assert configure("install") == "installed"
    config = json.loads(config_path.read_text())
    assert config["description"] == "keep me"
    assert set(config["hooks"]) == {"UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop"}
    assert config["hooks"]["PreToolUse"][0] == {"matcher": "^Bash$", "hooks": [other]}
    assert configure("install") == "installed"
    assert json.loads(config_path.read_text()) == config, "Repeated generation must not duplicate handlers"
    with zipfile.ZipFile(archive) as package:
        assert "plugin.json" in package.namelist(), "Manifest must be at archive root"
        assert "com.doubao/hooks/scripts/agent-lamp-hook" in package.namelist()
        assert json.loads(package.read("plugin.json"))["name"] == "cat-light"
        assert json.loads(package.read("com.doubao/hooks/hooks.json")) == config
        extracted = home / "extracted plugin with spaces"
        package.extractall(extracted)
        # Python's extraction does not restore Unix execute permissions.
        embedded = extracted / "com.doubao/hooks/scripts/agent-lamp-hook"
        embedded.chmod(0o700)
        # The plugin ships a shell launcher, not the Mach-O helper: Doubao quarantines
        # imported plugin files and Gatekeeper would block a quarantined ad-hoc binary.
        assert embedded.read_bytes().startswith(b"#!/bin/sh"), "Plugin must ship a shell launcher"
        assert b"Mach-O" not in embedded.read_bytes()[:4096]
        command = config["hooks"]["UserPromptSubmit"][0]["hooks"][0]["command"]
        result = subprocess.run(["/bin/sh", "-c", command], input=json.dumps(dict(
            session_id="embedded-session", hook_event_name="UserPromptSubmit", **doubao,
        )).encode(), cwd="/", env=dict(environment, PLUGIN_ROOT=str(extracted)),
                                capture_output=True, check=True)
        assert result.stdout == b"", "Hooks must not inject protocol output"
        assert len(sessions("doubao")) == 1
    archive.unlink()
    assert configure("state") == "partial"
    assert configure("install") == "installed"
    config_path.write_text("not json")
    assert configure("state") == "unreadable"
    result = subprocess.run([str(driver), "install"], env=config_environment, capture_output=True)
    assert result.returncode != 0 and config_path.read_text() == "not json"
    config_path.write_text(json.dumps(config))
    assert configure("remove") == "absent"
    assert not archive.exists() and not (root / "doubao").exists()
    assert json.loads(config_path.read_text()) == {"description": "keep me", "hooks": {
        "PreToolUse": [{"matcher": "^Bash$", "hooks": [other]}]}}
    assert configure("remove") == "absent", "Removal must be idempotent"

print("PASS: Doubao lifecycle/package/install/remove, Trae waiting, Codex/Claude filtering, Orca exclusion")
