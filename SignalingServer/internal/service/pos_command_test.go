package service

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"sync"
	"testing"
	"time"

	"quickdesk/signaling/internal/models"

	"gorm.io/gorm"
)

func testSigner(t *testing.T) *PosCommandSigner {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	must(t, err)
	der, err := x509.MarshalPKCS8PrivateKey(key)
	must(t, err)
	s, err := NewPosCommandSigner("k1", base64.StdEncoding.EncodeToString(der)+"\n")
	must(t, err)
	return s
}

// tablet answers as DialPOS does (RemoteCommandDoor and CommandEngine): it
// checks the signature, the tablet and the time, and runs an id only once.
type tablet struct {
	t      *testing.T
	public string // as it goes into the DialPOS build
	now    func() time.Time
	slow   time.Duration // how far its clock is behind

	mu        sync.Mutex
	online    bool
	off       bool  // the owner's switch
	onSince   int64 // by the tablet's clock
	needsOK   bool  // changes wait for a manager
	stopped   bool
	restarted bool              // its list of commands waiting for a manager is gone
	log       map[string]string // command_id -> status
	until     map[string]int64  // expires_at of a waiting command
	stops     int
	runs      []string         // command_ids that really ran, in order
	requests  []string         // every request that got through
	lose      map[string]error // request -> what the server gets instead of the answer
	drop      map[string]error // request -> the tablet never gets it
	onRun     func()
}

func (d *tablet) HostConnected(string) bool { d.mu.Lock(); defer d.mu.Unlock(); return d.online }

func (d *tablet) AskHost(_ context.Context, _ string, request string) (string, error) {
	var outer struct {
		KeyID     string `json:"key_id"`
		Payload   []byte `json:"payload"`
		Signature []byte `json:"signature"`
	}
	must(d.t, json.Unmarshal([]byte(request), &outer))
	id, key, _ := strings.Cut(d.public, "=")
	der, err := base64.StdEncoding.DecodeString(key)
	must(d.t, err)
	public, err := x509.ParsePKIXPublicKey(der)
	must(d.t, err)
	hash := sha256.Sum256(outer.Payload)
	if outer.KeyID != id || !ecdsa.VerifyASN1(public.(*ecdsa.PublicKey), hash[:], outer.Signature) {
		d.t.Fatalf("bad signature on %s", outer.Payload)
	}
	var r posRequest
	must(d.t, json.Unmarshal(outer.Payload, &r))
	if r.Version != 1 || r.RequestedBy == "" {
		d.t.Fatalf("incomplete request %s", outer.Payload)
	}

	d.mu.Lock()
	defer d.mu.Unlock()
	if !d.online {
		return "", ErrPosNotDelivered
	}
	if err := d.drop[r.Request]; err != nil {
		return "", err
	}
	d.requests = append(d.requests, r.Request)
	answer := d.answer(r)
	if err := d.lose[r.Request]; err != nil {
		return "", err
	}
	b, _ := json.Marshal(answer)
	return string(b), nil
}

type object = map[string]interface{}

func (d *tablet) answer(r posRequest) object {
	at := d.now().Add(-d.slow).UnixMilli()
	problem := func(code string) object {
		return object{"status": "REJECTED", "error": code, "message": code, "tablet_time": at}
	}
	switch {
	case d.off:
		return problem("OFF")
	case r.DeviceID != "pos-1":
		return problem("WRONG_DEVICE")
	case r.IssuedAt < d.onSince, r.IssuedAt > at+posClockError.Milliseconds(), at > r.ExpiresAt, r.ExpiresAt-r.IssuedAt > posRequestLife.Milliseconds():
		return problem("EXPIRED")
	}
	known := func(id string) object {
		status := d.log[id]
		o := object{"schema_version": "1.0", "command_id": id, "status": status, "message": "m:" + status}
		if status == "APPROVAL_REQUIRED" {
			o["waiting"] = at <= d.until[id] && !d.restarted
			o["error"] = status
		}
		return o
	}
	switch r.Request {
	case "status":
		if d.log[r.CommandID] == "" {
			return problem("NOT_FOUND")
		}
		return known(r.CommandID)
	case "cancel":
		if d.log[r.CommandID] == "SUCCEEDED" {
			return object{"command_id": r.CommandID, "cancelled": false}
		}
		d.log[r.CommandID] = "CANCELLED"
		return object{"command_id": r.CommandID, "cancelled": true}
	case "stop":
		d.stopped = true
		d.stops++
		return object{"stopped": true}
	case "list_commands":
		return object{"restaurant_id": "rest-1", "commands": []object{{"action": "menu.set_price"}}}
	}
	var c struct {
		Version      string          `json:"schema_version"`
		ID           string          `json:"command_id"`
		RestaurantID string          `json:"restaurant_id"`
		Action       string          `json:"action"`
		Parameters   json.RawMessage `json:"parameters"`
	}
	must(d.t, json.Unmarshal([]byte(r.Command), &c))
	if c.Version != "1.0" || c.RestaurantID != "rest-1" || c.Action == "" || c.Parameters[0] != '{' {
		d.t.Fatalf("bad command %s", r.Command)
	}
	if r.Request == "dry_run" {
		return object{"schema_version": "1.0", "command_id": c.ID, "status": "VALIDATED", "message": "ok"}
	}
	switch {
	case d.log[c.ID] == "CANCELLED":
		return object{"schema_version": "1.0", "command_id": c.ID, "status": "CANCELLED", "message": "cancelled"}
	case d.log[c.ID] == "SUCCEEDED":
	case d.stopped:
		d.log[c.ID] = "REJECTED"
	case d.needsOK:
		d.log[c.ID], d.until[c.ID] = "APPROVAL_REQUIRED", r.ExpiresAt
	default:
		d.log[c.ID] = "SUCCEEDED"
		d.runs = append(d.runs, c.ID)
	}
	if d.onRun != nil {
		d.onRun()
	}
	return known(c.ID)
}

type posTest struct {
	*testing.T
	db     *gorm.DB
	s      *PosCommandService
	tablet *tablet
	clock  time.Time
}

var posAdmin = PosCommandBy{AdminID: 7, Name: "kim", IP: "192.0.2.1"}

func newPosTest(t *testing.T) *posTest {
	t.Helper()
	db, _ := storageDB(t)
	businesses := newBusinesses(t, db, "")
	must(t, db.Exec(`INSERT INTO devices (device_id, device_uuid, pos_restaurant_id, pos_device_id, pos_remote_commands)
		VALUES ('111111111', 'u1', 'rest-1', 'pos-1', TRUE), ('222222222', 'u2', '', '', FALSE)`).Error)
	signer := testSigner(t)
	public, err := signer.PublicKey()
	must(t, err)
	p := &posTest{T: t, db: db, clock: time.Now().Truncate(time.Millisecond)}
	now := func() time.Time { return p.clock }
	p.tablet = &tablet{t: t, public: public, now: now, online: true, log: map[string]string{}, until: map[string]int64{}, lose: map[string]error{}, drop: map[string]error{}}
	p.s = NewPosCommandService(db, businesses, signer, p.tablet)
	p.s.now = now
	return p
}

func (p *posTest) create(id string) *models.PosCommand {
	p.Helper()
	row, err := p.s.Create(context.Background(), "111111111", PosCommandInput{
		CommandID: id, Action: "menu.set_price", Parameters: json.RawMessage(`{"item": "Pad Thai", "price": 14.50}`), Agent: "bot",
	}, posAdmin)
	must(p.T, err)
	return row
}

// pass lets time go by, and the queue work once.
func (p *posTest) pass(d time.Duration) {
	p.clock = p.clock.Add(d)
	p.s.runDue(context.Background()).Wait()
}

func (p *posTest) want(id string, status models.PosCommandStatus) *models.PosCommand {
	p.Helper()
	row, err := p.s.Get(context.Background(), id)
	must(p.T, err)
	if row.Status != status || (row.FinishedAt != nil) == (status == models.PosCommandPlanned || status == models.PosCommandQueued || status == models.PosCommandSent || status == models.PosCommandWaiting) {
		p.Fatalf("%s is %s (%s %q, finished %v), want %s", id, row.Status, row.ErrorCode, row.Message, row.FinishedAt, status)
	}
	return row
}

func (p *posTest) ran(want ...string) {
	p.Helper()
	if got := fmt.Sprint(p.tablet.runs); got != fmt.Sprint(want) {
		p.Fatalf("the tablet ran %s, want %v", got, want)
	}
}

func TestPosCommandRunsOnceAndIsRecorded(t *testing.T) {
	p := newPosTest(t)
	p.create("command-1")
	p.create("command-1") // the caller repeats itself
	p.pass(0)
	p.pass(time.Minute)
	row := p.want("command-1", models.PosCommandSucceeded)
	p.ran("command-1")
	if got := fmt.Sprint(p.tablet.requests); got != "[status run]" {
		t.Fatalf("requests %s", got)
	}
	if row.Parameters != `{"item":"Pad Thai","price":14.50}` || row.Message != "m:SUCCEEDED" || !strings.Contains(row.Answer, "SUCCEEDED") {
		t.Fatalf("row %+v", row)
	}
	// Same id, other command.
	_, err := p.s.Create(context.Background(), "111111111", PosCommandInput{CommandID: "command-1", Action: "menu.set_price"}, posAdmin)
	wantErr(t, "other parameters", err, ErrPosCommandExists)

	// Encrypted in the database, and not in the audit log either.
	for _, column := range []string{"parameters", "message", "answer"} {
		if stored := raw(t, p.db, "SELECT "+column+" FROM pos_commands"); !strings.HasPrefix(stored, "enc:v1:") {
			t.Fatalf("%s is stored as %q", column, stored)
		}
	}
	var logs []models.AuditLog
	must(t, p.db.Order("id").Find(&logs).Error)
	if len(logs) != 2 || logs[0].Action != "pos_command.create" || logs[1].Action != "pos_command.end" {
		t.Fatalf("audit %+v", logs)
	}
	for _, want := range []string{`"requested_by":"kim"`, `"agent":"bot"`, `"restaurant_id":"rest-1"`, `"pos_device_id":"pos-1"`, `"action":"menu.set_price"`, `"status":"SUCCEEDED"`} {
		if !strings.Contains(logs[1].Details, want) {
			t.Fatalf("audit %s lacks %s", logs[1].Details, want)
		}
	}
	if strings.Contains(logs[0].Details+logs[1].Details, "Pad Thai") {
		t.Fatal("the audit log holds the contents of the command")
	}
}

func TestPosCommandExpiresInTheQueue(t *testing.T) {
	p := newPosTest(t)
	p.tablet.online = false
	p.create("command-1")
	p.pass(9 * time.Minute)
	p.want("command-1", models.PosCommandQueued)
	p.pass(time.Minute)
	p.want("command-1", models.PosCommandExpired)
	p.tablet.online = true
	p.pass(time.Minute)
	p.ran()
}

func TestPosCommandWaitsForTheTablet(t *testing.T) {
	p := newPosTest(t)
	p.tablet.online = false
	p.create("command-1")
	p.create("command-2")
	p.pass(5 * time.Minute)
	p.tablet.online = true
	p.tablet.drop["run"] = ErrPosNotDelivered // DialPOS closed in between
	p.pass(posRetry)
	p.want("command-1", models.PosCommandQueued)
	p.want("command-2", models.PosCommandQueued) // never before the first
	delete(p.tablet.drop, "run")
	p.pass(time.Second)
	p.ran() // not yet due
	p.pass(posRetry)
	p.pass(posRetry)
	p.ran("command-1", "command-2")
	p.want("command-2", models.PosCommandSucceeded)
}

func TestPosCommandWithoutAnswerIsOnlyAskedAbout(t *testing.T) {
	p := newPosTest(t)
	p.create("command-1")
	p.create("command-2")
	p.tablet.lose["run"] = ErrPosNoAnswer
	p.pass(0)
	p.want("command-1", models.PosCommandSent)
	p.ran("command-1")
	p.tablet.online = false
	p.pass(time.Hour) // longer than the command was valid
	p.want("command-1", models.PosCommandSent)
	p.tablet.online = true
	p.pass(posRetry)
	p.want("command-1", models.PosCommandSucceeded)
	p.want("command-2", models.PosCommandExpired)
	p.ran("command-1")
}

func TestPosCommandThatNeverArrived(t *testing.T) {
	p := newPosTest(t)
	p.create("command-1")
	p.tablet.drop["run"] = ErrPosNoAnswer // lost on the way, and the server can't know
	p.pass(0)
	delete(p.tablet.drop, "run")
	p.pass(posAskAgain)
	p.pass(9 * time.Minute)
	p.want("command-1", models.PosCommandSent) // the tablet could still start it
	p.pass(2 * time.Minute)
	p.want("command-1", models.PosCommandExpired)
	p.ran()

	// The tablet never comes back.
	p.create("command-2")
	p.tablet.drop["run"] = ErrPosNoAnswer
	p.pass(0)
	p.tablet.online = false
	p.pass(posGiveUp + time.Hour)
	p.want("command-2", models.PosCommandUnknown)
}

func TestPosCommandWaitsForAManager(t *testing.T) {
	p := newPosTest(t)
	p.tablet.needsOK = true
	p.create("command-1")
	p.create("command-2")
	p.pass(0)
	row := p.want("command-1", models.PosCommandWaiting)
	if row.ErrorCode != "APPROVAL_REQUIRED" {
		t.Fatalf("row %+v", row)
	}
	p.pass(0)
	p.want("command-2", models.PosCommandWaiting) // not held up by the first
	p.tablet.log["command-1"] = "SUCCEEDED"       // a manager typed a PIN
	p.pass(posAskAgain)
	p.want("command-1", models.PosCommandSucceeded)
	// Nobody approves the second, and then the tablet restarts.
	p.tablet.restarted = true
	p.pass(posAskAgain)
	if row := p.want("command-2", models.PosCommandWaiting); !strings.Contains(row.Message, "no longer") {
		t.Fatalf("row %+v", row)
	}
	p.pass(11 * time.Minute)
	p.want("command-2", models.PosCommandWaiting)
	p.pass(2 * time.Minute)
	p.want("command-2", models.PosCommandExpired)
}

func TestPosCommandNotSentToAWrongClock(t *testing.T) {
	for _, slow := range []time.Duration{3 * time.Minute, -3 * time.Minute, 24 * time.Hour, -24 * time.Hour} {
		p := newPosTest(t)
		p.tablet.slow = slow
		p.create("command-1")
		p.pass(0)
		if row := p.want("command-1", models.PosCommandRejected); row.ErrorCode != "WRONG_CLOCK" {
			t.Fatalf("slow %v: %+v", slow, row)
		}
		if got := fmt.Sprint(p.tablet.requests); got != "[status]" {
			t.Fatalf("slow %v: requests %s", slow, got)
		}
	}
	p := newPosTest(t)
	p.tablet.slow = time.Minute
	p.create("command-1")
	p.pass(0)
	p.want("command-1", models.PosCommandSucceeded)
}

func TestPosCommandRefusedByThePos(t *testing.T) {
	p := newPosTest(t)
	p.tablet.off = true
	p.create("command-1")
	p.pass(0)
	if row := p.want("command-1", models.PosCommandRejected); row.ErrorCode != "OFF" {
		t.Fatalf("row %+v", row)
	}
	p.ran()

	// Turned off after it was sent: that says nothing about the command.
	p.tablet.off = false
	p.create("command-2")
	p.tablet.lose["run"] = ErrPosNoAnswer
	p.pass(0)
	p.tablet.off = true
	p.pass(posAskAgain)
	p.want("command-2", models.PosCommandSent)
	p.tablet.off = false
	p.pass(posAskAgain)
	p.want("command-2", models.PosCommandSucceeded)
}

func TestPosDryRun(t *testing.T) {
	p := newPosTest(t)
	dry := func(id string) {
		_, err := p.s.Create(context.Background(), "111111111", PosCommandInput{CommandID: id, Action: "menu.set_price", DryRun: true}, posAdmin)
		must(t, err)
	}
	dry("dry-run-1")
	p.pass(0)
	p.want("dry-run-1", models.PosCommandSucceeded)
	dry("dry-run-2")
	p.tablet.lose["dry_run"] = ErrPosNoAnswer
	p.pass(0)
	_, err := p.s.Cancel(context.Background(), "dry-run-2", posAdmin)
	wantErr(t, "cancel", err, ErrPosDryRunSent)
	p.pass(posAskAgain)
	p.want("dry-run-2", models.PosCommandUnknown)
	p.ran()
}

func TestPosCancel(t *testing.T) {
	p := newPosTest(t)
	ctx := context.Background()
	cancel := func(id string) {
		t.Helper()
		_, err := p.s.Cancel(ctx, id, posAdmin)
		must(t, err)
	}
	// Before it is sent.
	p.create("command-1")
	cancel("command-1")
	p.want("command-1", models.PosCommandCancelled)
	if n := raw(t, p.db, "SELECT COUNT(*) FROM audit_logs WHERE action = 'pos_command.end' AND details LIKE '%CANCELLED%'"); n != "1" {
		t.Fatalf("%s ends recorded", n)
	}
	if len(p.tablet.requests) != 0 {
		t.Fatalf("requests %v", p.tablet.requests)
	}
	_, err := p.s.Cancel(ctx, "command-1", posAdmin)
	wantErr(t, "again", err, ErrPosFinished)

	// While it waits for a manager.
	p.tablet.needsOK = true
	p.create("command-2")
	p.pass(0)
	cancel("command-2")
	p.want("command-2", models.PosCommandCancelled)

	// While the POS can't be reached: the queue cancels it later.
	p.create("command-3")
	p.pass(0)
	p.tablet.online = false
	cancel("command-3")
	p.want("command-3", models.PosCommandWaiting)
	p.tablet.online = true
	p.pass(posRetry)
	p.want("command-3", models.PosCommandCancelled)

	// Too late: it had run.
	p.tablet.needsOK = false
	p.create("command-4")
	p.tablet.lose["run"] = ErrPosNoAnswer
	p.pass(0)
	cancel("command-4")
	p.pass(0)
	p.want("command-4", models.PosCommandSucceeded)
	p.ran("command-4")

	// At the moment between the server's question and the sending.
	delete(p.tablet.lose, "run")
	p.create("command-5")
	stale := *p.want("command-5", models.PosCommandQueued)
	cancel("command-5")
	p.s.start(ctx, &stale, posAnswer{Error: "NOT_FOUND", TabletTime: p.clock.UnixMilli()}, p.clock)
	p.want("command-5", models.PosCommandCancelled)

	// Asked for just before the server stopped: the queue goes on with it.
	p.create("command-6")
	must(t, p.db.Exec(`UPDATE pos_commands SET status = 'SENT', signed_until = ?, cancel_by = 'kim' WHERE command_id = 'command-6'`, p.clock).Error)
	p.pass(0)
	p.want("command-6", models.PosCommandCancelled)
	p.ran("command-4")
}

func TestPosStop(t *testing.T) {
	p := newPosTest(t)
	ctx := context.Background()
	p.tablet.needsOK = true
	p.create("command-1")
	p.pass(0)
	p.create("command-2")
	p.tablet.online = false
	wantErr(t, "unreachable", p.s.Stop(ctx, "111111111", posAdmin), ErrPosNotDelivered)
	p.want("command-2", models.PosCommandCancelled)
	// Nothing new until the tablet has it, also after a restart of the server.
	_, err := p.s.Create(ctx, "111111111", PosCommandInput{Action: "menu.set_price"}, posAdmin)
	wantErr(t, "while stopping", err, ErrPosStopping)
	p.s = NewPosCommandService(p.db, p.s.businesses, p.s.signer, p.tablet)
	p.s.now = func() time.Time { return p.clock }
	p.pass(posRetry)
	p.tablet.online = true
	p.tablet.lose["stop"] = ErrPosNoAnswer
	p.pass(posRetry)
	p.want("command-1", models.PosCommandCancelled)
	delete(p.tablet.lose, "stop")
	p.pass(posRetry)
	p.pass(posRetry)
	p.pass(posRetry)
	if !p.tablet.stopped || p.tablet.stops != 2 {
		t.Fatalf("stopped %v, %d stops", p.tablet.stopped, p.tablet.stops)
	}

	must(t, p.s.Stop(ctx, "111111111", posAdmin))
	// Turned off, or a build without the key: that can end without anybody
	// ending the stop, so it is no confirmation.
	p.tablet.off = true
	wantErr(t, "off", p.s.Stop(ctx, "111111111", posAdmin), ErrPosBadAnswer)
	p.pass(posRetry)
	p.tablet.off = false
	p.pass(posRetry)
	wantErr(t, "no POS", p.s.Stop(ctx, "222222222", posAdmin), ErrPosNoPos)
	if n := raw(t, p.db, "SELECT COUNT(*) FROM devices WHERE pos_stop_at IS NOT NULL OR pos_stop_by <> ''"); n != "0" {
		t.Fatalf("%s stops left", n)
	}
	p.tablet.needsOK = false
	p.create("command-3")
	p.pass(0)
	p.want("command-3", models.PosCommandRejected)
	p.ran()
	if n := raw(t, p.db, "SELECT COUNT(*) FROM audit_logs WHERE action = 'pos_command.stop' AND admin_username = 'kim'"); n != "3" {
		t.Fatalf("%s stops recorded", n)
	}
}

func TestPosCommandStaysWithItsRestaurant(t *testing.T) {
	for name, change := range map[string]string{
		"business":   `UPDATE devices SET business_id = 2 WHERE device_id = '111111111'`,
		"restaurant": `UPDATE devices SET pos_restaurant_id = 'rest-2' WHERE device_id = '111111111'`,
		"removed":    `DELETE FROM devices WHERE device_id = '111111111'`,
	} {
		p := newPosTest(t)
		must(t, p.db.Exec(`INSERT INTO businesses (id, name) VALUES (2, 'Other')`).Error)
		p.create("command-1")
		must(t, p.db.Exec(change).Error)
		p.pass(0)
		if row := p.want("command-1", models.PosCommandRejected); row.ErrorCode != "DEVICE_CHANGED" || len(p.tablet.requests) != 0 {
			t.Fatalf("%s: %+v, requests %v", name, row, p.tablet.requests)
		}
	}
}

func TestPosCommandRefusedBeforeTheQueue(t *testing.T) {
	p := newPosTest(t)
	ctx := context.Background()
	good := PosCommandInput{Action: "menu.set_price"}
	try := func(what, device string, change func(*PosCommandInput), want error) {
		t.Helper()
		in := good
		if change != nil {
			change(&in)
		}
		_, err := p.s.Create(ctx, device, in, posAdmin)
		wantErr(t, what, err, want)
	}
	try("unknown device", "999999999", nil, gorm.ErrRecordNotFound)
	try("no POS", "222222222", nil, ErrPosNoPos)
	bad := map[string]func(*PosCommandInput){
		"short id":    func(in *PosCommandInput) { in.CommandID = "short" },
		"no action":   func(in *PosCommandInput) { in.Action = "" },
		"odd action":  func(in *PosCommandInput) { in.Action = "a b" },
		"list":        func(in *PosCommandInput) { in.Parameters = json.RawMessage(`[1]`) },
		"null":        func(in *PosCommandInput) { in.Parameters = json.RawMessage(`null`) },
		"two objects": func(in *PosCommandInput) { in.Parameters = json.RawMessage(`{},"role":{}`) },
		"long": func(in *PosCommandInput) {
			in.Parameters = json.RawMessage(`{"a":"` + strings.Repeat("x", posMaxParameters) + `"}`)
		},
		"too short life": func(in *PosCommandInput) { in.ExpiresIn = time.Second },
		"too long life":  func(in *PosCommandInput) { in.ExpiresIn = 2 * time.Hour },
		"long agent":     func(in *PosCommandInput) { in.Agent = strings.Repeat("x", 101) },
	}
	for what, change := range bad {
		try(what, "111111111", change, ErrPosBadCommand)
	}
	must(t, p.db.Exec(`UPDATE devices SET pos_remote_commands = FALSE`).Error)
	try("switched off", "111111111", nil, ErrPosSwitchedOff)
	must(t, p.db.Exec(`UPDATE devices SET pos_remote_commands = TRUE`).Error)
	p.tablet.online = false
	for i := 0; i < posMaxOpen; i++ {
		try("room", "111111111", nil, nil)
	}
	try("full", "111111111", nil, ErrPosTooMany)

	off := NewPosCommandService(p.db, nil, nil, p.tablet)
	_, err := off.Create(ctx, "111111111", good, posAdmin)
	wantErr(t, "no key", err, ErrPosOff)
	_, err = off.Catalog(ctx, "111111111", "kim")
	wantErr(t, "no key", err, ErrPosOff)
}

func TestPosCatalog(t *testing.T) {
	p := newPosTest(t)
	catalog, err := p.s.Catalog(context.Background(), "111111111", "kim")
	must(t, err)
	if !strings.Contains(string(catalog), "menu.set_price") {
		t.Fatalf("catalog %s", catalog)
	}
	p.tablet.off = true
	_, err = p.s.Catalog(context.Background(), "111111111", "kim")
	wantErr(t, "off", err, ErrPosBadAnswer)
}

// The biggest command a caller may give still fits in what the tablet takes.
func TestPosBiggestCommandFits(t *testing.T) {
	p := newPosTest(t)
	_, err := p.s.Create(context.Background(), "111111111", PosCommandInput{
		CommandID: "command-1", Action: "menu.set_price", Parameters: json.RawMessage(`{"a":"` + strings.Repeat("x", posMaxParameters-8) + `"}`),
	}, posAdmin)
	must(t, err)
	p.pass(0)
	p.want("command-1", models.PosCommandSucceeded)
}

func TestPosCommandTooLongOnceEscaped(t *testing.T) {
	p := newPosTest(t)
	for _, c := range []string{"<", `\"`} {
		_, err := p.s.Create(context.Background(), "111111111", PosCommandInput{
			Action: "menu.set_price", Parameters: json.RawMessage(`{"a":"` + strings.Repeat(c, 25_000) + `"}`),
		}, posAdmin)
		wantErr(t, c, err, ErrPosBadCommand)
	}
}

// A command whose end stays unknown must not hold up the ones after it for days.
func TestPosUnsettledCommandDoesNotBlockTheQueue(t *testing.T) {
	p := newPosTest(t)
	p.create("command-1")
	p.tablet.lose["run"] = ErrPosNoAnswer
	p.pass(0)
	delete(p.tablet.lose, "run")
	must(t, p.db.Exec(`UPDATE pos_commands SET pos_device_id = 'pos-0'`).Error) // the tablet was paired again
	p.create("command-2")
	p.pass(posAskAgain)
	p.want("command-2", models.PosCommandQueued)
	p.pass(posRequestLife + posClockError + posLateMargin)
	p.want("command-1", models.PosCommandSent)
	p.create("command-3")
	p.pass(posAskAgain)
	p.want("command-3", models.PosCommandSucceeded)
	p.ran("command-1", "command-3")
}

// Commands were turned on just now, on a tablet that is a little fast.
func TestPosCommandAfterTurningOn(t *testing.T) {
	p := newPosTest(t)
	p.tablet.slow = -time.Minute
	p.tablet.onSince = p.clock.Add(time.Minute).UnixMilli()
	p.create("command-1")
	p.pass(0)
	p.want("command-1", models.PosCommandQueued)
	p.pass(time.Minute)
	p.want("command-1", models.PosCommandSucceeded)

	// Turned on while the clock was far ahead: no use to wait for that.
	p.tablet.onSince = p.clock.Add(time.Hour).UnixMilli()
	p.create("command-2")
	p.pass(0)
	p.want("command-2", models.PosCommandQueued)
	p.pass(posClockError + posLateMargin)
	if row := p.want("command-2", models.PosCommandRejected); row.ErrorCode != "EXPIRED" {
		t.Fatalf("row %+v", row)
	}
}

func TestPosSignerRefusesOtherKeys(t *testing.T) {
	if s, err := NewPosCommandSigner("k1", " "); s != nil || err != nil {
		t.Fatalf("no key: %v %v", s, err)
	}
	p256, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	must(t, err)
	sec1, err := x509.MarshalECPrivateKey(p256) // what openssl genpkey writes
	must(t, err)
	if s, err := NewPosCommandSigner("k1", base64.StdEncoding.EncodeToString(sec1)); s == nil || err != nil {
		t.Fatalf("SEC 1 key: %v", err)
	}
	p384, err := ecdsa.GenerateKey(elliptic.P384(), rand.Reader)
	must(t, err)
	der, err := x509.MarshalPKCS8PrivateKey(p384)
	must(t, err)
	for _, key := range []string{"secret-text", base64.StdEncoding.EncodeToString([]byte("secret")), base64.StdEncoding.EncodeToString(der)} {
		_, err := NewPosCommandSigner("k1", key)
		if !errors.Is(err, errPosKey) || strings.Contains(err.Error(), "secret") {
			t.Fatalf("key: %v", err)
		}
	}
	if _, err := NewPosCommandSigner("k=1", base64.StdEncoding.EncodeToString(der)); !errors.Is(err, errPosKeyID) {
		t.Fatalf("key id: %v", err)
	}
}
