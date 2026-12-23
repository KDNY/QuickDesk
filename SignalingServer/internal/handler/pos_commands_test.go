package handler

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"

	"quickdesk/signaling/internal/accesscode"
	"quickdesk/signaling/internal/repository"
	"quickdesk/signaling/internal/service"

	"github.com/alicebob/miniredis/v2"
	"github.com/gin-gonic/gin"
	"github.com/gorilla/websocket"
	"github.com/redis/go-redis/v9"
	"gorm.io/driver/postgres"
	"gorm.io/gorm"
)

type signalServer struct {
	*testing.T
	db     *gorm.DB
	tokens *service.TokenService
	h      *RealtimeHandler
	url    string
}

// newSignalServer needs TEST_DATABASE_URL, like newWebServer. Device 111111111
// is registered.
func newSignalServer(t *testing.T) *signalServer {
	t.Helper()
	dsn := os.Getenv("TEST_DATABASE_URL")
	if dsn == "" {
		t.Skip("TEST_DATABASE_URL is not set")
	}
	gin.SetMode(gin.TestMode)
	check := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	cipher, err := accesscode.NewCipher(base64.StdEncoding.EncodeToString([]byte(strings.Repeat("k", 32))))
	check(err)
	accesscode.Register(cipher)
	const schema = "signal_test"
	root, err := gorm.Open(postgres.Open(dsn), &gorm.Config{})
	check(err)
	drop := func() { root.Exec("DROP SCHEMA IF EXISTS " + schema + " CASCADE") }
	drop()
	t.Cleanup(func() { drop(); closeDB(root) })
	check(root.Exec("CREATE SCHEMA " + schema).Error)
	db, err := gorm.Open(postgres.Open(dsn+" search_path="+schema), &gorm.Config{})
	check(err)
	t.Cleanup(func() { closeDB(db) })
	ddl, err := os.ReadFile("../../migrations/001_init.sql")
	check(err)
	check(db.Exec(string(ddl)).Error)
	check(db.Exec("INSERT INTO devices (device_id, device_uuid) VALUES ('111111111', 'u1')").Error)

	rdb := redis.NewClient(&redis.Options{Addr: miniredis.RunT(t).Addr()})
	businesses, err := service.NewBusinessService(db, service.NewSessionRecordingService(db), "home-key")
	check(err)
	tokens := service.NewTokenService(rdb)
	presence := service.NewPresenceService(rdb, "test")
	check(presence.Heartbeat(context.Background(), "111111111"))
	devices := service.NewDeviceService(repository.NewDeviceRepository(db), service.NewDeviceSecretService())
	h := NewRealtimeHandler(tokens, service.NewEventBus(rdb), presence, devices,
		service.NewFavoriteService(db), service.NewMetricsService(), rdb, service.NewUserService(db, service.UserServiceDeps{}), businesses)
	router := gin.New()
	router.GET("/signal", h.HandleSignal)
	server := httptest.NewServer(router)
	t.Cleanup(server.Close)
	return &signalServer{T: t, db: db, tokens: tokens, h: h, url: "ws" + strings.TrimPrefix(server.URL, "http") + "/signal"}
}

// closeDB gives its connections back: the database has room for only so many.
func closeDB(db *gorm.DB) {
	if pool, err := db.DB(); err == nil {
		_ = pool.Close()
	}
}

type frame map[string]interface{}

func (s *signalServer) connect(role service.SignalRole) (*websocket.Conn, string) {
	s.Helper()
	token, _, err := s.tokens.IssueSignalToken(context.Background(), service.SignalTokenPayload{DeviceID: "111111111", BusinessID: 1, Role: role})
	if err != nil {
		s.Fatal(err)
	}
	conn, _, err := websocket.DefaultDialer.Dial(s.url, nil)
	if err != nil {
		s.Fatal(err)
	}
	s.Cleanup(func() { _ = conn.Close() })
	s.write(conn, frame{"type": "auth", "signal_token": token, "role": string(role), "device_id": "111111111", "client_id": "cli-1"})
	hello := s.read(conn)
	if hello["type"] != "auth_ok" {
		s.Fatalf("auth: %v", hello)
	}
	s.until("registered", func() bool {
		s.h.signalMu.RLock()
		defer s.h.signalMu.RUnlock()
		if role == service.SignalRoleHost {
			sc := s.h.signalHosts["111111111"]
			return sc != nil && sc.sessionID == hello["session_id"] && s.h.presence.IsOnline(context.Background(), "111111111")
		}
		return s.h.signalClient["111111111"]["cli-1"] != nil
	})
	return conn, hello["session_id"].(string)
}

func (s *signalServer) until(what string, ok func() bool) {
	s.Helper()
	for i := 0; i < 500; i++ {
		if ok() {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	s.Fatalf("%s: not in time", what)
}

func (s *signalServer) write(conn *websocket.Conn, v interface{}) {
	s.Helper()
	text, isText := v.(string)
	if !isText {
		text = string(mustMarshal(v))
	}
	if err := conn.WriteMessage(websocket.TextMessage, []byte(text)); err != nil {
		s.Fatal(err)
	}
}

func (s *signalServer) read(conn *websocket.Conn) frame {
	s.Helper()
	_ = conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	var f frame
	if err := conn.ReadJSON(&f); err != nil {
		s.Fatal(err)
	}
	return f
}

type asked struct {
	text string
	err  error
}

func (s *signalServer) ask(ctx context.Context) chan asked {
	out := make(chan asked, 1)
	go func() {
		text, err := s.h.AskHost(ctx, "111111111", "signed")
		out <- asked{text, err}
	}()
	return out
}

func (s *signalServer) want(what string, got chan asked, text string, err error) {
	s.Helper()
	select {
	case a := <-got:
		if a.text != text || !errors.Is(a.err, err) {
			s.Fatalf("%s: got %q, %v, want %q, %v", what, a.text, a.err, text, err)
		}
	case <-time.After(5 * time.Second):
		s.Fatalf("%s: no answer", what)
	}
}

func TestPosCommandOverTheHostConnection(t *testing.T) {
	s := newSignalServer(t)
	ctx := context.Background()
	s.want("no host", s.ask(ctx), "", service.ErrPosNotDelivered)

	host, session := s.connect(service.SignalRoleHost)
	viewer, _ := s.connect(service.SignalRoleClient)

	got := s.ask(ctx)
	command := s.read(host)
	if command["type"] != "pos_command" || command["session_id"] != session || command["body"] != "signed" || command["client_id"] != nil {
		t.Fatalf("frame %v", command)
	}
	id := command["id"].(string)

	// A viewer knows the id somehow, and an answer comes for another id.
	s.write(viewer, frame{"type": "pos_command_result", "id": id, "body": "forged"})
	s.write(host, frame{"type": "pos_command_result", "id": "other", "body": "stray"})
	s.write(host, frame{"type": "pos_command_result", "id": id, "body": "answer"})
	s.write(host, frame{"type": "pos_command_result", "id": id, "body": "second"})
	s.want("answer", got, "answer", nil)

	for code, want := range map[string]error{
		"NOT_DELIVERED": service.ErrPosNotDelivered, "NO_ANSWER": service.ErrPosNoAnswer, "ANSWER_TOO_BIG": service.ErrPosNoAnswer,
	} {
		got = s.ask(ctx)
		s.write(host, frame{"type": "pos_command_result", "id": s.read(host)["id"], "error": code})
		s.want(code, got, "", want)
	}

	// Two at once, answered the other way round.
	first := s.ask(ctx)
	a := s.read(host)
	second := s.ask(ctx)
	b := s.read(host)
	s.write(host, frame{"type": "pos_command_result", "id": b["id"], "body": "b"})
	s.write(host, frame{"type": "pos_command_result", "id": a["id"], "body": "a"})
	s.want("first", first, "a", nil)
	s.want("second", second, "b", nil)

	short, cancel := context.WithTimeout(ctx, 50*time.Millisecond)
	defer cancel()
	got = s.ask(short)
	s.read(host)
	s.want("silent app", got, "", service.ErrPosNoAnswer)

	// A new connection can't answer what the old one was asked, and the drop
	// itself says nothing about the command.
	got = s.ask(ctx)
	id = s.read(host)["id"].(string)
	again, _ := s.connect(service.SignalRoleHost)
	s.want("reconnected", got, "", service.ErrPosNoAnswer)
	s.write(again, frame{"type": "pos_command_result", "id": id, "body": "late"})
}

func TestViewerCannotSpeakForTheServer(t *testing.T) {
	s := newSignalServer(t)
	host, session := s.connect(service.SignalRoleHost)
	viewer, viewerSession := s.connect(service.SignalRoleClient)
	if viewerSession == session {
		t.Fatal("the viewer got the host's session id")
	}
	forged := `{"type":"pos_command","id":"x","body":"y"}`
	// Only objects get through, and always with the viewer's name on them.
	for _, text := range []string{"\ufeff" + forged, "[" + forged + "]", `"text"`, "null", "<iq/>", forged + forged} {
		s.write(viewer, text)
	}
	s.write(viewer, forged)
	if got := s.read(host); got["client_id"] != "cli-1" || got["type"] != "pos_command" || got["session_id"] != nil {
		t.Fatalf("frame %v", got)
	}
	s.write(viewer, `{"payload":"<iq/>","client_id":"someone-else"}`)
	if got := s.read(host); got["client_id"] != "cli-1" || got["payload"] != "<iq/>" {
		t.Fatalf("frame %v", got)
	}
}

func TestHeartbeatStoresThePos(t *testing.T) {
	s := newSignalServer(t)
	ctx := context.Background()
	var body heartbeatReq
	if err := json.Unmarshal([]byte(`{"pos":{"restaurant_id":"rest-1","device_id":"pos-1","remote_commands":true}}`), &body); err != nil {
		t.Fatal(err)
	}
	stored := func(want string) {
		t.Helper()
		d, err := s.h.devices.GetByDeviceID(ctx, "111111111")
		if err != nil {
			t.Fatal(err)
		}
		if got := string(mustMarshal(posJSON(d))); got != want {
			t.Fatalf("pos %s, want %s", got, want)
		}
	}
	update := func(restaurant, pos string, on bool) {
		t.Helper()
		if err := s.h.devices.UpdatePos(ctx, "111111111", restaurant, pos, on); err != nil {
			t.Fatal(err)
		}
	}
	stored(`null`)
	update(body.Pos.RestaurantID, body.Pos.DeviceID, body.Pos.RemoteCommands)
	stored(`{"device_id":"pos-1","remote_commands":true,"restaurant_id":"rest-1","stopping":false}`)
	for _, bad := range []string{"", strings.Repeat("x", 129), "a\x00b", "\xff"} {
		update("rest-1", bad, true)
	}
	update("rest-1", "pos-1", false)
	stored(`{"device_id":"pos-1","remote_commands":false,"restaurant_id":"rest-1","stopping":false}`)
	// A stop stays when the tablet is paired again, but not for another restaurant.
	if err := s.db.Exec("UPDATE devices SET pos_stop_at = NOW(), pos_stop_by = 'kim'").Error; err != nil {
		t.Fatal(err)
	}
	update("rest-1", "pos-2", true)
	stored(`{"device_id":"pos-2","remote_commands":true,"restaurant_id":"rest-1","stopping":true}`)
	update("rest-2", "pos-2", true)
	stored(`{"device_id":"pos-2","remote_commands":true,"restaurant_id":"rest-2","stopping":false}`)
}
