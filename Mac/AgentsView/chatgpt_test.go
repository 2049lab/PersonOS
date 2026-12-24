package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const exportChat = `[{"conversation_id":"sample","title":"Coffee","create_time":1700000000,"current_node":"voice","mapping":{
 "root":{"message":null},
 "user":{"parent":"root","message":{"author":{"role":"user"},"create_time":1700000001,"content":{"content_type":"multimodal_text","parts":[{"content_type":"image_asset_pointer","asset_pointer":"hidden"},"“乌龙茶”"]}}},
 "other":{"parent":"user","message":{"author":{"role":"assistant"},"content":{"content_type":"text","parts":["old branch"]}}},
 "hidden":{"parent":"user","message":{"author":{"role":"assistant"},"metadata":{"is_visually_hidden_from_conversation":true},"content":{"content_type":"text","parts":["hidden"]}}},
 "reason":{"parent":"hidden","message":{"author":{"role":"assistant"},"content":{"content_type":"thoughts","thoughts":[{"content":"private"}]}}},
 "call":{"parent":"reason","message":{"author":{"role":"assistant"},"recipient":"tool","content":{"content_type":"text","parts":["hidden"]}}},
 "code":{"parent":"call","message":{"author":{"role":"assistant"},"content":{"content_type":"code","text":"hidden"}}},
 "answer":{"parent":"code","message":{"author":{"role":"assistant"},"create_time":1700000002,"content":{"content_type":"text","parts":["hello"]}}},
 "tool":{"parent":"answer","message":{"author":{"role":"tool"},"content":{"content_type":"multimodal_text","parts":["hidden"]}}},
 "voice":{"parent":"tool","message":{"author":{"role":"user"},"create_time":1700000003,"content":{"content_type":"multimodal_text","parts":[{"content_type":"audio_transcription","text":"好了"}]}}}
}}]`

func TestChatGPTExport(t *testing.T) {
	path := fixture(t, "conversations-000.json", exportChat)
	dir := filepath.Dir(path)
	write := func(name, value string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(dir, name), []byte(value), 0600); err != nil {
			t.Fatal(err)
		}
	}
	write("conversations-001.json", strings.Replace(exportChat, "sample", "second", 1))
	write("group_chats.json", "not an export")
	write("conversations-backup.json", "unselected")
	result, err := run(request{Agent: "chatgpt", Path: dir})
	r := result.(response)
	if err != nil || r.State != "ok" || len(r.Sessions) != 2 {
		t.Fatalf("export not parsed: %v %+v", err, r)
	}
	first := r.Sessions[0]
	if first.ID != "sample" || first.Title != "Coffee" || *first.Started != 1700000000 || len(first.Turns) != 3 ||
		first.Turns[0].Text != "“乌龙茶”" || first.Turns[1].Role != "assistant" || first.Turns[1].Text != "hello" ||
		first.Turns[2].Text != "〔语音转写〕好了" || *first.Turns[2].At != 1700000003 {
		t.Fatalf("bad projection: %+v", first)
	}
	write("conversations-001.json", exportChat)
	if v, _ := run(request{Agent: "chatgpt", Path: dir}); v.(response).State != "failed" {
		t.Fatal("duplicate IDs accepted")
	}
}

func TestChatGPTUnsafeExports(t *testing.T) {
	for _, parent := range []string{"missing", "voice"} {
		dir := filepath.Dir(fixture(t, "conversations.json", strings.Replace(exportChat, `"parent":"tool"`, `"parent":"`+parent+`"`, 1)))
		if v, _ := run(request{Agent: "chatgpt", Path: dir}); v.(response).State != "failed" {
			t.Fatal("invalid branch accepted")
		}
	}
	dir := t.TempDir()
	if err := os.Symlink(fixture(t, "other.json", exportChat), filepath.Join(dir, "conversations.json")); err != nil {
		t.Fatal(err)
	}
	if v, _ := run(request{Agent: "chatgpt", Path: dir}); v.(response).State != "failed" {
		t.Fatal("link followed")
	}
}
