package handler

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"

	"quickdesk/signaling/internal/accesscode"
	"quickdesk/signaling/internal/middleware"
	"quickdesk/signaling/internal/models"
	"quickdesk/signaling/internal/service"

	"github.com/alicebob/miniredis/v2"
	"github.com/gin-gonic/gin"
	"github.com/redis/go-redis/v9"
	"golang.org/x/crypto/bcrypt"
	"gorm.io/driver/postgres"
	"gorm.io/gorm"
)

const webOrigin = "https://web.example"

type webOrigins struct{}

func (webOrigins) GetAllowedOrigins() []string { return []string{webOrigin} }

type webServer struct {
	t          *testing.T
	db         *gorm.DB
	router     *gin.Engine
	businesses *service.BusinessService
	other      models.Business
	otherKey   string
}

// newWebServer needs an empty PostgreSQL database in TEST_DATABASE_URL, like
// the tests of package service. Accounts "owner" (home business) and "cook"
// (business Other, web access on) have the password "right-1".
func newWebServer(t *testing.T) *webServer {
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

	const schema = "web_signin_test"
	root, err := gorm.Open(postgres.Open(dsn), &gorm.Config{})
	check(err)
	drop := func() { root.Exec("DROP SCHEMA IF EXISTS " + schema + " CASCADE") }
	drop()
	t.Cleanup(drop)
	check(root.Exec("CREATE SCHEMA " + schema).Error)
	db, err := gorm.Open(postgres.Open(dsn+" search_path="+schema), &gorm.Config{})
	check(err)
	ddl, err := os.ReadFile("../../migrations/001_init.sql")
	check(err)
	check(db.Exec(string(ddl)).Error)

	rdb := redis.NewClient(&redis.Options{Addr: miniredis.RunT(t).Addr()})
	businesses, err := service.NewBusinessService(db, service.NewSessionRecordingService(db), "home-key")
	check(err)
	form := service.NewBusinessForm()
	form.Name, form.WebAccess = "Other", true
	other, key, err := businesses.Create(context.Background(), form)
	check(err)
	hash, err := bcrypt.GenerateFromPassword([]byte("right-1"), bcrypt.MinCost)
	check(err)
	for name, business := range map[string]uint{"owner": models.HomeBusinessID, "cook": other.ID} {
		check(db.Exec("INSERT INTO users (username, password, business_id) VALUES (?, ?, ?)", name, string(hash), business).Error)
	}

	users := service.NewUserService(db, service.UserServiceDeps{})
	tokens := service.NewTokenService(rdb)
	auth := NewAuthHandler(users, tokens, nil, service.NewEventBus(rdb), businesses, service.NewRateLimitService(rdb))
	router := gin.New()
	check(router.SetTrustedProxies([]string{"127.0.0.0/8"}))
	v1 := router.Group("/v1", middleware.NewAPIKeyAuth(businesses, webOrigins{}, tokens, users).Required())
	v1.POST("/auth/sessions", auth.CreateSession)
	v1.POST("/auth/tokens:refresh", auth.RefreshToken)
	who := func(c *gin.Context) { c.String(http.StatusOK, middleware.CurrentBusiness(c).Name) }
	v1.POST("/auth/register", who)
	v1.POST("/devices:provision", who)
	v1.GET("/ice-config", who)
	v1.GET("/features", who)
	v1.POST("/devices/:device_id/access-code:verify", who)
	v1.GET("/me", middleware.NewUserAuth(tokens, users).Required(), who)
	return &webServer{t: t, db: db, router: router, businesses: businesses, other: other, otherKey: key}
}

func (s *webServer) call(method, path, body string, headers ...string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, path, strings.NewReader(body))
	req.RemoteAddr = "127.0.0.1:1234"
	for i := 0; i < len(headers); i += 2 {
		req.Header.Set(headers[i], headers[i+1])
	}
	w := httptest.NewRecorder()
	s.router.ServeHTTP(w, req)
	return w
}

func (s *webServer) signIn(name, password string, headers ...string) *httptest.ResponseRecorder {
	return s.call("POST", "/v1/auth/sessions", fmt.Sprintf(`{"identifier":%q,"password":%q}`, name, password),
		append([]string{"Origin", webOrigin}, headers...)...)
}

func (s *webServer) want(what string, w *httptest.ResponseRecorder, status int, contains string) {
	s.t.Helper()
	if w.Code != status || !strings.Contains(w.Body.String(), contains) {
		s.t.Fatalf("%s: %d %s, want %d with %q", what, w.Code, w.Body.String(), status, contains)
	}
}

func TestWebSignInUsesTheBusinessOfTheAccount(t *testing.T) {
	s := newWebServer(t)
	w := s.signIn("cook", "right-1")
	s.want("sign-in", w, 200, "access_token")
	var session struct {
		Access  string `json:"access_token"`
		Refresh string `json:"refresh_token"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &session); err != nil {
		t.Fatal(err)
	}
	signedIn := []string{"Origin", webOrigin, "Authorization", "Bearer " + session.Access}
	for _, path := range []string{"/v1/me", "/v1/ice-config", "/v1/features"} {
		s.want(path, s.call("GET", path, "", signedIn...), 200, "Other")
	}
	s.want("verify", s.call("POST", "/v1/devices/1/access-code:verify", "{}", signedIn...), 200, "Other")

	// What needs a key stays closed, signed in or not.
	for _, path := range []string{"/v1/auth/register", "/v1/devices:provision"} {
		s.want(path, s.call("POST", path, "{}", signedIn...), 403, "KEY_NEEDED")
	}
	// The token alone, from somewhere else, is not enough.
	s.want("no origin", s.call("GET", "/v1/me", "", "Authorization", "Bearer "+session.Access), 403, "KEY_INVALID")

	refreshed := s.call("POST", "/v1/auth/tokens:refresh", fmt.Sprintf(`{"refresh_token":%q}`, session.Refresh), "Origin", webOrigin)
	s.want("refresh", refreshed, 200, "refresh_token")
	if err := json.Unmarshal(refreshed.Body.Bytes(), &session); err != nil {
		t.Fatal(err)
	}
	signedIn[3] = "Bearer " + session.Access

	// Turning the switch off stops a session that is already there.
	form := service.FormOf(s.other)
	form.WebAccess = false
	if _, err := s.businesses.Update(context.Background(), s.other.ID, form); err != nil {
		t.Fatal(err)
	}
	s.want("switched off", s.call("GET", "/v1/me", "", signedIn...), 403, "WEB_ACCESS_OFF")
	s.want("refresh switched off", s.call("POST", "/v1/auth/tokens:refresh", fmt.Sprintf(`{"refresh_token":%q}`, session.Refresh), "Origin", webOrigin), 401, "REFRESH_INVALID")
	s.want("sign-in switched off", s.signIn("cook", "right-1"), 403, "WEB_ACCESS_OFF")
	// The apps, which send a key, don't notice.
	s.want("app", s.call("GET", "/v1/me", "", "X-API-Key", s.otherKey, "Authorization", "Bearer "+session.Access), 200, "Other")
}

func TestWebNeedsSignInAndSwitch(t *testing.T) {
	s := newWebServer(t)
	for _, path := range []string{"/v1/ice-config", "/v1/features", "/v1/me"} {
		s.want(path, s.call("GET", path, "", "Origin", webOrigin), 401, "TOKEN_EXPIRED")
	}
	s.want("verify", s.call("POST", "/v1/devices/1/access-code:verify", "{}", "Origin", webOrigin), 401, "TOKEN_EXPIRED")
	s.want("other origin", s.call("GET", "/v1/ice-config", "", "Origin", "https://evil.example"), 403, "KEY_INVALID")
	s.want("wrong key", s.call("GET", "/v1/ice-config", "", "Origin", webOrigin, "X-API-Key", "nope"), 403, "KEY_INVALID")

	// The home business starts with the switch off, and only the right
	// password tells.
	s.want("right password", s.signIn("owner", "right-1"), 403, "WEB_ACCESS_OFF")
	s.want("wrong password", s.signIn("owner", "wrong"), 401, "INVALID_CREDENTIALS")
	s.want("empty name", s.signIn(" ", "right-1"), 401, "INVALID_CREDENTIALS")
}

func TestWebPasswordGuessesAreLimited(t *testing.T) {
	s := newWebServer(t)
	for i := 0; i < 20; i++ {
		s.want("right password", s.signIn("cook", "right-1"), 200, "access_token")
	}
	// An invented X-Forwarded-For doesn't make a new visitor: the proxy adds
	// the real address last.
	guess := func(i int) *httptest.ResponseRecorder {
		return s.signIn("cook", "wrong", "X-Forwarded-For", fmt.Sprintf("203.0.113.%d, 198.51.100.7", i))
	}
	for i := 0; i < 5; i++ {
		s.want("guess", guess(i), 401, "INVALID_CREDENTIALS")
	}
	s.want("guess 6", guess(6), 429, "TOO_MANY_ATTEMPTS")
	s.want("right password after guesses", s.signIn("cook", "right-1", "X-Forwarded-For", "198.51.100.7"), 429, "TOO_MANY_ATTEMPTS")
	s.want("from elsewhere", s.signIn("cook", "right-1", "X-Forwarded-For", "198.51.100.8"), 200, "access_token")

	// Trying other names from one address runs out too.
	last := 0
	for i := 0; i < 30 && last != 429; i++ {
		last = s.signIn(fmt.Sprintf("name%d", i), "wrong", "X-Forwarded-For", "198.51.100.9").Code
	}
	if last != 429 {
		t.Fatal("30 names from one address were not limited")
	}
}

func TestAppSaysWhenTheKeyIsOfAnotherBusiness(t *testing.T) {
	s := newWebServer(t)
	signIn := func(name, password string) *httptest.ResponseRecorder {
		return s.call("POST", "/v1/auth/sessions", fmt.Sprintf(`{"identifier":%q,"password":%q}`, name, password), "X-API-Key", s.otherKey)
	}
	s.want("own account", signIn("cook", "right-1"), 200, "access_token")
	for i := 0; i < 8; i++ {
		s.want("other business", signIn("owner", "right-1"), 403, "ACCOUNT_OTHER_BUSINESS")
	}
	s.want("unknown name", signIn("nobody", "right-1"), 401, "INVALID_CREDENTIALS")
	s.want("no name", signIn(" ", "right-1"), 401, "INVALID_CREDENTIALS")
	// Only the right password tells, and guessing doesn't find it.
	for i := 0; i < 5; i++ {
		s.want("guess", signIn("owner", "wrong"), 401, "INVALID_CREDENTIALS")
	}
	s.want("right password after guesses", signIn("owner", "right-1"), 401, "INVALID_CREDENTIALS")
	s.want("own account after guesses", signIn("cook", "right-1"), 200, "access_token")

	if err := s.db.Exec("UPDATE users SET status = false WHERE username = 'owner'").Error; err != nil {
		t.Fatal(err)
	}
	s.want("disabled account", signIn("owner", "right-1"), 401, "INVALID_CREDENTIALS")
}
