package service

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"
	"sync"
	"testing"
	"time"

	"quickdesk/signaling/internal/models"

	"github.com/alicebob/miniredis/v2"
	"github.com/redis/go-redis/v9"
	"gorm.io/gorm"
)

type agentTest struct {
	*posTest
	keys *PosAgentKeyService
	key  *models.PosAgentKey
	text string
}

func newAgentTest(t *testing.T) *agentTest {
	t.Helper()
	p := newPosTest(t)
	must(t, p.db.Exec(`INSERT INTO admin_users (id, username, password, role) VALUES (7, 'kim', 'x', 'super_admin'), (8, 'lee', 'x', 'super_admin')`).Error)
	rdb := redis.NewClient(&redis.Options{Addr: miniredis.RunT(t).Addr()})
	a := &agentTest{posTest: p, keys: NewPosAgentKeyService(p.db, p.s, NewRateLimitService(rdb))}
	a.key, a.text = a.newKey("Claude")
	return a
}

func (a *agentTest) newKey(name string) (*models.PosAgentKey, string) {
	a.Helper()
	k, text, err := a.keys.Create(context.Background(), "111111111", name, 0, posAdmin)
	must(a.T, err)
	return k, text
}

// call runs the queue while the agent waits.
func (a *agentTest) call(k *models.PosAgentKey, action, parameters string, dryRun bool) (*models.PosCommand, error) {
	stop, done := make(chan struct{}), make(chan struct{})
	go func() {
		defer close(done)
		for {
			select {
			case <-stop:
				return
			case <-time.After(20 * time.Millisecond):
				a.s.runDue(context.Background()).Wait()
			}
		}
	}()
	row, err := a.s.RunForAgent(context.Background(), k, action, json.RawMessage(parameters), dryRun, posAdmin)
	close(stop)
	<-done
	return row, err
}

func (a *agentTest) plan() *models.PosCommand {
	a.Helper()
	row, err := a.call(a.key, "update_item_price", `{"item_name":"Pad Thai","price":15.95}`, false)
	must(a.T, err)
	if row.Status != models.PosCommandPlanned || row.DryRun || row.Message != "ok" {
		a.Fatalf("plan %+v", row)
	}
	return row
}

func (a *agentTest) commands() (n int64) {
	a.Helper()
	must(a.T, a.db.Model(&models.PosCommand{}).Count(&n).Error)
	return n
}

func TestPosToolsAreTheKnownCommands(t *testing.T) {
	reads, changes := []string{}, 0
	for _, tool := range PosTools {
		var schema struct {
			Type       string                     `json:"type"`
			Properties map[string]json.RawMessage `json:"properties"`
			More       *bool                      `json:"additionalProperties"`
		}
		must(t, json.Unmarshal(tool.Parameters, &schema))
		if schema.Type != "object" || schema.More == nil || *schema.More || tool.Title == "" || !posAction.MatchString(tool.Action) {
			t.Fatalf("tool %+v", tool)
		}
		if tool.StoreApproval != (tool.ChangesData && tool.Group == "Orders") {
			t.Fatalf("%s: store approval %v", tool.Action, tool.StoreApproval)
		}
		if tool.ChangesData {
			changes++
		} else {
			reads = append(reads, tool.Action)
		}
	}
	// Whoever adds a command here lets agents run it without anybody's approval.
	if got := fmt.Sprint(reads); got != "[find_order get_order_details get_tables get_device_status get_printer_status get_daily_sales get_item_sales]" || changes != 14 {
		t.Fatalf("reads %s, %d changes", got, changes)
	}
}

func TestPosAgentReadsAtOnce(t *testing.T) {
	a := newAgentTest(t)
	row, err := a.call(a.key, "get_tables", `{}`, false)
	must(t, err)
	if row.Status != models.PosCommandSucceeded || row.DryRun || row.Agent != "Claude" || row.RequestedBy != "kim" || row.AgentKeyID != a.key.ID {
		t.Fatalf("row %+v", row)
	}
	a.ran(row.CommandID)

	a.tablet.online = false
	before := a.commands()
	_, err = a.call(a.key, "get_tables", `{}`, false)
	wantErr(t, "offline", err, ErrPosNotDelivered)
	if a.commands() != before {
		t.Fatal("a question to a POS that is away stays in the queue")
	}
}

func TestPosAgentChangeNeedsApproval(t *testing.T) {
	a := newAgentTest(t)
	row := a.plan()
	for i := 0; i < 5; i++ {
		a.pass(posRetry)
	}
	a.want(row.CommandID, models.PosCommandPlanned)
	a.ran()

	// Asking again makes no second plan.
	if same := a.plan(); same.CommandID != row.CommandID {
		t.Fatal("a second plan for the same change")
	}

	approved, err := a.s.Approve(context.Background(), row.CommandID, PosCommandBy{AdminID: 8, Name: "lee"})
	must(t, err)
	if approved.Status != models.PosCommandQueued || approved.ApprovedBy != "lee" || !approved.ExpiresAt.Equal(a.clock.Add(posDefaultLife)) || approved.Message != "" {
		t.Fatalf("approved %+v", approved)
	}
	a.pass(0)
	end := a.want(row.CommandID, models.PosCommandSucceeded)
	a.ran(row.CommandID)
	if end.ApprovedBy != "lee" || end.RequestedBy != "kim" || end.Parameters != row.Parameters {
		t.Fatalf("end %+v", end)
	}
	_, err = a.s.Approve(context.Background(), row.CommandID, posAdmin)
	wantErr(t, "approve twice", err, ErrPosNotPlanned)
	a.pass(posRetry)
	a.ran(row.CommandID)

	var logs []models.AuditLog
	must(t, a.db.Where("action LIKE 'pos_command.%' AND resource_id = ?", row.CommandID).Order("id").Find(&logs).Error)
	got := ""
	for _, l := range logs {
		got += l.Action + ":" + l.AdminUsername + " "
	}
	if !strings.HasPrefix(got, "pos_command.create:kim pos_command.approve:lee pos_command.end:") {
		t.Fatalf("audit %s", got)
	}
}

// An action this server does not know counts as a change, whatever the POS says.
func TestPosAgentUnknownActionIsAChange(t *testing.T) {
	a := newAgentTest(t)
	row, err := a.call(a.key, "something_new", `{}`, false)
	must(t, err)
	if row.Status != models.PosCommandPlanned {
		t.Fatalf("status %s", row.Status)
	}
	a.ran()
}

func TestPosAgentDryRunPlansNothing(t *testing.T) {
	a := newAgentTest(t)
	row, err := a.call(a.key, "update_item_price", `{"item_name":"Pad Thai","price":15.95}`, true)
	must(t, err)
	if row.Status != models.PosCommandSucceeded || !row.DryRun || a.commands() != 1 {
		t.Fatalf("row %+v, %d commands", row, a.commands())
	}
	_, err = a.s.Approve(context.Background(), row.CommandID, posAdmin)
	wantErr(t, "approve a test", err, ErrPosNotPlanned)
	a.ran()
}

// A change that fails its test, or whose test never ends, is not planned.
func TestPosAgentFailedTestPlansNothing(t *testing.T) {
	a := newAgentTest(t)
	a.tablet.off = true
	row, err := a.call(a.key, "update_item_price", `{"price":1}`, false)
	must(t, err)
	if row.Status != models.PosCommandRejected || !row.DryRun || a.commands() != 1 {
		t.Fatalf("row %+v, %d commands", row, a.commands())
	}
}

func TestPosAgentPlanEnds(t *testing.T) {
	ctx := context.Background()
	t.Run("nobody approves", func(t *testing.T) {
		a := newAgentTest(t)
		row := a.plan()
		a.clock = a.clock.Add(posPlanLife)
		_, err := a.s.Approve(ctx, row.CommandID, posAdmin)
		wantErr(t, "too late", err, ErrPosNotPlanned)
		a.pass(0)
		a.want(row.CommandID, models.PosCommandExpired)
		a.ran()
	})
	t.Run("the agent cancels", func(t *testing.T) {
		a := newAgentTest(t)
		row := a.plan()
		other, _ := a.newKey("GPT")
		_, err := a.s.CancelForAgent(ctx, other, row.CommandID, posAdmin)
		wantErr(t, "another key cancels", err, gorm.ErrRecordNotFound)
		_, err = a.s.GetForAgent(ctx, other, row.CommandID)
		wantErr(t, "another key looks", err, gorm.ErrRecordNotFound)
		_, err = a.s.CancelForAgent(ctx, a.key, row.CommandID, posAdmin)
		must(t, err)
		a.want(row.CommandID, models.PosCommandCancelled)
		if by := raw(t, a.db, "SELECT admin_username FROM audit_logs WHERE action = 'pos_command.cancel'"); by != "kim via Claude" {
			t.Fatalf("cancelled by %q", by)
		}
		_, err = a.s.Approve(ctx, row.CommandID, posAdmin)
		wantErr(t, "approve after cancel", err, ErrPosNotPlanned)
	})
	t.Run("emergency stop", func(t *testing.T) {
		a := newAgentTest(t)
		row := a.plan()
		must(t, a.s.Stop(ctx, "111111111", posAdmin))
		a.want(row.CommandID, models.PosCommandCancelled)
		_, err := a.s.Approve(ctx, row.CommandID, posAdmin)
		wantErr(t, "approve after stop", err, ErrPosNotPlanned)
		a.pass(time.Minute)
		a.ran()
	})
	t.Run("key revoked", func(t *testing.T) {
		a := newAgentTest(t)
		row := a.plan()
		_, err := a.keys.Revoke(ctx, a.key.ID, posAdmin)
		must(t, err)
		a.want(row.CommandID, models.PosCommandCancelled)
		// A call that had passed the sign-in a moment before.
		_, err = a.call(a.key, "get_tables", `{}`, false)
		wantErr(t, "revoked", err, ErrPosKeyInvalid)
	})
	t.Run("another POS on the device", func(t *testing.T) {
		a := newAgentTest(t)
		row := a.plan()
		for _, change := range []string{"pos_restaurant_id = 'rest-2'", "pos_device_id = 'pos-2'", "business_id = 2"} {
			must(t, a.db.Exec("INSERT INTO businesses (id, name) VALUES (2, 'Other') ON CONFLICT DO NOTHING").Error)
			must(t, a.db.Exec("UPDATE devices SET "+change+" WHERE device_id = '111111111'").Error)
			_, err := a.keys.Check(ctx, a.text)
			wantErr(t, change, err, ErrPosKeyInvalid)
			_, err = a.call(a.key, "get_tables", `{}`, false)
			wantErr(t, change, err, ErrPosKeyInvalid)
			_, err = a.s.Approve(ctx, row.CommandID, posAdmin)
			wantErr(t, change, err, ErrPosNotPlanned)
			must(t, a.db.Exec("UPDATE devices SET pos_restaurant_id = 'rest-1', pos_device_id = 'pos-1', business_id = 1 WHERE device_id = '111111111'").Error)
		}
		a.ran()
	})
	t.Run("the person behind the key is out", func(t *testing.T) {
		a := newAgentTest(t)
		row := a.plan()
		must(t, a.db.Exec("UPDATE admin_users SET status = FALSE WHERE id = 7").Error)
		_, err := a.s.Approve(ctx, row.CommandID, PosCommandBy{AdminID: 8, Name: "lee"})
		wantErr(t, "their plan", err, ErrPosNotPlanned)
	})
	t.Run("switched off", func(t *testing.T) {
		a := newAgentTest(t)
		row := a.plan()
		must(t, a.db.Exec("UPDATE devices SET pos_remote_commands = FALSE WHERE device_id = '111111111'").Error)
		_, err := a.s.Approve(ctx, row.CommandID, posAdmin)
		wantErr(t, "switched off", err, ErrPosSwitchedOff)
		a.want(row.CommandID, models.PosCommandPlanned)
	})
}

func TestPosAgentApproveAtTheSameMoment(t *testing.T) {
	a := newAgentTest(t)
	row := a.plan()
	var wg sync.WaitGroup
	var mu sync.Mutex
	ok := 0
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if _, err := a.s.Approve(context.Background(), row.CommandID, posAdmin); err == nil {
				mu.Lock()
				ok++
				mu.Unlock()
			}
		}()
	}
	wg.Wait()
	a.pass(0)
	a.pass(posRetry)
	if ok != 1 {
		t.Fatalf("approved %d times", ok)
	}
	a.ran(row.CommandID)
}

func TestPosAgentKeys(t *testing.T) {
	ctx := context.Background()
	a := newAgentTest(t)
	if !strings.HasPrefix(a.text, posAgentKeyPrefix) || len(a.text) != len(posAgentKeyPrefix)+43 || a.key.Last4 != a.text[len(a.text)-4:] {
		t.Fatal("the key has another form")
	}
	if stored := raw(t, a.db, "SELECT row_to_json(k)::text FROM pos_agent_keys k"); strings.Contains(stored, a.text) {
		t.Fatal("the key is stored")
	}
	check := func(what string, want error) {
		t.Helper()
		_, err := a.keys.Check(ctx, a.text)
		if want == nil {
			must(t, err)
			return
		}
		wantErr(t, what, err, want)
	}
	check("fresh", nil)
	k, err := a.keys.Check(ctx, a.text)
	must(t, err)
	if k.LastUsedAt == nil || k.ID != a.key.ID {
		t.Fatalf("key %+v", k)
	}
	for _, wrong := range []string{"", posAgentKeyPrefix, a.text + "x", hashKey(a.text)} {
		_, err := a.keys.Check(ctx, wrong)
		wantErr(t, "wrong key", err, ErrPosKeyInvalid)
	}

	admin := func(set string) { must(t, a.db.Exec("UPDATE admin_users SET "+set+" WHERE id = 7").Error) }
	admin("status = FALSE")
	check("administrator turned off", ErrPosKeyInvalid)
	admin("status = TRUE, role = 'admin'")
	check("administrator downgraded", ErrPosKeyInvalid)
	admin("role = 'super_admin'")
	check("administrator back", nil)

	clock := a.clock
	a.clock = clock.AddDate(0, 0, posAgentKeyDays)
	check("expired", ErrPosKeyInvalid)
	a.clock = clock
	_, err = a.keys.Revoke(ctx, a.key.ID, posAdmin)
	must(t, err)
	check("revoked", ErrPosKeyInvalid)
	must(t, a.db.Exec("DELETE FROM admin_users WHERE id = 7").Error)
	check("administrator deleted", ErrPosKeyInvalid)

	_, _, err = a.keys.Create(ctx, "222222222", "x", 0, posAdmin)
	wantErr(t, "no POS", err, ErrPosNoPos)
	_, _, err = a.keys.Create(ctx, "999999999", "x", 0, posAdmin)
	wantErr(t, "no device", err, gorm.ErrRecordNotFound)
	for _, bad := range []struct {
		name string
		days int
	}{{"", 1}, {" \n", 1}, {strings.Repeat("x", 41), 1}, {"x", -1}, {"x", 366}} {
		_, _, err = a.keys.Create(ctx, "111111111", bad.name, bad.days, posAdmin)
		wantErr(t, fmt.Sprintf("%+v", bad), err, ErrPosBadCommand)
	}

	var logs []models.AuditLog
	must(t, a.db.Where("resource_type = 'pos_agent_key'").Order("id").Find(&logs).Error)
	if len(logs) != 2 || logs[0].Action != "pos_agent_key.create" || logs[1].Action != "pos_agent_key.revoke" || strings.Contains(logs[0].Details, a.text) {
		t.Fatalf("audit %+v", logs)
	}
}

// However much an agent asks, administrators can still work.
func TestPosAgentLeavesRoom(t *testing.T) {
	ctx := context.Background()
	a := newAgentTest(t)
	ask := func(action string, i int) error {
		_, err := a.s.Create(ctx, "111111111", PosCommandInput{Action: action, Parameters: json.RawMessage(fmt.Sprintf(`{"n":%d}`, i)), Agent: "Claude", ExpiresIn: posMinLife, Key: a.key}, posAdmin)
		return err
	}
	for i := 0; i < posAgentMaxOpen; i++ {
		must(t, ask("get_tables", i))
	}
	wantErr(t, "one question too many", ask("get_tables", 99), ErrPosTooMany)
	for i := 0; i < posMaxOpen; i++ {
		must(t, ask("update_item_price", i))
	}
	wantErr(t, "one plan too many", ask("update_item_price", 99), ErrPosTooMany)
	a.create("command-1")
	var plan models.PosCommand
	must(t, a.db.Where("status = ?", models.PosCommandPlanned).First(&plan).Error)
	_, err := a.s.Approve(ctx, plan.CommandID, posAdmin)
	must(t, err)
}

func TestPosAgentKeyLimit(t *testing.T) {
	a := newAgentTest(t)
	for i := 0; i < posAgentPerMinute; i++ {
		must(t, a.keys.Count(context.Background(), a.key))
	}
	wantErr(t, "too often", a.keys.Count(context.Background(), a.key), ErrPosAgentBusy)
	other, _ := a.newKey("GPT")
	must(t, a.keys.Count(context.Background(), other))
}
