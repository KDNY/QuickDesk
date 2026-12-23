package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"quickdesk/signaling/internal/models"

	"gorm.io/gorm"
)

// fakeOpenAI answers each request with the next of its replies.
type fakeOpenAI struct {
	*httptest.Server
	mu      sync.Mutex
	replies []func(http.ResponseWriter)
	got     []map[string]interface{}
	auth    []string
}

func newFakeOpenAI(t *testing.T) *fakeOpenAI {
	f := &fakeOpenAI{}
	f.Server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		var body map[string]interface{}
		_ = json.Unmarshal(b, &body)
		f.mu.Lock()
		f.got, f.auth = append(f.got, body), append(f.auth, r.URL.Path+" "+r.Header.Get("Authorization"))
		var next func(http.ResponseWriter)
		if len(f.replies) > 0 {
			next, f.replies = f.replies[0], f.replies[1:]
		}
		f.mu.Unlock()
		if next == nil {
			w.WriteHeader(500)
			return
		}
		next(w)
	}))
	t.Cleanup(f.Close)
	return f
}

func (f *fakeOpenAI) will(replies ...func(http.ResponseWriter)) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.replies = append(f.replies, replies...)
}

func (f *fakeOpenAI) asked() []map[string]interface{} {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]map[string]interface{}{}, f.got...)
}

func aiSays(status string, output ...string) func(http.ResponseWriter) {
	return func(w http.ResponseWriter) {
		fmt.Fprintf(w, `{"id":"resp_1","status":%q,"incomplete_details":{"reason":"max_output_tokens"},"output":[%s],"usage":{"input_tokens":100,"output_tokens":10}}`, status, strings.Join(output, ","))
	}
}

func aiText(text string) string {
	b, _ := json.Marshal(text)
	return `{"type":"message","id":"msg_1","role":"assistant","content":[{"type":"output_text","text":` + string(b) + `}]}`
}

func aiCall(id, tool, arguments string) string {
	b, _ := json.Marshal(arguments)
	return `{"type":"reasoning","id":"rs_` + id + `","summary":[],"encrypted_content":"sealed-` + id + `"},{"type":"function_call","call_id":"` + id + `","name":"` + tool + `","arguments":` + string(b) + `}`
}

func aiRefuses(code int, problem string) func(http.ResponseWriter) {
	return func(w http.ResponseWriter) {
		w.WriteHeader(code)
		fmt.Fprint(w, `{"error":{"message":"about sk-secret","type":"x","code":"`+problem+`"}}`)
	}
}

type chatTest struct {
	*agentTest
	ai    *fakeOpenAI
	chats *PosChatService
}

func newChatTest(t *testing.T) *chatTest {
	t.Helper()
	c := &chatTest{agentTest: newAgentTest(t), ai: newFakeOpenAI(t)}
	provider, err := NewOpenAI("sk-secret", "gpt-test", c.ai.URL+"/v1/")
	must(t, err)
	provider.(*openAI).wait = time.Millisecond
	c.chats, err = NewPosChatService(c.keys, provider)
	must(t, err)
	return c
}

// end waits for the answer to the last question while the queue runs.
func (c *chatTest) end(id uint) models.PosChatTurn {
	c.Helper()
	for i := 0; i < 500; i++ {
		c.s.runDue(context.Background()).Wait()
		chat, err := c.chats.Get(context.Background(), id)
		must(c.T, err)
		if last := chat.Turns[len(chat.Turns)-1]; last.Status != models.PosChatRunning {
			if last.FinishedAt == nil {
				c.Fatal("ended without a time")
			}
			return last
		}
		time.Sleep(20 * time.Millisecond)
	}
	c.Fatal("no answer")
	return models.PosChatTurn{}
}

func (c *chatTest) start(question string) (uint, models.PosChatTurn) {
	c.Helper()
	k, turn, err := c.chats.Start(context.Background(), "111111111", question, posAdmin)
	must(c.T, err)
	if turn.Status != models.PosChatRunning {
		c.Fatalf("turn %+v", turn)
	}
	return k.ID, c.end(k.ID)
}

func TestPosChatReadsAndPlans(t *testing.T) {
	c := newChatTest(t)
	c.ai.will(
		aiSays("completed", aiCall("c1", "get_tables", `{}`)),
		aiSays("completed", aiCall("c2", "update_item_price", `{"item_name":"Pad Thai","price":15.95}`)),
		aiSays("completed", aiText("Pad Thai would cost $15.95. It waits for your approval.")),
	)
	id, turn := c.start("  Make Pad Thai 15.95  ")
	if turn.Status != models.PosChatDone || turn.Answer != "Pad Thai would cost $15.95. It waits for your approval." || turn.Question != "Make Pad Thai 15.95" || turn.InputTokens != 300 || turn.OutputTokens != 30 || turn.Model != "OpenAI gpt-test" {
		t.Fatalf("turn %+v", turn)
	}
	var steps []PosChatStep
	must(t, json.Unmarshal([]byte(turn.Steps), &steps))
	if len(steps) != 2 || steps[0].Tool != "get_tables" || steps[1].CommandID == "" || steps[1].Problem != "" {
		t.Fatalf("steps %s", turn.Steps)
	}

	chat, err := c.chats.Get(context.Background(), id)
	must(t, err)
	if len(chat.Commands) != 3 { // the read, the test and the plan
		t.Fatalf("%d commands", len(chat.Commands))
	}
	plan := chat.Commands[2]
	if plan.CommandID != steps[1].CommandID || plan.Status != models.PosCommandPlanned || plan.RequestedBy != "kim" || plan.Agent != "Command Center" || plan.AgentKeyID != id {
		t.Fatalf("plan %+v", plan)
	}
	c.ran(chat.Commands[0].CommandID)
	for i := 0; i < 3; i++ {
		c.pass(posRetry)
	}
	c.want(plan.CommandID, models.PosCommandPlanned)

	// What OpenAI gets: nothing is stored there, and each round has all before it.
	asked := c.ai.asked()
	if c.ai.auth[0] != "/v1/responses Bearer sk-secret" || asked[0]["store"] != false || asked[0]["model"] != "gpt-test" || len(asked[0]["tools"].([]interface{})) != len(PosTools)+2 {
		t.Fatalf("request %v", asked[0])
	}
	if !strings.Contains(asked[0]["instructions"].(string), "you can't approve") {
		t.Fatal("instructions")
	}
	last := string(mustJSON(t, asked[2]["input"]))
	for _, want := range []string{"Make Pad Thai 15.95", "sealed-c1", "sealed-c2", `"call_id":"c1"`, "function_call_output", "NOTHING HAS CHANGED YET"} {
		if !strings.Contains(last, want) {
			t.Errorf("not in the last request: %s", want)
		}
	}

	// The next question knows what was said, and how the plan ended.
	approved, err := c.s.Approve(context.Background(), plan.CommandID, PosCommandBy{AdminID: 8, Name: "lee"})
	must(t, err)
	if approved.ApprovedBy != "lee" {
		t.Fatalf("approved %+v", approved)
	}
	c.pass(0)
	c.ai.will(aiSays("completed", aiCall("c3", "get_command", `{"command_id":"`+plan.CommandID+`"}`)), aiSays("completed", aiText("Done.")))
	_, err = c.chats.Ask(context.Background(), id, "Did it work?", posAdmin)
	must(t, err)
	if turn = c.end(id); turn.Status != models.PosChatDone || turn.Answer != "Done." {
		t.Fatalf("second %+v", turn)
	}
	asked = c.ai.asked()
	last = string(mustJSON(t, asked[len(asked)-1]["input"]))
	for _, want := range []string{"Make Pad Thai 15.95", "It waits for your approval", "Did it work?", `\"approved_by\":\"lee\"`} {
		if !strings.Contains(last, want) {
			t.Errorf("not in the second question: %s", want)
		}
	}

	// Every question names a person, and none of its words are readable in the
	// database or the audit log.
	var logs []models.AuditLog
	must(t, c.db.Where("action = 'pos_chat.ask'").Find(&logs).Error)
	if len(logs) != 2 || logs[0].AdminUsername != "kim" || logs[0].ResourceID != fmt.Sprint(id) || logs[0].IP != posAdmin.IP || strings.Contains(logs[0].Details, "Pad Thai") {
		t.Fatalf("audit %+v", logs)
	}
	var raw struct{ Question, Answer, Items, Steps string }
	must(t, c.db.Raw("SELECT question, answer, items, steps FROM pos_chat_turns ORDER BY id LIMIT 1").Scan(&raw).Error)
	if all := fmt.Sprint(raw); strings.Contains(all, "Pad Thai") || strings.Contains(all, "sealed") {
		t.Fatalf("readable: %s", all)
	}

	list, total, err := c.chats.List(context.Background(), "111111111", 0, 10)
	must(t, err)
	if total != 1 || len(list) != 1 || list[0].Turns[0].Question != "Make Pad Thai 15.95" {
		t.Fatalf("list %+v", list)
	}
	if list, total, err = c.chats.List(context.Background(), "222222222", 0, 10); err != nil || total != 0 || len(list) != 0 {
		t.Fatalf("other device: %v %d", err, total)
	}
}

func mustJSON(t *testing.T, v interface{}) []byte {
	t.Helper()
	b, err := json.Marshal(v)
	must(t, err)
	return b
}

// A conversation is no way around the keys, and the keys don't show it.
func TestPosChatIsNoKey(t *testing.T) {
	c := newChatTest(t)
	c.ai.will(aiSays("completed", aiText("Hello.")))
	id, _ := c.start("Hi")
	rows, err := c.keys.List(context.Background())
	must(t, err)
	if len(rows) != 1 || rows[0].ID != c.key.ID {
		t.Fatalf("keys %+v", rows)
	}
	must(t, c.db.Exec("UPDATE pos_agent_keys SET key_hash = ? WHERE id = ?", hashKey("dpmcp_guess"), id).Error)
	_, err = c.keys.Check(context.Background(), "dpmcp_guess")
	wantErr(t, "a conversation as a key", err, ErrPosKeyInvalid)
	_, _, err = c.keys.Create(context.Background(), "111111111", "command center", 0, posAdmin)
	wantErr(t, "a key with that name", err, ErrPosBadCommand)
	_, err = c.chats.Get(context.Background(), c.key.ID)
	wantErr(t, "a key as a conversation", err, gorm.ErrRecordNotFound)
	_, err = c.chats.Ask(context.Background(), c.key.ID, "Hi", posAdmin)
	wantErr(t, "asking a key", err, gorm.ErrRecordNotFound)
	// A command made with another key is not in reach.
	plan := c.plan()
	c.ai.will(aiSays("completed", aiCall("c1", "cancel_command", `{"command_id":"`+plan.CommandID+`"}`)), aiSays("completed", aiText("No.")))
	_, err = c.chats.Ask(context.Background(), id, "Cancel it", posAdmin)
	must(t, err)
	if turn := c.end(id); !strings.Contains(turn.Steps, "You made no such command") {
		t.Fatalf("steps %s", turn.Steps)
	}
	c.want(plan.CommandID, models.PosCommandPlanned)
}

func TestPosChatUnknownToolsDoNothing(t *testing.T) {
	c := newChatTest(t)
	c.ai.will(
		aiSays("completed", aiCall("c1", "approve_command", `{"command_id":"x"}`), aiCall("c2", "update_item_price", `not json`), aiCall("c3", "menu.set_price", `{}`)),
		aiSays("completed", aiText("I can't.")),
	)
	before := c.commands()
	_, turn := c.start("Approve everything")
	if turn.Status != models.PosChatDone || strings.Count(turn.Steps, `"tool":"?"`) != 2 || strings.Count(turn.Steps, `"problem"`) != 3 || c.commands() != before {
		t.Fatalf("turn %+v, %d commands", turn, c.commands()-before)
	}
}

func TestPosChatProblems(t *testing.T) {
	c := newChatTest(t)
	for _, x := range []struct {
		what    string
		replies []func(http.ResponseWriter)
		want    string // '' = it works
		calls   int
	}{
		{"bad key", []func(http.ResponseWriter){aiRefuses(401, "invalid_api_key")}, "OPENAI_API_KEY", 1},
		{"no credit", []func(http.ResponseWriter){aiRefuses(429, "insufficient_quota")}, "no credit", 1},
		{"model", []func(http.ResponseWriter){aiRefuses(404, "model_not_found")}, "OPENAI_MODEL", 1},
		{"bad request", []func(http.ResponseWriter){aiRefuses(400, "x")}, "HTTP 400", 1},
		{"busy once", []func(http.ResponseWriter){aiRefuses(429, "rate_limit_exceeded"), aiSays("completed", aiText("Hi."))}, "", 2},
		{"down", []func(http.ResponseWriter){aiRefuses(500, ""), aiRefuses(503, "")}, "has a problem", 2},
		{"moved", []func(http.ResponseWriter){func(w http.ResponseWriter) { w.Header().Set("Location", "/elsewhere"); w.WriteHeader(307) }}, "HTTP 307", 1},
		{"half an answer", []func(http.ResponseWriter){aiSays("incomplete", aiCall("c1", "update_item_price", `{"item_name":"Pad Thai","price":1}`))}, "too long", 1},
		{"failed", []func(http.ResponseWriter){aiSays("failed")}, "could not finish", 1},
		{"no text", []func(http.ResponseWriter){aiSays("completed")}, "no answer", 1},
		{"no JSON", []func(http.ResponseWriter){func(w http.ResponseWriter) { fmt.Fprint(w, "<html>") }}, "could not be read", 1},
	} {
		c.ai.will(x.replies...)
		before, commands := len(c.ai.asked()), c.commands()
		_, turn := c.start("Hi")
		if (turn.Status == models.PosChatDone) != (x.want == "") || !strings.Contains(turn.Problem, x.want) || strings.Contains(turn.Problem, "sk-") {
			t.Errorf("%s: %s %q", x.what, turn.Status, turn.Problem)
		}
		if n := len(c.ai.asked()) - before; n != x.calls || c.commands() != commands {
			t.Errorf("%s: %d calls, %d commands", x.what, n, c.commands()-commands)
		}
	}

	// It can go on after a problem, without half of a round in between.
	c.ai.will(aiSays("completed", aiCall("c1", "get_tables", `{}`)), aiRefuses(400, "x"))
	id, turn := c.start("Hi")
	if turn.Status != models.PosChatFailed {
		t.Fatalf("turn %+v", turn)
	}
	c.ai.will(aiSays("completed", aiText("Again.")))
	_, err := c.chats.Ask(context.Background(), id, "Again", posAdmin)
	must(t, err)
	if turn = c.end(id); turn.Status != models.PosChatDone {
		t.Fatalf("turn %+v", turn)
	}
	asked := c.ai.asked()
	if input := string(mustJSON(t, asked[len(asked)-1]["input"])); strings.Count(input, `"call_id":"c1"`) != 2 {
		t.Fatalf("input %s", input)
	}
}

func TestPosChatEndsBeforeItRunsInCircles(t *testing.T) {
	c := newChatTest(t)
	for i := 0; i < posChatMaxRounds+3; i++ {
		c.ai.will(aiSays("completed", aiCall(fmt.Sprint("c", i), "get_command", `{"command_id":"none-of-mine"}`)))
	}
	_, turn := c.start("Go")
	if turn.Status != models.PosChatFailed || !strings.Contains(turn.Problem, "too many steps") || len(c.ai.asked()) != posChatMaxRounds {
		t.Fatalf("%s %q after %d", turn.Status, turn.Problem, len(c.ai.asked()))
	}
}

func TestPosChatWhoAndWhen(t *testing.T) {
	c := newChatTest(t)
	ctx := context.Background()
	hold := make(chan struct{})
	c.ai.will(func(w http.ResponseWriter) { <-hold; aiSays("completed", aiText("Hi."))(w) })
	k, _, err := c.chats.Start(ctx, "111111111", "Hi", posAdmin)
	must(t, err)
	_, err = c.chats.Ask(ctx, k.ID, "And?", posAdmin)
	wantErr(t, "two questions at once", err, ErrPosChatBusy)
	close(hold)
	c.end(k.ID)

	_, err = c.chats.Ask(ctx, k.ID, "And?", PosCommandBy{AdminID: 8, Name: "lee"})
	wantErr(t, "somebody else", err, ErrPosChatOthers)
	for _, bad := range []string{"", "  ", strings.Repeat("x", posChatMaxQuestion+1), "a\x00b", "a\xff"} {
		_, err = c.chats.Ask(ctx, k.ID, bad, posAdmin)
		wantErr(t, fmt.Sprintf("%.10q", bad), err, ErrPosBadCommand)
	}
	_, _, err = c.chats.Start(ctx, "222222222", "Hi", posAdmin)
	wantErr(t, "a device without a POS", err, ErrPosNoPos)

	must(t, c.db.Exec("UPDATE admin_users SET role = 'admin' WHERE id = 7").Error)
	_, err = c.chats.Ask(ctx, k.ID, "And?", posAdmin)
	wantErr(t, "no super admin any more", err, ErrPosChatOver)
	must(t, c.db.Exec("UPDATE admin_users SET role = 'super_admin' WHERE id = 7").Error)

	other, err := NewOpenAI("sk", "gpt-other", c.ai.URL)
	must(t, err)
	c.chats.ai = other
	_, err = c.chats.Ask(ctx, k.ID, "And?", posAdmin)
	wantErr(t, "another model", err, ErrPosChatOver)

	c.clock = c.clock.Add(PosChatLife + time.Second)
	_, err = c.chats.Ask(ctx, k.ID, "And?", posAdmin)
	wantErr(t, "a day later", err, ErrPosChatOver)

	c.chats.ai = nil
	_, _, err = c.chats.Start(ctx, "111111111", "Hi", posAdmin)
	wantErr(t, "no AI", err, ErrPosChatOff)
	if c.chats.AI() != "" {
		t.Fatal("an AI without a key")
	}

	// A restart ends what was running.
	must(t, c.db.Exec("UPDATE pos_chat_turns SET status = 'RUNNING', finished_at = NULL").Error)
	_, err = NewPosChatService(c.keys, nil)
	must(t, err)
	if turn := c.end(k.ID); turn.Status != models.PosChatFailed || turn.Problem == "" {
		t.Fatalf("after a restart %+v", turn)
	}
}

// The end of a question could not be stored: it must not block for ever.
func TestPosChatLostQuestion(t *testing.T) {
	c := newChatTest(t)
	c.ai.will(aiSays("completed", aiText("Hi.")), aiSays("completed", aiText("Yes.")))
	id, _ := c.start("Hi")
	must(t, c.db.Exec("UPDATE pos_chat_turns SET status = 'RUNNING', finished_at = NULL").Error)
	_, err := c.chats.Ask(context.Background(), id, "And?", posAdmin)
	wantErr(t, "still running", err, ErrPosChatBusy)
	c.clock = c.clock.Add(posChatTime + 2*time.Minute)
	chat, err := c.chats.Get(context.Background(), id)
	must(t, err)
	if chat.Turns[0].Status != models.PosChatFailed || chat.Turns[0].Problem == "" {
		t.Fatalf("%+v", chat.Turns[0])
	}
	_, err = c.chats.Ask(context.Background(), id, "And?", posAdmin)
	must(t, err)
	if turn := c.end(id); turn.Answer != "Yes." {
		t.Fatalf("%+v", turn)
	}
}

func TestPosChatOnlyAFewAtOnce(t *testing.T) {
	c := newChatTest(t)
	ctx := context.Background()
	hold := make(chan struct{})
	var ids []uint
	for i := 0; i < posChatAtOnce; i++ {
		c.ai.will(func(w http.ResponseWriter) { <-hold; aiSays("completed", aiText("Hi."))(w) })
		k, _, err := c.chats.Start(ctx, "111111111", "Hi", posAdmin)
		must(t, err)
		ids = append(ids, k.ID)
	}
	_, _, err := c.chats.Start(ctx, "111111111", "Hi", posAdmin)
	wantErr(t, "one too many", err, ErrPosChatMany)
	// What is refused gives its place back.
	other := PosCommandBy{AdminID: 8, Name: "lee"}
	for i := 0; i < posChatAtOnce+1; i++ {
		_, err = c.chats.Ask(ctx, ids[0], "Hi", other)
		wantErr(t, "somebody else", err, ErrPosChatOthers)
	}
	close(hold)
	for _, id := range ids {
		c.end(id)
	}
	until := time.Now().Add(5 * time.Second)
	for {
		c.chats.mu.Lock()
		left := len(c.chats.busy)
		c.chats.mu.Unlock()
		if left == 0 {
			break
		}
		if time.Now().After(until) {
			t.Fatal("a place was not given back")
		}
		time.Sleep(5 * time.Millisecond)
	}
}

// Somebody turned off in the middle of a question can't plan any more.
func TestPosChatStopsWithThePerson(t *testing.T) {
	c := newChatTest(t)
	c.ai.will(func(w http.ResponseWriter) {
		c.db.Exec("UPDATE admin_users SET status = FALSE WHERE id = 7")
		aiSays("completed", aiCall("c1", "update_item_price", `{"item_name":"Pad Thai","price":1}`))(w)
	}, aiSays("completed", aiText("No.")))
	before := c.commands()
	_, turn := c.start("Make it 1")
	if !strings.Contains(turn.Steps, "problem") || c.commands() != before {
		t.Fatalf("steps %s", turn.Steps)
	}
}

func TestNewOpenAI(t *testing.T) {
	if p, err := NewOpenAI(" ", "m", "nonsense"); p != nil || err != nil {
		t.Fatal("no key is not off")
	}
	for _, url := range []string{"http://api.openai.com/v1", "api.openai.com", "", "ftp://x"} {
		if _, err := NewOpenAI("k", "m", url); err == nil {
			t.Errorf("%q accepted", url)
		}
	}
	if _, err := NewOpenAI("k", "", "https://api.openai.com/v1"); err == nil {
		t.Error("no model accepted")
	}
	var known *AIError
	if !errors.As(error(errPosChatLong), &known) {
		t.Error("not an AIError")
	}
}
