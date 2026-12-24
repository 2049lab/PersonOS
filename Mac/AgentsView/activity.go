package main

import (
	"bufio"
	"bytes"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/klauspost/compress/zstd"
	"github.com/tidwall/gjson"
)

type header struct {
	id                     string
	hidden, legacy, events bool
	start                  *float64
}

func timestamp(v gjson.Result) *float64 {
	if n, err := strconv.ParseFloat(v.String(), 64); err == nil && n > 0 && n < 253402300800000 {
		if n > 1e11 {
			n /= 1000
		}
		return &n
	}
	t, err := time.Parse(time.RFC3339Nano, v.String())
	if err != nil {
		return nil
	}
	return seconds(t)
}

func lines(path string, visit func([]byte) bool) error {
	f, err := os.Open(path)
	if err != nil {
		return err
	}
	defer f.Close()
	var input io.Reader = f
	if strings.HasSuffix(path, ".zst") || strings.HasSuffix(path, ".zstd") {
		d, err := zstd.NewReader(f, zstd.WithDecoderConcurrency(1))
		if err != nil {
			return err
		}
		defer d.Close()
		input = d
	}
	scanner := bufio.NewScanner(input)
	scanner.Buffer(make([]byte, 128*1024), 32*1024*1024)
	for scanner.Scan() {
		if !visit(scanner.Bytes()) {
			break
		}
	}
	return scanner.Err()
}

func child(payload gjson.Result) bool {
	if payload.Get("source.subagent").Exists() || payload.Get("source.sub_agent").Exists() || payload.Get("source.internal").Exists() {
		return true
	}
	switch payload.Get("thread_source").Str {
	case "subagent", "sub_agent", "guardian_review", "memory_consolidation", "internal":
		return true
	}
	return false
}

func inspect(path, agent, pico string) (header, error) {
	h := header{legacy: true}
	if agent == "claude" && (strings.HasPrefix(filepath.Base(path), "agent-") || strings.Contains(path, "/subagents/")) {
		h.hidden = true
		return h, nil
	}
	n := 0
	var bad bool
	err := lines(path, func(line []byte) bool {
		if len(bytes.TrimSpace(line)) == 0 {
			return true
		}
		if !gjson.ValidBytes(line) {
			bad = true
			return false
		}
		n++
		r := gjson.ParseBytes(line)
		t := r.Get("type").Str
		p := r.Get("payload")
		if pico != "" && (strings.HasPrefix(p.Get("cwd").Str, pico+"/") || strings.HasPrefix(r.Get("cwd").Str, pico+"/")) {
			h.hidden = true
			return false
		}
		if agent == "codex" {
			if t == "session_meta" {
				if child(p) {
					h.hidden = true
					return false
				}
				h.id = p.Get("id").Str
				h.start = timestamp(p.Get("timestamp"))
				if h.start == nil {
					h.start = timestamp(r.Get("timestamp"))
				}
				h.legacy = !(p.Get("source").Exists() || p.Get("thread_source").Exists() || p.Get("cli_version").Exists() || p.Get("originator").Exists())
			}
			if t == "event_msg" && (p.Get("type").Str == "agent_message" || p.Get("type").Str == "user_message") {
				h.events = true
				return false
			}
			if t == "response_item" && p.Get("role").Str == "user" && !h.legacy {
				return false
			}
		} else if agent == "claude" {
			if id := r.Get("sessionId").Str; id != "" {
				h.id = id
				return false
			}
		} else if t == "session" {
			h.id = r.Get("id").Str
			h.start = timestamp(r.Get("createdAt"))
			if h.start == nil {
				h.start = timestamp(r.Get("timestamp"))
			}
			h.legacy = !r.Get("version").Exists() && !r.Get("seq").Exists()
			return false
		}
		return n < 32
	})
	if bad {
		return h, errors.New("invalid header")
	}
	return h, err
}

// Only message times leave this process. The index never stores conversation bodies.
func activity(files []string) map[string][]float64 {
	result := make(map[string][]float64)
	jobs := make(chan string)
	var mu sync.Mutex
	var wg sync.WaitGroup
	for i := 0; i < 2; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for path := range jobs {
				if !safeFile(path) {
					continue
				}
				var times []float64
				err := lines(path, func(line []byte) bool {
					if !bytes.Contains(line, []byte("\"user\"")) && !bytes.Contains(line, []byte("\"user_message\"")) && !bytes.Contains(line, []byte("\"session_meta\"")) {
						return true
					}
					kind := gjson.GetBytes(line, "type").Str
					if kind == "session_meta" && child(gjson.GetBytes(line, "payload")) {
						times = nil
						return false
					}
					var prompt string
					switch kind {
					case "response_item":
						if gjson.GetBytes(line, "payload.role").Str != "user" {
							return true
						}
						prompt = gjson.GetBytes(line, "payload.content.0.text").Str
						if (prompt == "" || strings.HasPrefix(strings.TrimSpace(prompt), "<image ")) &&
							gjson.GetBytes(line, `payload.content.#(type=="input_image")`).Exists() {
							prompt = "[image]"
						}
						if prompt == "" {
							prompt = gjson.GetBytes(line, "payload.content").Str
						}
					case "event_msg":
						if gjson.GetBytes(line, "payload.type").Str != "user_message" {
							return true
						}
						prompt = gjson.GetBytes(line, "payload.message").Str
					case "user":
						if gjson.GetBytes(line, "isMeta").Bool() || gjson.GetBytes(line, "isSidechain").Bool() || gjson.GetBytes(line, "isCompactSummary").Bool() {
							return true
						}
						prompt = gjson.GetBytes(line, "message.content").Str
						if prompt == "" && gjson.GetBytes(line, "message.content.0.type").Str == "text" {
							prompt = gjson.GetBytes(line, "message.content.0.text").Str
						}
					case "message":
						if gjson.GetBytes(line, "message.role").Str != "user" {
							return true
						}
						prompt = gjson.GetBytes(line, "message.content.0.text").Str
						if prompt == "" {
							prompt = gjson.GetBytes(line, "message.content").Str
						}
					case "user/message":
						if gjson.GetBytes(line, "data.delegationDepth").Int() != 0 {
							return true
						}
						prompt = gjson.GetBytes(line, "data.content").Str
						if prompt == "" {
							prompt = gjson.GetBytes(line, "data.content.0.text").Str
						}
					default:
						return true
					}
					prompt = strings.TrimSpace(prompt)
					if prompt == "" || strings.HasPrefix(prompt, "<") || strings.HasPrefix(prompt, "# AGENTS.md instructions") {
						return true
					}
					if stamp := timestamp(gjson.GetBytes(line, "timestamp")); stamp != nil {
						times = append(times, *stamp)
					}
					return true
				})
				if err == nil {
					mu.Lock()
					result[path] = append([]float64{}, times...)
					mu.Unlock()
				}
			}
		}()
	}
	for _, path := range files {
		jobs <- path
	}
	close(jobs)
	wg.Wait()
	return result
}
