// PersonOS reads a single selected transcript through pinned AgentsView providers.
// No daemon, synchronization service or second transcript database is started.
package main

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"time"

	"go.kenn.io/agentsview/internal/parser"
)

type request struct {
	Agent     string
	Preview   bool
	Path      string
	Pico      string
	Files     []string
	Selection string
	Turns     []turn
}
type turn struct {
	Role   string   `json:"role"`
	Text   string   `json:"text"`
	At     *float64 `json:"at"`
	Images []string `json:"images,omitempty"`
}
type conversation struct {
	ID      string   `json:"id"`
	Title   string   `json:"title"`
	Started *float64 `json:"started"`
	Turns   []turn   `json:"turns"`
}
type response struct {
	State    string         `json:"state"`
	Sessions []conversation `json:"sessions"`
}

func seconds(t time.Time) *float64 {
	if t.IsZero() || t.Unix() <= 0 {
		return nil
	}
	v := float64(t.Unix()) + float64(t.Nanosecond())/1e9
	return &v
}

// Reject hidden messages before handling either their text or their images.
// Mixed responses require the parser's explicit dialogue projection.
func publicText(m parser.ParsedMessage) (string, bool) {
	if m.IsSystem || m.IsSidechain || m.IsCompactBoundary || m.SourceSubtype == parser.SourceSubtypeToolResult ||
		(m.Role != parser.RoleUser && m.Role != parser.RoleAssistant) {
		return "", false
	}
	if m.DialogueText != nil {
		return *m.DialogueText, true
	}
	if m.HasThinking || m.HasToolUse || len(m.ToolCalls) > 0 || len(m.ToolResults) > 0 {
		return "", false
	}
	return m.Content, true
}

func safeFile(path string) bool {
	if !filepath.IsAbs(path) {
		return false
	}
	info, err := os.Lstat(path)
	return err == nil && info.Mode().IsRegular()
}

func read(req request) response {
	if !safeFile(req.Path) {
		return response{State: "failed"}
	}
	agent := parser.AgentType(req.Agent)
	dir := filepath.Dir(req.Path)
	ref := parser.SourceRef{DisplayPath: req.Path, ProjectHint: "local"}
	var meta header
	if agent != parser.AgentHermes {
		var err error
		meta, err = inspect(req.Path, req.Agent, req.Pico)
		if err != nil {
			return response{State: "failed"}
		}
		if meta.hidden {
			return response{State: "skip"}
		}
	}
	switch agent {
	case parser.AgentClaude, parser.AgentCodex:
		ref.Opaque = parser.MaterializedFileSource{Path: req.Path}
	case parser.AgentOpenClaw:
		dir = filepath.Dir(filepath.Dir(dir))
	case parser.AgentDeepSeekHarness:
		ref.Opaque = parser.JSONLSource{Path: req.Path}
	case parser.AgentHermes:
		if req.Selection != "" {
			ref.DisplayPath = parser.VirtualSourcePath(req.Path, req.Selection)
		}
		if filepath.Base(req.Path) != "state.db" {
			return response{State: "failed"}
		}
	default:
		return response{State: "failed"}
	}
	ctx := parser.WithoutFilesystemProjectDiscovery(context.Background())
	if agent == parser.AgentCodex && req.Preview {
		ctx = context.WithValue(ctx, parser.CodexPreviewKey{}, true)
	}
	provider, ok := parser.NewProvider(agent, parser.ProviderConfig{Roots: []string{dir}, Machine: "local"})
	if !ok {
		return response{State: "failed"}
	}
	out, err := provider.Parse(ctx, parser.ParseRequest{Source: ref, Machine: "local", ForceParse: true})
	if err != nil {
		if agent == parser.AgentHermes && strings.Contains(err.Error(), "no such column") || agent == parser.AgentDeepSeekHarness && meta.legacy {
			return response{State: "legacy"}
		}
		return response{State: "failed"}
	}
	if len(out.SourceErrors) > 0 || !out.ResultSetComplete {
		return response{State: "failed"}
	}
	result := response{State: "ok"}
	for _, entry := range out.Results {
		s := entry.Result.Session
		if s.RelationshipType == parser.RelSubagent || (agent == parser.AgentHermes && s.ParentSessionID != "") ||
			(req.Pico != "" && strings.HasPrefix(s.Cwd, req.Pico+"/")) {
			continue
		}
		if s.IsTruncated || s.MalformedLines > 0 {
			return response{State: "failed"}
		}
		id := strings.TrimPrefix(s.ID, req.Agent+":")
		if s.SourceSessionID != "" {
			id = s.SourceSessionID
		}
		if meta.id != "" && len(out.Results) == 1 {
			id = meta.id
		}
		c := conversation{ID: id, Title: s.SessionName, Started: seconds(s.StartedAt)}
		if meta.start != nil {
			c.Started = meta.start
		}
		c.Turns = dialogue(entry.Result.Messages)
		if len(c.Turns) > 0 {
			result.Sessions = append(result.Sessions, c)
		}
	}
	if len(out.Results) > 0 && len(result.Sessions) == 0 {
		for _, entry := range out.Results {
			if entry.Result.Session.RelationshipType == parser.RelSubagent {
				return response{State: "skip"}
			}
		}
	}
	if agent == parser.AgentCodex && meta.events && (meta.legacy || len(out.Results) == 0 || len(result.Sessions) == 0) {
		return response{State: "legacy"}
	}
	return result
}

func dialogue(messages []parser.ParsedMessage) []turn {
	var turns []turn
	for _, m := range messages {
		text, visible := publicText(m)
		if visible && (strings.TrimSpace(text) != "" || len(m.InputImages) > 0) {
			turns = append(turns, turn{Role: string(m.Role), Text: text, At: seconds(m.Timestamp), Images: m.InputImages})
		}
	}
	return turns
}

// The export-only provider never discovers or synchronizes a user's account.
func readChatGPT(dir string) response {
	failed := response{State: "failed"}
	info, err := os.Lstat(dir)
	if err != nil || !filepath.IsAbs(dir) || !info.IsDir() {
		return failed
	}
	provider, ok := parser.NewProvider(parser.AgentChatGPT, parser.ProviderConfig{Machine: "local"})
	reader, supported := provider.(parser.ChatGPTExportParser)
	if !ok || !supported {
		return failed
	}
	result := response{State: "ok"}
	seen := make(map[string]bool)
	err = reader.ParseChatGPTExport(dir, nil, func(entry parser.ParseResult) error {
		s := entry.Session
		id := strings.TrimPrefix(s.ID, "chatgpt:")
		if id == "" || seen[id] {
			return errors.New("missing or repeated conversation ID")
		}
		seen[id] = true
		result.Sessions = append(result.Sessions, conversation{ID: id, Title: s.SessionName, Started: seconds(s.StartedAt), Turns: dialogue(entry.Messages)})
		return nil
	})
	if err != nil {
		return failed
	}
	return result
}

// DOM adapters already have exact message boundaries. Project them without
// manufacturing a local log, tool event, or message timestamp.
func browserDialogue(turns []turn) ([]turn, error) {
	messages := make([]parser.ParsedMessage, 0, len(turns))
	for _, t := range turns {
		if (t.Role != "user" && t.Role != "assistant") || t.At != nil || strings.TrimSpace(t.Text) == "" {
			return nil, errors.New("invalid browser dialogue")
		}
		messages = append(messages, parser.ParsedMessage{Role: parser.RoleType(t.Role), Content: t.Text})
	}
	return dialogue(messages), nil
}

func run(req request) (any, error) {
	switch req.Agent {
	case "browser":
		return browserDialogue(req.Turns)
	case "chatgpt":
		return readChatGPT(req.Path), nil
	case "titles":
		if filepath.Base(req.Path) != parser.CodexSessionIndexFilename || !safeFile(req.Path) {
			return nil, errors.New("index not found")
		}
		return parser.CodexSessionIndexTitles(req.Path), nil
	case "activity":
		return activity(req.Files), nil
	default:
		return read(req), nil
	}
}

func main() {
	var req request
	if json.NewDecoder(os.Stdin).Decode(&req) != nil {
		os.Exit(2)
	}
	value, err := run(req)
	if err != nil || json.NewEncoder(os.Stdout).Encode(value) != nil {
		os.Exit(1)
	}
}
