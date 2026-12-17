package service

import (
	"errors"
	"testing"

	"quickdesk/signaling/internal/models"
)

func uidPtr(v uint) *uint { return &v }

// Binding exposes the access code and code-free control, so only the current
// owner may re-bind without proof (device-claim hole, 2026-12-17).
func TestCheckBindProof(t *testing.T) {
	cases := []struct {
		name string
		dev  models.Device
		user uint
		code string
		want error
	}{
		{"owner rebinds without code", models.Device{UserID: uidPtr(1), AccessCode: "123456"}, 1, "", nil},
		{"unbound device, no code", models.Device{AccessCode: "123456"}, 2, "", ErrBindProofRequired},
		{"unbound device, right code", models.Device{AccessCode: "123456"}, 2, "123456", nil},
		{"unbound device, wrong code", models.Device{AccessCode: "123456"}, 2, "654321", ErrBindProofInvalid},
		{"takeover, no code", models.Device{UserID: uidPtr(1), AccessCode: "123456"}, 2, "", ErrBindProofRequired},
		{"takeover, wrong code", models.Device{UserID: uidPtr(1), AccessCode: "123456"}, 2, "12345", ErrBindProofInvalid},
		{"takeover, right code", models.Device{UserID: uidPtr(1), AccessCode: "123456"}, 2, "123456", nil},
		{"device never set a code", models.Device{}, 2, "anything", ErrBindProofInvalid},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			d := tc.dev
			if got := CheckBindProof(&d, tc.user, tc.code); !errors.Is(got, tc.want) {
				t.Fatalf("CheckBindProof() = %v, want %v", got, tc.want)
			}
		})
	}
}
