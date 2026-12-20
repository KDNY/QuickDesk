package service

import (
	"bytes"
	"context"
	"encoding/json"
	"image/png"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"quickdesk/signaling/internal/config"
	"quickdesk/signaling/internal/models"
)

func keyEmails(t *testing.T, cfg config.EmailConfig, handler http.HandlerFunc) *KeyEmailService {
	t.Helper()
	srv := httptest.NewServer(handler)
	old := resendURL
	resendURL = srv.URL
	t.Cleanup(func() { resendURL = old; srv.Close() })
	return NewKeyEmailService(cfg, &SettingsService{cache: &models.Settings{SiteName: "DialPOS Support"}})
}

var testEmailConfig = config.EmailConfig{
	ResendKey: "re_test", From: "Support <no-reply@example.com>", Enabled: true,
	DownloadURL: "https://example.com/downloads", DownloadCode: "open-123", SupportPhone: "555-0100",
}

func TestKeyEmailHasTheKeyAndAQRCode(t *testing.T) {
	var auth string
	var sent struct {
		From, Subject, HTML, Text string
		To                        []string
		Attachments               []struct {
			Content   []byte
			ContentID string `json:"content_id"`
		}
	}
	s := keyEmails(t, testEmailConfig, func(w http.ResponseWriter, r *http.Request) {
		auth = r.Header.Get("Authorization")
		raw, _ := io.ReadAll(r.Body)
		if err := json.Unmarshal(raw, &sent); err != nil {
			t.Error(err)
		}
		_, _ = w.Write([]byte(`{"id":"1"}`))
	})
	must(t, s.Send(context.Background(), "owner@example.com", `Ben & Jo <b>`, "dsk_0123"))

	if auth != "Bearer re_test" || sent.From != testEmailConfig.From || len(sent.To) != 1 || sent.To[0] != "owner@example.com" {
		t.Fatalf("auth %q from %q to %v", auth, sent.From, sent.To)
	}
	for _, want := range []string{"dsk_0123", "https://example.com/downloads", "open-123", "555-0100", "DialPOS Support"} {
		if !strings.Contains(sent.HTML, want) || !strings.Contains(sent.Text, want) {
			t.Errorf("%q is missing from the email", want)
		}
	}
	if !strings.Contains(sent.HTML, "Ben &amp; Jo &lt;b&gt;") || !strings.Contains(sent.Text, "Ben & Jo <b>") {
		t.Error("business name not escaped in HTML, or escaped in text")
	}
	if len(sent.Attachments) != 1 || !strings.Contains(sent.HTML, "cid:"+sent.Attachments[0].ContentID) {
		t.Fatal("the QR code is not the image in the email")
	}
	if _, err := png.Decode(bytes.NewReader(sent.Attachments[0].Content)); err != nil {
		t.Fatal(err)
	}
}

func TestKeyEmailFailures(t *testing.T) {
	s := keyEmails(t, testEmailConfig, func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusForbidden)
		_, _ = w.Write([]byte(`{"message":"The domain is not verified"}`))
	})
	err := s.Send(context.Background(), "owner@example.com", "Noodle Bar", "dsk_0123")
	wantErr(t, "refused by Resend", err, ErrEmailFailed)
	if !strings.Contains(err.Error(), "not verified") || strings.Contains(err.Error(), "dsk_0123") {
		t.Fatalf("message: %v", err)
	}

	off := NewKeyEmailService(config.EmailConfig{}, nil)
	wantErr(t, "not set up", off.Send(context.Background(), "owner@example.com", "Noodle Bar", "dsk_0123"), ErrEmailOff)
}

func TestParseEmail(t *testing.T) {
	if got, err := ParseEmail(" owner@example.com "); err != nil || got != "owner@example.com" {
		t.Fatalf("%q %v", got, err)
	}
	for _, bad := range []string{"", "owner", "Owner <owner@example.com>", "a@example.com, b@example.com", "a@example.com\r\nBcc: b@example.com"} {
		if _, err := ParseEmail(bad); err == nil {
			t.Errorf("%q accepted", bad)
		}
	}
}
