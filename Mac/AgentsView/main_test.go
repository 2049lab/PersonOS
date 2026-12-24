package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"go.kenn.io/agentsview/internal/parser"
)

func fixture(t *testing.T, name, records string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), name)
	if err := os.WriteFile(path, []byte(records), 0600); err != nil {
		t.Fatal(err)
	}
	return path
}

func TestNativeCodex(t *testing.T) {
	p := fixture(t, "rollout-one.jsonl", HEADER)
	r := read(request{Agent: "codex", Path: p})
	if r.State != "ok" || len(r.Sessions) != 1 || len(r.Sessions[0].Turns) != 2 || r.Sessions[0].Turns[1].Text != "yes" {
		t.Fatalf("unexpected dialogue %+v", r)
	}
	if len(activity([]string{p})[p]) != 1 {
		t.Fatal("environment or tool activity counted")
	}
	for _, marker := range []string{"subagent", "guardian_review"} {
		child := fixture(t, "rollout-other.jsonl", strings.Replace(HEADER, "\"thread_source\":\"user\"", "\"thread_source\":\""+marker+"\"", 1))
		if read(request{Agent: "codex", Path: child}).State != "skip" || len(activity([]string{child})[child]) != 0 {
			t.Fatal("child visible")
		}
	}
}
func TestClaudeText(t *testing.T) {
	file := fixture(t, "example.jsonl", CC)
	result := read(request{Agent: "claude", Path: file})
	if result.State != "ok" || len(result.Sessions) != 1 || len(result.Sessions[0].Turns) != 2 || result.Sessions[0].Turns[1].Text != "answer" {
		t.Fatalf("unexpected text %+v", result)
	}
}

const HEADER = `{"type":"session_meta","timestamp":"2026-02-24T11:33:33Z","payload":{"thread_source":"user","id":"one","source":"vscode"}}
{"type":"response_item","timestamp":"2026-02-24T11:33:34Z","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>internal</environment_context>"}]}}
{"type":"response_item","timestamp":"2026-02-24T11:33:35Z","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"hello"}]}}
{"type":"response_item","timestamp":"2026-02-24T11:33:36Z","payload":{"type":"function_call_output","output":"private"}}
{"type":"response_item","timestamp":"2026-02-24T11:33:37Z","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"yes"}]}}
`
const CC = `{"type":"user","sessionId":"sample","message":{"role":"user","content":"question"}}
{"type":"assistant","sessionId":"sample","message":{"role":"assistant","content":[{"type":"thinking","thinking":"private"},{"type":"text","text":"answer"}]}}
`

func TestBrowserDialogue(t *testing.T) {
	quoted := "Quoted:\n\n我\nNot a third turn."
	r, err := browserDialogue([]turn{{Role: "user", Text: "Hi"}, {Role: "assistant", Text: quoted}})
	if err != nil || len(r) != 2 || r[1].Text != quoted || r[0].At != nil {
		t.Fatal("browser projection changed roles or assigned a time")
	}
	for _, invalid := range []turn{{Role: "tool", Text: "private"}, {Role: "user", Text: "x", At: new(1.0)}} {
		if _, err := browserDialogue([]turn{invalid}); err == nil {
			t.Fatal("unexpected browser field")
		}
	}
}

func TestCodexImageOnly(t *testing.T) {
	p := fixture(t, "rollout-one.jsonl", HEADER+`{"type":"response_item","timestamp":"2026-02-25T11:33:35Z","payload":{"type":"message","role":"user","content":[{"type":"input_image","image_url":"data:image/png;base64,YWJj"}]}}
`)
	r := read(request{Agent: "codex", Path: p})
	if len(r.Sessions) != 1 || len(r.Sessions[0].Turns) != 3 || len(activity([]string{p})[p]) != 2 {
		t.Fatal("image-only user message lost in dialogue or daily activity")
	}
}

func TestCodexInlineImagesOnlyOnPreview(t *testing.T) {
	p := fixture(t, "rollout-one.jsonl", HEADER+`{"type":"response_item","timestamp":"2026-02-25T11:33:35Z","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"question"},{"type":"input_image","image_url":"data:image/png;base64,YWJj"},{"type":"input_image","image_url":"file:///private/skip"},{"type":"input_image","image_url":"https://example.invalid/skip"}]}}
{"type":"response_item","timestamp":"2026-02-25T11:33:36Z","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"hello"},{"type":"input_image","image_url":"data:image/png;base64,YWJj"}]}}
`)
	for _, preview := range []bool{false, true} {
		r := read(request{Agent: "codex", Path: p, Preview: preview})
		turns := r.Sessions[0].Turns
		images := turns[2].Images
		if len(images) != 3 || images[1] != "" || images[2] != "" || (images[0] != "") != preview || len(turns[3].Images) > 0 {
			t.Fatal("unexpected preview payload")
		}
	}
}

func TestHiddenImageIsNotADialogue(t *testing.T) {
	for _, m := range []parser.ParsedMessage{{IsSystem: true}, {IsSidechain: true}, {HasToolUse: true}} {
		m.Role = parser.RoleUser
		m.InputImages = []string{"data:image/png;base64,YWJj"}
		if len(dialogue([]parser.ParsedMessage{m})) != 0 {
			t.Fatal("hidden image escaped into dialogue")
		}
	}
}
