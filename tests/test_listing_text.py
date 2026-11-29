"""What the directories show comes from files here: server.json (MCP Registry), mcpb/manifest.json (the Claude Desktop
bundle), and the plugin's manifest, marketplace entry and README. They must name every tool the server really has, and
what babelscribe is."""
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def text(rel):
    return (ROOT / rel).read_text(encoding="utf-8")


def load(rel):
    return json.loads(text(rel))


def server_tools():
    """Read from the source, so this runs without the mcp package (Python 3.9)."""
    names = re.findall(r"@srv\.tool\((?:.*\n)*?\s+(?:async )?def (\w+)\(", text("babelscribe/mcp_server.py"))
    assert len(names) >= 8 and len(names) == len(set(names))
    return set(names)


def test_the_source_is_read_right():
    from test_api_stability import MCP_TOOLS
    assert MCP_TOOLS <= server_tools()


def test_the_desktop_bundle_lists_every_tool():
    assert {t["name"] for t in load("mcpb/manifest.json")["tools"]} == server_tools()


def test_the_plugin_readme_lists_every_tool_and_says_where_text_goes():
    readme = text("plugin/README.md")
    listed = readme.split("## Tools", 1)[1].split("\n## ", 1)[0]
    assert set(re.findall(r"`([a-z_]+)`", listed)) >= server_tools()
    sends = " ".join(readme.split("- **Sends:**", 1)[1].split("\n## ", 1)[0].split())
    assert "translate_subtitles" in sends and "the model server you run on this computer" in sends
    assert "BABELSCRIBE_LLM_ALLOW_REMOTE" in sends


def test_the_registry_description_fits_and_says_what_it_is():
    said = load("server.json")["description"]
    assert len(said) <= 100, "the MCP Registry's limit: a longer one fails the publish on a tag"
    assert "Thai/Hindi accurate mode" in said and "Desktop app" in said


def test_the_bundle_and_plugin_descriptions_say_what_it_is():
    plugin = load("plugin/.claude-plugin/plugin.json")["description"]
    entry = load(".claude-plugin/marketplace.json")["plugins"][0]["description"]
    assert plugin == entry
    for said in (plugin, load("mcpb/manifest.json")["long_description"]):
        assert "desktop app" in said and "Thai and Hindi" in said
