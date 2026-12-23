package handler

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/service"

	"github.com/alicebob/miniredis/v2"
	"github.com/gin-gonic/gin"
	"github.com/modelcontextprotocol/go-sdk/mcp"
	"github.com/redis/go-redis/v9"
)

// mcpPOS is a POS that does whatever it is told.
type mcpPOS struct{ ran chan string }

func (p *mcpPOS) HostConnected(string) bool { return true }

func (p *mcpPOS) AskHost(_ context.Context, _ string, request string) (string, error) {
	var outer struct {
		Payload []byte `json:"payload"`
	}
	_ = json.Unmarshal([]byte(request), &outer)
	var r struct {
		Request string `json:"request"`
		Command string `json:"command"`
	}
	_ = json.Unmarshal(outer.Payload, &r)
	var c struct {
		ID     string          `json:"command_id"`
		Action string          `json:"action"`
		Params json.RawMessage `json:"parameters"`
	}
	_ = json.Unmarshal([]byte(r.Command), &c)
	answer := gin.H{"command_id": c.ID, "tablet_time": time.Now().UnixMilli()}
	switch r.Request {
	case "dry_run":
		answer["status"], answer["message"] = "VALIDATED", "Pad Thai: 14.95 to 15.95"
	case "run":
		answer["status"], answer["message"] = "SUCCEEDED", "done"
		answer["result"] = gin.H{"got": c.Params}
		p.ran <- c.Action
	default:
		answer = gin.H{"status": "REJECTED", "error": "NOT_FOUND", "message": "none", "tablet_time": time.Now().UnixMilli()}
	}
	return string(mustMarshal(answer)), nil
}

type mcpTest struct {
	*testing.T
	*signalServer
	commands *service.PosCommandService
	keys     *service.PosAgentKeyService
	pos      *mcpPOS
	url      string
	key      string
}

func newMCPTest(t *testing.T) *mcpTest {
	t.Helper()
	s := newSignalServer(t)
	check := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	check(s.db.Exec(`UPDATE devices SET pos_restaurant_id = 'rest-1', pos_device_id = 'pos-1', pos_remote_commands = TRUE`).Error)
	check(s.db.Exec(`INSERT INTO admin_users (id, username, password, role) VALUES (7, 'kim', 'x', 'super_admin')`).Error)
	private, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	check(err)
	der, err := x509.MarshalPKCS8PrivateKey(private)
	check(err)
	signer, err := service.NewPosCommandSigner("k1", base64.StdEncoding.EncodeToString(der))
	check(err)
	businesses, err := service.NewBusinessService(s.db, service.NewSessionRecordingService(s.db), "home-key")
	check(err)
	m := &mcpTest{T: t, signalServer: s, pos: &mcpPOS{ran: make(chan string, 10)}}
	m.commands = service.NewPosCommandService(s.db, businesses, signer, m.pos)
	rdb := redis.NewClient(&redis.Options{Addr: miniredis.RunT(t).Addr()})
	m.keys = service.NewPosAgentKeyService(s.db, m.commands, service.NewRateLimitService(rdb))
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() { defer close(done); m.commands.Run(ctx) }()
	t.Cleanup(func() { cancel(); <-done })
	_, m.key, err = m.keys.Create(ctx, "111111111", "Claude", 0, service.PosCommandBy{AdminID: 7, Name: "kim"})
	check(err)
	router := gin.New()
	router.Any("/v1/mcp", NewPosMCPHandler(m.keys, "test").Handle)
	server := httptest.NewServer(router)
	t.Cleanup(server.Close)
	m.url = server.URL + "/v1/mcp"
	return m
}

type withKey struct{ key string }

func (w withKey) RoundTrip(r *http.Request) (*http.Response, error) {
	r = r.Clone(r.Context())
	r.Header.Set("Authorization", "Bearer "+w.key)
	return http.DefaultTransport.RoundTrip(r)
}

func (m *mcpTest) client() *mcp.ClientSession {
	m.T.Helper()
	c := mcp.NewClient(&mcp.Implementation{Name: "test", Version: "1"}, nil)
	session, err := c.Connect(context.Background(), &mcp.StreamableClientTransport{Endpoint: m.url, HTTPClient: &http.Client{Transport: withKey{m.key}}}, nil)
	if err != nil {
		m.T.Fatal(err)
	}
	m.T.Cleanup(func() { _ = session.Close() })
	return session
}

func (m *mcpTest) call(session *mcp.ClientSession, tool string, args map[string]any) (map[string]any, bool) {
	m.T.Helper()
	r, err := session.CallTool(context.Background(), &mcp.CallToolParams{Name: tool, Arguments: args})
	if err != nil {
		m.T.Fatal(err)
	}
	var out map[string]any
	if err := json.Unmarshal([]byte(r.Content[0].(*mcp.TextContent).Text), &out); err != nil {
		m.T.Fatal(err)
	}
	return out, r.IsError
}

func TestPosMCPTools(t *testing.T) {
	m := newMCPTest(t)
	list, err := m.client().ListTools(context.Background(), nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(list.Tools) != len(service.PosTools)+2 {
		t.Fatalf("%d tools", len(list.Tools))
	}
	changes := map[string]bool{}
	for _, tool := range service.PosTools {
		changes[tool.Action] = tool.ChangesData
	}
	for _, tool := range list.Tools {
		schema := string(mustMarshal(tool.InputSchema))
		wantDry := changes[tool.Name]
		if strings.Contains(schema, `"dry_run"`) != wantDry {
			t.Errorf("%s: dry_run in %s", tool.Name, schema)
		}
		if tool.Annotations.ReadOnlyHint == (wantDry || tool.Name == "cancel_command") {
			t.Errorf("%s: read only %v", tool.Name, tool.Annotations.ReadOnlyHint)
		}
		if d := tool.Annotations.DestructiveHint; (d != nil && !*d) != (tool.Name == "cancel_command") {
			t.Errorf("%s: not destructive", tool.Name)
		}
		for _, no := range []string{"shell", "sql", "exec", "pay", "refund", "stop"} {
			if strings.Contains(tool.Name, no) {
				t.Errorf("tool %s", tool.Name)
			}
		}
	}
}

func TestPosMCPReadPlanApprove(t *testing.T) {
	m := newMCPTest(t)
	session := m.client()
	out, bad := m.call(session, "get_tables", map[string]any{"status": "open"})
	if bad || out["status"] != "SUCCEEDED" || out["result"].(map[string]any)["got"].(map[string]any)["status"] != "open" {
		t.Fatalf("read: %v", out)
	}
	if ran := <-m.pos.ran; ran != "get_tables" {
		t.Fatalf("ran %s", ran)
	}

	args := map[string]any{"item_name": "Pad Thai", "price": 15.95, "dry_run": true}
	out, bad = m.call(session, "update_item_price", args)
	if bad || out["status"] != "SUCCEEDED" || out["dry_run"] != true || !strings.Contains(out["message"].(string), "Nothing has changed") {
		t.Fatalf("dry run: %v", out)
	}
	delete(args, "dry_run")
	out, bad = m.call(session, "update_item_price", args)
	if bad || out["status"] != "PLANNED" || out["final"] != false || out["details"] != "Pad Thai: 14.95 to 15.95" || !strings.Contains(out["message"].(string), "NOTHING HAS CHANGED YET") {
		t.Fatalf("plan: %v", out)
	}
	time.Sleep(2500 * time.Millisecond)
	if len(m.pos.ran) != 0 {
		t.Fatal("a plan ran without approval")
	}
	id := out["command_id"].(string)
	if _, err := m.commands.Approve(context.Background(), id, service.PosCommandBy{AdminID: 7, Name: "kim"}); err != nil {
		t.Fatal(err)
	}
	if ran := <-m.pos.ran; ran != "update_item_price" {
		t.Fatalf("ran %s", ran)
	}
	m.until("the end", func() bool {
		out, _ = m.call(session, "get_command", map[string]any{"command_id": id})
		return out["status"] == "SUCCEEDED"
	})
	got := out["result"].(map[string]any)["got"].(map[string]any)
	if out["approved_by"] != "kim" || got["dry_run"] != nil || got["price"] != 15.95 {
		t.Fatalf("end: %v", out)
	}
	for tool, args := range map[string]map[string]any{
		"get_command": {"command_id": "no-such-command"}, "cancel_command": {}, "update_item_price": {"dry_run": "yes"},
	} {
		if out, bad := m.call(session, tool, args); !bad || out["error"] == nil {
			t.Errorf("%s: %v", tool, out)
		}
	}
}

func TestPosMCPSignIn(t *testing.T) {
	m := newMCPTest(t)
	body := `{"jsonrpc":"2.0","id":1,"method":"tools/list"}`
	do := func(method, url, body string, headers ...string) (int, string) {
		t.Helper()
		r, _ := http.NewRequest(method, url, bytes.NewBufferString(body))
		r.Header.Set("Content-Type", "application/json")
		r.Header.Set("Accept", "application/json, text/event-stream")
		for i := 0; i < len(headers); i += 2 {
			r.Header.Set(headers[i], headers[i+1])
		}
		res, err := http.DefaultClient.Do(r)
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		b, _ := io.ReadAll(res.Body)
		return res.StatusCode, string(b)
	}
	for _, c := range []struct {
		what   string
		url    string
		header []string
		want   int
	}{
		{"with the key", m.url, []string{"Authorization", "Bearer " + m.key}, 200},
		{"nothing", m.url, nil, 401},
		{"wrong key", m.url, []string{"Authorization", "Bearer dpmcp_x"}, 401},
		{"key in the address", m.url + "?token=" + m.key, nil, 401},
		{"key as API key", m.url, []string{"X-API-Key", m.key}, 401},
		{"from a web page", m.url, []string{"Authorization", "Bearer " + m.key, "Origin", "https://evil.example"}, 403},
		{"from a web page", m.url, []string{"Authorization", "Bearer " + m.key, "Origin", "null"}, 403},
	} {
		if code, text := do("POST", c.url, body, c.header...); code != c.want || strings.Contains(text, m.key) {
			t.Errorf("%s: %d %.200s", c.what, code, text)
		}
	}
	if code, _ := do("POST", m.url, `{"a":"`+strings.Repeat("x", 300*1024)+`"}`, "Authorization", "Bearer "+m.key); code < 400 || code >= 500 {
		t.Errorf("a huge request: %d", code)
	}
	if code, _ := do("GET", m.url, "", "Authorization", "Bearer "+m.key); code != 405 {
		t.Errorf("GET: %d", code)
	}
	if err := m.db.Exec("UPDATE admin_users SET status = FALSE").Error; err != nil {
		t.Fatal(err)
	}
	if code, _ := do("POST", m.url, body, "Authorization", "Bearer "+m.key); code != 401 {
		t.Errorf("administrator turned off: %d", code)
	}
}

// signIn does what AdminAuth.Required does for a super admin.
func signIn(c *gin.Context, id uint) {
	c.Set("auth.admin_id", id)
	c.Set("auth.admin", &models.AdminUser{ID: id, Username: "kim", Role: models.RoleSuperAdmin})
}

// Admins approve; a key can't, and the endpoints of the key service work.
func TestPosAgentKeyEndpoints(t *testing.T) {
	m := newMCPTest(t)
	h := NewAdminPosCommandsHandler(m.commands, m.keys)
	router := gin.New()
	router.Use(func(c *gin.Context) { signIn(c, 7) })
	router.POST("/pos-agent-keys", h.CreateKey)
	router.GET("/pos-agent-keys", h.ListKeys)
	router.POST("/pos-agent-keys/:key_id/revoke", h.RevokeKey)
	router.POST("/pos-commands/:command_id/approve", h.Approve)
	do := func(method, path, body string, want int) map[string]any {
		t.Helper()
		w := httptest.NewRecorder()
		router.ServeHTTP(w, httptest.NewRequest(method, path, strings.NewReader(body)))
		if w.Code != want {
			t.Fatalf("%s %s: %d %s", method, path, w.Code, w.Body)
		}
		var out map[string]any
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return out
	}
	made := do("POST", "/pos-agent-keys", `{"device_id":"111111111","name":"GPT","expires_days":7}`, 201)
	key, _ := made["key"].(string)
	if !strings.HasPrefix(key, "dpmcp_") {
		t.Fatalf("made %v", made)
	}
	list := string(mustMarshal(do("GET", "/pos-agent-keys", "", 200)))
	if strings.Contains(list, key) || strings.Contains(list, "hash") || !strings.Contains(list, `"GPT"`) {
		t.Fatalf("list %s", list)
	}
	var row models.PosAgentKey
	if err := m.db.Where("name = 'GPT'").First(&row).Error; err != nil {
		t.Fatal(err)
	}
	do("POST", "/pos-agent-keys/2/revoke", "", 200)
	if _, err := m.keys.Check(context.Background(), key); err == nil {
		t.Fatal("a revoked key works")
	}
	do("POST", "/pos-agent-keys/99/revoke", "", 404)
	do("POST", "/pos-agent-keys", `{"device_id":"111111111","name":""}`, 400)
	do("POST", "/pos-commands/none/approve", "", 404)
}

// oneAnswerAI plans a price and then says so.
type oneAnswerAI struct{}

func (oneAnswerAI) Name() string                                         { return "Test ai" }
func (oneAnswerAI) Question(text string) json.RawMessage                 { return mustMarshal(text) }
func (oneAnswerAI) Result(_ service.AICall, text string) json.RawMessage { return mustMarshal(text) }
func (oneAnswerAI) Reply(_ context.Context, _ string, _ []service.PosAgentTool, items []json.RawMessage) (service.AIReply, error) {
	if len(items) == 1 {
		return service.AIReply{Calls: []service.AICall{{ID: "1", Tool: "update_item_price", Arguments: json.RawMessage(`{"item_name":"Pad Thai","price":15.95}`)}}}, nil
	}
	return service.AIReply{Text: "Planned."}, nil
}

func TestPosChatEndpoints(t *testing.T) {
	m := newMCPTest(t)
	chats, err := service.NewPosChatService(m.keys, oneAnswerAI{})
	if err != nil {
		t.Fatal(err)
	}
	admin := uint(7)
	h, commands := NewAdminPosChatsHandler(chats), NewAdminPosCommandsHandler(m.commands, m.keys)
	router := gin.New()
	router.Use(func(c *gin.Context) { signIn(c, admin) })
	router.GET("/pos-chats", h.List)
	router.POST("/pos-chats", h.Start)
	router.GET("/pos-chats/:chat_id", h.Get)
	router.POST("/pos-chats/:chat_id/questions", h.Ask)
	router.GET("/pos-commands", commands.List)
	do := func(method, path, body string, want int) map[string]any {
		t.Helper()
		w := httptest.NewRecorder()
		router.ServeHTTP(w, httptest.NewRequest(method, path, strings.NewReader(body)))
		if w.Code != want {
			t.Fatalf("%s %s: %d %s", method, path, w.Code, w.Body)
		}
		var out map[string]any
		_ = json.Unmarshal(w.Body.Bytes(), &out)
		return out
	}
	made := do("POST", "/pos-chats", `{"device_id":"111111111","question":"Pad Thai to 15.95"}`, 202)
	path := "/pos-chats/" + string(mustMarshal(made["id"]))
	var chat map[string]any
	m.until("the answer", func() bool {
		chat = do("GET", path, "", 200)
		return chat["questions"].([]any)[0].(map[string]any)["status"] == "DONE"
	})
	list := chat["commands"].([]any)
	plan := list[len(list)-1].(map[string]any)
	if plan["status"] != "PLANNED" || plan["message"] != "Pad Thai: 14.95 to 15.95" || plan["title"] == "" || plan["changes_data"] != true || plan["parameters"].(map[string]any)["price"] != 15.95 {
		t.Fatalf("plan %v", plan)
	}
	if strings.Contains(string(mustMarshal(chat)), "items") {
		t.Fatal("what the AI keeps is shown")
	}
	all := do("GET", "/pos-chats?device_id=111111111", "", 200)
	if item := all["items"].([]any)[0].(map[string]any); all["ai"] != "Test ai" || item["first_question"] != "Pad Thai to 15.95" || item["admin"] != "kim" {
		t.Fatalf("list %v", all)
	}
	if got := do("GET", "/pos-commands?status=PLANNED&agent_key_id="+string(mustMarshal(made["id"])), "", 200); len(got["items"].([]any)) != 1 {
		t.Fatalf("plans %v", got)
	}
	do("GET", "/pos-chats/1", "", 404) // that is the key of the test
	do("GET", "/pos-chats/99", "", 404)
	do("POST", "/pos-chats", `{"device_id":"999999999","question":"Hi"}`, 404)
	do("POST", path+"/questions", `{"question":""}`, 400)
	admin = 8
	do("POST", path+"/questions", `{"question":"Hi"}`, 403)
}
