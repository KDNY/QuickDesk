package service

import (
	"context"
	"errors"
	"testing"

	"github.com/alicebob/miniredis/v2"
	"github.com/redis/go-redis/v9"
)

func TestSignedOutSessionsStopAtOnce(t *testing.T) {
	ctx := context.Background()
	s := NewTokenService(redis.NewClient(&redis.Options{Addr: miniredis.RunT(t).Addr()}))
	works := func(tok SessionTokens) bool {
		_, err := s.VerifyAccessToken(ctx, ScopeUser, tok.AccessToken)
		return err == nil
	}

	login, err := s.IssueSession(ctx, ScopeUser, 1, SessionMetadata{})
	must(t, err)
	other, err := s.IssueSession(ctx, ScopeUser, 2, SessionMetadata{})
	must(t, err)
	if id, ok := s.RefreshSubject(ctx, ScopeUser, login.RefreshToken); !ok || id != 1 {
		t.Fatalf("RefreshSubject = %d, %v", id, ok)
	}
	next, err := s.RotateRefreshToken(ctx, ScopeUser, login.RefreshToken) // looking did not use it up
	must(t, err)
	if !works(login) || !works(next) || !works(other) {
		t.Fatal("live sessions must work")
	}

	s.RevokeAllForSubject(ctx, ScopeUser, 1)
	if works(login) || works(next) {
		t.Fatal("access token still works after signing out everywhere")
	}
	if _, err := s.RotateRefreshToken(ctx, ScopeUser, next.RefreshToken); !errors.Is(err, ErrRefreshInvalid) {
		t.Fatalf("refresh after signing out: %v", err)
	}
	if !works(other) {
		t.Fatal("another account was signed out")
	}
	again, err := s.IssueSession(ctx, ScopeUser, 1, SessionMetadata{})
	must(t, err)
	if !works(again) {
		t.Fatal("signing in again must work")
	}
}
